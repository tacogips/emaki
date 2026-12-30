#!/usr/bin/env python3
"""Executable controls for odin/pdf_bridge.

Usage: python -B odin/pdf_bridge/controls.py <fresh-evidence-directory>

Stages: Lean differential vectors evaluated from a private copy of the
audited PdfBridge.lean; the same cases driven through the production
decision core in an isolated mirror harness; and three targeted mutations
(revision reuse, page selection, texture release) that must fail at their
named assertions after a successful build, then pass again when restored.
Prints PDF_BRIDGE_CONTROLS_OK only after every stage passes.
"""

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/pdf_bridge"
EVIDENCE: Path


class ControlError(RuntimeError):
    pass


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def run(name, cmd, cwd=None, env=None):
    text = "$ " + " ".join(str(c) for c in cmd) + "\n"
    full_env = dict(os.environ)
    if env:
        full_env.update(env)
    proc = subprocess.run(
        [str(c) for c in cmd],
        cwd=str(cwd or ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=1200,
        env=full_env,
    )
    out = proc.stdout or ""
    code = proc.returncode
    text += out + f"\nexit={code}\n"
    (EVIDENCE / (name + ".log")).write_text(text, encoding="utf-8")
    print(f"stage {name}: exit={code} (log {name}.log)", flush=True)
    return code, out


def make_mirror(name):
    mirror = EVIDENCE / name
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc")
    # Preserve links rather than dereferencing unrelated (possibly dangling)
    # checkout links. Regular source files remain private to the mirror.
    shutil.copytree(ROOT / "odin", mirror / "odin", ignore=ignore, symlinks=True)
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    return mirror


LEAN_APPEND = r'''
open PdfBridge
def vk : Key := ⟨1, 1, 7, [112, 100, 102, 45, 98, 111, 111, 107], [115], 0, 2, 1⟩
def ve : Entry := { key := vk, texture := 5 }
def b2n (b : Bool) : Nat := if b then 1 else 0
def optN : Option Nat -> Nat
  | some n => n
  | none => 999
def led : Ledger := execute [Event.retire, Event.offer true false, Event.offer true true]
def vectors : List Nat :=
  [ b2n (decide (publish true false vk (some ve) = some ve)),
    b2n (decide (publish false false vk (some ve) = none)),
    b2n (decide (publish true true vk (some ve) = none)),
    b2n (decide (publish true false { vk with revision := 2 } (some ve) = none)),
    b2n (decide (publish true false { vk with localPage := 1 } (some ve) = none)),
    b2n (decide (publish true false vk none = none)),
    b2n (suppress vk (some vk) false),
    b2n (suppress vk (some vk) true),
    b2n (suppress vk none false),
    b2n (suppress vk (some { vk with width := 1 }) false),
    optN (admit 8 0 8 8),
    optN (admit 8 1 8 0),
    optN (admit 8 0 4 8),
    optN (admit 8 4 4 2),
    led.released,
    led.received,
    b2n led.held,
    b2n (decide ((settle (settle led Event.retire) Event.retire).received = (settle led Event.retire).received) &&
      decide ((settle (settle led Event.retire) Event.retire).released = (settle led Event.retire).released) &&
      decide ((settle (settle led Event.retire) Event.retire).held = (settle led Event.retire).held)),
    b2n (decide ((settle led (Event.offer true false)).released = led.released + 1)),
    b2n (decide (publish true false { vk with id := 8 } (some ve) = none)),
    b2n (decide (publish true false { vk with kind := [120] } (some ve) = none)),
    b2n (decide (publish true false { vk with payload := [120] } (some ve) = none)),
    b2n (decide (publish true false { vk with width := 1 } (some ve) = none)),
    b2n (decide (publish true false { vk with height := 2 } (some ve) = none)) ]
#eval vectors
'''

LEAN_WANT = [1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 8, 999, 999, 6, 2, 2, 0, 1, 1, 1, 1, 1, 1, 1]


def stage_lean_vectors():
    scratch = EVIDENCE / "lean-scratch"
    scratch.mkdir()
    src = (ROOT / PKG / "proofs" / "PdfBridge.lean").read_text(encoding="utf-8")
    (scratch / "Eval.lean").write_text(src + LEAN_APPEND, encoding="utf-8")
    code, out = run("lean-vectors", ["mise", "exec", "--", "lean", str(scratch / "Eval.lean")])
    expect(code == 0, f"lean vectors evaluation failed: {out[-2000:]}")
    matches = re.findall(r"\[(?:\s*\d+\s*,?)+\]", out)
    found = [int(n) for n in re.findall(r"\d+", matches[-1])] if matches else None
    expect(found == LEAN_WANT, f"lean evaluated vectors {found} want {LEAN_WANT}: {out[-2000:]}")
    return found


HARNESS = r'''#+build darwin
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import dec "../odin/pdf_bridge/decision"
import eh "../odin/element_host"
import page "../odin/page"

Src :: struct { prov: ^Prov }
Prov :: struct {
	render_fail: bool,
	acquire_fail: bool,
	acquires: int,
	drops: int,
	renders: int,
	last_page: u32,
}
Up :: struct { fail: bool, uploads: int, frees: int, alloc: runtime.Allocator }

table: page.Page_Source_Table

src_id :: proc(state: rawptr) -> u64 { return 3 }
src_count :: proc(state: rawptr) -> u32 { return 3 }
src_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 200, height = 300, kind = page.source_kind_pdf()}, true
}
src_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}
src_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}
src_render :: proc(state: rawptr, p, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	prov := (^Src)(state).prov
	prov.renders += 1
	prov.last_page = p
	if prov.render_fail {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None { return {}, {}, res }
	for i in 0 ..< len(bm.pixels) { bm.pixels[i] = 77 }
	return bm, {}, .None
}

acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	prov := (^Prov)(user)
	st, merr := new(Src, allocator)
	if merr != nil { return {}, .Out_Of_Memory }
	st.prov = prov
	prov.acquires += 1
	lease := eh.Lease{handle = st, source = page.Page_Source{state = st, table = &table}}
	if prov.acquire_fail { return lease, .Unavailable }
	return lease, .None
}

drop :: proc(user: rawptr, handle: rawptr) {
	prov := (^Prov)(user)
	prov.drops += 1
	free((^Src)(handle), context.allocator)
}

upload :: proc(user: rawptr, w, h: int, pixels: []u8) -> (rawptr, bool) {
	up := (^Up)(user)
	if up.fail { return nil, false }
	tok := new(int, up.alloc)
	up.uploads += 1
	return rawptr(tok), true
}

release :: proc(user: rawptr, tex: rawptr) {
	up := (^Up)(user)
	up.frees += 1
	free((^int)(tex), up.alloc)
}

fail :: proc(msg: string) -> ! {
	fmt.eprintfln("%s", msg)
	os.exit(1)
}

KEY1 :: eh.Key{id = 7, kind = "pdf-book", payload = "s.pdf#pages=1-2"}

Rig :: struct { st: dec.State, prov: Prov, up: Up }

rig_new :: proc(r: ^Rig, limits: dec.Limits) {
	table = page.Page_Source_Table{
		source_id = src_id, page_count = src_count, page_meta = src_meta,
		text_layer = src_text, image_regions = src_regions, render = src_render,
	}
	r.up.alloc = context.allocator
	provider := eh.Provider{user = &r.prov, acquire = acquire, drop = drop}
	if e := dec.init(&r.st, provider, &r.up, upload, release, context.allocator, limits); e != .None {
		fail("HARNESS_INIT_FAIL")
	}
	keys := [1]eh.Key{KEY1}
	if e := dec.sync(&r.st, 1, keys[:]); e != .None {
		fail("HARNESS_SYNC_FAIL")
	}
}

emit :: proc(name: string, v: int) {
	fmt.printfln("%s %d", name, v)
}

b2i :: proc(b: bool) -> int { return 1 if b else 0 }

main :: proc() {
	mode := "vectors"
	if len(os.args) > 1 { mode = os.args[1] }
	lim8 := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	switch mode {
	case "vectors":
		r: Rig
		rig_new(&r, dec.DEFAULT_LIMITS)
		d := dec.Demand{key = KEY1, page = 0, width = 2, height = 1}
		emit("vec_pub_match", b2i(dec.paint(&r.st, 1, d, nil).authorized))
		bad_id := eh.Key{id = 8, kind = KEY1.kind, payload = KEY1.payload}
		bad_kind := eh.Key{id = KEY1.id, kind = "x", payload = KEY1.payload}
		bad_payload := eh.Key{id = KEY1.id, kind = KEY1.kind, payload = "x"}
		emit("vec_pub_id", b2i(dec.paint(&r.st, 1, dec.Demand{key = bad_id, page = 0, width = 2, height = 1}, nil).status == .Stale))
		emit("vec_pub_kind", b2i(dec.paint(&r.st, 1, dec.Demand{key = bad_kind, page = 0, width = 2, height = 1}, nil).status == .Stale))
		emit("vec_pub_payload", b2i(dec.paint(&r.st, 1, dec.Demand{key = bad_payload, page = 0, width = 2, height = 1}, nil).status == .Stale))
		before := r.prov.renders
		width_miss := dec.paint(&r.st, 1, dec.Demand{key = KEY1, page = 0, width = 1, height = 1}, nil)
		emit("vec_pub_width", b2i(width_miss.authorized && r.prov.renders == before + 1))
		_ = dec.paint(&r.st, 1, d, nil)
		before = r.prov.renders
		height_miss := dec.paint(&r.st, 1, dec.Demand{key = KEY1, page = 0, width = 2, height = 2}, nil)
		emit("vec_pub_height", b2i(height_miss.authorized && r.prov.renders == before + 1))
		_ = dec.paint(&r.st, 1, d, nil)
		_ = dec.set_visible(&r.st, 1, false)
		emit("vec_pub_hidden", b2i(!dec.paint(&r.st, 1, d, nil).authorized))
		_ = dec.set_visible(&r.st, 1, true)
		tok, _ := page.cancel_token_create()
		page.cancel_token_cancel(tok)
		emit("vec_pub_cancel", b2i(!dec.paint(&r.st, 1, d, &tok).authorized))
		page.cancel_token_release(&tok)
		emit("vec_pub_rev", b2i(!dec.paint(&r.st, 2, d, nil).authorized))
		dpage := dec.Demand{key = KEY1, page = 1, width = 2, height = 1}
		emit("vec_pub_page", b2i(!dec.paint(&r.st, 1, dpage, nil).authorized))
		unknown := eh.Key{id = 99, kind = "pdf-book", payload = "s.pdf#pages=1-2"}
		emit("vec_pub_nil", b2i(!dec.paint(&r.st, 1, dec.Demand{key = unknown, page = 0, width = 2, height = 1}, nil).authorized))
		r.prov.render_fail = true
		dw := dec.Demand{key = KEY1, page = 0, width = 1, height = 1}
		_ = dec.paint(&r.st, 1, dw, nil)
		r.prov.render_fail = false
		renders_before := r.prov.renders
		st := dec.paint(&r.st, 1, dw, nil)
		emit("vec_sup_match", b2i(st.status == .Backend && r.prov.renders == renders_before))
		emit("vec_sup_retry", b2i(dec.retry(&r.st, 1, KEY1) == .None && dec.paint(&r.st, 1, dw, nil).authorized))
		_ = dec.destroy(&r.st)
		r2: Rig
		rig_new(&r2, lim8)
		oc := dec.paint(&r2.st, 1, dec.Demand{key = KEY1, page = 0, width = 2, height = 1}, nil)
		emit("vec_admit_exact", int(dec.stats(&r2.st).retained) if oc.authorized else -1)
		emit("vec_admit_over", b2i(dec.paint(&r2.st, 1, dec.Demand{key = KEY1, page = 0, width = 3, height = 1}, nil).status == .Limit))
		_ = dec.destroy(&r2.st)
		r3: Rig
		rig_new(&r3, dec.DEFAULT_LIMITS)
		r3.prov.acquire_fail = true
		failed := dec.paint(&r3.st, 1, d, nil)
		emit("vec_ledger_failed_offer", b2i(failed.status == .Unavailable && r3.prov.acquires == 1 && r3.prov.drops == 1))
		_ = dec.destroy(&r3.st)
		drops_before := r3.prov.drops
		_ = dec.destroy(&r3.st)
		emit("vec_ledger_retire_twice", b2i(r3.prov.drops == drops_before && r3.prov.acquires == r3.prov.drops))
		fmt.println("PDF_BRIDGE_HARNESS_VECTORS_OK")
	case "revision":
		r: Rig
		rig_new(&r, dec.DEFAULT_LIMITS)
		d := dec.Demand{key = KEY1, page = 0, width = 2, height = 1}
		if !dec.paint(&r.st, 1, d, nil).authorized { fail("PDF_BRIDGE_CONTROL_REVISION_REUSE setup") }
		keys := [1]eh.Key{KEY1}
		if dec.sync(&r.st, 2, keys[:]) != .None { fail("PDF_BRIDGE_CONTROL_REVISION_REUSE sync2") }
		if !dec.paint(&r.st, 2, d, nil).authorized { fail("PDF_BRIDGE_CONTROL_REVISION_REUSE") }
		_ = dec.destroy(&r.st)
		fmt.println("REVISION_OK")
	case "page":
		r: Rig
		rig_new(&r, dec.DEFAULT_LIMITS)
		if dec.set_page(&r.st, 1, KEY1, 1) != .None { fail("PDF_BRIDGE_CONTROL_WRONG_PAGE set") }
		d := dec.Demand{key = KEY1, page = 1, width = 2, height = 1}
		oc := dec.paint(&r.st, 1, d, nil)
		if !oc.authorized || r.prov.last_page != 1 { fail("PDF_BRIDGE_CONTROL_WRONG_PAGE") }
		_ = dec.destroy(&r.st)
		fmt.println("PAGE_OK")
	case "release":
		r: Rig
		rig_new(&r, dec.DEFAULT_LIMITS)
		d := dec.Demand{key = KEY1, page = 0, width = 2, height = 1}
		if !dec.paint(&r.st, 1, d, nil).authorized { fail("PDF_BRIDGE_CONTROL_RELEASE_BALANCE setup") }
		_ = dec.destroy(&r.st)
		_ = dec.destroy(&r.st)
		if r.prov.acquires != r.prov.drops || r.up.uploads != r.up.frees {
			fail("PDF_BRIDGE_CONTROL_RELEASE_BALANCE")
		}
		fmt.println("RELEASE_OK")
	case:
		fail("HARNESS_MODE_FAIL")
	}
}
'''


def build_harness(mirror, out_name, label):
    harness_dir = mirror / "harness"
    code, out = run(
        label + "-build",
        ["mise", "exec", "--", "odin", "build", str(harness_dir), "-vet", f"-out:{EVIDENCE / out_name}"],
        cwd=mirror,
    )
    expect(code == 0, f"harness build failed: {out[-2000:]}")
    return EVIDENCE / out_name


def stage_vectors(lean_vectors):
    mirror = make_mirror("mirror")
    harness_dir = mirror / "harness"
    harness_dir.mkdir()
    (harness_dir / "main.odin").write_text(HARNESS, encoding="utf-8")
    (EVIDENCE / "mirror.path").write_text(str(mirror), encoding="utf-8")
    harness_bin = build_harness(mirror, "harness", "harness")
    code, out = run("vectors", [harness_bin, "vectors"])
    expect(code == 0, f"vectors harness failed: {out[-2000:]}")
    expect("PDF_BRIDGE_HARNESS_VECTORS_OK" in out, f"vectors marker missing: {out[-2000:]}")
    vals = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[0].startswith("vec_"):
            expect(parts[0] not in vals, f"duplicate production vector: {parts[0]}")
            vals[parts[0]] = parts[1]
    want = {
        "vec_pub_match": "1",
        "vec_pub_hidden": "1",
        "vec_pub_cancel": "1",
        "vec_pub_rev": "1",
        "vec_pub_page": "1",
        "vec_pub_nil": "1",
        "vec_pub_id": "1",
        "vec_pub_kind": "1",
        "vec_pub_payload": "1",
        "vec_pub_width": "1",
        "vec_pub_height": "1",
        "vec_sup_match": "1",
        "vec_sup_retry": "1",
        "vec_admit_exact": "8",
        "vec_admit_over": "1",
        "vec_ledger_failed_offer": "1",
        "vec_ledger_retire_twice": "1",
    }
    for name, expected in want.items():
        expect(vals.get(name) == expected, f"production vector {name}: got {vals.get(name)} want {expected}: {out[-2000:]}")
    # Compare only semantically corresponding observations; unsupported Lean
    # cases are documented as a remaining coverage gap in implementation.md.
    shared = {"vec_pub_match": 0, "vec_pub_hidden": 1, "vec_pub_cancel": 2,
              "vec_pub_rev": 3, "vec_pub_page": 4, "vec_pub_nil": 5,
              "vec_sup_match": 6, "vec_admit_exact": 10,
              "vec_ledger_retire_twice": 17, "vec_ledger_failed_offer": 18,
              "vec_pub_id": 19, "vec_pub_kind": 20, "vec_pub_payload": 21,
              "vec_pub_width": 22, "vec_pub_height": 23}
    for name, index in shared.items():
        expect(int(vals[name]) == lean_vectors[index],
               f"differential vector {name}: production {vals[name]} Lean {lean_vectors[index]}")


def stage_replay_regression():
    runner = EVIDENCE / "replay-regression"
    code, out = run("replay-regression-build", [
        "mise", "exec", "--", "odin", "build", PKG + "/replay",
        "-vet", "-collection:emaki=odin", f"-out:{runner}",
    ])
    expect(code == 0, f"replay regression build failed: {out[-2000:]}")
    traces = [ROOT / PKG / "tests" / name for name in
              ("init_mounts_set.itf.json", "mounted_set.itf.json", "init_counters.itf.json", "cancel_upload.itf.json")]
    code, out = run("replay-regression", [runner, *traces])
    expect(code == 0 and out.splitlines().count("Replayed 4 traces") == 1,
           f"replay regression failed: {out[-2000:]}")


MUTATIONS = [
    (
        "revision",
        "PDF_BRIDGE_CONTROL_REVISION_REUSE",
        "if s.has_rev && rev == s.rev && keys_unchanged(s, keys) {",
        "if s.has_rev && keys_unchanged(s, keys) {",
    ),
    (
        "page",
        "PDF_BRIDGE_CONTROL_WRONG_PAGE",
        "\trow.page = index\n",
        "\t_ = index\n",
    ),
    (
        "release",
        "PDF_BRIDGE_CONTROL_RELEASE_BALANCE",
        "\t\trelease_row_tex(s, &row)\n",
        "\t\trow.has_tex = row.has_tex\n",
    ),
]


def stage_mutations(enabled=True):
    mirror = Path((EVIDENCE / "mirror.path").read_text(encoding="utf-8").strip())
    target = mirror / "odin" / "pdf_bridge" / "decision" / "decision.odin"
    original = (ROOT / PKG / "decision" / "decision.odin").read_text(encoding="utf-8")
    ok_marker = {"revision": "REVISION_OK", "page": "PAGE_OK", "release": "RELEASE_OK"}
    for mode, marker, anchor, replacement in MUTATIONS:
        base_bin = build_harness(mirror, f"harness-{mode}-base", f"{mode}-base")
        code, out = run(f"{mode}-baseline", [base_bin, mode])
        expect(code == 0 and ok_marker[mode] in out, f"baseline {mode} failed: {out[-2000:]}")
        if not enabled:
            continue
        mutated = original.replace(anchor, replacement, 1)
        expect(mutated != original, f"mutation anchor not found for {mode}")
        target.write_text(mutated, encoding="utf-8")
        mutant_bin = build_harness(mirror, f"harness-{mode}-mutant", f"{mode}-mutant")
        code, out = run(f"{mode}-mutant", [mutant_bin, mode])
        expect(code != 0 and marker in out.splitlines(),
               f"mutant {mode} must fail at {marker}: code={code} {out[-2000:]}")
        target.write_text(original, encoding="utf-8")
        restored_bin = build_harness(mirror, f"harness-{mode}-restored", f"{mode}-restored")
        code, out = run(f"{mode}-restored", [restored_bin, mode])
        expect(code == 0 and ok_marker[mode] in out, f"restored {mode} failed: {out[-2000:]}")


def main():
    global EVIDENCE
    enabled = fault_controls.wanted("test:pdf-window", [(name, Path(PKG) / "decision/decision.odin", old, 2 if name == "release" else 1)
                                     for name, _, old, _ in MUTATIONS])
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh-evidence-directory>", file=sys.stderr)
        return 2
    EVIDENCE = Path(sys.argv[1]).resolve()
    if EVIDENCE.exists() and any(EVIDENCE.iterdir()):
        print(f"evidence directory must be fresh: {EVIDENCE}", file=sys.stderr)
        return 2
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    try:
        stage_replay_regression()
        lean_vectors = stage_lean_vectors()
        stage_vectors(lean_vectors)
        stage_mutations(enabled)
    except ControlError as exc:
        print(f"PDF_BRIDGE_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("PDF_BRIDGE_CONTROLS_OK" if enabled else "PDF_BRIDGE_CHECKS_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
