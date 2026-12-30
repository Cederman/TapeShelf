#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Read VHS Signal Monitor telemetry. No third-party modules or movie access."""
import argparse
import collections
import csv
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import sys
import uuid

LOG = "CaptureLog.jsonl"
MAX_LINE = 1024 * 1024
FRAME_KEYS = ("part", "frame", "frameMS", "frameHostNS")
COLUMNS = """sessionID tapeID seq loggedUTC atMS throughMS originHostNS part frame frameMS frameHostNS
observationOverlapsStart queueBytes uncompressedThroughMS encodingParts freeBytes videoFrames pcmFrames verifiedMS""".split()
CLOCK = "audioOffsetMS largestOffsetMS videoOffsetMS videoSteps batchedAudio firstStepMS".split()
READING = """endHostNS intervalMS classification blankState idleRunMS playbackSeen polls stablePAL failedReads
vcr vcrPolls colour colourPolls videoFrames incompleteFrames idleFrames videoUSBErrors audioUSBErrors
shortFields longFields longestFrameMS meanLumaChange spatialLumaDifference slantedFrames analysedFrames
chromaRowDifference lumaSamples lumaP01 lumaP99 lowLimitSamples highLimitSamples pcmFrames leftRMSDBFS
rightRMSDBFS leftPeakDBFS rightPeakDBFS leftFullScale rightFullScale flags tapeFlag quietCamera audioStatus uniformDark""".split()
TRANSPORT = """videoPackets audioPackets videoPacketErrors audioPacketErrors videoTransferErrors
audioTransferErrors videoBytes audioBytes videoEmpty audioEmpty audioDiscardedBytes field1Lines field2Lines
field1Runs field2Runs emptyLines lowTagLines""".split()
STORAGE = ["workingSpaceBytes", "verifiedBytes", "measuredBytesPerMinute"]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def regular(path):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0))
    f = os.fdopen(fd, "rb")
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        f.close()
        raise ValueError("Expected a regular file.")
    return f


def bounded(path, mb):
    with regular(path) as f:
        data = f.read(mb * 1024 * 1024 + 1)
    require(len(data) <= mb * 1024 * 1024, "Oversized index.")
    return data


def parsed(raw):
    def invalid(s):
        raise ValueError("Expected finite JSON numbers, got " + s)
    value = json.loads(raw, parse_constant=invalid)
    require(isinstance(value, dict), "Expected a JSON object.")
    return value


def check_anchors(parent, manifest, anchors):
    require(manifest["id"] == manifest["captureLog"]["sourceSessionID"],
            "Use the original folder for frame checks. A recovery can renumber parts.")
    checked = 0
    for part, targets in sorted(anchors.items()):
        require(0 < part <= len(manifest["segments"]), "Unknown part.")
        meta = manifest["segments"][part - 1]
        data = bounded(parent / f"Part-{part:05d}.csv", 8)
        require(meta["id"] == part and hashlib.sha256(data).hexdigest() == meta["indexSHA256"],
                f"Part {part} packet index checksum mismatch.")
        rows = csv.DictReader(io.StringIO(data.decode("utf-8")))
        video = [r for r in rows if r["track"] == "v"]
        require(len(video) == meta["videoFrames"], "Incorrect indexed frame count.")
        for num, ms, host in targets:
            require(0 < num <= len(video), "Unknown video frame.")
            ref = video[num - 1]
            require(host == ref["host_ns"] and ms == int(ref["session_ms"]),
                    f"Frame mismatch in part {part}, video frame {num}.")
            checked += 1
    return checked


def cell(v):
    if isinstance(v, list):
        v = "|".join(v)
    # Keep text fields inert when the CSV is opened in a spreadsheet.
    if isinstance(v, str) and v.lstrip().startswith(("=", "+", "-", "@")):
        return "'" + v
    return v


def flatten(row):
    m = row["reading"]
    for obj, keys in [(row, COLUMNS), (row.get("clock", {}), CLOCK),
                      (m, READING), (m.get("transport", {}), TRANSPORT), (row, STORAGE)]:
        for key in keys:
            yield cell(obj.get(key))


def inspect(path, verify=False, frames=False):
    """Read a snapshot of the growing file, using only newline-terminated records."""
    if path.is_dir():
        # Keep a flat recording authoritative even if it has a Capture subfolder.
        if not os.path.lexists(path / "Capture.json") and not os.path.lexists(path / LOG):
            nested = path / "Capture"
            if nested.is_dir():
                require(not nested.is_symlink(), "Expected an original Capture folder.")
                path = nested
        path = path / LOG
    manifest_path = path.with_name("Capture.json")
    manifest = parsed(bounded(manifest_path, 32)) if manifest_path.exists() else {}
    info = manifest.get("captureLog", {})
    sealed = bool(info.get("sha256"))
    require(not verify or sealed, "No sealed log in Capture.json. The recording may still be open.")
    require(not frames or sealed, "Frame checking requires a sealed original recording.")
    digest = hashlib.sha256()
    kinds, flags = collections.Counter(), collections.Counter()
    anchors = collections.defaultdict(list)
    spans, active = [], None
    ids, opened, closed, storage = None, None, None, None
    count, complete_bytes, torn = 0, 0, False
    with regular(path) as f:
        size = os.fstat(f.fileno()).st_size
        require(size <= 512 * 1024 * 1024, "Log is larger than 512 MiB.")
        while complete_bytes < size:
            line = f.readline(min(MAX_LINE + 1, size - complete_bytes))
            require(line and len(line) <= MAX_LINE, "File changed or contains an oversized line.")
            if not line.endswith(b"\n"):
                torn = True
                break
            digest.update(line)
            complete_bytes += len(line)
            count += 1
            r = parsed(line)
            kind = r["kind"]
            require(r["schemaVersion"] == 1 and r["seq"] == count, f"Schema or sequence mismatch at line {count}.")
            require(closed is None, "Found data after closed.")
            require(isinstance(kind, str) and bool(kind), "Missing event name.")
            if count == 1:
                require(kind == "opened", "Expected opened as the first entry.")
                opened = r
                ids = r["sessionID"], r["tapeID"]
                for key in ids:
                    uuid.UUID(key)
            require(kind != "opened" or count == 1, "Duplicate opened event.")
            require(ids == (r["sessionID"], r["tapeID"]), "Session or tape ID changed inside log.")
            start, end = r["atMS"], r.get("throughMS", r["atMS"])
            require(type(start) is int and type(end) is int and 0 <= start <= end, "Invalid millisecond range.")
            kinds[kind] += 1
            if kind in ("sample", "closed") and "verifiedBytes" in r:
                storage = r
            if kind == "sample":
                m = r["reading"]
                require("throughMS" in r and isinstance(m.get("flags"), list), "Incomplete sample.")
                flags.update(m["flags"])
                if active and m["blankState"] in ("likelyBlank", "possibleEnd", "noPicture"):
                    active["throughMS"] = end
            elif kind == "blankHint":
                if active is None:
                    active = {"atMS": start, "uncertain": True}
                    spans.append(active)
                active.update(throughMS=end, reason=r["reason"])
            elif kind in ("blankCleared", "disconnected"):
                if active:
                    active["nextEvent"] = kind
                    active["nextClassification"] = r.get("reason")
                active = None
            elif kind == "closed":
                closed = r
            if frames and kind in ("sample", "markFrame") and any(k in r for k in FRAME_KEYS):
                part, num, ms, host = (r[k] for k in FRAME_KEYS)
                anchors[part].append((num, ms, host))
    require(opened, "No complete log records.")
    if info:
        require(info["sourceSessionID"] == ids[0] and manifest["tapeID"] == ids[1],
                "Log does not belong to this manifest.")
        require(info["file"] == LOG and info["schemaVersion"] == 1, "Unexpected log format.")
    if sealed:
        require(not torn and closed and count == info["entries"] and kinds["sample"] == info["measurements"],
                "Closed log is incomplete or counts differ.")
        require(digest.hexdigest() == info["sha256"], "Log checksum mismatch.")
    result = dict(sessionID=ids[0], tapeID=ids[1], entries=count, samples=kinds["sample"],
                  status="checked" if sealed else "unsealed", ignoredPartialLine=torn, kinds=kinds,
                  flaggedIntervals=flags, possibleBlankSections=spans, profile=opened.get("profile"),
                  format=opened.get("format"), closure=closed)
    if storage:
        # Keep one complete reading. A missing rate before the first part
        # verifies is different from a measured zero.
        fields = ["kind", "seq", "loggedUTC", "atMS", "throughMS", "verifiedMS", "freeBytes"] + STORAGE
        result["latestStorage"] = {key: storage[key] for key in fields if key in storage}
    if info.get("issue"):
        result["issue"] = info["issue"]
    if frames:
        result["frameReferencesChecked"] = check_anchors(path.parent, manifest, anchors)
    return result, path, complete_bytes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="Recording folder, Capture folder or CaptureLog.jsonl")
    parser.add_argument("--verify", action="store_true", help="Require a matching sealed Capture.json")
    parser.add_argument("--check-frames", action="store_true", help="Also verify references against original part CSV files")
    formats = parser.add_mutually_exclusive_group()
    formats.add_argument("--csv", action="store_true", help="Write sample rows as CSV")
    formats.add_argument("--events", action="store_true", help="Write non-sample events as JSON Lines")
    opts = parser.parse_args()
    result, path, end = inspect(opts.path, opts.verify, opts.check_frames)
    if not (opts.csv or opts.events):
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return
    if result["status"] != "checked":
        print("Unsealed log. Reporting complete lines only.", file=sys.stderr)
    if opts.csv:
        writer = csv.writer(sys.stdout, lineterminator="\n")
        writer.writerow(COLUMNS + ["clock."+k for k in CLOCK] + ["reading."+k for k in READING] +
                        ["reading.transport."+k for k in TRANSPORT] + STORAGE)
    with regular(path) as f:
        while f.tell() < end:
            line = f.readline(MAX_LINE + 1)
            require(line.endswith(b"\n") and f.tell() <= end, "Log changed during export.")
            row = parsed(line)
            if opts.csv and row["kind"] == "sample":
                writer.writerow(flatten(row))
            elif opts.events and row["kind"] != "sample":
                print(line.decode("utf-8"), end="")


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        pass
    except (OSError, ValueError, KeyError, TypeError, csv.Error, AttributeError, RecursionError) as e:
        sys.exit(f"Cannot read capture log. {e}")
