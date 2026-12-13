#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Sums up a run of Tools/bench-transitions.sh, or compares two.

    analyse.py summary build/bench/<label>      # prints and writes summary.tsv
    analyse.py compare build/bench/<a> build/bench/<b>
"""

import csv
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

COLUMNS = [
    "sequence", "label", "kind", "n", "median_ms", "p95_ms", "max_ms",
    "frames", "expected", "hitches", "hitch_ms", "longest_frame_ms", "main_longest_ms",
    "trigger_to_change_ms", "first_frame_ms", "frames_before_present", "no_source_tile", "grid_jump_max", "clip_ready_ms",
    "interrupted", "gave_up", "violations",
]

# What compare sets side by side, with the summary column each comes from.
COMPARED = [
    ("median_ms", "median ms"), ("p95_ms", "p95 ms"), ("hitches", "hitches"), ("hitch_ms", "hitch ms"),
    ("longest_frame_ms", "longest frame"), ("main_longest_ms", "main busy"), ("trigger_to_change_ms", "to change"),
    ("no_source_tile", "no source tile"), ("violations", "violations"),
]


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]


def number(value):
    if value is None:
        return ""
    if isinstance(value, float):
        return f"{value:.1f}"
    return str(value)


def read_run(folder):
    """Each sequence's intervals and violations, from <sequence>.jsonl."""
    runs = {}
    for path in sorted(folder.glob("*.jsonl")):
        lines = []
        for text in path.read_text().splitlines():
            try:
                lines.append(json.loads(text))
            except json.JSONDecodeError:
                continue
        runs[path.stem] = lines
    return runs


def summarise(folder):
    rows = []
    for sequence, lines in read_run(folder).items():
        groups = defaultdict(list)
        violations = defaultdict(int)
        for line in lines:
            if line.get("kind") == "violation":
                violations[line.get("label", "")] += 1
                continue
            if line.get("kind") != "interval":
                continue
            name = line.get("name", "")
            kind = "sequence" if line.get("span") else name
            groups[(line.get("label", ""), kind)].append(line)
        labels_seen = set()
        for (label, kind), items in sorted(groups.items(), key=lambda pair: (pair[0][0], pair[0][1])):
            durations = [item["durationMs"] for item in items]
            def values(key):
                return [item[key] for item in items if isinstance(item.get(key), (int, float)) and not isinstance(item.get(key), bool)]
            # Steps scroll the grid along with them, so only an open or close moving it is a jump.
            jumps = [abs(item["offsetEnd"] - item["offsetStart"]) for item in items if kind in ("open", "close") and "offsetEnd" in item]
            trigger = values("triggerToChangeMs")
            first = values("firstFrameAfterChangeMs")
            clip = values("clipReadyMs")
            main = values("mainLongestMs")
            # A violation belongs to the label it was found under; it's counted once, on its first row.
            counted = violations.get(label, 0) if label not in labels_seen else 0
            labels_seen.add(label)
            rows.append({
                "sequence": sequence, "label": label, "kind": kind, "n": len(items),
                "median_ms": statistics.median(durations), "p95_ms": percentile(durations, 0.95), "max_ms": max(durations),
                "frames": sum(values("frames")), "expected": sum(values("expectedFrames")),
                "hitches": sum(values("hitches")), "hitch_ms": round(sum(values("hitchMs")), 1),
                "longest_frame_ms": max(values("longestFrameMs"), default=None),
                "main_longest_ms": max(main, default=None),
                "trigger_to_change_ms": statistics.median(trigger) if trigger else None,
                "first_frame_ms": statistics.median(first) if first else None,
                # A pop-in rather than a zoom would show here as no tile on screen to grow from.
                # Whether the photo was drawn over its tile before growing is for the strips to say:
                # the frame count before presenting is often 0 on opens that visibly zoom.
                "frames_before_present": statistics.median(values("framesBeforePresent")) if values("framesBeforePresent") else None,
                "no_source_tile": sum(1 for item in items if item.get("sourceTile") is False) if kind == "open" else None,
                "grid_jump_max": max(jumps, default=None),
                "clip_ready_ms": statistics.median(clip) if clip else None,
                "interrupted": sum(1 for item in items if item.get("interrupted")),
                "gave_up": sum(1 for item in items if item.get("gaveUp")),
                "violations": counted,
            })
        for label, count in violations.items():
            if label not in labels_seen:
                rows.append({"sequence": sequence, "label": label, "kind": "violation", "n": 0, "violations": count})
    return rows


def write_tsv(rows, path):
    with path.open("w", newline="") as file:
        writer = csv.writer(file, delimiter="\t")
        writer.writerow(COLUMNS)
        for row in rows:
            writer.writerow([number(row.get(column)) for column in COLUMNS])


def print_table(header, rows):
    widths = [max(len(str(cell)) for cell in column) for column in zip(header, *rows)]
    for line in [header] + rows:
        print("  ".join(str(cell).ljust(width) for cell, width in zip(line, widths)).rstrip())


def summary(folder):
    rows = summarise(folder)
    write_tsv(rows, folder / "summary.tsv")
    shown = ["sequence", "label", "kind", "n", "median_ms", "p95_ms", "max_ms", "frames", "expected", "hitches",
             "hitch_ms", "longest_frame_ms", "main_longest_ms", "trigger_to_change_ms", "frames_before_present", "no_source_tile", "grid_jump_max",
             "clip_ready_ms", "violations"]
    print_table(shown, [[number(row.get(column)) for column in shown] for row in rows])
    tests = folder / "tests.tsv"
    if tests.exists():
        failed = [line.split("\t")[0] for line in tests.read_text().splitlines() if line.endswith("failed")]
        if failed:
            print(f"\nTests that failed: {', '.join(failed)} (see their -test.log)")
    for sequence, lines in read_run(folder).items():
        for line in lines:
            if line.get("kind") == "violation":
                print(f"violation  {sequence}  {line.get('label')}: {line.get('message')}")
    print(f"\nWrote {folder / 'summary.tsv'}")


def read_summary(folder):
    path = folder / "summary.tsv"
    if not path.exists():
        rows = summarise(folder)
        write_tsv(rows, path)
    with path.open() as file:
        return {(row["sequence"], row["label"], row["kind"]): row for row in csv.DictReader(file, delimiter="\t")}


def compare(first, second):
    a, b = read_summary(first), read_summary(second)
    header = ["sequence", "label", "kind", "n"]
    for _, title in COMPARED:
        header += [f"{title} {first.name}", f"{title} {second.name}"]
    rows = []
    for key in sorted(set(a) | set(b)):
        left, right = a.get(key, {}), b.get(key, {})
        row = list(key) + [f"{left.get('n', '-')}/{right.get('n', '-')}"]
        for column, _ in COMPARED:
            row += [left.get(column, "-") or "-", right.get(column, "-") or "-"]
        rows.append(row)
    print_table(header, rows)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "summary":
        summary(Path(sys.argv[2]))
    elif len(sys.argv) == 4 and sys.argv[1] == "compare":
        compare(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        print(__doc__.strip())
        sys.exit(1)


if __name__ == "__main__":
    main()
