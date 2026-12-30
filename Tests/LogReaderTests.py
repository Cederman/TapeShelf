#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the stand-alone reader against the Mac recorder's synthetic sidecars."""
import csv
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

fixture = Path(".build/test-log07")
reader = Path("Tools/read_capture_log.py")
package = Path("Examples/SignalLog.zip")
fixture.parent.mkdir(exist_ok=True)
schema = Path("Tools/CaptureLog-v1.schema.json").read_bytes()


def check_schema(folder):
    shape = json.loads(schema)
    for line in (folder / "CaptureLog.jsonl").read_bytes().splitlines():
        record = json.loads(line)
        assert set(shape["required"]) <= record.keys() <= set(shape["properties"])
        if record["kind"] == "sample":
            reading = shape["definitions"]["reading"]
            assert set(reading["required"]) <= record["reading"].keys() <= set(reading["properties"])


def read(folder, *options, succeeds=True):
    p = subprocess.run([sys.executable, "-B", str(reader), str(folder), *options],
                       text=True, capture_output=True, check=False)
    assert (p.returncode == 0) == succeeds, p.stderr
    if not succeeds:
        assert not p.stdout and "Traceback" not in p.stderr, p.stderr
        return p.stderr
    return p.stdout


# The optional standalone example also works on machines without AppKit.
# On a fresh checkout, make test-log-reader generates the Swift fixture.
example = tempfile.TemporaryDirectory(dir=fixture.parent)
if package.is_file():
    sample = Path(example.name)
    with zipfile.ZipFile(package) as archive:
        for name in ["Capture.json", "CaptureLog.jsonl"] + [f"Part-{i:05d}.csv" for i in range(1, 5)]:
            (sample / name).write_bytes(archive.read("SignalLog/Example/" + name))
        assert archive.read("SignalLog/Tools/read_capture_log.py") == reader.read_bytes()
        assert archive.read("SignalLog/CAPTURE-LOG.md") == Path("docs/CAPTURE-LOG.md").read_bytes()
        assert archive.read("SignalLog/Tools/CaptureLog-v1.schema.json") == schema
        check_schema(sample)
        for output, options in [("Summary.json", []), ("Samples.csv", ["--csv"]), ("Events.jsonl", ["--events"])]:
            assert read(sample, "--verify", "--check-frames", *options) == archive.read("SignalLog/" + output).decode()
    print("PASS standalone sample, reader, guide, summary, full CSV and event stream.")
    if not fixture.exists():
        fixture = sample
if not fixture.is_dir():
    sys.exit("Run make test-log-reader on a Mac to generate the synthetic recording log.")
check_schema(fixture)
summary = json.loads(read(fixture, "--verify", "--check-frames"))
assert summary["status"] == "checked" and summary["samples"] == 50
assert summary["frameReferencesChecked"] == 51 and summary["profile"]["contrast"] == 112
assert summary["possibleBlankSections"] == [
    dict(atMS=2000, throughMS=48000, reason="possibleEnd", uncertain=True,
         nextEvent="blankCleared", nextClassification="movingWithAudio")
]
samples = list(csv.DictReader(io.StringIO(read(fixture / "CaptureLog.jsonl", "--csv"))))
assert len(samples) == 50 and samples[0]["reading.leftRMSDBFS"] == "-20"
assert samples[2]["reading.rightRMSDBFS"] == "" and samples[2]["reading.idleFrames"] == "25"
assert samples[46]["reading.blankState"] == "possibleEnd" and samples[48]["reading.blankState"] == "watching"
events = [json.loads(row) for row in read(fixture, "--events").splitlines()]
assert len(events) + len(samples) == summary["entries"] and events[-1]["kind"] == "closed"
if "verifiedBytes" in events[-1]:
    storage = summary["latestStorage"]
    assert storage["kind"] == "closed" and "freeBytes" not in storage
    for key in ["verifiedMS", "verifiedBytes", "measuredBytesPerMinute"]:
        assert storage[key] == events[-1][key] > 0
else:
    assert "latestStorage" not in summary
print("PASS checked manifest, 50 CSV readings, 51 exact sample and mark references, 2–48 s range and later scene.")

with tempfile.TemporaryDirectory(dir=".build") as root:
    log = Path(root) / "CaptureLog.jsonl"
    records = [json.loads(line) for line in (fixture / log.name).read_bytes().splitlines()]
    readings = [r for r in records if r["kind"] == "sample"]
    first, latest = readings[0], readings[15]
    first["reading"].pop("uniformDark", None)
    readings[1]["reading"]["uniformDark"] = False
    latest["reading"]["uniformDark"] = True
    fields = ["workingSpaceBytes", "verifiedBytes", "measuredBytesPerMinute"]
    for key in fields:
        first.pop(key, None)
    latest.update(workingSpaceBytes=1_000_000_000, verifiedMS=0, verifiedBytes=0)
    latest.pop("measuredBytesPerMinute", None)

    def snapshot():
        log.write_text("".join(json.dumps(r) + "\n" for r in records[:latest["seq"]]) + '{"verifiedBytes":99')
        return json.loads(read(log))

    live = snapshot()
    assert live["ignoredPartialLine"] and live["latestStorage"]["verifiedBytes"] == 0
    assert "measuredBytesPerMinute" not in live["latestStorage"]
    latest.update(verifiedMS=15_000, verifiedBytes=105_000_000, measuredBytesPerMinute=420_000_000)
    live = snapshot()
    assert live["latestStorage"]["seq"] == latest["seq"] and live["latestStorage"]["kind"] == "sample"
    csv_rows = list(csv.DictReader(io.StringIO(read(log, "--csv"))))
    assert [csv_rows[i]["reading.uniformDark"] for i in [0, 1, -1]] == ["", "False", "True"]
    assert list(csv_rows[0])[-3:] == fields
    for key in fields:
        assert csv_rows[0][key] == "" and csv_rows[-1][key] == str(live["latestStorage"][key]) == str(latest[key])
print("PASS checked bytes, rate and workspace in the last complete reading and CSV. Missing values stay empty.")

with tempfile.TemporaryDirectory(dir=".build") as root:
    recording = Path(root) / "VHS sample"
    capture = recording / "Capture"
    shutil.copytree(fixture, capture)
    assert json.loads(read(recording, "--verify", "--check-frames")) == summary
    assert read(recording, "--csv") == read(capture, "--csv")
    assert read(recording, "--events") == read(capture, "--events")
    (recording / "Capture.json").write_text("{}")
    assert "No sealed" in read(recording, "--verify", succeeds=False)
    linked = Path(root) / "linked"
    linked.mkdir()
    (linked / "Capture").symlink_to(capture.resolve(), target_is_directory=True)
    read(linked, "--verify", succeeds=False)
print("PASS portable and flat recording folders, CSV, events, frame references and linked folder refusal.")

with tempfile.TemporaryDirectory(dir=".build") as root:
    copy = Path(root) / "copy"
    shutil.copytree(fixture, copy)
    log = copy / "CaptureLog.jsonl"
    meta = copy / "Capture.json"
    lines = log.read_bytes().splitlines(keepends=True)
    data = meta.read_bytes()
    log.write_bytes(b"".join(lines[:10]) + lines[10][:34])
    assert "incomplete" in read(copy, "--verify", succeeds=False)
    meta.unlink()
    partial = json.loads(read(copy))
    assert partial["entries"] == 10 and partial["status"] == "unsealed" and partial["ignoredPartialLine"]
    assert "No sealed" in read(copy, "--verify", succeeds=False)
    log.write_bytes(lines[0] + lines[2])
    assert "sequence" in read(copy, succeeds=False)
    log.write_bytes(lines[0] + b"bad line\n")
    read(copy, succeeds=False)
    meta.write_bytes(data)
    original = b"".join(lines)
    log.write_bytes(original.replace(b'"contrast":112', b'"contrast":113'))
    assert "checksum" in read(copy, "--csv", succeeds=False)
    log.write_bytes(original)
    modified = json.loads(data)
    modified["captureLog"]["sourceSessionID"] = "DAD95BE8-7A31-4DB6-992D-ECEF86F759C1"
    meta.write_text(json.dumps(modified))
    assert "belong" in read(copy, succeeds=False)
    meta.write_bytes(data)
    altered = copy / "Part-00001.csv"
    altered.write_bytes(altered.read_bytes()+b"\n")
    assert "index checksum" in read(copy, "--check-frames", succeeds=False)
    altered.write_bytes((fixture / altered.name).read_bytes())
    changed = original.replace(b'"frameHostNS":"10840000000"', b'"frameHostNS":"10840000001"')
    assert changed != original
    log.write_bytes(changed)
    modified = json.loads(data)
    modified["captureLog"]["sha256"] = hashlib.sha256(changed).hexdigest()
    meta.write_text(json.dumps(modified))
    assert "Frame mismatch" in read(copy, "--check-frames", succeeds=False)
    meta.write_bytes(data)
    log.unlink()
    log.symlink_to((fixture / log.name).resolve())
    read(copy, succeeds=False)
print("PASS active or torn log, bad sequence, malformed row, wrong session, changed settings, altered packet index, wrong frame and linked file.")
example.cleanup()
