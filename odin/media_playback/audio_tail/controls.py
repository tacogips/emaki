"""Negative controls for the audio-tail native smoke.

Run with one fresh output directory:

    python -B odin/media_playback/audio_tail/controls.py <fresh-dir>

For both build modes this builds the native smoke with -vet from an isolated
copy of the Odin sources inside the output directory, requires a clean
baseline, mutates exactly the duration conversion in avfoundation's
load_asset so the reported metadata duration comes from the asset instead of
the selected video track (preserving video_end and all decode logic), and
requires the precise single failure `audio tail: video probe` with the
observed 2200 ms. It then restores the source byte-for-byte and requires the
baseline again. Compilation errors, unrelated crashes and timeouts never
count as the expected failure.

Finally it checks that the workflow verifier's inspect_movie rejects a
video-only movie (a.mov), copies truncated inside the moov and mdat atoms,
copies whose video mdhd duration, audio mdhd duration or movie mvhd duration
is shortened by one tick, a copy whose video mdhd duration is lengthened by
one tick, copies whose video or audio mdhd timescale is changed by one tick,
copies whose video or audio stsz sample count is decremented or zeroed, a
copy whose audio handler type is rewritten to video, a copy whose video mdhd
version byte is unsupported, and empty input, while the originals stay
byte-identical and the good movie still passes. Copies whose audio mdhd
duration or movie mvhd duration is lengthened by one tick, whose video stts
delta is changed, or whose video edit-list duration is shortened are accepted
by inspect_movie (it checks only lower bounds and ignores stts/edts), so
those cases are rejected instead by the exact metadata this script requires
of every accepted movie: the exact track table (video 1 s / 10 samples,
audio 11/5 s / 105600 samples), movie duration exactly 11/5 s, per-track stts
entries video [(10, 60)] and audio [(105600, 1)], per-track edit-list entries
video [(600, 0)] and audio [(1320, 0)] in movie timescale units, and stsz
sample sizes video 0 (per-entry table) and audio 2.

Prints AUDIO_TAIL_CONTROLS_OK on its own line only after every control passes.
"""

import difflib
import hashlib
import importlib.util
import json
import re
import shutil
import subprocess
import sys
from fractions import Fraction
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

HERE = Path(__file__).resolve()
REPO = HERE.parents[3]
PKG = "odin/media_playback"
MODES = check_modes.modes()
LABELS = (
    "audio tail: track durations",
    "audio tail: video probe",
    "audio tail: final pixels",
    "audio tail: cached seek",
    "tail: recovered frame 9 at 900 ms",
    "native handles balanced after all streams closed",
)
OLD = "\tms, merr := rat_to_ms(dur)\n"
NEW = (
    '\tadur_time := send_time(asset, "duration")\n'
    "\tadur, _ := cmtime_to_rat(adur_time.value, adur_time.timescale, adur_time.flags)\n"
    "\tif adur.num > 0 {\n"
    "\t\tdur = adur\n"
    "\t}\n"
    "\tms, merr := rat_to_ms(dur)\n"
)
FAIL_PROBE_RE = re.compile(r"^FAIL: audio tail: video probe \(line [0-9]+\)$", re.M)
PROBE_LINE = "audio_tail_probe duration_ms={ms} err=0 w=100 h=60 rate=10"
# Exact track table for the generated movie: the workflow inspector checks
# a lower bound for audio duration and only positivity for its sample count,
# so requiring equality here is strictly stronger.
EXPECTED_TRACKS = {b"vide": (Fraction(1), 10), b"soun": (Fraction(11, 5), 105600)}
# Exact movie/track metadata the workflow inspector does not check: it only
# bounds the movie/audio durations below and ignores stts, edts and the stsz
# sample-size field entirely. Values probed from the generated movie.
EXPECTED_MVHD = Fraction(11, 5)
EXPECTED_STTS = {b"vide": [(10, 60)], b"soun": [(105600, 1)]}
EXPECTED_ELST = {b"vide": [(600, 0)], b"soun": [(1320, 0)]}
EXPECTED_STSZ_SIZE = {b"vide": 0, b"soun": 2}
EXPECTED_METADATA = {
    "mvhd": EXPECTED_MVHD,
    "stts": EXPECTED_STTS,
    "elst": EXPECTED_ELST,
    "stsz_size": EXPECTED_STSZ_SIZE,
}
TRACK_DIAGNOSTIC_PREFIX = "audio tail track durations:"


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def need(cond, message):
    if not cond:
        raise RuntimeError(message)


def resolve_odin():
    # The mise shim only resolves inside the checkout; builds run with the
    # isolated copy as cwd, so resolve the pinned binary to an absolute path.
    mise = shutil.which("mise")
    if mise is not None:
        try:
            proc = subprocess.run([mise, "which", "odin"], cwd=str(REPO),
                                  capture_output=True, text=True, timeout=check_jobs.TIMEOUT, check=False)
        except (OSError, subprocess.TimeoutExpired):
            proc = None
        if proc is not None and proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    return shutil.which("odin")


def load_inspector():
    path = REPO / ".riela/workflows/audio-tail/native.py"
    spec = importlib.util.spec_from_file_location("audio_tail_workflow_native", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.inspect_movie


def copy_sources(dest):
    ignore = shutil.ignore_patterns("*.o", "__pycache__")
    for rel in ("odin/rich", "odin/document", PKG):
        shutil.copytree(REPO / rel, dest / rel, ignore=ignore)
    for rel in ("vendor/gekko", "vendor/raven/quint-odin"):
        if (REPO / rel).exists():
            shutil.copytree(REPO / rel, dest / rel, ignore=ignore)


def run_step(name, argv, cwd, timeout=check_jobs.TIMEOUT):
    print(f"$ {' '.join(map(str, argv))}", flush=True)
    try:
        proc = subprocess.run(
            [str(a) for a in argv], cwd=str(cwd), stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, timeout=timeout, check=False,
        )
    except subprocess.TimeoutExpired as err:
        raise RuntimeError(f"{name}: timeout after {timeout}s") from err
    except OSError as err:
        raise RuntimeError(f"{name}: cannot start: {err}") from err
    print(proc.stdout, end="" if proc.stdout.endswith("\n") or not proc.stdout else "\n", flush=True)
    print(f"{name}: exit={proc.returncode}", flush=True)
    return proc.returncode, proc.stdout


def build(odin, iso, mode, tag, out_dir):
    binary = out_dir / f"native-{tag}-{mode}"
    flags = ["-vet", "-debug", "-o:none"] if mode == "none" else ["-vet", "-o:speed"]  # check-modes: flags of a mode chosen by the helper
    code, _ = run_step(
        f"build-{tag}-{mode}",
        [odin, "build", iso / PKG / "native_smoke", *flags, f"-out:{binary}"],
        cwd=iso,
    )
    need(code == 0 and binary.is_file(), f"build {tag} {mode} failed with exit {code}")
    return binary


def check_labels(text, stage):
    for label in LABELS:
        count = text.splitlines().count("NATIVE PASS " + label)
        need(count == 1, f"{stage}: label {label!r} passed {count} times, want exactly 1")


def inspect_ok(inspect_movie, path, stage):
    need(path.is_file() and not path.is_symlink(), f"{stage}: {path} is not a regular file")
    need(path.stat().st_size <= 32 * 1024 * 1024, f"{stage}: movie exceeds 32 MiB")
    data = path.read_bytes()
    tracks = inspect_movie(data)
    need(tracks == EXPECTED_TRACKS,
         f"{stage}: track table {tracks} != exact {EXPECTED_TRACKS}")
    metadata = exact_metadata(data)
    need(metadata == EXPECTED_METADATA,
         f"{stage}: exact metadata {metadata} != {EXPECTED_METADATA}")
    return tracks


def probe_line_once(text, ms, stage):
    line = PROBE_LINE.format(ms=ms)
    count = text.splitlines().count(line)
    need(count == 1, f"{stage}: probe line {line!r} seen {count} times, want exactly 1")


def no_track_diagnostics(text, stage):
    diags = [ln for ln in text.splitlines() if ln.startswith(TRACK_DIAGNOSTIC_PREFIX)]
    need(not diags, f"{stage}: independent track check reported diagnostics: {diags[:3]}")


def run_smoke(binary, fixtures, stage):
    fixtures.mkdir(parents=True)
    code, text = run_step(stage, [binary, fixtures], cwd=fixtures)
    return code, text


def baseline_assertions(text, code, fixtures, inspect_movie, stage):
    need(code == 0, f"{stage}: baseline exit {code}, want 0")
    m = re.search(r"NATIVE SMOKE OK checks=(\d+)", text)
    need(m is not None, f"{stage}: missing NATIVE SMOKE OK summary")
    total = sum(1 for line in text.splitlines() if line.startswith("NATIVE PASS "))
    need(total == int(m.group(1)), f"{stage}: named passes {total} != summary checks {m.group(1)}")
    need("FAIL:" not in text, f"{stage}: baseline contains a failure line")
    check_labels(text, stage)
    probe_line_once(text, 1000, stage)
    no_track_diagnostics(text, stage)
    inspect_ok(inspect_movie, fixtures / "audio-tail.mov", stage)


def mutant_assertions(text, code, fixtures, inspect_movie, stage):
    need(code == 1, f"{stage}: mutant exit {code}, want exactly 1 (no crash or timeout)")
    fails = [line for line in text.splitlines() if line.startswith("FAIL:")]
    need(len(fails) == 1 and FAIL_PROBE_RE.match(fails[0]) is not None,
         f"{stage}: want exactly the anchored probe failure, got {fails}")
    m = re.search(r"NATIVE SMOKE FAILED failures=1 checks=(\d+)", text)
    need(m is not None, f"{stage}: want failure summary with one failure and a check count")
    total_passes = sum(1 for line in text.splitlines() if line.startswith("NATIVE PASS "))
    need(total_passes + 1 == int(m.group(1)),
         f"{stage}: passes {total_passes} + 1 failure != reported checks {m.group(1)}")
    # Every required label has an exact expected multiplicity under the mutant:
    # independent evidence and the pre-existing tail/balance checks still pass,
    # while the probe and both dependent audio-tail checks are suppressed.
    want_counts = {
        "audio tail: track durations": 1,
        "audio tail: video probe": 0,
        "audio tail: final pixels": 0,
        "audio tail: cached seek": 0,
        "tail: recovered frame 9 at 900 ms": 1,
        "native handles balanced after all streams closed": 1,
    }
    for label, want in want_counts.items():
        got = text.splitlines().count("NATIVE PASS " + label)
        need(got == want, f"{stage}: label {label!r} passed {got} times, want {want}")
    probe_line_once(text, 2200, stage)
    no_track_diagnostics(text, stage)
    need(text.splitlines().count("NATIVE PASS native handles balanced after all streams closed") == 1,
         f"{stage}: native balance must still pass")
    need("panic" not in text.lower(), f"{stage}: mutant run panicked")
    inspect_ok(inspect_movie, fixtures / "audio-tail.mov", stage)


# --- atom location for the inspect_movie rejection controls -------------------


def boxes_at(data, start, end):
    """Yield (kind, box_start, header_len, box_end) for boxes in data[start:end]."""
    i = start
    while i + 8 <= end:
        size = int.from_bytes(data[i:i + 4], "big")
        header = 8
        if size == 1:
            need(i + 16 <= end, "truncated 64-bit box size")
            size = int.from_bytes(data[i + 8:i + 16], "big")
            header = 16
        elif size == 0:
            size = end - i
        need(header <= size and i + size <= end, "box extends past its parent")
        yield data[i + 4:i + 8], i, header, i + size
        i += size


def find_child(data, start, end, kind):
    # Returns (content_start, header_len, box_end) for the first matching box.
    for k, box_start, header, box_end in boxes_at(data, start, end):
        if k == kind:
            return box_start + header, header, box_end
    raise RuntimeError(f"missing {kind!r} atom")


def _versioned_duration_field(data, box_start, header, end, kind):
    need(box_start + header < end, f"truncated {kind} version")
    version = data[box_start + header]
    need(version in (0, 1), f"unsupported {kind} version {version}")
    field_off = (12 if version == 0 else 20) + 4
    size = 4 if version == 0 else 8
    need(box_start + header + field_off + size <= end, f"truncated {kind} duration")
    return box_start + header + field_off, size


def track_duration_field(data, handler_kind):
    """Absolute (offset, size) of the named track's mdhd duration field."""
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, ts, th, te in boxes_at(data, mh, me):
        if kind != b"trak":
            continue
        dh, _dhh, de = find_child(data, ts + th, te, b"mdia")
        handler = None
        mdhd = None
        for k2, bs2, hd2, _be2 in boxes_at(data, dh, de):
            if k2 == b"hdlr":
                handler = data[bs2 + hd2 + 8:bs2 + hd2 + 12]
            elif k2 == b"mdhd":
                mdhd = (bs2, hd2, _be2)
        if handler == handler_kind:
            need(mdhd is not None, f"{handler_kind!r} mdhd missing")
            return _versioned_duration_field(data, *mdhd, b"mdhd")
    raise RuntimeError(f"track {handler_kind!r} not found")


def video_mdhd_duration_field(data):
    return track_duration_field(data, b"vide")


def movie_mvhd_duration_field(data):
    """Absolute (offset, size) of the movie header's mvhd duration field."""
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, bs, hd, _be in boxes_at(data, mh, me):
        if kind == b"mvhd":
            return _versioned_duration_field(data, bs, hd, _be, b"mvhd")
    raise RuntimeError("mvhd not found")


def track_stsz_count_field(data, handler_kind):
    """Absolute (offset, size) of the named track's stsz sample-count field."""
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, ts, th, te in boxes_at(data, mh, me):
        if kind != b"trak":
            continue
        dh, _dhh, de = find_child(data, ts + th, te, b"mdia")
        handler = None
        stsz = None
        for k2, bs2, hd2, be2 in boxes_at(data, dh, de):
            if k2 == b"hdlr":
                handler = data[bs2 + hd2 + 8:bs2 + hd2 + 12]
            elif k2 == b"minf":
                sh, _shh, se = find_child(data, bs2 + hd2, be2, b"stbl")
                for k3, bs3, hd3, _be3 in boxes_at(data, sh, se):
                    if k3 == b"stsz":
                        stsz = (bs3, hd3)
        if handler == handler_kind:
            need(stsz is not None, f"{handler_kind!r} stsz missing")
            bs2, hd2 = stsz
            # stsz body: version/flags (4) + sample_size (4) + sample_count (4).
            return bs2 + hd2 + 8, 4
    raise RuntimeError(f"track {handler_kind!r} not found")


def track_handler_field(data, handler_kind):
    """Absolute offset of the named track's hdlr handler-type field."""
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, ts, th, te in boxes_at(data, mh, me):
        if kind != b"trak":
            continue
        dh, _dhh, de = find_child(data, ts + th, te, b"mdia")
        handler_off = None
        for k2, bs2, hd2, _be2 in boxes_at(data, dh, de):
            if k2 == b"hdlr":
                handler_off = bs2 + hd2 + 8
                if data[handler_off:handler_off + 4] == handler_kind:
                    return handler_off
        need(handler_off is not None, f"track {handler_kind!r} not found")
    raise RuntimeError(f"track {handler_kind!r} not found")


def track_mdhd_content(data, handler_kind):
    """Absolute offset of the named track's mdhd content (version byte)."""
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, ts, th, te in boxes_at(data, mh, me):
        if kind != b"trak":
            continue
        dh, _dhh, de = find_child(data, ts + th, te, b"mdia")
        handler = None
        mdhd_off = None
        for k2, bs2, hd2, _be2 in boxes_at(data, dh, de):
            if k2 == b"hdlr":
                handler = data[bs2 + hd2 + 8:bs2 + hd2 + 12]
            elif k2 == b"mdhd":
                mdhd_off = bs2 + hd2
        if handler == handler_kind:
            need(mdhd_off is not None, f"{handler_kind!r} mdhd missing")
            return mdhd_off
    raise RuntimeError(f"track {handler_kind!r} not found")


def track_timescale_field(data, handler_kind):
    """Absolute (offset, size) of the named track's mdhd timescale field."""
    off, _ = track_duration_field(data, handler_kind)
    # Both versions store a 32-bit timescale immediately before duration.
    return off - 4, 4


def mvhd_timescale_duration(data):
    """(timescale, duration) raw fields of the movie mvhd header."""
    duration = movie_mvhd_duration_field(data)
    return field_value(data, (duration[0] - 4, 4)), field_value(data, duration)


def _track_child(data, handler_kind, wanted):
    # Absolute (content_start, box_end) of `wanted` inside the named track's
    # mdia/minf/stbl chain, or, for edts/elst, directly inside the trak.
    mh, _hh, me = find_child(data, 0, len(data), b"moov")
    for kind, ts, th, te in boxes_at(data, mh, me):
        if kind != b"trak":
            continue
        handler = None
        mdia = None
        edts = None
        for k2, bs2, hd2, be2 in boxes_at(data, ts + th, te):
            if k2 == b"mdia":
                mdia = (bs2 + hd2, be2)
            elif k2 == b"edts":
                edts = (bs2 + hd2, be2)
            elif k2 == b"hdlr":
                pass
        # Handler lives inside mdia; locate it before descending.
        if mdia is None:
            continue
        dh, de = mdia
        for k2, bs2, hd2, _be2 in boxes_at(data, dh, de):
            if k2 == b"hdlr":
                handler = data[bs2 + hd2 + 8:bs2 + hd2 + 12]
        if handler != handler_kind:
            continue
        if wanted == b"elst":
            need(edts is not None, f"{handler_kind!r} edts missing")
            eh, ee = edts
            content, _ch, _ce = find_child(data, eh, ee, b"elst")
            return content
        need(mdia is not None, f"{handler_kind!r} mdia missing")
        for k2, bs2, hd2, be2 in boxes_at(data, dh, de):
            if k2 == b"minf":
                sh, _shh, se = find_child(data, bs2 + hd2, be2, b"stbl")
                content, _ch, _ce = find_child(data, sh, se, wanted)
                return content
        raise RuntimeError(f"track {handler_kind!r} has no {wanted!r}")
    raise RuntimeError(f"track {handler_kind!r} not found")


def track_stts_entries(data, handler_kind):
    content = _track_child(data, handler_kind, b"stts")
    count = int.from_bytes(data[content + 4:content + 8], "big")
    entries = []
    for i in range(count):
        off = content + 8 + 8 * i
        entries.append((int.from_bytes(data[off:off + 4], "big"),
                        int.from_bytes(data[off + 4:off + 8], "big")))
    return entries


def track_stts_first_delta_field(data, handler_kind):
    content = _track_child(data, handler_kind, b"stts")
    need(int.from_bytes(data[content + 4:content + 8], "big") >= 1, "stts has no entries")
    return content + 12, 4


def track_elst_entries(data, handler_kind):
    content = _track_child(data, handler_kind, b"elst")
    version = data[content]
    count = int.from_bytes(data[content + 4:content + 8], "big")
    entries = []
    for i in range(count):
        if version == 1:
            off = content + 8 + 20 * i
            duration = int.from_bytes(data[off:off + 8], "big")
            media_time = int.from_bytes(data[off + 8:off + 16], "big", signed=True)
        else:
            off = content + 8 + 12 * i
            duration = int.from_bytes(data[off:off + 4], "big")
            media_time = int.from_bytes(data[off + 4:off + 8], "big", signed=True)
        entries.append((duration, media_time))
    return entries


def track_elst_first_duration_field(data, handler_kind):
    content = _track_child(data, handler_kind, b"elst")
    need(data[content] == 0, "elst version 1 not supported by this locator")
    need(int.from_bytes(data[content + 4:content + 8], "big") >= 1, "elst has no entries")
    return content + 8, 4


def track_stsz_size(data, handler_kind):
    count_off, _count_size = track_stsz_count_field(data, handler_kind)
    return int.from_bytes(data[count_off - 4:count_off], "big")


def exact_metadata(data):
    timescale, duration = mvhd_timescale_duration(data)
    need(timescale > 0, "mvhd timescale is zero")
    return {
        "mvhd": Fraction(duration, timescale),
        "stts": {kind: track_stts_entries(data, kind) for kind in (b"vide", b"soun")},
        "elst": {kind: track_elst_entries(data, kind) for kind in (b"vide", b"soun")},
        "stsz_size": {kind: track_stsz_size(data, kind) for kind in (b"vide", b"soun")},
    }


def rejected(inspect_movie, data, want_timing, stage, want_text=None):
    # want_timing: True = timing rejection, False = truncation rejection,
    # None = any ValueError (e.g. empty input has no moov to unpack).
    # want_text, when given, must appear in the rejection message instead.
    try:
        inspect_movie(data)
    except ValueError as err:
        if want_text is not None:
            need(want_text in str(err), f"{stage}: want rejection containing {want_text!r}, got: {err}")
        elif want_timing is True:
            need("incorrect movie timing" in str(err), f"{stage}: want timing rejection, got: {err}")
        elif want_timing is False:
            need("incorrect movie timing" not in str(err)
                 and ("bad atom size" in str(err) or "truncated" in str(err)),
                 f"{stage}: want truncation rejection, got: {err}")
        return
    raise RuntimeError(f"{stage}: inspect_movie unexpectedly accepted the input")


def exact_rejected(inspect_movie, data, stage):
    # inspect_movie accepts this mutation (its audio/movie checks are lower
    # bounds only and it ignores stts/edts); the exact track table and exact
    # metadata required by inspect_ok must reject it.
    tracks = inspect_movie(data)
    metadata = exact_metadata(data)
    need(tracks != EXPECTED_TRACKS or metadata != EXPECTED_METADATA,
         f"{stage}: exact track/metadata unexpectedly match {tracks} {metadata}")


def with_field(data, field, value, stage):
    field_off, field_size = field
    mutated = bytearray(data)
    need(0 <= value < 256 ** field_size, f"{stage}: value {value} does not fit field")
    mutated[field_off:field_off + field_size] = value.to_bytes(field_size, "big")
    return bytes(mutated)


def field_value(data, field):
    field_off, field_size = field
    return int.from_bytes(data[field_off:field_off + field_size], "big")


def decremented(data, field, stage):
    value = field_value(data, field)
    need(value > 0, f"{stage}: field is zero, cannot decrement")
    return with_field(data, field, value - 1, stage)


def incremented(data, field):
    return with_field(data, field, field_value(data, field) + 1, "increment")


def rejection_controls(inspect_movie, fixtures, work):
    work.mkdir(parents=True)
    good_path = fixtures / "audio-tail.mov"
    video_only = fixtures / "a.mov"
    need(video_only.is_file(), f"video-only fixture missing: {video_only}")
    good = good_path.read_bytes()
    good_hash = sha256(good)
    video_only_hash = sha256(video_only.read_bytes())
    inspect_ok(inspect_movie, good_path, "rejection-controls baseline")

    rejected(inspect_movie, video_only.read_bytes(), True, "video-only a.mov")

    mh, _hh, me = find_child(good, 0, len(good), b"moov")
    cut = mh + 8  # inside the moov atom body
    need(0 < cut < len(good), "moov truncation point out of range")
    truncated_path = work / "truncated.mov"
    truncated_path.write_bytes(good[:cut])
    rejected(inspect_movie, truncated_path.read_bytes(), False, "truncated in moov")

    shortened = decremented(good, video_mdhd_duration_field(good), "video mdhd shortened by one tick")
    (work / "shortened.mov").write_bytes(shortened)
    rejected(inspect_movie, shortened, True, "video mdhd shortened by one tick")

    audio_short = decremented(good, track_duration_field(good, b"soun"), "audio mdhd shortened by one tick")
    (work / "audio-shortened.mov").write_bytes(audio_short)
    rejected(inspect_movie, audio_short, True, "audio mdhd shortened by one tick")

    movie_short = decremented(good, movie_mvhd_duration_field(good), "mvhd shortened by one tick")
    (work / "mvhd-shortened.mov").write_bytes(movie_short)
    rejected(inspect_movie, movie_short, True, "mvhd shortened by one tick")

    count_field = track_stsz_count_field(good, b"vide")
    count_value = field_value(good, count_field)
    need(count_value == 10, f"video stsz count is {count_value}, want 10 before decrement")
    fewer = decremented(good, count_field, "video stsz count decremented")
    (work / "fewer-samples.mov").write_bytes(fewer)
    rejected(inspect_movie, fewer, True, "video stsz count decremented below 10")

    zeroed = with_field(good, count_field, 0, "video stsz count zeroed")
    (work / "zero-samples.mov").write_bytes(zeroed)
    rejected(inspect_movie, zeroed, None, "video stsz count zeroed",
             want_text="empty or duplicate")

    lengthened = incremented(good, video_mdhd_duration_field(good))
    (work / "lengthened.mov").write_bytes(lengthened)
    rejected(inspect_movie, lengthened, True, "video mdhd lengthened by one tick")

    handler_off = track_handler_field(good, b"soun")
    need(good[handler_off:handler_off + 4] == b"soun", "audio handler field mismatch")
    wrong_kind = bytearray(good)
    wrong_kind[handler_off:handler_off + 4] = b"vide"
    (work / "wrong-handler.mov").write_bytes(bytes(wrong_kind))
    rejected(inspect_movie, bytes(wrong_kind), None, "audio handler rewritten to video",
             want_text="empty or duplicate")

    bad_version = bytearray(good)
    bad_version[track_mdhd_content(good, b"vide")] = 2
    (work / "bad-mdhd-version.mov").write_bytes(bytes(bad_version))
    rejected(inspect_movie, bytes(bad_version), None, "video mdhd version 2",
             want_text="unsupported time header")

    audio_count_field = track_stsz_count_field(good, b"soun")
    audio_count = field_value(good, audio_count_field)
    need(audio_count == 105600, f"audio stsz count is {audio_count}, want 105600 before decrement")
    audio_fewer = decremented(good, audio_count_field, "audio stsz count decremented")
    (work / "audio-fewer-samples.mov").write_bytes(audio_fewer)
    exact_rejected(inspect_movie, audio_fewer, "audio stsz count decremented (exact table only)")

    video_ts_field = track_timescale_field(good, b"vide")
    need(field_value(good, video_ts_field) == 600,
         f"video mdhd timescale is {field_value(good, video_ts_field)}, want 600")
    video_ts_short = decremented(good, video_ts_field, "video mdhd timescale decremented")
    (work / "video-timescale-short.mov").write_bytes(video_ts_short)
    rejected(inspect_movie, video_ts_short, True, "video mdhd timescale decremented by one tick")

    audio_ts_field = track_timescale_field(good, b"soun")
    need(field_value(good, audio_ts_field) == 48000,
         f"audio mdhd timescale is {field_value(good, audio_ts_field)}, want 48000")
    audio_ts_long = incremented(good, audio_ts_field)
    (work / "audio-timescale-long.mov").write_bytes(audio_ts_long)
    rejected(inspect_movie, audio_ts_long, True, "audio mdhd timescale incremented by one tick")

    audio_long = incremented(good, track_duration_field(good, b"soun"))
    (work / "audio-lengthened.mov").write_bytes(audio_long)
    exact_rejected(inspect_movie, audio_long, "audio mdhd lengthened by one tick (exact table only)")

    mvhd_field = movie_mvhd_duration_field(good)
    mvhd_long = incremented(good, mvhd_field)
    (work / "mvhd-lengthened.mov").write_bytes(mvhd_long)
    exact_rejected(inspect_movie, mvhd_long, "mvhd lengthened by one tick (exact metadata only)")

    stts_field = track_stts_first_delta_field(good, b"vide")
    need(field_value(good, stts_field) == 60,
         f"video stts first delta is {field_value(good, stts_field)}, want 60")
    stts_changed = incremented(good, stts_field)
    (work / "stts-delta-changed.mov").write_bytes(stts_changed)
    exact_rejected(inspect_movie, stts_changed, "video stts delta incremented (exact metadata only)")

    elst_field = track_elst_first_duration_field(good, b"vide")
    need(field_value(good, elst_field) == 600,
         f"video elst duration is {field_value(good, elst_field)}, want 600")
    elst_short = decremented(good, elst_field, "video elst duration decremented")
    (work / "elst-shortened.mov").write_bytes(elst_short)
    exact_rejected(inspect_movie, elst_short, "video elst duration decremented (exact metadata only)")

    audio_zeroed = with_field(good, audio_count_field, 0, "audio stsz count zeroed")
    (work / "audio-zero-samples.mov").write_bytes(audio_zeroed)
    rejected(inspect_movie, audio_zeroed, None, "audio stsz count zeroed",
             want_text="empty or duplicate")

    mdat_content, _mdat_header, _mdat_end = find_child(good, 0, len(good), b"mdat")
    mdat_cut = mdat_content + 100
    need(0 < mdat_cut < len(good), "mdat truncation point out of range")
    mdat_truncated_path = work / "truncated-mdat.mov"
    mdat_truncated_path.write_bytes(good[:mdat_cut])
    rejected(inspect_movie, mdat_truncated_path.read_bytes(), False, "truncated in mdat")

    rejected(inspect_movie, b"", None, "empty input")

    need(sha256(good_path.read_bytes()) == good_hash, "good movie changed during rejection controls")
    need(sha256(video_only.read_bytes()) == video_only_hash, "a.mov changed during rejection controls")
    inspect_ok(inspect_movie, good_path, "rejection-controls recheck")


def main(argv):
    enabled = fault_controls.wanted("verify:media-playback", [
        ("duration-source", Path(PKG) / "avfoundation/provider.odin", OLD),
    ], REPO)
    need(len(argv) == 2, "usage: controls.py <fresh output directory>")
    out = Path(argv[1]).resolve()
    if out.exists():
        need(not any(out.iterdir()), f"output directory is not fresh: {out}")
    else:
        out.mkdir(parents=True)
    inspect_movie = load_inspector()
    odin = resolve_odin()
    need(odin is not None, "odin is not on PATH (run under mise exec)")
    facts = {"modes": {}}
    iso = out / "src"
    try:
        copy_sources(iso)
        source = iso / PKG / "avfoundation/provider.odin"
        pristine = source.read_bytes()
        need(pristine.decode("utf-8").count(OLD) == 1,
             "the load_asset duration conversion was not found exactly once")
        mutated = pristine.decode("utf-8").replace(OLD, NEW).encode("utf-8")
        patch = "".join(difflib.unified_diff(
            pristine.decode("utf-8").splitlines(True), mutated.decode("utf-8").splitlines(True),
            "a/avfoundation/provider.odin", "b/avfoundation/provider.odin"))
        first_fixtures = None
        for mode in MODES:
            facts["modes"][mode] = {}
            flags_stage = out / mode
            flags_stage.mkdir()

            source.write_bytes(pristine)
            binary = build(odin, iso, mode, "pristine", flags_stage)
            fixtures = flags_stage / "pristine-fixtures"
            code, text = run_smoke(binary, fixtures, f"run-pristine-{mode}")
            baseline_assertions(text, code, fixtures, inspect_movie, f"pristine {mode}")
            if first_fixtures is None:
                first_fixtures = fixtures
            facts["modes"][mode]["pristine_binary_sha256"] = sha256(binary.read_bytes())

            if enabled:
                source.write_bytes(mutated)
                patch_path = flags_stage / "mutant.patch"
                patch_path.write_text(patch, encoding="utf-8")
                mut_binary = build(odin, iso, mode, "mutant", flags_stage)
                mfixtures = flags_stage / "mutant-fixtures"
                mcode, mtext = run_smoke(mut_binary, mfixtures, f"run-mutant-{mode}")
                mutant_assertions(mtext, mcode, mfixtures, inspect_movie, f"mutant {mode}")
                facts["modes"][mode].update({
                    "patch": str(patch_path),
                    "pristine_sha256": sha256(pristine),
                    "mutant_sha256": sha256(mutated),
                    "mutant_binary_sha256": sha256(mut_binary.read_bytes()),
                    "mutant_failures": 1,
                })
                need(sha256(binary.read_bytes()) != sha256(mut_binary.read_bytes()),
                     f"mutant {mode} binary equals pristine binary")

                source.write_bytes(pristine)
                need(sha256(source.read_bytes()) == sha256(pristine),
                     f"restored source is not byte-for-byte pristine ({mode})")
                rbinary = build(odin, iso, mode, "restored", flags_stage)
                rfixtures = flags_stage / "restored-fixtures"
                rcode, rtext = run_smoke(rbinary, rfixtures, f"run-restored-{mode}")
                baseline_assertions(rtext, rcode, rfixtures, inspect_movie, f"restored {mode}")
                facts["modes"][mode]["restored_binary_sha256"] = sha256(rbinary.read_bytes())

        need(first_fixtures is not None, "no baseline fixtures were produced")
        rejection_controls(inspect_movie, first_fixtures, out / "controls-inputs")
        facts["rejections"] = ("video-only timing, moov truncation, mdat truncation, "
                               "video/audio mdhd and mvhd one-tick-short timing, "
                               "video mdhd one-tick-long timing, video mdhd timescale "
                               "one-tick-short timing, audio mdhd timescale one-tick-long "
                               "timing, video/audio stsz count decremented, video/audio "
                               "stsz count zeroed, audio handler rewritten to video, "
                               "video mdhd version 2, audio mdhd and mvhd one-tick-long "
                               "(exact metadata only), video stts delta changed and video "
                               "elst duration shortened (exact metadata only), "
                               "audio stsz count decremented (exact table only), empty input")
    finally:
        (out / "controls-facts.json").write_text(json.dumps(facts, indent=2), encoding="utf-8")
    print("AUDIO_TAIL_CONTROLS_OK" if enabled else "AUDIO_TAIL_CHECKS_OK")


if __name__ == "__main__":
    main(sys.argv)
