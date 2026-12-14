#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Looks through a bench run's screen recordings for freezes and jumps.

    video.py build/bench/<label>

The simulator records a frame only when the screen changes, so a still screen is a long gap
between frames. A freeze is such a gap of FREEZE_MS or more with motion on both sides: the frame
before it was changing at the frame rate, and the frame after it changed again. A jump is a frame
that differs from the one before by JUMP_RATIO times as much as its neighbours do.

Both are only leads. The recorder drops frames of its own when the Mac is busy, which reads as a
freeze; and much of what's on screen changes in one frame by design (a step swaps the photo
at once, buttons appear), which reads as a jump. Look at the strip before believing either.
Writes video-findings.tsv, and strips/<video>-<time>.png with the five frames around each.
Also strips/<video>-<label>-<open|close>-<n>.png: frames across the first few of each label's
transitions, found by the clock the probe and the recorder share (to within a frame or two),
to see whether the photo grew out of its tile or popped in.
"""

import bisect
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

FREEZE_MS = 40
# Mean grey-level change (0–255) over the scaled-down frame that counts as motion.
MOTION = 0.6
JUMP_RATIO = 4
JUMP_MIN = 3.0
# The worst of each kind per video, so a noisy recording doesn't bury the run in pictures.
MAX_STRIPS = 15
# Transition strips: how many of each label's opens and closes, and frames across each.
TRANSITIONS_PER_LABEL = 2
TRANSITION_SAMPLES = 8


def frame_changes(video):
    """(time, change from the frame before) for every frame after the first, in order."""
    command = [
        "ffmpeg", "-v", "fatal", "-i", str(video), "-fps_mode", "passthrough",
        "-vf", "scale=120:-2,format=gray,tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-",
        "-f", "null", "-",
    ]
    output = subprocess.run(command, capture_output=True, text=True, check=True).stdout
    frames, time = [], None
    for line in output.splitlines():
        match = re.search(r"pts_time:([0-9.]+)", line)
        if match:
            time = float(match.group(1))
            continue
        match = re.search(r"YAVG=([0-9.]+)", line)
        if match and time is not None:
            frames.append((time, float(match.group(1))))
    return frames


def first_time(video):
    command = ["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "frame=pts_time", "-of", "csv=p=0", "-read_intervals", "%+#1", str(video)]
    text = subprocess.run(command, capture_output=True, text=True).stdout.strip().splitlines()
    return float(text[0].strip(",")) if text else 0.0


def findings(times, deltas):
    found = []
    for i in range(2, len(times) - 1):
        gap = (times[i] - times[i - 1]) * 1000
        before_gap = (times[i - 1] - times[i - 2]) * 1000
        moving_before = deltas[i - 1] >= MOTION and before_gap < 30
        if gap >= FREEZE_MS and moving_before and deltas[i] >= MOTION:
            found.append(("freeze", i, times[i - 1], gap, f"{gap:.0f} ms still between moving frames; then a change of {deltas[i]:.1f}"))
    for i in range(1, len(deltas)):
        neighbours = [deltas[j] for j in range(max(1, i - 3), min(len(deltas), i + 4)) if j != i]
        if not neighbours:
            continue
        typical = sorted(neighbours)[len(neighbours) // 2]
        if deltas[i] >= JUMP_MIN and deltas[i] >= JUMP_RATIO * max(typical, 0.25):
            found.append(("jump", i, times[i], deltas[i] / max(typical, 0.25), f"change {deltas[i]:.1f} against {typical:.2f} around it"))
    return found


def transitions(run, video, times):
    """The first few opens and closes of each label, placed in the video by the clock the probe
    and the recorder share, each as the frames on screen at TRANSITION_SAMPLES moments across it."""
    probe, anchor = run / f"{video.stem}.jsonl", run / f"{video.stem}-video-start.txt"
    if not probe.exists() or not anchor.exists():
        return []
    lines = [json.loads(text) for text in probe.read_text().splitlines() if text.strip()]
    wall = next((line["wall"] for line in lines if line.get("kind") == "start"), None)
    if wall is None:
        return []
    offset = wall - float(anchor.read_text().strip()) + times[0]
    chosen, seen = [], {}
    for line in lines:
        if line.get("kind") != "interval" or line.get("name") not in ("open", "close"):
            continue
        key = (line["label"], line["name"])
        seen[key] = seen.get(key, 0) + 1
        if seen[key] > TRANSITIONS_PER_LABEL:
            continue
        begin = offset + line["start"] - 0.05
        length = line["durationMs"] / 1000 + 0.1
        moments = [begin + length * k / (TRANSITION_SAMPLES - 1) for k in range(TRANSITION_SAMPLES)]
        # The frame on screen at each moment: the last one recorded before it.
        frames = [max(0, bisect.bisect_right(times, moment) - 1) for moment in moments]
        name = f"{video.stem}-{line['label'].replace('/', '_')}-{line['name']}-{seen[key]}"
        chosen.append((name, frames))
    return chosen


def strips(video, chosen, folder):
    """One picture per (name, frame indices): the frames side by side, 200 points wide each."""
    if not chosen:
        return {}
    with tempfile.TemporaryDirectory() as scratch:
        # Every frame, small: a select filter naming a hundred frames runs ffmpeg out of memory.
        subprocess.run([
            "ffmpeg", "-v", "fatal", "-i", str(video), "-fps_mode", "passthrough",
            # Numbered in order: the simulator's recordings can repeat or go back in time, which
            # the JPEG encoder refuses.
            "-vf", "setpts=N/TB,scale=200:-2", "-enc_time_base", "1", "-q:v", "3", f"{scratch}/%06d.jpg",
        ], check=True)
        pictures = dict(enumerate(sorted(Path(scratch).glob("*.jpg"))))
        made = {}
        for name, frames in chosen:
            inputs = [pictures[j] for j in frames if j in pictures]
            if len(inputs) < 2:
                continue
            out = folder / f"{name}.png"
            command = ["ffmpeg", "-v", "fatal", "-y"]
            for path in inputs:
                command += ["-i", str(path)]
            command += ["-filter_complex", f"hstack=inputs={len(inputs)}", str(out)]
            subprocess.run(command, check=True)
            made[name] = out
        return made


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip())
        sys.exit(1)
    run = Path(sys.argv[1])
    folder = run / "strips"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    rows = []
    for video in sorted(run.glob("*.mp4")):
        changes = frame_changes(video)
        # The first frame has no change of its own; its time comes first.
        times = [first_time(video)] + [time for time, _ in changes]
        deltas = [0.0] + [change for _, change in changes]
        found = findings(times, deltas)
        chosen = []
        for kind in ("freeze", "jump"):
            worst = sorted((f for f in found if f[0] == kind), key=lambda f: -f[3])[:MAX_STRIPS]
            chosen += [(f"{video.stem}-{time:07.3f}-{kind}", list(range(max(0, i - 2), i + 3))) for kind, i, time, *_ in worst]
        moves = transitions(run, video, times)
        made = strips(video, chosen + moves, folder)
        for kind, i, time, size, note in sorted(found, key=lambda f: f[2]):
            strip = made.get(f"{video.stem}-{time:07.3f}-{kind}")
            rows.append([video.stem, f"{time:.3f}", kind, f"{size:.1f}", note, str(strip.relative_to(run)) if strip else ""])
        freezes = sum(1 for f in found if f[0] == "freeze")
        print(f"{video.stem}: {freezes} freezes, {len(found) - freezes} jumps, {len(moves)} transition strips")
    with (run / "video-findings.tsv").open("w") as file:
        file.write("video\ttime_s\tkind\tsize\tnote\tstrip\n")
        for row in rows:
            file.write("\t".join(row) + "\n")
    print(f"Wrote {run / 'video-findings.tsv'} and {folder}")


if __name__ == "__main__":
    main()
