#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Turns the call stacks in a tester's crash and freeze reports (MetricKit's JSON) into functions
and source lines, with `atos` and the dSYMs kept for each build. Apple's own `xcrun crashlog` reads
.ips and .crash files, but not these.

    Tools/symbolicate.py "Takeup Activity Log.zip"
    Tools/symbolicate.py report.json [folder of dSYMs or an .xcarchive ...]

It looks for dSYMs in release/dSYMs, where Tools/release-mac.sh and Tools/testflight-ios.sh keep each
build's (<version>-<build> for the Mac's, <version>-<build>-ios for the iPhone and iPad's), in Xcode's
archives, and in any folder given."""
import argparse, json, pathlib, re, subprocess, sys, zipfile

PROJECT = pathlib.Path(__file__).resolve().parent.parent


def main_checkout():
    """Where release/ is when this runs from a worktree: releases are made in the main checkout."""
    found = subprocess.run(["git", "-C", PROJECT, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                           capture_output=True, text=True)
    return pathlib.Path(found.stdout.strip()).parent if found.returncode == 0 else PROJECT


PLACES = list(dict.fromkeys([PROJECT / "release/dSYMs", main_checkout() / "release/dSYMs",
                             pathlib.Path.home() / "Library/Developer/Xcode/Archives"]))


def reports(path):
    if path.suffix != ".zip":
        return [(path.name, path.read_bytes())]
    with zipfile.ZipFile(path) as archive:
        return [(name, archive.read(name)) for name in sorted(archive.namelist())
                if name.endswith(".json") and not name.startswith("__MACOSX/")]


def find_dsyms(places):
    """Each binary's UUID, with the file holding its symbols and its architecture."""
    found = {}
    for dsym in (d for place in places for d in ([place] if place.suffix == ".dSYM" else place.rglob("*.dSYM"))):
        output = subprocess.run(["dwarfdump", "--uuid", dsym], capture_output=True, text=True).stdout
        for uuid, arch, binary in re.findall(r"UUID: (\S+) \((\S+)\) (.+)", output):
            found[uuid.upper()] = (binary, arch)
    return found


def offset(frame):
    """How far into its binary the frame is. Some systems have given the binary's load address
    as the offset: https://developer.apple.com/forums/thread/681967"""
    value = frame.get("offsetIntoBinaryTextSegment", 0)
    return value if value < 1 << 32 else frame.get("address", value) - value


def walk(frames):
    """Every frame with its depth, outermost in the file first."""
    waiting = [(frame, 0) for frame in reversed(frames)]
    while waiting:
        frame, depth = waiting.pop()
        yield frame, depth
        waiting.extend((sub, depth + 1) for sub in reversed(frame.get("subFrames", [])))


def symbolicate(frames, dsyms):
    wanted = {}
    for frame in frames:
        uuid = frame.get("binaryUUID", "").upper()
        if uuid in dsyms and offset(frame) >= 0:
            wanted.setdefault(uuid, set()).add(offset(frame))
    names = {}
    for uuid, offsets in wanted.items():
        binary, arch = dsyms[uuid]
        offsets = sorted(offsets)
        output = subprocess.run(["xcrun", "atos", "-arch", arch, "-o", binary, "-offset", "-f", "/dev/stdin"],
                                input="\n".join(map(hex, offsets)), capture_output=True, text=True, check=True).stdout
        names.update(zip(((uuid, o) for o in offsets), output.splitlines()))
    return names


def main():
    # A stack overflow's frames are nested hundreds deep, which the JSON parser counts too.
    sys.setrecursionlimit(50_000)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("report", type=pathlib.Path)
    parser.add_argument("dsyms", type=pathlib.Path, nargs="*")
    arguments = parser.parse_args()

    dsyms = find_dsyms(arguments.dsyms + PLACES)
    missing = set()
    found = reports(arguments.report)
    if not found:
        sys.exit("There are no crash or freeze reports in it.")
    for name, data in found:
        print(f"== {name}")
        payload = json.loads(data)
        for kind, diagnostics in payload.items():
            if not kind.endswith("Diagnostics"):
                continue
            for diagnostic in diagnostics:
                print(f"\n{kind.removesuffix('Diagnostics')}")
                for key, value in diagnostic.get("diagnosticMetaData", {}).items():
                    print(f"  {key}: {value}")
                stacks = diagnostic.get("callStackTree", {}).get("callStacks", [])
                frames = [list(walk(stack.get("callStackRootFrames", []))) for stack in stacks]
                names = symbolicate([frame for stack in frames for frame, _ in stack], dsyms)
                for number, (stack, rows) in enumerate(zip(stacks, frames)):
                    print(f"\n  Stack {number}{' (the one blamed)' if stack.get('threadAttributed') else ''}")
                    for frame, depth in rows:
                        uuid, binary = frame.get("binaryUUID", "").upper(), frame.get("binaryName", "?")
                        if binary.startswith(("Takeup", "AMSMB2", "Sparkle")) and uuid not in dsyms:
                            missing.add(f"{binary} {uuid}")
                        where = names.get((uuid, offset(frame))) or f"{binary} + {offset(frame)}"
                        samples = f"  ({frame['sampleCount']} samples)" if frame.get("sampleCount", 1) > 1 else ""
                        print(f"  {depth:4} {where}{samples}")
        print()
    for binary in sorted(missing):
        print(f"No dSYM found for {binary}", file=sys.stderr)


if __name__ == "__main__":
    main()
