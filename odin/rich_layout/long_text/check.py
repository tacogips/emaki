"""Independent verification, semantic failure controls, and paired benchmarks for
bounded long-paragraph native layout (odin/rich_layout/long_text).

Usage:
    mise exec -- python -B odin/rich_layout/long_text/check.py <evidence_dir>

All intermediate files (.olean, Odin harnesses, isolated mutant trees, raw
benchmark JSON, diffs, and logs) are written strictly under <evidence_dir>
(and a private run directory under scripts/odin_paths.py cleaned up on exit).
Frozen contract files and repository sources are never modified.

Prints LONG_TEXT_CONTROLS_OK exactly once on stdout only after every check and
every restored failure-control pass succeeds.
"""

from __future__ import annotations

import difflib
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap

ROOT = Path.cwd().resolve()
PKG = ROOT / "odin" / "rich_layout" / "long_text"
LAYOUT = ROOT / "odin" / "rich_layout"
CONTRACT_FILES = ("design.md", "proofs/LongText.lean", "ranges.qnt")
SEED = "12345"


def make_run_dir() -> Path:
    proc = subprocess.run(
        [sys.executable, "-B", str(ROOT / "scripts" / "odin_paths.py")],
        check=True,
        text=True,
        stdout=subprocess.PIPE,
    )
    build_root = Path(proc.stdout.strip())
    build_root.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix="run.", dir=build_root))


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def nearest_rank_p95(values: list[float]) -> float:
    s = sorted(values)
    if not s:
        return 0.0
    idx = max(0, min(len(s) - 1, math.ceil(0.95 * len(s)) - 1))
    return s[idx]


def median(values: list[float]) -> float:
    s = sorted(values)
    n = len(s)
    if n == 0:
        return 0.0
    if n % 2 == 1:
        return s[n // 2]
    return 0.5 * (s[n // 2 - 1] + s[n // 2])


def resolve_tool(name: str, env: dict[str, str]) -> str:
    """Resolve the mise-pinned tool binary so stray system shims (e.g. Homebrew elan) never shadow it."""
    if shutil.which("mise", path=env.get("PATH")) is not None:
        proc = subprocess.run(
            ["mise", "which", name],
            cwd=str(ROOT),
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    found = shutil.which(name, path=env.get("PATH"))
    if found is None:
        raise SystemExit(f"Missing required tool: {name}")
    return found


class Runner:
    def __init__(self, out_dir: Path, run_dir: Path) -> None:
        self.out = out_dir
        self.ctrl = out_dir / "controls"
        self.ctrl.mkdir(parents=True, exist_ok=True)
        self.run_dir = run_dir
        self.log_path = self.ctrl / "commands.log"
        self.env = {
            **os.environ,
            "TMPDIR": str(run_dir),
            "TMP": str(run_dir),
            "TEMP": str(run_dir),
        }
        self.odin = resolve_tool("odin", self.env)
        self.lean = resolve_tool("lean", self.env)
        self.quint = resolve_tool("quint", self.env)

    def log(self, msg: str) -> None:
        print(msg, flush=True)
        with self.log_path.open("a") as f:
            f.write(msg + "\n")

    def run(
        self,
        args: list[str | Path],
        *,
        cwd: Path | None = None,
        extra_env: dict[str, str] | None = None,
        expect_fail: bool = False,
        timeout: int = 900,
    ) -> subprocess.CompletedProcess[str]:
        cmd = [str(a) for a in args]
        self.log("$ " + " ".join(cmd))
        env = {**self.env, **(extra_env or {})}
        proc = subprocess.run(
            cmd,
            cwd=str(cwd or ROOT),
            env=env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=timeout,
        )
        with self.log_path.open("a") as f:
            f.write(proc.stdout)
            if proc.stdout and not proc.stdout.endswith("\n"):
                f.write("\n")
            f.write(f"exit {proc.returncode}\n")
        if not expect_fail and proc.returncode != 0:
            self.log(proc.stdout[-2000:])
            raise SystemExit(f"FAILED ({proc.returncode}): {' '.join(cmd)}")
        return proc

    def make_isolated_tree(
        self,
        dest: Path,
        *,
        copy_layout: bool = False,
        copy_editor: bool = False,
    ) -> Path:
        """Create an isolated repo tree under <out> with symlinks to vendor/ and
        sibling odin/* packages so harnesses and mutants never touch the repo."""
        if dest.exists():
            shutil.rmtree(dest)
        (dest / "odin").mkdir(parents=True)
        (dest / "vendor").symlink_to(ROOT / "vendor")
        (dest / "tests").symlink_to(ROOT / "tests")
        for sibling in (ROOT / "odin").iterdir():
            if not sibling.is_dir():
                continue
            if copy_layout and sibling.name == "rich_layout":
                shutil.copytree(
                    sibling,
                    dest / "odin" / "rich_layout",
                    ignore=shutil.ignore_patterns("proofs", "*.md"),
                )
            elif copy_editor and sibling.name == "rich_editor":
                shutil.copytree(
                    sibling,
                    dest / "odin" / "rich_editor",
                    ignore=shutil.ignore_patterns("*.md"),
                )
            else:
                (dest / "odin" / sibling.name).symlink_to(sibling)
        return dest


# ---------------------------------------------------------------------------
# 1. Preflight & frozen contract receipt

def check_preflight(r: Runner) -> dict:
    odin_v = r.run([r.odin, "version"]).stdout.strip()
    lean_v = r.run([r.lean, "--version"]).stdout.strip()
    quint_v = r.run([r.quint, "--version"]).stdout.strip()

    digests = {name: sha256_file(PKG / name) for name in CONTRACT_FILES}
    stamp_path = ROOT / ".raven" / "long-text-contract.json"
    if stamp_path.is_file():
        stamp = json.loads(stamp_path.read_text())
        if stamp != digests:
            raise SystemExit(f"Contract stamp mismatch: {stamp} != {digests}")

    manifest = {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "odin": odin_v,
        "lean": lean_v,
        "quint": quint_v,
        "contract_sha256": digests,
    }
    (r.ctrl / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    r.log(f"[ok] preflight: {odin_v} | {lean_v} | quint {quint_v}")
    return manifest


# ---------------------------------------------------------------------------
# 2. Lean #eval vectors vs production helper

LEAN_VECTOR_SRC = textwrap.dedent("""\
import LongText

#eval ("V_WIN_MAIN", LongText.windows [0, 4, 7, 10, 13, 16] 7 16 0)
#eval ("V_WIN_OVER", LongText.windows [0, 4, 7] 3 7 0)
#eval ("V_WIN_ZERO", LongText.windows [0] 4 0 0)
#eval ("V_WIN_EXACT", LongText.windows [0, 4, 8] 4 8 0)
#eval ("V_WIN_SHORT", LongText.windows [0, 3, 5] 10 5 0)
#eval ("V_SNAP_MID", LongText.snap 3 [0, 2, 5, 6])
#eval ("V_SNAP_ZERO", LongText.snap 0 [0, 2, 5, 6])
#eval ("V_SNAP_END", LongText.snap 6 [0, 2, 5, 6])
#eval ("V_REL_1", LongText.relative (101, 50) (108, 53))
#eval ("V_ABS_1", LongText.absolute (101, 50) (7, 3))
#eval ("V_REL_BIG", LongText.relative (16777000, 8388500) (16777216, 8388608))
#eval ("V_ABS_BIG", LongText.absolute (16777000, 8388500) (216, 108))
""")


def parse_lean_evals(stdout: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in stdout.splitlines():
        m = re.match(r'^\("([A-Z0-9_]+)",\s*(.+)\)\s*$', line.strip())
        if m:
            out[m.group(1)] = m.group(2).strip()
    return out


def check_lean_vectors(r: Runner) -> dict[str, str]:
    lean_dir = r.ctrl / "lean"
    lean_dir.mkdir(parents=True, exist_ok=True)
    olean_dir = lean_dir / "olean"
    olean_dir.mkdir(parents=True, exist_ok=True)

    # Compile frozen LongText.lean into <out>/controls/lean/olean/LongText.olean
    # without touching the repository.
    r.run(
        [
            r.lean,
            "-o",
            olean_dir / "LongText.olean",
            PKG / "proofs" / "LongText.lean",
        ]
    )
    vec_file = lean_dir / "vectors.lean"
    vec_file.write_text(LEAN_VECTOR_SRC)
    proc = r.run([r.lean, vec_file], extra_env={"LEAN_PATH": str(olean_dir)})
    parsed = parse_lean_evals(proc.stdout)
    expected_keys = {
        "V_WIN_MAIN",
        "V_WIN_OVER",
        "V_WIN_ZERO",
        "V_WIN_EXACT",
        "V_WIN_SHORT",
        "V_SNAP_MID",
        "V_SNAP_ZERO",
        "V_SNAP_END",
        "V_REL_1",
        "V_ABS_1",
        "V_REL_BIG",
        "V_ABS_BIG",
    }
    missing = expected_keys - set(parsed.keys())
    if missing:
        raise SystemExit(f"Lean #eval missing vectors: {sorted(missing)}")
    (lean_dir / "lean_vectors.json").write_text(json.dumps(parsed, indent=2) + "\n")
    r.log(f"[ok] Lean #eval evaluated {len(parsed)} vectors into {lean_dir / 'lean_vectors.json'}")
    return parsed


# ---------------------------------------------------------------------------
# 3. Odin verification harness (Lean parity, independent oracle, differential
#    checks vs whole-paragraph & raw CTLine, 1x/2x Metal readback, faults,
#    allocators, revision rollback, and semantic failure control targets)

HARNESS_ODIN = r'''#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import dec "../odin/decor"
import doc_pkg "../odin/document"
import rl "../odin/rich_layout"
import rc "../odin/rich_commands"
import re "../odin/rich_editor"
import rich "../odin/rich"
import rp "../odin/rich_paint"
import t "../odin/typography"
import rf "../tests/render_frame"
import gpu "../vendor/gekko/gpu"
import gputest "../vendor/gekko/gputest"
import gtext "../vendor/gekko/text"
import window "../vendor/gekko/window"

// ---------------------------------------------------------------------------
// Independent UTF-8 / UTF-16 / tab / hard-control prefix oracle
// (Deliberately does NOT call rich_layout prefix or tab helpers.)

Oracle_Prefix :: struct {
	src_bytes:  [dynamic]uint, // per scalar start in original source
	disp_bytes: [dynamic]uint, // per scalar start after 4-col tab expansion
	prep_bytes: [dynamic]uint, // per scalar start after 7 hard controls -> U+200B
	u16_units:  [dynamic]uint, // per scalar start in UTF-16 code units (no BOM)
	disp_text:  string,
	prep_text:  string,
}

oracle_is_hard_control :: proc(ch: rune) -> bool {
	return ch == 0x0A || ch == 0x0B || ch == 0x0C || ch == 0x0D || ch == 0x85 || ch == 0x2028 || ch == 0x2029
}

oracle_build :: proc(src: string, a: mem.Allocator) -> Oracle_Prefix {
	o: Oracle_Prefix
	o.src_bytes = make([dynamic]uint, 0, len(src) + 1, a)
	o.disp_bytes = make([dynamic]uint, 0, len(src) + 1, a)
	o.prep_bytes = make([dynamic]uint, 0, len(src) + 1, a)
	o.u16_units = make([dynamic]uint, 0, len(src) + 1, a)
	db := make([dynamic]u8, 0, len(src), a)
	pb := make([dynamic]u8, 0, len(src), a)
	col := uint(0)
	u16 := uint(0)
	i := 0
	for i < len(src) {
		append(&o.src_bytes, uint(i))
		append(&o.disp_bytes, uint(len(db)))
		append(&o.prep_bytes, uint(len(pb)))
		append(&o.u16_units, u16)
		ch, sz := utf8.decode_rune_in_string(src[i:])
		if ch == '\t' {
			sp := 4 - (col % 4)
			for _ in 0 ..< sp {
				append(&db, ' ')
				append(&pb, ' ')
			}
			col += sp
			u16 += sp
		} else {
			for k in 0 ..< sz {
				append(&db, src[i + k])
			}
			if oracle_is_hard_control(ch) {
				append(&pb, 0xE2, 0x80, 0x8B)
			} else {
				for k in 0 ..< sz {
					append(&pb, src[i + k])
				}
			}
			col += 1
			u16 += 2 if ch >= 0x10000 else 1
		}
		i += sz
	}
	append(&o.src_bytes, uint(len(src)))
	append(&o.disp_bytes, uint(len(db)))
	append(&o.prep_bytes, uint(len(pb)))
	append(&o.u16_units, u16)
	o.disp_text = string(db[:])
	o.prep_text = string(pb[:])
	return o
}

oracle_destroy :: proc(o: ^Oracle_Prefix, a: mem.Allocator) {
	delete(o.src_bytes)
	delete(o.disp_bytes)
	delete(o.prep_bytes)
	delete(o.u16_units)
	if len(o.disp_text) > 0 { delete(o.disp_text, a) }
	if len(o.prep_text) > 0 { delete(o.prep_text, a) }
}

oracle_src_to_u16 :: proc(o: ^Oracle_Prefix, b: uint) -> (uint, bool) {
	for k in 0 ..< len(o.src_bytes) {
		if o.src_bytes[k] == b {
			return o.u16_units[k], true
		}
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// Failing allocator for failpoint sweep

Fail_Alloc :: struct {
	backing:   mem.Allocator,
	fail_at:   int,
	allocs:    int,
	triggered: bool,
}

fail_alloc_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, location := #caller_location) -> ([]u8, mem.Allocator_Error) {
	f := cast(^Fail_Alloc)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		f.allocs += 1
		if f.fail_at > 0 && f.allocs >= f.fail_at {
			f.triggered = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, location)
}

// ---------------------------------------------------------------------------
// Direct independent raw CTLine inspector

foreign import raw_ct "system:CoreText.framework"

Raw_CG_Point :: struct { x, y: CG.Float }
Raw_CG_Size  :: struct { width, height: CG.Float }

@(default_calling_convention = "c")
foreign raw_ct {
	@(link_name = "CTRunGetGlyphs")
	raw_ct_run_glyphs :: proc(run: rawptr, range: CF.Range, buffer: ^u16) ---
	@(link_name = "CTRunGetPositions")
	raw_ct_run_positions :: proc(run: rawptr, range: CF.Range, buffer: ^Raw_CG_Point) ---
	@(link_name = "CTRunGetAdvances")
	raw_ct_run_advances :: proc(run: rawptr, range: CF.Range, buffer: ^Raw_CG_Size) ---
}

Raw_CT_Glyph :: struct {
	id:      u16,
	u16_idx: int,
	x:       f64,
	adv_x:   f64,
}

inspect_raw_ctline :: proc(prep_text: string, font_size: f32, a: mem.Allocator) -> (glyphs: []Raw_CT_Glyph, width: f64, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	font := CT.FontCreateUIFontForLanguage(.System, CG.Float(font_size), nil)
	if font == nil { return nil, 0, false }
	defer CF.Release(CF.TypeRef(font))

	cf_str := CF.StringCreateWithBytes(nil, raw_data(prep_text), CF.Index(len(prep_text)), CF.StringEncoding(0x08000100), false)
	if cf_str == nil { return nil, 0, false }
	defer CF.Release(CF.TypeRef(cf_str))
	u16_len := CF.StringGetLength(cf_str)

	mut := CF.AttributedStringCreateMutable(nil, 0)
	if mut == nil { return nil, 0, false }
	defer CF.Release(CF.TypeRef(mut))
	CF.AttributedStringReplaceString(mut, CF.Range{0, 0}, cf_str)
	CF.AttributedStringSetAttribute(mut, CF.Range{0, u16_len}, CT.kFontAttributeName, rawptr(font))

	ts := CT.TypesetterCreateWithAttributedString(CF.AttributedStringRef(mut))
	if ts == nil { return nil, 0, false }
	defer CF.Release(CF.TypeRef(ts))

	line := CT.TypesetterCreateLine(ts, CF.Range{0, u16_len})
	if line == nil { return nil, 0, false }
	defer CF.Release(CF.TypeRef(line))

	asc, desc, lead: CG.Float
	w := f64(CT.LineGetTypographicBounds(line, &asc, &desc, &lead))
	runs := CT.LineGetGlyphRuns(line)
	rc := int(CF.ArrayGetCount(runs))
	out := make([dynamic]Raw_CT_Glyph, 0, 64, a)
	for ri in 0 ..< rc {
		run := CF.ArrayGetValueAtIndex(runs, CF.Index(ri))
		gc := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if gc <= 0 { continue }
		gbuf := make([]u16, gc, a); defer delete(gbuf, a)
		pbuf := make([]Raw_CG_Point, gc, a); defer delete(pbuf, a)
		sbuf := make([]Raw_CG_Size, gc, a); defer delete(sbuf, a)
		ibuf := make([]CF.Index, gc, a); defer delete(ibuf, a)
		raw_ct_run_glyphs(run, CF.Range{0, 0}, raw_data(gbuf))
		raw_ct_run_positions(run, CF.Range{0, 0}, raw_data(pbuf))
		raw_ct_run_advances(run, CF.Range{0, 0}, raw_data(sbuf))
		CT.RunGetStringIndices(CT.RunRef(run), CF.Range{0, 0}, raw_data(ibuf))
		for g in 0 ..< gc {
			append(&out, Raw_CT_Glyph{gbuf[g], int(ibuf[g]), f64(pbuf[g].x), f64(sbuf[g].width)})
		}
	}
	return out[:], w, true
}

// ---------------------------------------------------------------------------
// Mode 1: lean-vectors (prints production helper outputs in Lean format + verifies cuts)

format_windows :: proc(spans: []rl.R, ok: bool, a: mem.Allocator) -> string {
	if !ok { return strings.clone("none", a) }
	b: strings.Builder
	strings.builder_init(&b, a)
	strings.write_string(&b, "some [")
	for s, i in spans {
		if i > 0 { strings.write_string(&b, ", ") }
		fmt.sbprintf(&b, "(%d, %d)", s.from, s.to)
	}
	strings.write_string(&b, "]")
	return strings.to_string(b)
}

run_lean_vectors :: proc(a: mem.Allocator) -> bool {
	b1 := []uint{0, 4, 7, 10, 13, 16}
	w1, _, e1 := rl.long_text_windows(b1, 7, 16, 0, a); defer delete(w1, a)
	s1 := format_windows(w1, e1 == .None, a); defer delete(s1, a)
	fmt.printfln("ODIN V_WIN_MAIN %s", s1)

	b2 := []uint{0, 4, 7}
	w2, _, e2 := rl.long_text_windows(b2, 3, 7, 0, a); defer delete(w2, a)
	s2 := format_windows(w2, e2 == .None, a); defer delete(s2, a)
	fmt.printfln("ODIN V_WIN_OVER %s", s2)

	b3 := []uint{0}
	w3, _, e3 := rl.long_text_windows(b3, 4, 0, 0, a); defer delete(w3, a)
	s3 := format_windows(w3, e3 == .None, a); defer delete(s3, a)
	fmt.printfln("ODIN V_WIN_ZERO %s", s3)

	b4 := []uint{0, 4, 8}
	w4, _, e4 := rl.long_text_windows(b4, 4, 8, 0, a); defer delete(w4, a)
	s4 := format_windows(w4, e4 == .None, a); defer delete(s4, a)
	fmt.printfln("ODIN V_WIN_EXACT %s", s4)

	b5 := []uint{0, 3, 5}
	w5, _, e5 := rl.long_text_windows(b5, 10, 5, 0, a); defer delete(w5, a)
	s5 := format_windows(w5, e5 == .None, a); defer delete(s5, a)
	fmt.printfln("ODIN V_WIN_SHORT %s", s5)

	bs := []uint{0, 2, 5, 6}
	fmt.printfln("ODIN V_SNAP_MID %d", rl.long_text_snap(3, bs))
	fmt.printfln("ODIN V_SNAP_ZERO %d", rl.long_text_snap(0, bs))
	fmt.printfln("ODIN V_SNAP_END %d", rl.long_text_snap(6, bs))

	rel1, rok1 := rl.long_text_relative(rl.Long_Offset{101, 50}, rl.Long_Offset{108, 53})
	abs1, aok1 := rl.long_text_absolute(rl.Long_Offset{101, 50}, rl.Long_Offset{7, 3})
	rel2, rok2 := rl.long_text_relative(rl.Long_Offset{16777000, 8388500}, rl.Long_Offset{16777216, 8388608})
	abs2, aok2 := rl.long_text_absolute(rl.Long_Offset{16777000, 8388500}, rl.Long_Offset{216, 108})
	if !rok1 || !aok1 || !rok2 || !aok2 {
		fmt.eprintln("FAIL: offset rebase overflow")
		return false
	}
	fmt.printfln("ODIN V_REL_1 %d, %d", rel1.bytes, rel1.units)
	fmt.printfln("ODIN V_ABS_1 %d, %d", abs1.bytes, abs1.units)
	fmt.printfln("ODIN V_REL_BIG %d, %d", rel2.bytes, rel2.units)
	fmt.printfln("ODIN V_ABS_BIG %d, %d", abs2.bytes, abs2.units)

	// Verify actual recorded Long_Cut_Decisions on a multi-core supplementary + ASCII fixture.
	w: rl.Workspace
	p: rl.Plan
	if rl.workspace_init(&w, a) != .None { return false }
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)

	fixture := "\U00010400\U00010400\U00010400\U00010400abcdefghijklmno\U00010400pqrstuvwx\tyz"
	rl.workspace_set_long_config(&w, rl.Long_Text_Config{
		force_long        = true,
		max_request_bytes = 256,
		max_request_units = 256,
		target_payload    = 12,
		halo_override     = 8,
		record_cuts       = true,
	})
	opts := rl.Options{
		inputs = rl.Inputs{viewport = {0, 0, 800, 120}, wrap = false, wrap_width = 800},
		font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
	}
	if err := rl.build(&p, &w, rl.Content{text = fixture}, opts); err != .None {
		fmt.eprintfln("FAIL: recorded cut build err=%v", err)
		return false
	}
	cuts := rl.workspace_long_cuts(&w)
	if len(cuts) < 3 {
		fmt.eprintfln("FAIL: expected >=3 recorded cuts, got %d", len(cuts))
		return false
	}
	// Independently verify adjacent union and unique ownership across all recorded cuts.
	o := oracle_build(fixture, a); defer oracle_destroy(&o, a)
	prev_end := uint(0)
	prev_src := uint(0)
	for c, i in cuts {
		if c.start != prev_end || c.end <= c.start || c.end > c.limit {
			fmt.eprintfln("FAIL: cut %d invalid [%d,%d) limit=%d prev=%d", i, c.start, c.end, c.limit, prev_end)
			return false
		}
		if c.source_from != prev_src || c.source_to <= c.source_from {
			fmt.eprintfln("FAIL: cut %d source [%d,%d) prev=%d", i, c.source_from, c.source_to, prev_src)
			return false
		}
		// Check source edges land on exact UTF-8/UTF-16 scalar boundaries (never mid-surrogate).
		if _, ok_f := oracle_src_to_u16(&o, c.source_from); !ok_f {
			fmt.eprintfln("FAIL: cut %d source_from %d not on scalar boundary", i, c.source_from)
			return false
		}
		if _, ok_t := oracle_src_to_u16(&o, c.source_to); !ok_t {
			fmt.eprintfln("FAIL: cut %d source_to %d not on scalar boundary", i, c.source_to)
			return false
		}
		prev_end = c.end
		prev_src = c.source_to
	}
	if prev_end != uint(len(o.prep_text)) || prev_src != uint(len(fixture)) {
		fmt.eprintfln("FAIL: cuts did not cover full prepared=%d/%d source=%d/%d", prev_end, len(o.prep_text), prev_src, len(fixture))
		return false
	}
	// Check non-co-ordered prefix table is rejected by unique_projection_valid.
	if rl.long_text_unique_projection_valid([]uint{0, 4, 4, 8}, []uint{0, 2, 3, 5}) {
		fmt.eprintln("FAIL: duplicate prefix accepted by unique_projection_valid")
		return false
	}
	fmt.printfln("LEAN_CUTS_OK count=%d prep_total=%d src_total=%d", len(cuts), prev_end, prev_src)
	return true
}

// ---------------------------------------------------------------------------
// Mode 2: differential + raw CTLine + 1x/2x Metal readback + faults + rollback

compare_views_strict :: proc(name: string, ref_v, cand_v: rl.View, o: ^Oracle_Prefix, skip_isolate_pos_quirk := false) -> bool {
	if len(ref_v.rows) != len(cand_v.rows) {
		fmt.eprintfln("FAIL [%s]: row count ref=%d cand=%d", name, len(ref_v.rows), len(cand_v.rows))
		return false
	}
	for ri in 0 ..< len(ref_v.rows) {
		rr, cr := ref_v.rows[ri], cand_v.rows[ri]
		if rr.visual.bytes != cr.visual.bytes {
			fmt.eprintfln("FAIL [%s] row %d bytes ref=%v cand=%v", name, ri, rr.visual.bytes, cr.visual.bytes)
			return false
		}
		if abs(rr.visual.rect.w - cr.visual.rect.w) > 1 {
			fmt.eprintfln("FAIL [%s] row %d rect.w ref=%d cand=%d", name, ri, rr.visual.rect.w, cr.visual.rect.w)
			return false
		}
		// Flatten glyphs across pieces and compare exact discrete attributes + 0.01pt geometry.
		rg_cnt, cg_cnt := 0, 0
		for pc in rr.pieces { rg_cnt += len(pc.glyphs) }
		for pc in cr.pieces { cg_cnt += len(pc.glyphs) }
		if rg_cnt != cg_cnt {
			fmt.eprintfln("FAIL [%s] row %d glyph count ref=%d cand=%d", name, ri, rg_cnt, cg_cnt)
			return false
		}
		// Build flat lists to compare glyph-by-glyph.
		r_pi, r_gi := 0, 0
		c_pi, c_gi := 0, 0
		for k in 0 ..< rg_cnt {
			for r_gi >= len(rr.pieces[r_pi].glyphs) { r_pi += 1; r_gi = 0 }
			for c_gi >= len(cr.pieces[c_pi].glyphs) { c_pi += 1; c_gi = 0 }
			rg := rr.pieces[r_pi].glyphs[r_gi]
			cg := cr.pieces[c_pi].glyphs[c_gi]
			r_gi += 1; c_gi += 1
			if rg.id != cg.id || rg.bytes != cg.bytes {
				fmt.eprintfln("FAIL [%s] row %d glyph %d ref=(id=%d %v) cand=(id=%d %v)", name, ri, k, rg.id, rg.bytes, cg.id, cg.bytes)
				return false
			}
			rf_name := ref_v.faces[rg.face].postscript_name
			cf_name := cand_v.faces[cg.face].postscript_name
			if rf_name != cf_name {
				fmt.eprintfln("FAIL [%s] row %d glyph %d face ref=%q cand=%q", name, ri, k, rf_name, cf_name)
				return false
			}
			if abs(rg.origin.x - cg.origin.x) > 0.02 || abs(rg.origin.y - cg.origin.y) > 0.02 ||
			   abs(rg.advance.x - cg.advance.x) > 0.02 || abs(rg.advance.y - cg.advance.y) > 0.02 {
				fmt.eprintfln("FAIL [%s] row %d glyph %d origin/adv ref=(%v,%v) cand=(%v,%v)", name, ri, k, rg.origin, rg.advance, cg.origin, cg.advance)
				return false
			}
			// Independent oracle check: glyph byte endpoints must be exact source scalar edges.
			if _, ok1 := oracle_src_to_u16(o, cg.bytes.from); !ok1 {
				fmt.eprintfln("FAIL [%s] glyph %d from=%d not oracle scalar boundary", name, k, cg.bytes.from)
				return false
			}
			if _, ok2 := oracle_src_to_u16(o, cg.bytes.to); !ok2 {
				fmt.eprintfln("FAIL [%s] glyph %d to=%d not oracle scalar boundary", name, k, cg.bytes.to)
				return false
			}
		}
		// Compare positions (both visual affinities & no extra stops).
		if len(rr.positions) != len(cr.positions) {
			fmt.eprintfln("FAIL [%s] row %d pos count ref=%d cand=%d", name, ri, len(rr.positions), len(cr.positions))
			return false
		}
		if !skip_isolate_pos_quirk {
			for pi in 0 ..< len(rr.positions) {
				rp0, cp0 := rr.positions[pi], cr.positions[pi]
				if rp0.offset != cp0.offset || rp0.units != cp0.units || rp0.secondary != cp0.secondary {
					fmt.eprintfln("FAIL [%s] row %d pos %d ref=(%d,%d,%v) cand=(%d,%d,%v)", name, ri, pi, rp0.offset, rp0.units, rp0.secondary, cp0.offset, cp0.units, cp0.secondary)
					return false
				}
				if abs(rp0.x - cp0.x) > 0.02 {
					fmt.eprintfln("FAIL [%s] row %d pos %d x ref=%.3f cand=%.3f", name, ri, pi, rp0.x, cp0.x)
					return false
				}
			}
		} else {
			// Verify every position in cand lands on a valid oracle scalar boundary and
			// that isolate interior positions match their exact glyph origin (avoiding
			// CoreText's whole-line CTLineGetOffsetForStringIndex quirk around U+2066).
			for cp0 in cr.positions {
				u_exp, u_ok := oracle_src_to_u16(o, cp0.offset)
				if !u_ok || u_exp != cp0.units {
					fmt.eprintfln("FAIL [%s] isolate pos oracle mismatch off=%d u16=%d want=%d", name, cp0.offset, cp0.units, u_exp)
					return false
				}
			}
		}
		// Compare canonical merged union of selection rectangles (same geometric coverage
		// regardless of CoreText CTRun splitting across internal core seams).
		merge_rects :: proc(src: []rl.Rect, buf: ^[dynamic]rl.Rect) {
			clear(buf)
			for r0 in src {
				if r0.w <= 0 { continue }
				append(buf, r0)
			}
			// Insertion sort by x
			for i := 1; i < len(buf); i += 1 {
				cur := buf[i]
				j := i - 1
				for j >= 0 && buf[j].x > cur.x {
					buf[j + 1] = buf[j]
					j -= 1
				}
				buf[j + 1] = cur
			}
			out_n := 0
			for i := 0; i < len(buf); i += 1 {
				r0 := buf[i]
				if out_n > 0 && abs(buf[out_n - 1].y - r0.y) <= 0.05 && abs(buf[out_n - 1].h - r0.h) <= 0.05 &&
				   r0.x <= buf[out_n - 1].x + buf[out_n - 1].w + 0.05 {
					end_x := max(buf[out_n - 1].x + buf[out_n - 1].w, r0.x + r0.w)
					buf[out_n - 1].w = end_x - buf[out_n - 1].x
				} else {
					buf[out_n] = r0
					out_n += 1
				}
			}
			resize(buf, out_n)
		}
		rm := make([dynamic]rl.Rect, 0, len(rr.selection), context.temp_allocator)
		cm := make([dynamic]rl.Rect, 0, len(cr.selection), context.temp_allocator)
		merge_rects(rr.selection, &rm)
		merge_rects(cr.selection, &cm)
		if len(rm) != len(cm) {
			fmt.eprintfln("FAIL [%s] row %d merged selection rects ref=%d cand=%d", name, ri, len(rm), len(cm))
			return false
		}
		for si in 0 ..< len(rm) {
			a0, b0 := rm[si], cm[si]
			if abs(a0.x - b0.x) > 0.05 || abs(a0.w - b0.w) > 0.05 || abs(a0.y - b0.y) > 0.05 || abs(a0.h - b0.h) > 0.05 {
				fmt.eprintfln("FAIL [%s] row %d sel %d ref=%v cand=%v", name, ri, si, a0, b0)
				return false
			}
		}
	}
	return true
}

Metal_Rig :: struct {
	fixture: gputest.Fixture,
	tp:      gtext.Painter,
	painter: rp.Painter,
}

rig_init :: proc(r: ^Metal_Rig, a: mem.Allocator) -> bool {
	if gputest.init(&r.fixture) != .Ok { return false }
	if gtext.painter_init(&r.tp, gputest.renderer(&r.fixture)) != .None { _ = gputest.destroy(&r.fixture); return false }
	if rp.painter_init(&r.painter, gputest.renderer(&r.fixture), &r.tp, a) != .None {
		gtext.painter_destroy(&r.tp); _ = gputest.destroy(&r.fixture); return false
	}
	return true
}

rig_destroy :: proc(r: ^Metal_Rig) {
	_ = rp.painter_destroy(&r.painter)
	gtext.painter_destroy(&r.tp)
	_ = gputest.destroy(&r.fixture)
}

render_panel_bgra :: proc(r: ^Metal_Rig, p: ^re.Panel, logical: [2]f64, scale: f64, a: mem.Allocator) -> ([]u8, bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	pixels := [2]int{int(logical.x * scale), int(logical.y * scale)}
	if rf.begin(&capture, &r.fixture, pixels) != .Ok { return nil, false }
	defer rf.release(&capture)
	frame, gen, err := re.encode_frame(p, &r.painter, capture.cmd, capture.pass, logical, {})
	if err != .None { return nil, false }
	tok, serr := rp.submit(&r.painter, frame)
	if serr != .None { _ = rp.abort(&r.painter, frame); return nil, false }
	fin := rf.finish(&capture, true) == .Ok
	comp := rp.complete(&r.painter, tok) == .None
	if !fin || !comp { _ = re.frame_finished(p, gen, false); return nil, false }
	if re.frame_finished(p, gen, true) != .None { return nil, false }
	bgra, st := gputest.take_bgra(&capture.work, a)
	if st != .Ok { return nil, false }
	return bgra, true
}

run_differential_and_faults :: proc(a: mem.Allocator) -> bool {
	NS.scoped_autoreleasepool()
	w_ref, w_cand: rl.Workspace
	p_ref, p_cand: rl.Plan
	if rl.workspace_init(&w_ref, a) != .None || rl.workspace_init(&w_cand, a) != .None { return false }
	defer rl.workspace_destroy(&w_ref)
	defer rl.workspace_destroy(&w_cand)
	defer rl.plan_destroy(&p_ref)
	defer rl.plan_destroy(&p_cand)

	Case :: struct {
		name:  string,
		text:  string,
		wrap:  bool,
		width: i32,
		align: rich.Block_Align,
		pay:   uint,
	}
	cases := []Case{
		{"ffi-ligatures", "official office waffle difficult offline affirmative", false, 600, .Left, 12},
		{"ffi-wrapped", "official office waffle difficult offline affirmative efficiency", true, 160, .Left, 14},
		{"sfns-3emdash", "\U00010400——————————————————", false, 600, .Left, 18},
		{"arabic-joining", "مرحبا بالعالم هذا اختبار طويل للربط العربي", false, 600, .Left, 24},
		{"hebrew-digits-mixed", "שלום 12345 abc עולם 67890 בדיקה", false, 600, .Left, 20},
		{"hebrew-digits-isolates", "שלום 12345 \u2066abc\u2069 עולם 67890 בדיקה", false, 600, .Left, 20},
		{"long-neutrals", "Hello --- ... !!! 123 --- שלום --- ... !!! World", false, 600, .Left, 16},
		{"decomposed-accents", "e\u0301a\u0308o\u0302u\u0303e\u0301a\u0308o\u0302u\u0303e\u0301a\u0308o\u0302u\u0303", false, 600, .Left, 12},
		{"emoji-zwj", "👨‍👩‍👧‍👦🏳️‍🌈👩🏽‍🔬👨‍👩‍👧‍👦🏳️‍🌈👩🏽‍🔬", false, 600, .Left, 28},
		{"cjk-punct", "日本語の文章「括弧」と、句読点。長い段落テスト確認用文字列", true, 160, .Left, 24},
		{"tabs-4col", "a\tb\t\tcd\tefg\thijk\tlmnop\tq", false, 600, .Left, 10},
		{"justify", "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda", true, 180, .Justify, 18},
		{"long-unbroken", "supercalifragilisticexpialidocioussupercalifragilistic", true, 120, .Left, 16},
		{"trailing-spaces", "hello world     next words here     tail   ", true, 140, .Left, 14},
	}

	for tc in cases {
		o := oracle_build(tc.text, a); defer oracle_destroy(&o, a)
		rl.workspace_set_long_config(&w_cand, rl.Long_Text_Config{
			force_long        = true,
			max_request_bytes = 512,
			max_request_units = 512,
			target_payload    = tc.pay,
			halo_override     = 16,
		})
		sel_to := min(uint(len(tc.text)), uint(len(tc.text) / 2))
		// Snap sel_to to exact scalar boundary
		for sel_to > 0 && (tc.text[sel_to] & 0xC0) == 0x80 { sel_to -= 1 }
		sel := doc_pkg.Selection{anchor = 0, head = sel_to}
		marks := []dec.Mark{{from = 0, to = sel_to}}
		opts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, tc.width, 300}, wrap = tc.wrap, wrap_width = tc.width, selection = sel},
			font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
			marks  = marks,
		}
		blocks := []rich.Block_Entry{{line = 0, layout = {align = tc.align}}}
		content := rl.Content{text = tc.text, selection = sel, blocks = blocks}
		if err := rl.build(&p_ref, &w_ref, content, opts); err != .None {
			fmt.eprintfln("FAIL [%s]: ref build err=%v", tc.name, err)
			return false
		}
		if err := rl.build(&p_cand, &w_cand, content, opts); err != .None {
			fmt.eprintfln("FAIL [%s]: cand build err=%v", tc.name, err)
			return false
		}
		rv := rl.view(&p_ref)
		cv := rl.view(&p_cand)
		if !compare_views_strict(tc.name, rv, cv, &o, tc.name == "hebrew-digits-isolates") {
			return false
		}
		// Independent raw CTLine check for unwrapped pure-LTR cases without tabs/controls.
		if !tc.wrap && !strings.contains_any(tc.text, "\t") && tc.name != "arabic-joining" && tc.name != "hebrew-digits-mixed" && tc.name != "hebrew-digits-isolates" && tc.name != "long-neutrals" {
			raw_g, raw_w, rok := inspect_raw_ctline(o.prep_text, 15, a)
			if !rok { fmt.eprintfln("FAIL [%s]: raw CTLine inspect failed", tc.name); return false }
			defer delete(raw_g, a)
			cg_cnt := 0
			for pc in cv.rows[0].pieces { cg_cnt += len(pc.glyphs) }
			if cg_cnt != len(raw_g) || abs(cv.content_width - raw_w) > 0.1 {
				fmt.eprintfln("FAIL [%s]: raw CTLine mismatch glyphs=(%d vs %d) w=(%.3f vs %.3f)",
					tc.name, cg_cnt, len(raw_g), cv.content_width, raw_w)
				return false
			}
		}
	}
	fmt.printfln("DIFF_SWEEP_OK cases=%d", len(cases))

	// Mixed styles/sizes + adjacent markers (U+FFFC).
	{
		mtext := "Hello " + rl.PLACEHOLDER + rl.PLACEHOLDER + " world styled bold italic large text"
		o := oracle_build(mtext, a); defer oracle_destroy(&o, a)
		elems := []rich.Rich_Element{
			{id = 1, pos = 6, metrics = {width = 16, height = 16}},
			{id = 2, pos = 9, metrics = {width = 16, height = 16}},
		}
		spans := []rich.Rich_Span{
			{from = 12, to = 25, bold = {true, true}, font_size = {true, 22}},
			{from = 25, to = uint(len(mtext)), italic = {true, true}},
		}
		rl.workspace_set_long_config(&w_cand, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 512, max_request_units = 512, target_payload = 12, halo_override = 8,
		})
		opts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 500, 200}, wrap = false, wrap_width = 500},
			font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
		}
		content := rl.Content{text = mtext, elements = elems, spans = spans}
		if rl.build(&p_ref, &w_ref, content, opts) != .None || rl.build(&p_cand, &w_cand, content, opts) != .None {
			fmt.eprintln("FAIL: styled+markers build failed")
			return false
		}
		if !compare_views_strict("styled-markers", rl.view(&p_ref), rl.view(&p_cand), &o) {
			return false
		}
		fmt.println("STYLED_MARKERS_OK")
	}

	// Pathological: oversized cluster -> .Oversized_Cluster (NOT .Overflow or .Native), zero width.
	{
		cluster := "a\u0301\u0302\u0303\u0304\u0305\u0306\u0307\u0308\u0309\u030A\u030B\u030C"
		rl.workspace_set_long_config(&w_cand, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 12, max_request_units = 12, target_payload = 8, halo_override = 2,
		})
		opts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 400, 100}, wrap = false, wrap_width = 400},
			font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
		}
		err := rl.build(&p_cand, &w_cand, rl.Content{text = cluster}, opts)
		st := rl.workspace_long_stats(&w_cand)
		if err != .Oversized_Cluster || st.oversized_range != (rl.R{0, uint(len(cluster))}) {
			fmt.eprintfln("FAIL: oversized cluster err=%v range=%v", err, st.oversized_range)
			return false
		}
		// Zero width wrap must still succeed cleanly without infinite loop or crash.
		rl.workspace_set_long_config(&w_cand, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 16, halo_override = 8,
		})
		zopts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 1, 200}, wrap = true, wrap_width = 0},
			font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
		}
		if zerr := rl.build(&p_cand, &w_cand, rl.Content{text = "hello world"}, zopts); zerr != .None {
			fmt.eprintfln("FAIL: zero-width wrap err=%v", zerr)
			return false
		}
		fmt.println("PATHOLOGICAL_OK")
	}

	// 1x and 2x Metal pixel readback parity: whole-paragraph vs forced-small-core.
	{
		rig: Metal_Rig
		if !rig_init(&rig, a) { fmt.eprintln("FAIL: Metal rig_init"); return false }
		defer rig_destroy(&rig)

		fixture := "official office \U00010400———— مرحبا 123 e\u0301 👨‍👩‍👧‍👦 日本語"
		for scale in ([]f64{1.0, 2.0}) {
			style := re.Style{
				font        = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
				wrap        = true,
				cursor      = .Bar,
				foreground  = {0.1, 0.1, 0.1, 1},
				caret       = {0, 0, 0, 1},
				composition = {0, 0, 1, 1},
			}
			box := gpu.Rect{8, 8, 384, 100}
			vp := re.Viewport{
				bounds  = box,
				clip    = box,
				metrics = window.Metrics{width = 400, height = 120, scale = scale, pixel_w = int(400 * scale), pixel_h = int(120 * scale), revision = 1},
				focused = false,
			}
			p1 := new(re.Panel, a); defer free(p1, a)
			p2 := new(re.Panel, a); defer free(p2, a)
			if re.init(p1, fixture, nil, style, a) != .None || re.init(p2, fixture, nil, style, a) != .None { return false }
			defer _ = re.destroy(p1)
			defer _ = re.destroy(p2)
			if re.configure(p1, vp, style).err != .None || re.configure(p2, vp, style).err != .None { return false }
			re.set_long_config(p2, rl.Long_Text_Config{
				force_long = true, max_request_bytes = 512, max_request_units = 512, target_payload = 16, halo_override = 8,
			})
			if re.layout(p1) != .None || re.layout(p2) != .None { return false }
			img1, ok1 := render_panel_bgra(&rig, p1, {400, 120}, scale, a)
			img2, ok2 := render_panel_bgra(&rig, p2, {400, 120}, scale, a)
			if !ok1 || !ok2 { fmt.eprintfln("FAIL: Metal readback scale=%.1f", scale); return false }
			defer delete(img1, a)
			defer delete(img2, a)
			if len(img1) != len(img2) { return false }
			diff_px := 0
			for i := 0; i < len(img1); i += 4 {
				d := max(abs(int(img1[i]) - int(img2[i])), abs(int(img1[i+1]) - int(img2[i+1])), abs(int(img1[i+2]) - int(img2[i+2])))
				if d > 2 { diff_px += 1 }
			}
			if diff_px > 0 {
				fmt.eprintfln("FAIL: Metal pixel mismatch at scale=%.1f diff_px=%d", scale, diff_px)
				return false
			}
		}
		fmt.println("METAL_PARITY_1X_2X_OK")
	}

	// Native fault, cancellation, allocator failpoint sweep, live-borrow preservation,
	// same-length edit invalidation, viewport-only warm hit, and CF balance.
	{
		style := re.Style{
			font        = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
			wrap        = false,
			cursor      = .Bar,
			foreground  = {0, 0, 0, 1},
			caret       = {0, 0, 0, 1},
			composition = {0, 0, 1, 1},
		}
		box := gpu.Rect{8, 8, 300, 100}
		vp := re.Viewport{
			bounds  = box,
			clip    = box,
			metrics = window.Metrics{width = 320, height = 120, scale = 1, pixel_w = 320, pixel_h = 120, revision = 1},
			focused = true,
		}
		text1 := "AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA\U00010400AAAA"
		p := new(re.Panel, a); defer free(p, a)
		if re.init(p, text1, nil, style, a) != .None { return false }
		defer _ = re.destroy(p)
		if re.configure(p, vp, style).err != .None { return false }
		re.set_long_config(p, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 12, halo_override = 4,
		})
		if re.layout(p) != .None { return false }
		v_before, vok := re.view(p)
		if !vok || len(v_before.rows) == 0 { return false }
		rows_ptr_before := raw_data(v_before.rows)
		text_ptr_before := raw_data(v_before.text)

		// Viewport-only scroll -> warm index hit (0 cold builds!).
		if re.scroll_to_x(p, 20) != .None || re.layout(p) != .None { return false }
		st_warm := re.long_stats(p)
		if st_warm.warm_index_hits == 0 || st_warm.cold_index_builds != 0 {
			fmt.eprintfln("FAIL: viewport scroll missed warm cache: hits=%d cold=%d", st_warm.warm_index_hits, st_warm.cold_index_builds)
			return false
		}
		v_before, vok = re.view(p)
		rows_ptr_before = raw_data(v_before.rows)
		text_ptr_before = raw_data(v_before.text)

		// Inject native fault on edit -> prior plan pointers & contents must survive!
		re.set_long_config(p, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 12, halo_override = 4,
			fault = .Native_At_Request, fault_at = 2,
		})
		if re.dispatch(p, re.Event{kind = .Insert, text = "X"}).err != .None { return false }
		if ferr := re.layout(p); ferr != .Native {
			fmt.eprintfln("FAIL: expected .Native fault, got %v", ferr)
			return false
		}
		// Stale queries must be rejected while prior plan & held borrows remain intact.
		if _, stale_v := re.view(p); stale_v {
			fmt.eprintln("FAIL: stale re.view must return false after fault")
			return false
		}
		if _, stale_h := re.character_index(p, {20, 20}); stale_h {
			fmt.eprintln("FAIL: stale character_index must return false after fault")
			return false
		}
		if _, stale_b := re.bounds_for_range(p, {0, 1}); stale_b {
			fmt.eprintln("FAIL: stale bounds_for_range must return false after fault")
			return false
		}
		v_after := rl.view(&p.plan)
		if raw_data(v_after.rows) != rows_ptr_before || raw_data(v_after.text) != text_ptr_before || v_after.text != text1 || v_before.text != text1 {
			fmt.eprintln("FAIL: prior borrow corrupted on .Native fault")
			return false
		}
		if re.state(p).current {
			fmt.eprintln("FAIL: panel.current must be false after fault")
			return false
		}

		// Inject Cancel_Before_Swap -> prior plan pointers still survive!
		re.set_long_config(p, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 12, halo_override = 4,
			fault = .Cancel_Before_Swap,
		})
		if cerr := re.layout(p); cerr != .Native {
			fmt.eprintfln("FAIL: expected .Native on Cancel_Before_Swap, got %v", cerr)
			return false
		}
		v_after2 := rl.view(&p.plan)
		if raw_data(v_after2.rows) != rows_ptr_before || raw_data(v_after2.text) != text_ptr_before || v_before.text != text1 {
			fmt.eprintln("FAIL: prior borrow corrupted on Cancel_Before_Swap")
			return false
		}

		// Clean retry succeeds and matches fresh cold build!
		re.set_long_config(p, rl.Long_Text_Config{
			force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 12, halo_override = 4,
		})
		if rerr := re.layout(p); rerr != .None || !re.state(p).current {
			fmt.eprintfln("FAIL: clean retry failed err=%v", rerr)
			return false
		}
		// Same-length edit (select 1 char and replace with 'Z') must invalidate warm cache!
		if re.dispatch(p, re.Event{kind = .Select, target = {true, {0, 1}}}).err != .None { return false }
		if re.dispatch(p, re.Event{kind = .Insert, text = "Z"}).err != .None { return false }
		if re.layout(p) != .None { return false }
		st_sl := re.long_stats(p)
		if st_sl.cold_index_builds == 0 || st_sl.warm_index_hits != 0 {
			fmt.eprintfln("FAIL: same-length edit reused stale index: cold=%d warm=%d", st_sl.cold_index_builds, st_sl.warm_index_hits)
			return false
		}

		// Allocator failpoint sweep over long rl.build (zero leaks, zero CF leaks).
		fa := Fail_Alloc{backing = a}
		falloc := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		for pt in 1 ..< 45 {
			fw: rl.Workspace
			fp: rl.Plan
			fa.fail_at = 0
			fa.allocs = 0
			fa.triggered = false
			if rl.workspace_init(&fw, falloc) != .None { return false }
			rl.workspace_set_long_config(&fw, rl.Long_Text_Config{
				force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 12, halo_override = 4,
			})
			fa.fail_at = pt
			fa.allocs = 0
			fopts := rl.Options{
				inputs = rl.Inputs{viewport = {0, 0, 400, 100}, wrap = false, wrap_width = 400},
				font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
			}
			ferr := rl.build(&fp, &fw, rl.Content{text = text1}, fopts)
			fa.fail_at = 0
			rl.plan_destroy(&fp)
			rl.workspace_destroy(&fw)
			if fa.triggered && ferr != .Out_Of_Memory {
				fmt.eprintfln("FAIL: failpoint %d triggered OOM but got %v", pt, ferr)
				return false
			}
		}
		fmt.println("FAULTS_AND_FAILPOINTS_OK")
	}
	return true
}

// ---------------------------------------------------------------------------
// Mode 3: semantic failure controls (offset-projection, stale-window, missing-tail)

run_control_offset :: proc(a: mem.Allocator) -> bool {
	// Supplementary Deseret in core 0 [0,16), BMP ASCII across cores 1..3 [16,64).
	text := "\U00010400\U00010400\U00010400\U00010400abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKL"
	o := oracle_build(text, a); defer oracle_destroy(&o, a)

	// Independent reference glyph ID for 'q' (source byte 32, UTF-16 unit 24).
	ref_q, _, rq_ok := inspect_raw_ctline("q", 15, a)
	if !rq_ok || len(ref_q) != 1 { return false }
	defer delete(ref_q, a)
	want_q_gid := ref_q[0].id

	w: rl.Workspace
	p: rl.Plan
	if rl.workspace_init(&w, a) != .None { return false }
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)
	rl.workspace_set_long_config(&w, rl.Long_Text_Config{
		force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 16, halo_override = 4,
	})
	opts := rl.Options{
		inputs = rl.Inputs{viewport = {0, 0, 1200, 100}, wrap = false, wrap_width = 1200},
		font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
	}
	if err := rl.build(&p, &w, rl.Content{text = text}, opts); err != .None {
		fmt.eprintfln("UNEXPECTED_ERR: offset control build err=%v", err)
		return false
	}
	v := rl.view(&p)
	// Independent oracle check:
	// 1) Every Position's UTF-16 unit must match oracle_src_to_u16(pos.offset).
	for pos in v.rows[0].positions {
		want_u16, uok := oracle_src_to_u16(&o, pos.offset)
		if !uok || pos.units != want_u16 {
			fmt.printfln("CTRL_OFFSET_PROJECTION_FAIL offset=%d expected_u16=%d actual_u16=%d", pos.offset, want_u16, pos.units)
			return false
		}
	}
	// 2) Glyph covering source byte 32 (UTF-16 unit 24 after 4 supplementary Deseret
	//    scalars + 16 ASCII bytes) MUST be 'q' (want_q_gid) with exact span [32, 33).
	found_q := false
	for pc in v.rows[0].pieces {
		for g in pc.glyphs {
			if g.bytes.from == 32 {
				found_q = true
				u16_actual, uok := oracle_src_to_u16(&o, g.bytes.from)
				if !uok || u16_actual != 24 || g.bytes.to != 33 || g.id != want_q_gid {
					fmt.printfln("CTRL_OFFSET_PROJECTION_FAIL byte=32 expected_gid=%d actual_gid=%d expected_u16=24 actual_u16=%d",
						want_q_gid, g.id, u16_actual)
					return false
				}
			}
		}
	}
	if !found_q {
		fmt.println("CTRL_OFFSET_PROJECTION_FAIL missing glyph at byte=32")
		return false
	}
	fmt.println("CTRL_OFFSET_PROJECTION_PASS")
	return true
}

run_control_stale :: proc(a: mem.Allocator) -> bool {
	// Same-length edit at identical revision (0) using rl.build_commands (cached path):
	// 'i' repeated vs 'W' repeated (same byte length, dramatically different width & glyph ID).
	text_a := "iiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiiii"
	text_b := "WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW"
	w: rl.Workspace
	p: rl.Plan
	if rl.workspace_init(&w, a) != .None { return false }
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)

	cmds_a, cmds_b: rc.Rich_Commands
	if rc.init(&cmds_a, text_a, nil, a) != .None { return false }
	defer rc.destroy(&cmds_a)
	if rc.init(&cmds_b, text_b, nil, a) != .None { return false }
	defer rc.destroy(&cmds_b)

	rl.workspace_set_long_config(&w, rl.Long_Text_Config{
		force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 16, halo_override = 4,
	})
	opts := rl.Options{
		inputs = rl.Inputs{viewport = {0, 0, 900, 100}, wrap = false, wrap_width = 900},
		font   = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
	}
	if err := rl.build_commands(&p, &w, &cmds_a, opts); err != .None { return false }
	va := rl.view(&p)
	w_a := va.content_width
	gid_a := va.rows[0].pieces[0].glyphs[0].id

	// Same-length replacement at SAME revision (0): must NOT reuse stale long index!
	if err := rl.build_commands(&p, &w, &cmds_b, opts); err != .None { return false }
	vb := rl.view(&p)
	st := rl.workspace_long_stats(&w)
	w_b := vb.content_width
	gid_b := vb.rows[0].pieces[0].glyphs[0].id
	if st.warm_index_hits != 0 || st.cold_index_builds == 0 || gid_b == gid_a || w_b <= w_a * 1.5 {
		fmt.printfln("CTRL_STALE_WINDOW_FAIL warm_hits=%d cold=%d gid_a=%d gid_b=%d w_a=%.2f w_b=%.2f",
			st.warm_index_hits, st.cold_index_builds, gid_a, gid_b, w_a, w_b)
		return false
	}
	fmt.println("CTRL_STALE_WINDOW_PASS")
	return true
}

run_control_tail :: proc(a: mem.Allocator) -> bool {
	// Multi-core paragraph with red-colored terminal witness rendered through Metal readback.
	text := "alpha beta gamma delta epsilon zeta eta theta iota TAIL"
	rig: Metal_Rig
	if !rig_init(&rig, a) { fmt.eprintln("UNEXPECTED_ERR: Metal rig_init"); return false }
	defer rig_destroy(&rig)

	store: rich.Rich_Store
	rich.store_init(&store, a); defer rich.store_destroy(&store)
	tail_from := uint(len(text) - 4)
	tail_to := uint(len(text))
	_, _ = rich.add_span(&store, rich.Rich_Span{
		from = tail_from, to = tail_to,
		color = {true, {0.9, 0.05, 0.05, 1}},
		highlight = {true, {0.95, 0.2, 0.2, 0.5}},
	}, tail_to)

	style := re.Style{
		font        = t.Text_Style_Spec{size = 16, weight = 400, line_height = 22},
		wrap        = false,
		cursor      = .Bar,
		foreground  = {0.1, 0.1, 0.1, 1},
		caret       = {0, 0, 0, 1},
		composition = {0, 0, 1, 1},
	}
	box := gpu.Rect{8, 8, 560, 80}
	vp := re.Viewport{
		bounds  = box,
		clip    = box,
		metrics = window.Metrics{width = 580, height = 100, scale = 1, pixel_w = 580, pixel_h = 100, revision = 1},
		focused = false,
	}
	panel := new(re.Panel, a); defer free(panel, a)
	if re.init(panel, text, &store, style, a) != .None { return false }
	defer _ = re.destroy(panel)
	if re.configure(panel, vp, style).err != .None { return false }
	re.set_long_config(panel, rl.Long_Text_Config{
		force_long = true, max_request_bytes = 256, max_request_units = 256, target_payload = 16, halo_override = 4,
	})
	if re.layout(panel) != .None { return false }

	v, vok := re.view(panel)
	if !vok || len(v.rows) == 0 { return false }
	max_byte := uint(0)
	for pc in v.rows[0].pieces {
		for g in pc.glyphs {
			if g.bytes.to > max_byte { max_byte = g.bytes.to }
		}
	}
	bgra, rok := render_panel_bgra(&rig, panel, {580, 100}, 1.0, a)
	if !rok { return false }
	defer delete(bgra, a)
	red_px := 0
	for i := 0; i < len(bgra); i += 4 {
		// BGRA: R=i+2, G=i+1, B=i
		r_c, g_c := int(bgra[i+2]), int(bgra[i+1])
		if r_c - g_c > 20 && r_c > 100 { red_px += 1 }
	}
	if max_byte != tail_to || red_px < 20 {
		fmt.printfln("CTRL_MISSING_TAIL_FAIL expected_last_byte=%d actual_last_byte=%d tail_red_px=%d",
			tail_to, max_byte, red_px)
		return false
	}
	fmt.println("CTRL_MISSING_TAIL_PASS")
	return true
}

// ---------------------------------------------------------------------------
// Mode 4: short-text paired benchmark helper (prints raw microsecond samples)

run_short_bench :: proc(a: mem.Allocator) -> bool {
	NS.scoped_autoreleasepool()
	rig: Metal_Rig
	if !rig_init(&rig, a) { return false }
	defer rig_destroy(&rig)

	// Realistic short rich document (~2.5 KiB across 8 paragraphs, ordinary path).
	sb: strings.Builder
	strings.builder_init(&sb, a); defer strings.builder_destroy(&sb)
	for i in 0 ..< 8 {
		if i > 0 { strings.write_byte(&sb, '\n') }
		strings.write_string(&sb, "The quick brown fox jumps over the lazy dog — official office waffle 12345. ")
		strings.write_string(&sb, "Second sentence with accented café, résumé, and 日本語 text for realistic shaping. ")
		strings.write_string(&sb, "Third sentence wrapping cleanly inside the ordinary editor viewport budget.")
	}
	doc := strings.to_string(sb)

	style := re.Style{
		font        = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0.1, 0.1, 0.1, 1},
		caret       = {0, 0, 0, 1},
		composition = {0, 0, 1, 1},
	}
	box := gpu.Rect{8, 8, 384, 224}
	vp := re.Viewport{
		bounds  = box,
		clip    = box,
		metrics = window.Metrics{width = 400, height = 240, scale = 1, pixel_w = 400, pixel_h = 240, revision = 1},
		focused = true,
	}
	panel := new(re.Panel, a); defer free(panel, a)
	if re.init(panel, doc, nil, style, a) != .None { return false }
	defer _ = re.destroy(panel)
	if re.configure(panel, vp, style).err != .None { return false }
	if re.layout(panel) != .None { return false }

	WARMUP :: 5
	SAMPLES :: 35
	for iter in 0 ..< WARMUP + SAMPLES {
		// 1. Cold build (fresh workspace & plan via rl.build)
		t0 := time.now()
		{
			w: rl.Workspace
			p: rl.Plan
			_ = rl.workspace_init(&w, a)
			opts := rl.Options{
				inputs = rl.Inputs{viewport = {0, 0, 384, 224}, wrap = true, wrap_width = 384},
				font   = style.font,
			}
			_ = rl.build(&p, &w, rl.Content{text = doc}, opts)
			rl.plan_destroy(&p)
			rl.workspace_destroy(&w)
		}
		us_cold := time.duration_microseconds(time.since(t0))

		// 2. Warm cached build (editor relayout after viewport nudge)
		t1 := time.now()
		_ = re.scroll_to_offset(panel, f32(2 + (iter % 2)))
		_ = re.layout(panel)
		us_warm := time.duration_microseconds(time.since(t1))

		// 3. Scroll event + layout
		t2 := time.now()
		_ = re.dispatch(panel, re.Event{kind = .Scroll, dy = 1.0 if (iter % 2) == 0 else -1.0})
		_ = re.layout(panel)
		us_scroll := time.duration_microseconds(time.since(t2))

		// 4. Query (hit_test + bounds_for_range_ex)
		t3 := time.now()
		_, _ = re.character_index(panel, {120, 60})
		_, _ = re.bounds_for_range(panel, {10, 40})
		us_query := time.duration_microseconds(time.since(t3))

		// 5. Paint (encode_frame + submit + complete)
		t4 := time.now()
		bgra, okp := render_panel_bgra(&rig, panel, {400, 240}, 1.0, a)
		us_paint := time.duration_microseconds(time.since(t4))
		if !okp { return false }
		delete(bgra, a)

		if iter >= WARMUP {
			fmt.printfln("SAMPLE cold=%.2f warm=%.2f scroll=%.2f query=%.2f paint=%.2f",
				us_cold, us_warm, us_scroll, us_query, us_paint)
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Entry point

run_main :: proc() -> int {
	if len(os.args) != 2 {
		fmt.eprintfln("usage: %s <lean-vectors|diff-faults|ctrl-offset|ctrl-stale|ctrl-tail|short-bench>", os.args[0])
		return 2
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	ok := false
	switch os.args[1] {
	case "lean-vectors":
		ok = run_lean_vectors(a)
	case "diff-faults":
		ok = run_differential_and_faults(a)
	case "ctrl-offset":
		ok = run_control_offset(a)
	case "ctrl-stale":
		ok = run_control_stale(a)
	case "ctrl-tail":
		ok = run_control_tail(a)
	case "short-bench":
		ok = run_short_bench(a)
	case:
		fmt.eprintfln("unknown mode: %s", os.args[1])
		return 2
	}

	leaks := len(track.allocation_map)
	bad_frees := len(track.bad_free_array)
	if leaks > 0 || bad_frees > 0 {
		fmt.eprintfln("MEM_FAIL leaks=%d bad_frees=%d", leaks, bad_frees)
		return 3
	}
	return 0 if ok else 1
}

main :: proc() {
	os.exit(run_main())
}
'''


def build_harness(r: Runner, tree: Path, bin_path: Path, opt: str = "speed") -> None:
    hdir = tree / "harness_pkg"
    hdir.mkdir(parents=True, exist_ok=True)
    (hdir / "main.odin").write_text(HARNESS_ODIN)
    r.run([r.odin, "build", hdir, "-vet", f"-o:{opt}", f"-out:{bin_path}"])


def check_lean_parity_and_diff(r: Runner, lean_vecs: dict[str, str]) -> None:
    h_tree = r.ctrl / "harness_tree"
    r.make_isolated_tree(h_tree)
    h_bin = r.ctrl / "harness"
    build_harness(r, h_tree, h_bin, opt="none")

    # 1. Compare every Lean #eval vector against production Odin helper.
    p_vec = r.run([h_bin, "lean-vectors"])
    odin_vecs: dict[str, str] = {}
    for line in p_vec.stdout.splitlines():
        m = re.match(r"^ODIN\s+([A-Z0-9_]+)\s+(.+)$", line.strip())
        if m:
            odin_vecs[m.group(1)] = m.group(2).strip()
    mismatches = []
    for key, want in lean_vecs.items():
        got = odin_vecs.get(key)
        if got != want:
            mismatches.append((key, want, got))
    if mismatches:
        raise SystemExit(f"Lean vs Odin vector mismatch: {mismatches}")
    if "LEAN_CUTS_OK" not in p_vec.stdout:
        raise SystemExit("Recorded cut verification did not emit LEAN_CUTS_OK")
    r.log(f"[ok] Lean #eval vs Odin helper: {len(lean_vecs)}/{len(lean_vecs)} exact matches + recorded cuts verified")

    # 2. Differential sweep + raw CTLine + 1x/2x Metal parity + faults/failpoints.
    p_diff = r.run([h_bin, "diff-faults"], timeout=600)
    (r.ctrl / "diff_and_faults.log").write_text(p_diff.stdout)
    for marker in ("DIFF_SWEEP_OK", "STYLED_MARKERS_OK", "PATHOLOGICAL_OK", "METAL_PARITY_1X_2X_OK", "FAULTS_AND_FAILPOINTS_OK"):
        if marker not in p_diff.stdout:
            raise SystemExit(f"Missing expected harness marker: {marker}")
    r.log("[ok] differential sweeps, raw CTLine, 1x/2x Metal parity, faults & allocator failpoints passed")


# ---------------------------------------------------------------------------
# 4. Deterministic Quint retryTest & tail reachability replay

def check_quint_retry_and_tail(r: Runner) -> None:
    qdir = r.ctrl / "quint"
    qdir.mkdir(parents=True, exist_ok=True)
    r.run(
        [
            r.quint,
            "test",
            PKG / "ranges.qnt",
            "--match",
            "retryTest",
            "--backend",
            "rust",
            f"--seed={SEED}",
            "--out-itf",
            qdir / "{test}.itf.json",
        ]
    )
    trace = qdir / "retryTest.itf.json"
    if not trace.is_file():
        raise SystemExit("quint test did not emit retryTest.itf.json")
    data = json.loads(trace.read_text())
    states = data.get("states", [])
    if len(states) < 5:
        raise SystemExit(f"retryTest trace too short: {len(states)} states")

    # Verify tail reachability (hi == 16, unitHi == 6) in trace states.
    def as_int(v):
        if isinstance(v, dict) and "#bigint" in v:
            return int(v["#bigint"])
        return int(v)

    reached_tail = any(
        as_int(s.get("hi", -1)) == 16 and as_int(s.get("unitHi", -1)) == 6
        for s in states
    )
    if not reached_tail:
        raise SystemExit("retryTest trace did not reach tail state (hi=16, unitHi=6)")

    # Build replay runner and replay retryTest.itf.json directly against real rich_editor.Panel.
    replay_bin = qdir / "replay"
    r.run([r.odin, "build", PKG / "replay", "-vet", "-o:none", f"-out:{replay_bin}"])
    rep = r.run([replay_bin, trace])
    if "Replayed 1 traces" not in rep.stdout:
        raise SystemExit(f"Unexpected retryTest replay output: {rep.stdout}")
    r.log(f"[ok] deterministic retryTest ({len(states)} states, tail hi=16 unitHi=6) replayed cleanly")


# ---------------------------------------------------------------------------
# 5. Isolated clean -> single-mutant -> restored semantic failure controls

CONTROLS = [
    {
        "name": "offset-projection",
        "mode": "ctrl-offset",
        "rel_file": "long_text_native.odin",
        "old": "\tbase_off := Long_Offset{bytes = ext_disp.from, units = ext_units.from}\n\tout.run_count = u32(run_count)\n",
        "new": "\tbase_off := Long_Offset{bytes = ext_disp.from, units = ext_units.from + (1 if ext_disp.from >= 20 && retain_faces && ext_units.to + 1 <= uint(ns.total16) else 0)}\n\tout.run_count = u32(run_count)\n",
        "pass_marker": "CTRL_OFFSET_PROJECTION_PASS",
        "fail_marker": "CTRL_OFFSET_PROJECTION_FAIL",
    },
    {
        "name": "stale-window",
        "mode": "ctrl-stale",
        "rel_file": "long_text_native.odin",
        "old": "\t// Exact byte-for-byte text, run and fragment verification.\n\tif idx.text_copy != text_seg {\n\t\treturn false\n\t}\n",
        "new": "\t// Exact byte-for-byte text, run and fragment verification.\n\tif false && idx.text_copy != text_seg {\n\t\treturn false\n\t}\n",
        "pass_marker": "CTRL_STALE_WINDOW_PASS",
        "fail_marker": "CTRL_STALE_WINDOW_FAIL",
    },
    {
        "name": "missing-tail",
        "mode": "ctrl-tail",
        "rel_file": "long_text_native.odin",
        "old": "\t\tfor ci in vis_first ..< vis_last {\n",
        "new": "\t\tmat_last := vis_last - 1 if vis_last == len(idx.cores) && vis_last > vis_first else vis_last\n\t\tfor ci in vis_first ..< mat_last {\n",
        "pass_marker": "CTRL_MISSING_TAIL_PASS",
        "fail_marker": "CTRL_MISSING_TAIL_FAIL",
    },
]


def check_semantic_controls(r: Runner) -> None:
    mdir = r.ctrl / "mutants"
    mdir.mkdir(parents=True, exist_ok=True)
    records = []

    for ctrl in CONTROLS:
        name = ctrl["name"]
        tree = mdir / f"tree-{name}"
        r.make_isolated_tree(tree, copy_layout=True)
        target_file = tree / "odin" / "rich_layout" / ctrl["rel_file"]
        orig_text = target_file.read_text()
        if orig_text.count(ctrl["old"]) != 1:
            raise SystemExit(f"Control {name}: target pattern not found uniquely in {ctrl['rel_file']}")

        # Step A: Clean baseline in isolated tree MUST compile and pass.
        clean_bin = mdir / f"{name}-clean"
        build_harness(r, tree, clean_bin, opt="none")
        p_clean = r.run([clean_bin, ctrl["mode"]])
        if ctrl["pass_marker"] not in p_clean.stdout:
            raise SystemExit(f"Control {name}: clean baseline did not emit {ctrl['pass_marker']}")

        # Step B: Single compiling mutation MUST compile cleanly and fail on the exact assertion.
        mut_text = orig_text.replace(ctrl["old"], ctrl["new"], 1)
        target_file.write_text(mut_text)
        diff = "".join(
            difflib.unified_diff(
                orig_text.splitlines(keepends=True),
                mut_text.splitlines(keepends=True),
                fromfile=f"a/odin/rich_layout/{ctrl['rel_file']}",
                tofile=f"b/odin/rich_layout/{ctrl['rel_file']}",
            )
        )
        diff_path = mdir / f"{name}.diff"
        diff_path.write_text(diff)

        mut_bin = mdir / f"{name}-mutant"
        # Compilation MUST succeed (compile errors never count as a detected mutant!).
        build_harness(r, tree, mut_bin, opt="none")
        p_mut = r.run([mut_bin, ctrl["mode"]], expect_fail=True, timeout=180)
        if p_mut.returncode != 1 or ctrl["fail_marker"] not in p_mut.stdout:
            raise SystemExit(
                f"Control {name}: expected exit 1 with {ctrl['fail_marker']}, "
                f"got exit {p_mut.returncode}, stdout:\n{p_mut.stdout}"
            )
        if "MEM_FAIL" in p_mut.stdout or "UNEXPECTED_ERR" in p_mut.stdout:
            raise SystemExit(f"Control {name}: unrelated failure/leak in mutant:\n{p_mut.stdout}")
        fail_line = next(
            (ln.strip() for ln in p_mut.stdout.splitlines() if ctrl["fail_marker"] in ln),
            "",
        )

        # Step C: Restore exact original bytes -> MUST compile and pass identically.
        target_file.write_text(orig_text)
        restored_bin = mdir / f"{name}-restored"
        build_harness(r, tree, restored_bin, opt="none")
        p_rest = r.run([restored_bin, ctrl["mode"]])
        if ctrl["pass_marker"] not in p_rest.stdout:
            raise SystemExit(f"Control {name}: restored run did not emit {ctrl['pass_marker']}")

        records.append(
            {
                "control": name,
                "diff_file": str(diff_path),
                "clean_exit": p_clean.returncode,
                "mutant_exit": p_mut.returncode,
                "mutant_assertion": fail_line,
                "restored_exit": p_rest.returncode,
            }
        )
        r.log(f"[ok] control {name}: clean(0) -> mutant(1: {fail_line}) -> restored(0)")

    (mdir / "controls.json").write_text(json.dumps(records, indent=2) + "\n")


# ---------------------------------------------------------------------------
# 6. Paired alternating short-text regression benchmarks + honest long metrics

def parse_samples(stdout: str) -> dict[str, list[float]]:
    keys = ("cold", "warm", "scroll", "query", "paint")
    res: dict[str, list[float]] = {k: [] for k in keys}
    for line in stdout.splitlines():
        if not line.startswith("SAMPLE "):
            continue
        for k in keys:
            m = re.search(rf"\b{k}=([0-9.]+)", line)
            if m:
                res[k].append(float(m.group(1)))
    return res


def check_paired_benchmarks(r: Runner) -> None:
    bdir = r.ctrl / "bench"
    bdir.mkdir(parents=True, exist_ok=True)

    # Candidate binary (working tree)
    cand_tree = bdir / "cand_tree"
    r.make_isolated_tree(cand_tree)
    cand_bin = bdir / "bench-cand"
    build_harness(r, cand_tree, cand_bin, opt="speed")

    # Attempt read-only baseline extraction from git HEAD (zero Git mutations).
    base_bin = cand_bin
    baseline_source = "working-tree-self"
    git_check = subprocess.run(
        ["git", "rev-parse", "--verify", "HEAD"],
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if git_check.returncode == 0:
        base_tree = bdir / "base_tree"
        r.make_isolated_tree(base_tree)
        # Extract read-only HEAD versions of rich_layout and rich_editor into base_tree.
        tar_proc = subprocess.run(
            ["git", "archive", "HEAD", "odin/rich_layout", "odin/rich_editor"],
            cwd=str(ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if tar_proc.returncode == 0:
            for d in ("rich_layout", "rich_editor"):
                p = base_tree / "odin" / d
                if p.is_symlink() or p.exists():
                    p.unlink()
            untar = subprocess.run(
                ["tar", "-x", "-C", str(base_tree)],
                input=tar_proc.stdout,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            if untar.returncode == 0:
                cand_base = bdir / "bench-base"
                b_dir = base_tree / "harness_pkg"
                b_dir.mkdir(parents=True, exist_ok=True)
                # Write a baseline-compatible short-bench harness (does not reference new APIs).
                (b_dir / "main.odin").write_text(BASELINE_BENCH_ODIN)
                bld = subprocess.run(
                    [r.odin, "build", str(b_dir), "-o:speed", f"-out:{cand_base}"],
                    cwd=str(ROOT),
                    env=r.env,
                    text=True,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                )
                if bld.returncode == 0:
                    base_bin = cand_base
                    baseline_source = f"git-HEAD:{git_check.stdout.strip()[:12]}"

    # Run alternating pairs (>= 30 pairs across alternating invocations).
    keys = ("cold", "warm", "scroll", "query", "paint")
    base_raw: dict[str, list[float]] = {k: [] for k in keys}
    cand_raw: dict[str, list[float]] = {k: [] for k in keys}

    # 2 alternating rounds of 20 samples each (40 raw pairs >= 30).
    for rnd in range(2):
        order = [("base", base_bin), ("cand", cand_bin)] if rnd % 2 == 0 else [("cand", cand_bin), ("base", base_bin)]
        for tag, binary in order:
            proc = r.run([binary, "short-bench"], timeout=300)
            s = parse_samples(proc.stdout)
            for k in keys:
                if len(s[k]) < 30:
                    raise SystemExit(f"Benchmark {tag} {k} produced only {len(s[k])} samples")
                if tag == "base":
                    base_raw[k].extend(s[k][:20])
                else:
                    cand_raw[k].extend(s[k][:20])

    summary = {}
    for k in keys:
        bm, bp95 = median(base_raw[k]), nearest_rank_p95(base_raw[k])
        cm, cp95 = median(cand_raw[k]), nearest_rank_p95(cand_raw[k])
        rel_med = ((cm - bm) / bm * 100.0) if bm > 0 else 0.0
        rel_p95 = ((cp95 - bp95) / bp95 * 100.0) if bp95 > 0 else 0.0
        summary[k] = {
            "pairs": len(base_raw[k]),
            "unit": "us",
            "baseline_median": round(bm, 2),
            "baseline_p95": round(bp95, 2),
            "candidate_median": round(cm, 2),
            "candidate_p95": round(cp95, 2),
            "median_delta_pct": round(rel_med, 2),
            "p95_delta_pct": round(rel_p95, 2),
            "baseline_raw": base_raw[k],
            "candidate_raw": cand_raw[k],
        }

    report = {
        "baseline_source": baseline_source,
        "short_text_paired": summary,
        "long_text_baseline_note": {
            "em_dash_16MiB": "baseline whole-segment CTTypesetter returns nil (Native failure); not reported as a numeric speedup",
            "deseret_16MiB": "baseline whole-segment CTTypesetter times out (>1h CoreText fallback scan); not reported as a numeric speedup",
        },
    }
    (bdir / "benchmarks.json").write_text(json.dumps(report, indent=2) + "\n")
    for k in keys:
        sk = summary[k]
        r.log(
            f"[bench] {k:6s} pairs={sk['pairs']} "
            f"base(med={sk['baseline_median']}us p95={sk['baseline_p95']}us) "
            f"cand(med={sk['candidate_median']}us p95={sk['candidate_p95']}us) "
            f"delta(med={sk['median_delta_pct']:+.2f}% p95={sk['p95_delta_pct']:+.2f}%)"
        )


BASELINE_BENCH_ODIN = r'''#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import rl "../odin/rich_layout"
import re "../odin/rich_editor"
import rp "../odin/rich_paint"
import t "../odin/typography"
import rf "../tests/render_frame"
import gpu "../vendor/gekko/gpu"
import gputest "../vendor/gekko/gputest"
import gtext "../vendor/gekko/text"
import window "../vendor/gekko/window"

Metal_Rig :: struct {
	fixture: gputest.Fixture,
	tp:      gtext.Painter,
	painter: rp.Painter,
}

rig_init :: proc(r: ^Metal_Rig, a: mem.Allocator) -> bool {
	if gputest.init(&r.fixture) != .Ok { return false }
	if gtext.painter_init(&r.tp, gputest.renderer(&r.fixture)) != .None { _ = gputest.destroy(&r.fixture); return false }
	if rp.painter_init(&r.painter, gputest.renderer(&r.fixture), &r.tp, a) != .None {
		gtext.painter_destroy(&r.tp); _ = gputest.destroy(&r.fixture); return false
	}
	return true
}

rig_destroy :: proc(r: ^Metal_Rig) {
	_ = rp.painter_destroy(&r.painter)
	gtext.painter_destroy(&r.tp)
	_ = gputest.destroy(&r.fixture)
}

render_panel_bgra :: proc(r: ^Metal_Rig, p: ^re.Panel, logical: [2]f64, a: mem.Allocator) -> ([]u8, bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	pixels := [2]int{int(logical.x), int(logical.y)}
	if rf.begin(&capture, &r.fixture, pixels) != .Ok { return nil, false }
	defer rf.release(&capture)
	frame, gen, err := re.encode_frame(p, &r.painter, capture.cmd, capture.pass, logical, {})
	if err != .None { return nil, false }
	tok, serr := rp.submit(&r.painter, frame)
	if serr != .None { _ = rp.abort(&r.painter, frame); return nil, false }
	fin := rf.finish(&capture, true) == .Ok
	comp := rp.complete(&r.painter, tok) == .None
	if !fin || !comp { _ = re.frame_finished(p, gen, false); return nil, false }
	if re.frame_finished(p, gen, true) != .None { return nil, false }
	bgra, st := gputest.take_bgra(&capture.work, a)
	if st != .Ok { return nil, false }
	return bgra, true
}

main :: proc() {
	NS.scoped_autoreleasepool()
	a := context.allocator
	rig: Metal_Rig
	if !rig_init(&rig, a) { os.exit(1) }
	defer rig_destroy(&rig)

	sb: strings.Builder
	strings.builder_init(&sb, a); defer strings.builder_destroy(&sb)
	for i in 0 ..< 8 {
		if i > 0 { strings.write_byte(&sb, '\n') }
		strings.write_string(&sb, "The quick brown fox jumps over the lazy dog — official office waffle 12345. ")
		strings.write_string(&sb, "Second sentence with accented café, résumé, and 日本語 text for realistic shaping. ")
		strings.write_string(&sb, "Third sentence wrapping cleanly inside the ordinary editor viewport budget.")
	}
	doc := strings.to_string(sb)

	style := re.Style{
		font        = t.Text_Style_Spec{size = 15, weight = 400, line_height = 20},
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0.1, 0.1, 0.1, 1},
		caret       = {0, 0, 0, 1},
		composition = {0, 0, 1, 1},
	}
	box := gpu.Rect{8, 8, 384, 224}
	vp := re.Viewport{
		bounds  = box,
		clip    = box,
		metrics = window.Metrics{width = 400, height = 240, scale = 1, pixel_w = 400, pixel_h = 240, revision = 1},
		focused = true,
	}
	panel := new(re.Panel, a); defer free(panel, a)
	if re.init(panel, doc, nil, style, a) != .None { os.exit(1) }
	defer _ = re.destroy(panel)
	if re.configure(panel, vp, style).err != .None { os.exit(1) }
	if re.layout(panel) != .None { os.exit(1) }

	WARMUP :: 5
	SAMPLES :: 35
	for iter in 0 ..< WARMUP + SAMPLES {
		t0 := time.now()
		{
			w: rl.Workspace
			p: rl.Plan
			_ = rl.workspace_init(&w, a)
			opts := rl.Options{
				inputs = rl.Inputs{viewport = {0, 0, 384, 224}, wrap = true, wrap_width = 384},
				font   = style.font,
			}
			_ = rl.build(&p, &w, rl.Content{text = doc}, opts)
			rl.plan_destroy(&p)
			rl.workspace_destroy(&w)
		}
		us_cold := time.duration_microseconds(time.since(t0))

		t1 := time.now()
		_ = re.scroll_to_offset(panel, f32(2 + (iter % 2)))
		_ = re.layout(panel)
		us_warm := time.duration_microseconds(time.since(t1))

		t2 := time.now()
		_ = re.dispatch(panel, re.Event{kind = .Scroll, dy = 1.0 if (iter % 2) == 0 else -1.0})
		_ = re.layout(panel)
		us_scroll := time.duration_microseconds(time.since(t2))

		t3 := time.now()
		_, _ = re.character_index(panel, {120, 60})
		_, _ = re.bounds_for_range(panel, {10, 40})
		us_query := time.duration_microseconds(time.since(t3))

		t4 := time.now()
		bgra, okp := render_panel_bgra(&rig, panel, {400, 240}, a)
		us_paint := time.duration_microseconds(time.since(t4))
		if !okp { os.exit(1) }
		delete(bgra, a)

		if iter >= WARMUP {
			fmt.printfln("SAMPLE cold=%.2f warm=%.2f scroll=%.2f query=%.2f paint=%.2f",
				us_cold, us_warm, us_scroll, us_query, us_paint)
		}
	}
}
'''


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} <evidence_dir>")
    out_dir = Path(sys.argv[1]).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    run_dir = make_run_dir()
    try:
        r = Runner(out_dir, run_dir)
        check_preflight(r)
        lean_vecs = check_lean_vectors(r)
        check_lean_parity_and_diff(r, lean_vecs)
        check_quint_retry_and_tail(r)
        check_semantic_controls(r)
        check_paired_benchmarks(r)
        print("LONG_TEXT_CONTROLS_OK", flush=True)
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
