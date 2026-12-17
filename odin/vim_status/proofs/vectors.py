#!/usr/bin/env python3
"""Independent differential vectors for odin/vim_status.

This model is written from odin/vim_status/design.md (integer rounding,
half-open pixel intervals, scalar budget charging, sanitization and retry
rules), not by calling the Odin implementation.  It emits:

* proofs/vectors.json  -- frozen rows consumed by reviewers and check.py
* ../vectors_test.odin -- generated Odin test asserting production helpers
  (`bar_cells`, `bar_bands`, `split`, `bounded_text`, `retry_text`,
  `write_left`) reproduce every row in both build modes.

Run with no arguments to regenerate both files; `--check` fails if either
checked-in file differs from regeneration.  Floats follow IEEE-754 f64 with
explicit f32 narrowing at the same points design.md specifies.  UTF-8
decoding mirrors Go/Odin `unicode/utf8`: strict scalar validation
(no overlong forms, surrogates above U+10FFFF, or truncation), invalid
examined scalars report a one-byte error.
"""
import json
import math
import struct
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def f32(x):
    return struct.unpack("f", struct.pack("f", x))[0]


def round_half_up(x):
    return math.floor(x + 0.5)


# --------------------------------------------------------------------------
# bar_cells / bar_bands (design.md "Appearance and bounds")

def bar_cells(width, sx, left_demand, pending_demand):
    if (width < 0 or width > 16384 or not math.isfinite(sx) or sx <= 0
            or sx > 64 or left_demand < 0 or pending_demand < 0):
        return None
    outer = min(round_half_up(8 * sx), width // 4)
    available = width - 2 * outer
    ld = min(left_demand, width)
    pd = min(pending_demand, width)
    left = min(available, ld, round_half_up(24 * sx))
    pending = min(available - left, pd)
    slack = available - left - pending
    gap = min(slack // 2, round_half_up(8 * sx))
    slack -= 2 * gap
    left += min(slack, ld - left)
    start_pending = width - outer - pending
    return {
        "left": [outer, outer + left],
        "message": [outer + left + gap, start_pending - gap],
        "pending": [start_pending, width - outer],
    }


def bar_bands(seam, height, sy):
    if (seam < 0 or height < seam or height > 16384
            or not math.isfinite(sy) or sy <= 0 or sy > 64):
        return None
    border = min(height - seam, round_half_up(sy))
    below = height - seam - border
    pad = 0 if below == 0 else min(round_half_up(3 * sy), (below - 1) // 2)
    return {
        "border": [seam, seam + border],
        "text": [seam + border + pad, height - pad],
    }


# --------------------------------------------------------------------------
# split (design.md "One geometry for display and input")

def edge_to_pixel(e, length, pixels):
    v = math.ceil((e / length) * pixels - 0.5)
    if not (v > 0):
        return 0
    if v > pixels:
        return pixels
    return int(v)


def split(logical, pixels, present):
    lx, ly = logical
    px, py = pixels
    for x in logical:
        if math.isnan(x) or math.isinf(x) or x < 0:
            return {"error": "Bad_Input"}
    if px < 0 or py < 0:
        return {"error": "Bad_Input"}
    if lx == 0 or ly == 0 or px == 0 or py == 0:
        return {"error": "Suspended"}
    w, h = f32(lx), f32(ly)
    if math.isinf(w) or math.isinf(h) or not (w > 0) or not (h > 0):
        return {"error": "Bad_Input"}
    sx, sy = px / lx, py / ly
    if not (math.isfinite(sx) and math.isfinite(sy) and sx > 0 and sy > 0):
        return {"error": "Bad_Input"}
    if sx > 64 or sy > 64:
        return {"error": "Bad_Input"}
    if present and (px > 16384 or py > 16384):
        return {"error": "Limit"}
    edge = h
    if present:
        e = ly / 4
        if py >= 2:
            e = min(max(ly - 25, e), ly * ((py - 1) / py))
        edge = f32(e)
        if not (edge > 0) or not (float(edge) < ly):
            return {"error": "Bad_Input"}
    seam = py
    if present:
        seam = edge_to_pixel(float(edge), ly, py)
        if seam >= py:
            return {"error": "Bad_Input"}
    return {
        "error": "None",
        "seam": seam,
        "editor_height": float(edge),
        "bar_y": float(edge) if present else 0.0,
        "bar_height": (ly - float(edge)) if present else 0.0,
        "scale": [sx, sy],
    }


# --------------------------------------------------------------------------
# bounded_text / retry_text (design.md "Text and damage")

def decode_first(data):
    """Strict UTF-8 first scalar; -> (codepoint, width) or (None, 1)."""
    if not data:
        return None, 1
    b0 = data[0]
    if b0 < 0x80:
        return b0, 1
    if 0xC2 <= b0 <= 0xDF:
        need, cp, lo = 1, b0 & 0x1F, 0x80
    elif 0xE0 <= b0 <= 0xEF:
        need, cp, lo = 2, b0 & 0x0F, 0x800
    elif 0xF0 <= b0 <= 0xF4:
        need, cp, lo = 3, b0 & 0x07, 0x10000
    else:
        return None, 1
    if len(data) < need + 1:
        return None, 1
    for i in range(1, need + 1):
        if not (0x80 <= data[i] <= 0xBF):
            return None, 1
        cp = (cp << 6) | (data[i] & 0x3F)
    if cp < lo or cp > 0x10FFFF or 0xD800 <= cp <= 0xDFFF:
        return None, 1
    return cp, need + 1


def decode_last(data):
    """Go DecodeLastRune semantics over data[:lo] (data is the prefix)."""
    if not data:
        return None, 1
    if data[-1] < 0x80:
        return data[-1], 1
    start = None
    for i in range(len(data) - 1, max(-1, len(data) - 5), -1):
        if (data[i] & 0xC0) != 0x80:
            start = i
            break
    if start is None:
        return None, 1
    cp, width = decode_first(data[start:])
    if cp is None or width != len(data) - start:
        return None, 1
    return cp, width


SANITIZED = lambda cp: (cp <= 0x1F or 0x7F <= cp <= 0x9F
                        or cp in (0x2028, 0x2029))


def bounded_text(source, budget, suffix):
    if budget < 0 or budget > 512:
        return None
    lo, hi, used = 0, len(source), 0
    if suffix:
        lo = len(source)
        while lo > 0 and used < budget:
            cp, width = decode_last(source[:lo])
            if cp is None:
                return None
            if width > budget - used:
                break
            lo -= width
            used += width
    else:
        hi = 0
        while hi < len(source) and used < budget:
            cp, width = decode_first(source[hi:])
            if cp is None:
                return None
            if width > budget - used:
                break
            hi += width
            used += width
    out = bytearray()
    i = lo
    while i < hi:
        cp, width = decode_first(source[i:hi])
        out += b" " if SANITIZED(cp) else source[i:i + width]
        i += width
    return {"bytes": bytes(out).hex(), "truncated": lo > 0 or hi < len(source)}


def retry_text(current, suffix, badge):
    if len(current) <= 0 or len(current) > 512:
        return None
    if len(current) == 1 and current[0:1] == b"?":
        return None
    if not badge:
        shorter = bounded_text(current, len(current) // 2, suffix)
        if shorter is None:
            return None
        raw = bytes.fromhex(shorter["bytes"])
        if 0 < len(raw) < len(current):
            return {"bytes": raw.hex(), "truncated": True, "replaced": False}
    return {"bytes": b"?".hex(), "truncated": True, "replaced": True}


# --------------------------------------------------------------------------
# Row corpus

def build_rows():
    rows = {"bar_cells": [], "bar_bands": [], "split": [],
            "bounded_text": [], "retry_text": [], "write_left": []}

    def add(section, row):
        row = dict(row)
        row["id"] = "%s-%04d" % (section, len(rows[section]))
        rows[section].append(row)

    for width in (0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 31, 32, 33, 100, 101,
                  1600, 16384, 16385):
        for ld, pd in ((0, 0), (70, 20), (10000, 10000), (5, 5)):
            add("bar_cells", {"width": width, "sx": 1.0, "ld": ld, "pd": pd,
                              "want": bar_cells(width, 1.0, ld, pd)})
    for sx in (0.5, 1.5, 2.0, 64.0, 65.0, 0.0):
        add("bar_cells", {"width": 100, "sx": sx, "ld": 70, "pd": 20,
                          "want": bar_cells(100, sx, 70, 20)})
    add("bar_cells", {"width": 100, "sx": 1.0, "ld": -1, "pd": 0,
                      "want": bar_cells(100, 1.0, -1, 0)})

    for below in range(0, 13):
        add("bar_bands", {"seam": 10, "height": 11 + below, "sy": 1.0,
                          "want": bar_bands(10, 11 + below, 1.0)})
    add("bar_bands", {"seam": 575, "height": 600, "sy": 1.0,
                      "want": bar_bands(575, 600, 1.0)})
    for sy in (0.5, 1.5, 2.0, 3.0, 64.0, 65.0, 0.0):
        add("bar_bands", {"seam": 0, "height": 100, "sy": sy,
                          "want": bar_bands(0, 100, sy)})
    add("bar_bands", {"seam": 2, "height": 1, "sy": 1.0,
                      "want": bar_bands(2, 1, 1.0)})
    add("bar_bands", {"seam": 0, "height": 16385, "sy": 1.0,
                      "want": bar_bands(0, 16385, 1.0)})
    add("bar_bands", {"seam": 0, "height": 0, "sy": 1.0,
                      "want": bar_bands(0, 0, 1.0)})

    split_cases = [
        ((800.0, 600.0), (1600, 1200), True),
        ((800.0, 600.0), (1600, 1200), False),
        ((1.0, 1.0), (1, 1), True),
        ((1.0, 1.0), (1, 1), False),
        ((100.0, 100.0), (100, 1), True),
        ((100.0, 100.0), (100, 2), True),
        ((100.0, 26.0), (52, 52), True),
        ((100.0, 25.0), (50, 50), True),
        ((100.0, 24.0), (48, 48), True),
        ((100.0, 10.0), (20, 20), True),
        ((100.0, 4.0), (8, 8), True),
        ((100.0, 3.0), (6, 6), True),
        ((100.0, 2.0), (4, 4), True),
        ((1000.0, 800.0), (1000, 800), True),
        ((390.0, 844.0), (780, 1688), True),
        ((390.0, 844.0), (1170, 2532), True),
        ((0.0, 600.0), (0, 1200), True),
        ((800.0, 0.0), (1600, 1200), False),
        ((800.0, 600.0), (1600, 0), True),
        ((-1.0, 600.0), (0, 1200), True),
        ((800.0, -600.0), (1600, 1200), True),
        ((800.0, 600.0), (-5, 1200), True),
        ((800.0, 600.0), (1600, 16385), True),
        ((800.0, 600.0), (1600, 16385), False),
        ((10.0, 10.0), (1000, 1000), True),
        ((10.0, 10.0), (641, 641), True),
        ((10.0, 10.0), (640, 640), True),
        ((1e30, 600.0), (1600, 1200), True),
        ((800.0, 600.0), (200000, 1200), True),
    ]
    for logical, pixels, present in split_cases:
        add("split", {"logical": list(logical), "pixels": list(pixels),
                      "present": present, "want": split(logical, pixels, present)})

    sources = [
        b"abcdef",
        "a\x7fb\u0085c\u2028d".encode("utf-8"),
        "a\u732bz".encode("utf-8"),
        "A\U0001F600B".encode("utf-8"),
        "\ufffd".encode("utf-8"),
        b"\xffa",
        b"a\xff",
        b"\xff",
        b"\xef\xbf\xbd",
        "\u732ba".encode("utf-8"),
        b"a\xe7\x8c",
        b"\x00\xc2\x9f\xe2\x80\xa9",
        "\x1f ~\x7f\u009f\u00a0\u2027\u2028\u2029\u202a".encode("utf-8"),
        b"",
        b"?",
        b"ab",
    ]
    budgets = (0, 1, 2, 3, 4, 5, 6, 7, 8, 32, 512, 513, -1)
    for src in sources:
        for budget in budgets:
            for suffix in (False, True):
                add("bounded_text", {"source": src.hex(), "budget": budget,
                                     "suffix": suffix,
                                     "want": bounded_text(src, budget, suffix)})
    group = "a\u732b\u0085".encode("utf-8") * 100
    for budget in range(0, 513):
        for suffix in (False, True):
            add("bounded_text", {"source": group.hex(), "budget": budget,
                                 "suffix": suffix,
                                 "want": bounded_text(group, budget, suffix)})

    retry_cases = [
        (b"ab\xe7\x8c", False, False),
        (b"?", False, False),
        (b"abcdef", False, False),
        (b"abcdef", True, False),
        (b"abcdef", False, True),
        (b"ab", False, False),
        (b"a", False, False),
        (b"-- NORMAL --", False, True),
        (b"", False, False),
        (b"??", True, False),
        ("\u732b".encode("utf-8"), False, False),
        ("\u732b\u732b".encode("utf-8"), True, False),
    ]
    for current, suffix, badge in retry_cases:
        add("retry_text", {"current": current.hex(), "suffix": suffix,
                           "badge": badge,
                           "want": retry_text(current, suffix, badge)})

    write_cases = [
        ([b"-- ", b"NORMAL", b" --"], 64),
        ([b"-- ", b"NORMAL", b" --"], 12),
        ([b"-- ", b"NORMAL", b" --"], 11),
        ([b"", b"", b""], 0),
        ([b":", b"wq", b""], 3),
        ([b":", b"wq", b""], 2),
        ([b"/", "foo".encode(), b""], 4),
    ]
    for spans, cap in write_cases:
        total = sum(len(s) for s in spans)
        add("write_left",
            {"spans": [s.hex() for s in spans], "cap": cap,
             "want": ({"n": total, "ok": True} if total <= cap
                      else {"n": 0, "ok": False})})
    return rows


# --------------------------------------------------------------------------
# Odin emission

def odin_str(raw):
    """Odin string literal; raw UTF-8 where the bytes are valid UTF-8."""
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        parts = []
        for b in raw:
            if b in (0x22, 0x5C) or b < 0x20 or b == 0x7F or b >= 0x80:
                parts.append("\\x%02x" % b)
            else:
                parts.append(chr(b))
        return '"' + "".join(parts) + '"'
    parts = []
    for ch in text:
        if ch in ('"', "\\") or ord(ch) < 0x20 or ord(ch) == 0x7F:
            for b in ch.encode("utf-8"):
                parts.append("\\x%02x" % b)
        else:
            parts.append(ch)
    return '"' + "".join(parts) + '"'


def odin_float(x):
    if math.isnan(x):
        return "math.nan_f64()"
    if math.isinf(x):
        return "math.inf_f64(1)" if x > 0 else "math.inf_f64(-1)"
    r = repr(float(x))
    return r


def emit_odin(rows):
    lines = [
        "#+test",
        "package vim_status",
        "",
        "import \"core:testing\"",
        "",
        "// Generated by proofs/vectors.py from design.md formulas; do not edit.",
        "// Regenerate: python3 -B odin/vim_status/proofs/vectors.py",
        "",
        "@(test)",
        "test_differential_vectors :: proc(t: ^testing.T) {",
    ]
    for r in rows["bar_cells"]:
        if r["want"] is None:
            lines.append(
                f' _, bad := bar_cells({r["width"]}, {odin_float(r["sx"])}, {r["ld"]}, {r["pd"]}); testing.expect(t, !bad)')
        else:
            w = r["want"]
            lines.append(
                f' cells, ok := bar_cells({r["width"]}, {odin_float(r["sx"])}, {r["ld"]}, {r["pd"]}); '
                f'testing.expect(t, ok && cells.left == Interval{{{w["left"][0]}, {w["left"][1]}}}'
                f' && cells.message == Interval{{{w["message"][0]}, {w["message"][1]}}}'
                f' && cells.pending == Interval{{{w["pending"][0]}, {w["pending"][1]}}})')
    for r in rows["bar_bands"]:
        if r["want"] is None:
            lines.append(
                f' _, bad := bar_bands({r["seam"]}, {r["height"]}, {odin_float(r["sy"])}); testing.expect(t, !bad)')
        else:
            w = r["want"]
            lines.append(
                f' bands, ok := bar_bands({r["seam"]}, {r["height"]}, {odin_float(r["sy"])}); '
                f'testing.expect(t, ok && bands.border == Interval{{{w["border"][0]}, {w["border"][1]}}}'
                f' && bands.text == Interval{{{w["text"][0]}, {w["text"][1]}}})')
    for r in rows["split"]:
        lx, ly = r["logical"]
        px, py = r["pixels"]
        present = "true" if r["present"] else "false"
        w = r["want"]
        if w["error"] != "None":
            lines.append(
                f' _, serr := split({{{odin_float(lx)}, {odin_float(ly)}}}, {{{px}, {py}}}, {present}); '
                f'testing.expect_value(t, serr, .{w["error"]})')
        else:
            lines.append(
                f' sp, serr := split({{{odin_float(lx)}, {odin_float(ly)}}}, {{{px}, {py}}}, {present}); '
                f'testing.expect(t, serr == .None && sp.seam == {w["seam"]}'
                f' && sp.editor.height == {odin_float(w["editor_height"])}'
                f' && sp.bar.y == {odin_float(w["bar_y"])} && sp.bar.height == {odin_float(w["bar_height"])}'
                f' && sp.scale == [2]f64{{{odin_float(w["scale"][0])}, {odin_float(w["scale"][1])}}})')
    group_hex = ("a\u732b\u0085".encode("utf-8") * 100).hex()
    lines.append(f'group_bytes: [600]u8; copy(group_bytes[:], transmute([]u8)string({odin_str(bytes.fromhex(group_hex))})); group_src := string(group_bytes[:])')
    for r in rows["bounded_text"]:
        # The 600-byte group sweep (every budget 0..512, both edges) stays
        # complete in vectors.json; the generated Odin test asserts every
        # 16th budget plus the scalar-boundary edges as frozen literals.
        # The full every-budget sweep is asserted against fragment-built
        # expectations in bounded_text_capacity_contents (line_test.odin).
        if r["source"] == group_hex and not (
                r["budget"] % 16 == 0 or r["budget"] in (1, 2, 3, 4, 5, 6, 511, 512)):
            continue
        src = "group_src" if r["source"] == group_hex else odin_str(bytes.fromhex(r["source"]))
        suffix = "true" if r["suffix"] else "false"
        want = "nil" if r["want"] is None else r["want"]
        if want == "nil":
            lines.append(
                f' _, bok := bounded_text({src}, {r["budget"]}, {suffix}); testing.expect(t, !bok)')
        else:
            exp = bytes.fromhex(want["bytes"])
            trunc = "true" if want["truncated"] else "false"
            lines.append(
                f' bt, bok := bounded_text({src}, {r["budget"]}, {suffix}); '
                f'testing.expect(t, bok && bt.truncated == {trunc} && string(bt.bytes[:bt.length]) == {odin_str(exp)})')
    for r in rows["retry_text"]:
        current = bytes.fromhex(r["current"])
        suffix = "true" if r["suffix"] else "false"
        badge = "true" if r["badge"] else "false"
        seed = (f'seed: Bounded_Text; seed.length = {len(current)}; '
                f'copy(seed.bytes[:], transmute([]u8)string({odin_str(current)}))')
        if r["want"] is None:
            lines.append(
                f' {{ {seed}; _, _, rok := retry_text(seed, {suffix}, {badge}); testing.expect(t, !rok) }}')
        else:
            w = r["want"]
            exp = bytes.fromhex(w["bytes"])
            replaced = "true" if w["replaced"] else "false"
            lines.append(
                f' {{ {seed}; nxt, repl, rok := retry_text(seed, {suffix}, {badge}); '
                f'testing.expect(t, rok && repl == {replaced} && nxt.truncated && string(nxt.bytes[:nxt.length]) == {odin_str(exp)}) }}')
    for r in rows["write_left"]:
        spans = [bytes.fromhex(s) for s in r["spans"]]
        span_lits = ", ".join(odin_str(s) for s in spans)
        cap = r["cap"]
        w = r["want"]
        if w["ok"]:
            joined = b"".join(spans)
            lines.append(
                f' {{ wl := Line{{left = {{{span_lits}}}}}; '
                f'buf: [64]u8; n, wok := write_left(wl, buf[:{cap}]); '
                f'testing.expect(t, wok && n == {w["n"]} && string(buf[:n]) == {odin_str(joined)}) }}')
        else:
            lines.append(
                f' {{ wl := Line{{left = {{{span_lits}}}}}; buf: [64]u8; '
                f'for i in 0..<len(buf) {{ buf[i] = 0xEE }}; n, wok := write_left(wl, buf[:{cap}]); '
                f'{{ for b in buf {{ testing.expect(t, b == 0xEE) }} }}; testing.expect(t, !wok && n == 0) }}')
    lines.append("}")
    lines.append("")
    wrapped = []
    for line in lines:
        if line.startswith(" ") and not line.startswith("  "):
            line = "{" + line + " }"
        wrapped.append(line)
    return "\n".join(wrapped)


def main():
    check = "--check" in sys.argv[1:]
    rows = build_rows()
    doc = {
        "generator": "odin/vim_status/proofs/vectors.py",
        "source": "odin/vim_status/design.md",
        "rows": rows,
    }
    json_text = json.dumps(doc, indent=1, sort_keys=True) + "\n"
    odin_text = emit_odin(rows)
    json_path = HERE / "vectors.json"
    odin_path = ROOT / "odin" / "vim_status" / "vectors_test.odin"
    if check:
        ok = (json_path.read_text() == json_text
              and odin_path.read_text() == odin_text)
        print("vectors check:", "ok" if ok else "DRIFT")
        return 0 if ok else 1
    json_path.write_text(json_text)
    odin_path.write_text(odin_text)
    counts = {k: len(v) for k, v in rows.items()}
    print("wrote", json_path, odin_path, counts)
    return 0


if __name__ == "__main__":
    sys.exit(main())
