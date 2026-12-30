#!/usr/bin/env python3
"""Matched staging, baseline profiling, interleaved A/B timing, diagnostic API call
counting, and exact BGRA pixel verification harness for odin/rich_paint.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import random
import shutil
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import check_modes  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]
# the Raven output directory may be a link. Odin reports resolved paths, so every stage root is anchored to the real directory.
RAVEN_DIR = (raven_home.output_dir()).resolve()
BASE_SRC = RAVEN_DIR / "co-paint-base" / "atlas"
GEKKO = REPO_ROOT / "vendor/gekko"
CAND_SRC = GEKKO / "atlas"
PAINT_SRC = REPO_ROOT / "odin" / "rich_paint"
BENCH_SRC = REPO_ROOT / "bench" / "rich_paint"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def tree_hashes(root: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for p in sorted(root.rglob("*")):
        if p.is_file() and p.suffix in {".odin", ".metal"}:
            out[str(p.relative_to(root))] = sha256_file(p)
    return out


def run_cmd(cmd: list[str], cwd: Path, env: dict[str, str] | None = None, log_path: Path | None = None) -> subprocess.CompletedProcess[str]:
    merged_env = os.environ.copy()
    merged_env["MISE_OFFLINE"] = "1"
    if env:
        merged_env.update(env)
    proc = subprocess.run(cmd, cwd=str(cwd), env=merged_env, text=True, capture_output=True)
    if log_path is not None:
        log_path.parent.mkdir(parents=True, exist_ok=True)
        with log_path.open("w", encoding="utf-8") as f:
            f.write(f"$ {' '.join(cmd)}\n# cwd={cwd}\n# exit={proc.returncode}\n")
            if proc.stdout:
                f.write(proc.stdout)
            if proc.stderr:
                f.write("\n--- STDERR ---\n")
                f.write(proc.stderr)
    return proc


def stage_tree(stage_root: Path, atlas_src: Path) -> None:
    if stage_root.exists():
        shutil.rmtree(stage_root)
    (stage_root / "odin").mkdir(parents=True, exist_ok=True)
    (stage_root / "bench").mkdir(parents=True, exist_ok=True)
    (stage_root / "artifacts").mkdir(parents=True, exist_ok=True)

    # Copy rich_paint and bench/rich_paint so relative imports resolve strictly inside stage_root.
    shutil.copytree(PAINT_SRC, stage_root / "odin" / "rich_paint")
    shutil.copytree(BENCH_SRC, stage_root / "bench" / "rich_paint")

    # Symlink sibling odin packages identically.
    for entry in sorted((REPO_ROOT / "odin").iterdir()):
        if entry.name == "rich_paint":
            continue
        os.symlink(entry, stage_root / "odin" / entry.name)

    # Each renderer variant gets a private package. Never patch the submodule.
    staged = stage_root / "vendor/gekko"
    (staged / "atlas").mkdir(parents=True)
    for file in atlas_files(atlas_src):
        shutil.copy2(file, staged / "atlas" / file.name)
    for package in GEKKO.iterdir():
        if package.is_dir() and not package.name.startswith(".") and package.name != "atlas":
            os.symlink(package, staged / package.name)
    for package in (REPO_ROOT / "vendor").iterdir():
        if package.name != "gekko":
            os.symlink(package, stage_root / "vendor" / package.name)
    mise_toml = REPO_ROOT / "mise.toml"
    if mise_toml.exists():
        os.symlink(mise_toml, stage_root / "mise.toml")


def atlas_files(root: Path):
    return sorted(p for p in root.iterdir()
                  if p.suffix in (".odin", ".metal") and not p.name.endswith("_test.odin"))


def input_hashes(root: Path, atlas: Path) -> dict[str, str]:
    hashes = {"atlas/" + p.name: sha256_file(p) for p in atlas_files(atlas)}
    for folder in ("odin/rich_paint", "bench/rich_paint"):
        hashes.update({folder + "/" + name: h for name, h in tree_hashes(root / folder).items()})
    return hashes


def verify_stage_sources(stage_root: Path, expected_src: Path, label: str) -> dict[str, str]:
    exp_hashes = input_hashes(REPO_ROOT, expected_src)
    got_hashes = input_hashes(stage_root, stage_root / "vendor/gekko/atlas")
    if exp_hashes != got_hashes:
        raise RuntimeError(f"Staged {label} hashes do not match {expected_src}")
    return got_hashes


def check_private_sources(stage_root: Path, deps: dict, label: str) -> None:
    """Check compiled packages and the actual shader chosen by Odin's #load."""
    # Only the root is canonicalized: the private children below it must not lead elsewhere.
    stage_root = stage_root.resolve()
    shaders = {Path(f).resolve() for f in deps["load_files"] if Path(f).name == "atlas.metal"}
    if shaders != {stage_root / "vendor/gekko/atlas/atlas.metal"}:
        raise RuntimeError(f"Build {label}: unexpected atlas shader paths {shaders}")
    for directory in ("odin/rich_paint", "bench/rich_paint", "vendor/gekko/atlas"):
        package = stage_root / directory
        compiled, loaded = [], []
        for found, key in ((compiled, "source_files"), (loaded, "load_files")):
            for name in deps[key]:
                if Path(name).parent.name != package.name:
                    continue
                path = Path(name).resolve()
                if package.name != "rich_paint" or path.parent.parent.name == package.parent.name:
                    found.append(path)
        # Only a compiled source establishes the package; no file of either list may be foreign.
        files = {*compiled, *loaded}
        if not any(f.suffix == ".odin" for f in compiled) or any(f.parent != package for f in files):
            raise RuntimeError(f"Build {label}: expected private sources for {directory}, got {files}")


def build_staged(stage_root: Path, label: str,
                 mode: str = "speed") -> Path:  # check-modes: timing commands measure optimized code
    out_bin = stage_root / "artifacts" / "paint-bench"
    deps_file = stage_root / "artifacts" / "deps.json"
    log_path = RAVEN_DIR / f"build-{label}.log"
    cmd = [
        "mise",
        "exec",
        "--",
        "odin",
        "build",
        "bench/rich_paint",
        "-o:" + mode,
        "-out:" + str(out_bin),
        "-export-dependencies:json",
        "-export-dependencies-file:" + str(deps_file),
    ]
    proc = run_cmd(cmd, cwd=stage_root, log_path=log_path)
    if proc.returncode != 0:
        raise RuntimeError(f"Build {label} failed (exit {proc.returncode}); see {log_path}\n{proc.stderr}")
    deps = json.loads(deps_file.read_text(encoding="utf-8"))
    check_private_sources(stage_root, deps, label)
    sources = deps["source_files"] + deps["load_files"]
    inputs = {str(f): sha256_file(Path(f)) for f in sources if Path(f).is_file()}
    inputs[str(out_bin)] = sha256_file(out_bin)
    (stage_root / "artifacts/mode").write_text(mode)
    (stage_root / "artifacts/inputs.json").write_text(json.dumps(inputs))
    shutil.copy2(deps_file, RAVEN_DIR / f"deps-{label}.json")
    return out_bin


def instrument_diag_encode(stage_root: Path) -> None:
    subprocess.run([sys.executable, "-B", GEKKO / "bench/atlas/diagnose.py", stage_root], check=True)


def parse_time_output(text: str) -> tuple[dict[tuple[str, int], dict], dict[tuple[str, int], dict], dict[tuple[str, int], list[dict]]]:
    cold: dict[tuple[str, int], dict] = {}
    warm_meta: dict[tuple[str, int], dict] = {}
    samples: dict[tuple[str, int], list[dict]] = defaultdict(list)

    for line in text.splitlines():
        parts = line.split("\t")
        if not parts:
            continue
        tag = parts[0]
        if tag == "COLD":
            wl, sc = parts[1], int(parts[2])
            cold[(wl, sc)] = {
                "prepare_ns": int(parts[3]),
                "encode_ns": int(parts[4]),
                "frame_ns": int(parts[5]),
                "gpu_ns": int(parts[6]),
                "sprite_draws": int(parts[7]),
                "quad_draws": int(parts[8]),
                "batch_flushes": int(parts[9]),
                "page_switches": int(parts[10]),
                "scissor_sets": int(parts[11]),
                "glyph_hits": int(parts[12]),
                "glyph_misses": int(parts[13]),
                "uploads": int(parts[14]),
                "upload_bytes": int(parts[15]),
                "page_creates": int(parts[16]),
                "page_resets": int(parts[17]),
                "atlas_pages": int(parts[18]),
                "atlas_bytes": int(parts[19]),
                "atlas_regions": int(parts[20]),
                "allocs": int(parts[21]),
                "alloc_bytes": int(parts[22]),
            }
        elif tag == "WARM_META":
            wl, sc = parts[1], int(parts[2])
            warm_meta[(wl, sc)] = {
                "samples": int(parts[3]),
                "sprite_draws": int(parts[4]),
                "quad_draws": int(parts[5]),
                "batch_flushes": int(parts[6]),
                "page_switches": int(parts[7]),
                "scissor_sets": int(parts[8]),
                "glyph_hits": int(parts[9]),
                "glyph_misses": int(parts[10]),
                "uploads": int(parts[11]),
                "upload_bytes": int(parts[12]),
                "page_creates": int(parts[13]),
                "page_resets": int(parts[14]),
                "atlas_pages": int(parts[15]),
                "atlas_bytes": int(parts[16]),
                "atlas_regions": int(parts[17]),
                "allocs": int(parts[18]),
                "alloc_bytes": int(parts[19]),
                "pixels": int(parts[20]),
            }
        elif tag == "SAMPLE":
            wl, sc = parts[1], int(parts[2])
            samples[(wl, sc)].append(
                {
                    "idx": int(parts[3]),
                    "prepare_ns": int(parts[4]),
                    "encode_ns": int(parts[5]),
                    "frame_ns": int(parts[6]),
                    "gpu_ns": int(parts[7]),
                }
            )
    return cold, warm_meta, samples


def percentile(vals: list[float], p: float) -> float:
    if not vals:
        return float("nan")
    s = sorted(vals)
    if len(s) == 1:
        return s[0]
    k = (len(s) - 1) * p
    lo = math.floor(k)
    hi = math.ceil(k)
    if lo == hi:
        return s[lo]
    return s[lo] + (s[hi] - s[lo]) * (k - lo)


def bootstrap_ratio_ci(ratios: list[float], resamples: int = 10000, seed: int = 12345) -> tuple[float, float, float]:
    rng = random.Random(seed)
    n = len(ratios)
    obs = statistics.median(ratios)
    boot: list[float] = []
    for _ in range(resamples):
        draw = [ratios[rng.randrange(n)] for _ in range(n)]
        boot.append(statistics.median(draw))
    boot.sort()
    lo = percentile(boot, 0.025)
    hi = percentile(boot, 0.975)
    return obs, lo, hi


def cmd_baseline(args: argparse.Namespace) -> int:
    stage_a = RAVEN_DIR / "stage-a"
    stage_tree(stage_a, BASE_SRC)
    hashes_a = verify_stage_sources(stage_a, BASE_SRC, "A")
    bin_a = build_staged(stage_a, "stage-a")

    # Info run
    info_log = RAVEN_DIR / "baseline-info.log"
    iproc = run_cmd([str(bin_a), "--mode=info"], cwd=stage_a, log_path=info_log)
    if iproc.returncode != 0:
        print(f"Info failed: {iproc.stderr}", file=sys.stderr)
        return 1
    print("=== Environment & Workload Info ===")
    print(iproc.stdout.strip())

    # Timing run
    time_log = RAVEN_DIR / "baseline-time.log"
    env = {"MTL_DEBUG_LAYER": "0", "METAL_DEVICE_WRAPPER_TYPE": "0"}
    tproc = run_cmd(
        [
            str(bin_a),
            "--mode=time",
            f"--workload={args.workload}",
            f"--scale={args.scale}",
            f"--warmup={args.warmup}",
            f"--samples={args.samples}",
        ],
        cwd=stage_a,
        env=env,
        log_path=time_log,
    )
    if tproc.returncode != 0:
        print(f"Baseline timing failed: {tproc.stderr}", file=sys.stderr)
        return 1

    (RAVEN_DIR / "baseline-time.tsv").write_text(tproc.stdout, encoding="utf-8")
    cold, warm_meta, samples = parse_time_output(tproc.stdout)

    print("\n=== Baseline Warm Summary (us) ===")
    print(
        f"{'workload':<22} {'sc':>2} {'prep_med':>9} {'prep_p95':>9} {'enc_med':>9} {'enc_p95':>9} "
        f"{'enc%cpu':>7} {'frm_med':>9} {'gpu_med':>9} {'draws':>6} {'flush':>5} {'scis':>4} {'allocs':>6}"
    )
    for key in sorted(samples.keys()):
        wl, sc = key
        rows = samples[key]
        prep = [r["prepare_ns"] / 1000.0 for r in rows]
        enc = [r["encode_ns"] / 1000.0 for r in rows]
        frm = [r["frame_ns"] / 1000.0 for r in rows]
        gpu = [r["gpu_ns"] / 1000.0 for r in rows if r["gpu_ns"] >= 0]
        p_med = statistics.median(prep)
        e_med = statistics.median(enc)
        f_med = statistics.median(frm)
        g_med = statistics.median(gpu) if gpu else float("nan")
        enc_pct = 100.0 * e_med / (p_med + e_med) if (p_med + e_med) > 0 else 0.0
        wm = warm_meta[key]
        print(
            f"{wl:<22} {sc:>1}x {p_med:>9.2f} {percentile(prep, 0.95):>9.2f} "
            f"{e_med:>9.2f} {percentile(enc, 0.95):>9.2f} {enc_pct:>6.1f}% "
            f"{f_med:>9.2f} {g_med:>9.2f} {wm['sprite_draws']:>6} {wm['batch_flushes']:>5} "
            f"{wm['scissor_sets']:>4} {wm['allocs']:>6}"
        )

    print("\n=== Baseline Cold Summary (us) ===")
    print(
        f"{'workload':<22} {'sc':>2} {'prep':>9} {'enc':>9} {'frame':>9} {'gpu':>9} "
        f"{'misses':>6} {'uploads':>7} {'up_bytes':>9} {'pages':>5} {'allocs':>6} {'alloc_B':>9}"
    )
    for key in sorted(cold.keys()):
        wl, sc = key
        c = cold[key]
        g_us = c["gpu_ns"] / 1000.0 if c["gpu_ns"] >= 0 else float("nan")
        print(
            f"{wl:<22} {sc:>1}x {c['prepare_ns']/1000.0:>9.2f} {c['encode_ns']/1000.0:>9.2f} "
            f"{c['frame_ns']/1000.0:>9.2f} {g_us:>9.2f} {c['glyph_misses']:>6} {c['uploads']:>7} "
            f"{c['upload_bytes']:>9} {c['atlas_pages']:>5} {c['allocs']:>6} {c['alloc_bytes']:>9}"
        )

    meta_out = {
        "hashes_a": hashes_a,
        "time_log": str(time_log),
        "info_log": str(info_log),
    }
    (RAVEN_DIR / "baseline-meta.json").write_text(json.dumps(meta_out, indent=2), encoding="utf-8")
    return 0


def ensure_staged_bin(stage_root: Path, src: Path, label: str, reuse: bool,
                      mode: str = "speed") -> tuple[Path, dict[str, str]]:  # check-modes: timing commands measure optimized code
    out_bin = stage_root / "artifacts" / "paint-bench"
    if reuse and out_bin.exists() and (stage_root / "odin" / "rich_paint").exists():
        hashes = verify_stage_sources(stage_root, src, label)
        inputs = json.loads((stage_root / "artifacts/inputs.json").read_text())
        if (str(out_bin) not in inputs or str(stage_root / "vendor/gekko/atlas/atlas.metal") not in inputs
                or any(sha256_file(Path(f)) != digest for f, digest in inputs.items())):
            raise RuntimeError(f"Stale {label} binary or dependency. Run without --reuse.")
        built = stage_root / "artifacts/mode"
        if not built.is_file() or built.read_text() != mode:
            raise RuntimeError(f"{label} binary was not built with -o:{mode}. Run without --reuse.")
        return out_bin, hashes
    stage_tree(stage_root, src)
    hashes = verify_stage_sources(stage_root, src, label)
    return build_staged(stage_root, label, mode), hashes


def cmd_pixels(args: argparse.Namespace) -> int:
    stage_a = RAVEN_DIR / "stage-a"
    stage_b = RAVEN_DIR / "stage-b"
    bin_a, _ = ensure_staged_bin(stage_a, BASE_SRC, "A", args.reuse, check_modes.product())
    bin_b, _ = ensure_staged_bin(stage_b, CAND_SRC, "B", args.reuse, check_modes.product())

    dir_a = RAVEN_DIR / "pixels-a"
    dir_b = RAVEN_DIR / "pixels-b"
    for d in (dir_a, dir_b):
        if d.exists():
            shutil.rmtree(d)
        d.mkdir(parents=True, exist_ok=True)

    env = {"MTL_DEBUG_LAYER": "1"}
    log_a = RAVEN_DIR / "pixels-a-mtl-debug.log"
    log_b = RAVEN_DIR / "pixels-b-mtl-debug.log"

    pa = run_cmd([str(bin_a), "--mode=pixels", f"--workload={args.workload}", f"--scale={args.scale}", f"--out-dir={dir_a}"], cwd=stage_a, env=env, log_path=log_a)
    pb = run_cmd([str(bin_b), "--mode=pixels", f"--workload={args.workload}", f"--scale={args.scale}", f"--out-dir={dir_b}"], cwd=stage_b, env=env, log_path=log_b)

    if pa.returncode != 0:
        print(f"ERROR: pixels A failed (exit {pa.returncode}); see {log_a}\n{pa.stderr}", file=sys.stderr)
        return 1
    if pb.returncode != 0:
        print(f"ERROR: pixels B failed (exit {pb.returncode}); see {log_b}\n{pb.stderr}", file=sys.stderr)
        return 1

    # Confirm Metal API Validation Enabled banner and verify zero validation errors on stderr.
    for label, stderr in (("A", pa.stderr), ("B", pb.stderr)):
        lines = [ln for ln in stderr.splitlines() if ln.strip()]
        saw_enabled = any("Metal API Validation Enabled" in ln for ln in lines)
        if not saw_enabled:
            print(f"ERROR: Metal API Validation did not activate for {label}:\n{stderr}", file=sys.stderr)
            return 1
        unexpected = [ln for ln in lines if "Metal API Validation Enabled" not in ln]
        if unexpected:
            print(f"ERROR: Metal validation diagnostic in {label}:\n" + "\n".join(unexpected), file=sys.stderr)
            return 1

    def parse_pixels(txt: str) -> dict[tuple[str, int], dict]:
        res: dict[tuple[str, int], dict] = {}
        for line in txt.splitlines():
            parts = line.split("\t")
            if parts and parts[0] == "PIXEL":
                wl, sc = parts[1], int(parts[2])
                res[(wl, sc)] = {
                    "w": int(parts[3]),
                    "h": int(parts[4]),
                    "ink": int(parts[5]),
                    "fnv64": parts[6],
                    "sprite_draws": int(parts[7]),
                    "quad_draws": int(parts[8]),
                    "batch_flushes": int(parts[9]),
                    "page_switches": int(parts[10]),
                    "scissor_sets": int(parts[11]),
                    "warm_misses": int(parts[12]),
                }
        return res

    rows_a = parse_pixels(pa.stdout)
    rows_b = parse_pixels(pb.stdout)
    if set(rows_a.keys()) != set(rows_b.keys()):
        print("ERROR: fixture key sets differ between A and B", file=sys.stderr)
        return 1

    mismatches = 0
    print(f"{'fixture':<28} {'sc':>2} {'size':>9} {'ink':>7} {'draws':>5} {'flsh':>4} {'scis':>4} {'fnv64':>16} {'match':>6}")
    for key in sorted(rows_a.keys()):
        wl, sc = key
        ra = rows_a[key]
        rb = rows_b[key]
        fa = dir_a / f"{wl}_{sc}x.bgra"
        fb = dir_b / f"{wl}_{sc}x.bgra"
        ba = fa.read_bytes()
        bb = fb.read_bytes()

        counters_ok = (
            ra["w"] == rb["w"]
            and ra["h"] == rb["h"]
            and ra["sprite_draws"] == rb["sprite_draws"]
            and ra["quad_draws"] == rb["quad_draws"]
            and ra["batch_flushes"] == rb["batch_flushes"]
            and ra["page_switches"] == rb["page_switches"]
            and ra["scissor_sets"] == rb["scissor_sets"]
            and rb["warm_misses"] == 0
        )
        bytes_ok = ba == bb
        ok = counters_ok and bytes_ok
        status = "EXACT" if ok else "DIFF"
        print(
            f"{wl:<28} {sc:>1}x {ra['w']:>4}x{ra['h']:<4} {ra['ink']:>7} "
            f"{ra['sprite_draws']:>5} {ra['batch_flushes']:>4} {ra['scissor_sets']:>4} "
            f"{ra['fnv64']:>16} {status:>6}"
        )
        if not counters_ok:
            print(f"  COUNTER MISMATCH A={ra} B={rb}", file=sys.stderr)
            mismatches += 1
        if not bytes_ok:
            mismatches += 1
            w = ra["w"]
            for idx in range(0, min(len(ba), len(bb)), 4):
                if ba[idx : idx + 4] != bb[idx : idx + 4]:
                    px = idx // 4
                    x, y = px % w, px // w
                    print(
                        f"  FIRST PIXEL MISMATCH {wl} {sc}x at ({x},{y}): "
                        f"A_bgra={list(ba[idx:idx+4])} B_bgra={list(bb[idx:idx+4])}",
                        file=sys.stderr,
                    )
                    break

    print(f"\nCompared {len(rows_a)} offscreen Metal BGRA images (MTL_DEBUG_LAYER=1): mismatches={mismatches}")
    return 0 if mismatches == 0 else 1


def cmd_diag(args: argparse.Namespace) -> int:
    stage_a = RAVEN_DIR / "stage-a-diag"
    stage_b = RAVEN_DIR / "stage-b-diag"
    stage_tree(stage_a, BASE_SRC)
    stage_tree(stage_b, CAND_SRC)
    verify_stage_sources(stage_a, BASE_SRC, "A-diag-pre")
    verify_stage_sources(stage_b, CAND_SRC, "B-diag-pre")
    instrument_diag_encode(stage_a)
    instrument_diag_encode(stage_b)
    bin_a = build_staged(stage_a, "stage-a-diag")
    bin_b = build_staged(stage_b, "stage-b-diag")

    workloads = [
        "r6_fixture",
        "dense_ascii",
        "dense_ascii_frac_clip",
        "vis_rows_32",
        "vis_rows_32k",
        "large_japanese",
        "styled_ascii",
        "mixed_fallback",
    ]
    if args.workload != "all":
        workloads = [args.workload]
    scales = [1, 2] if args.scale == "all" else [int(args.scale)]

    print(
        f"{'workload':<22} {'sc':>2} {'sprites':>7} {'flushes':>7} {'A_calls':>8} {'B_calls':>8} "
        f"{'A_vbytes':>9} {'B_vbytes':>9} {'A_tex':>5} {'B_tex':>5} {'A_scis':>6} {'B_scis':>6}"
    )
    diag_records: list[dict] = []
    for wl in workloads:
        for sc in scales:
            # 1 cold + 0 warmup + 1 warm = 2 frames; divide totals by 2 for exact per-frame counts.
            pa = run_cmd([str(bin_a), "--mode=time", f"--workload={wl}", f"--scale={sc}", "--warmup=0", "--samples=1"], cwd=stage_a)
            pb = run_cmd([str(bin_b), "--mode=time", f"--workload={wl}", f"--scale={sc}", "--warmup=0", "--samples=1"], cwd=stage_b)
            if pa.returncode != 0 or pb.returncode != 0:
                print(f"ERROR: diag failed on {wl} {sc}x", file=sys.stderr)
                return 1

            def parse_diag(txt: str) -> dict[str, int]:
                for line in txt.splitlines():
                    if line.startswith("DIAG_ATLAS\t"):
                        d: dict[str, int] = {}
                        for kv in line.split("\t")[1:]:
                            k, v = kv.split("=")
                            d[k] = int(v)
                        return d
                raise RuntimeError("Missing DIAG_ATLAS line")

            _, wm_a, _ = parse_time_output(pa.stdout)
            _, wm_b, _ = parse_time_output(pb.stdout)
            da = parse_diag(pa.stdout)
            db = parse_diag(pb.stdout)
            ma = wm_a[(wl, sc)]
            mb = wm_b[(wl, sc)]
            assert ma["sprite_draws"] == mb["sprite_draws"], f"sprite_draws mismatch on {wl} {sc}x"
            assert ma["batch_flushes"] == mb["batch_flushes"], f"batch_flushes mismatch on {wl} {sc}x"
            assert da["vertex_bytes"] == db["vertex_bytes"], f"vertex_bytes mismatch on {wl} {sc}x"
            assert da["tex_binds"] == db["tex_binds"], f"tex_binds mismatch on {wl} {sc}x"
            rec = {
                "workload": wl,
                "scale": sc,
                "sprite_draws": ma["sprite_draws"],
                "batch_flushes": ma["batch_flushes"],
                "a_draw_calls": da["draw_calls"] // 2,
                "b_draw_calls": db["draw_calls"] // 2,
                "a_vertex_bytes": da["vertex_bytes"] // 2,
                "b_vertex_bytes": db["vertex_bytes"] // 2,
                "a_tex_binds": da["tex_binds"] // 2,
                "b_tex_binds": db["tex_binds"] // 2,
                "a_scissor_calls": da["scissor_calls"] // 2,
                "b_scissor_calls": db["scissor_calls"] // 2,
            }
            diag_records.append(rec)
            print(
                f"{wl:<22} {sc:>1}x {rec['sprite_draws']:>7} {rec['batch_flushes']:>7} "
                f"{rec['a_draw_calls']:>8} {rec['b_draw_calls']:>8} "
                f"{rec['a_vertex_bytes']:>9} {rec['b_vertex_bytes']:>9} "
                f"{rec['a_tex_binds']:>5} {rec['b_tex_binds']:>5} "
                f"{rec['a_scissor_calls']:>6} {rec['b_scissor_calls']:>6}"
            )

    (RAVEN_DIR / "diag-calls.json").write_text(json.dumps(diag_records, indent=2), encoding="utf-8")
    return 0


def cmd_ab(args: argparse.Namespace) -> int:
    stage_a = RAVEN_DIR / "stage-a"
    stage_b = RAVEN_DIR / "stage-b"
    bin_a, hashes_a = ensure_staged_bin(stage_a, BASE_SRC, "A", args.reuse)
    bin_b, hashes_b = ensure_staged_bin(stage_b, CAND_SRC, "B", args.reuse)

    raw_dir = RAVEN_DIR / "ab-raw"
    if raw_dir.exists():
        shutil.rmtree(raw_dir)
    raw_dir.mkdir(parents=True, exist_ok=True)

    env = {"MTL_DEBUG_LAYER": "0", "METAL_DEVICE_WRAPPER_TYPE": "0"}
    blocks = args.blocks

    # Per (workload, scale) store per-block summary and pooled raw samples.
    # block_data[variant][key] = list of dicts per block
    block_med: dict[str, dict[tuple[str, int], list[dict[str, float]]]] = {"A": defaultdict(list), "B": defaultdict(list)}
    pooled: dict[str, dict[tuple[str, int], dict[str, list[float]]]] = {
        "A": defaultdict(lambda: defaultdict(list)),
        "B": defaultdict(lambda: defaultdict(list)),
    }
    warm_meta_last: dict[str, dict[tuple[str, int], dict]] = {"A": {}, "B": {}}
    cold_all: dict[str, dict[tuple[str, int], list[dict]]] = {"A": defaultdict(list), "B": defaultdict(list)}

    t_start = time.monotonic()
    for blk in range(blocks):
        order = [("A", stage_a, bin_a), ("B", stage_b, bin_b)] if blk % 2 == 0 else [("B", stage_b, bin_b), ("A", stage_a, bin_a)]
        for var, sroot, sbin in order:
            proc = run_cmd(
                [
                    str(sbin),
                    "--mode=time",
                    f"--workload={args.workload}",
                    f"--scale={args.scale}",
                    f"--warmup={args.warmup}",
                    f"--samples={args.samples}",
                ],
                cwd=sroot,
                env=env,
            )
            if proc.returncode != 0:
                print(f"ERROR: block {blk} variant {var} failed (exit {proc.returncode}):\n{proc.stderr}", file=sys.stderr)
                return 1
            (raw_dir / f"block_{blk:02d}_{var}.tsv").write_text(proc.stdout, encoding="utf-8")
            cold, wmeta, samps = parse_time_output(proc.stdout)
            for key, rows in samps.items():
                prep = [r["prepare_ns"] / 1000.0 for r in rows]
                enc = [r["encode_ns"] / 1000.0 for r in rows]
                frm = [r["frame_ns"] / 1000.0 for r in rows]
                gpu = [r["gpu_ns"] / 1000.0 for r in rows if r["gpu_ns"] >= 0]
                c = cold[key]
                cold_all[var][key].append(c)
                warm_meta_last[var][key] = wmeta[key]
                block_med[var][key].append(
                    {
                        "prepare": statistics.median(prep),
                        "encode": statistics.median(enc),
                        "encode_p95": percentile(enc, 0.95),
                        "frame": statistics.median(frm),
                        "gpu": statistics.median(gpu) if gpu else float("nan"),
                        "cold_frame": c["frame_ns"] / 1000.0,
                        "cold_encode": c["encode_ns"] / 1000.0,
                    }
                )
                pooled[var][key]["prepare"].extend(prep)
                pooled[var][key]["encode"].extend(enc)
                pooled[var][key]["frame"].extend(frm)
                pooled[var][key]["gpu"].extend(gpu)
                pooled[var][key]["cold_frame"].append(c["frame_ns"] / 1000.0)
        print(f"[block {blk+1}/{blocks} done, order={order[0][0]}{order[1][0]}, elapsed={time.monotonic()-t_start:.1f}s]", flush=True)

    # Verify zero warm allocations, zero warm misses/uploads, and identical logical counters.
    for key in sorted(pooled["A"].keys()):
        ma = warm_meta_last["A"][key]
        mb = warm_meta_last["B"][key]
        assert mb["allocs"] == 0, f"Warm B allocated {mb['allocs']} times on {key}"
        assert mb["glyph_misses"] == 0, f"Warm B had {mb['glyph_misses']} misses on {key}"
        assert mb["uploads"] == 0, f"Warm B had {mb['uploads']} uploads on {key}"
        assert ma["sprite_draws"] == mb["sprite_draws"], f"sprite_draws changed on {key}"
        assert ma["batch_flushes"] == mb["batch_flushes"], f"batch_flushes changed on {key}"
        assert ma["atlas_pages"] == mb["atlas_pages"], f"atlas_pages changed on {key}"
        assert ma["atlas_bytes"] == mb["atlas_bytes"], f"atlas_bytes changed on {key}"

    summary_rows: list[dict] = []
    print("\n=== Paired Interleaved A/B Results (12 blocks x 200 warm frames; times in us) ===")
    print(
        f"{'workload':<22} {'sc':>2} {'encA_med':>8} {'encB_med':>8} {'B/A_enc':>8} {'CI95_enc':>17} "
        f"{'p95A':>7} {'p95B':>7} {'prep_B/A':>8} {'frm_B/A':>8} {'gpu_B/A':>8} {'cold_B/A':>8}"
    )

    for key in sorted(pooled["A"].keys()):
        wl, sc = key
        ba = block_med["A"][key]
        bb = block_med["B"][key]
        assert len(ba) == blocks and len(bb) == blocks

        def metric_ci(field: str) -> tuple[float, float, float]:
            rats = [bb[i][field] / ba[i][field] for i in range(blocks) if ba[i][field] > 0 and not math.isnan(ba[i][field]) and not math.isnan(bb[i][field])]
            if not rats:
                return float("nan"), float("nan"), float("nan")
            return bootstrap_ratio_ci(rats, resamples=10000, seed=12345)

        enc_r, enc_lo, enc_hi = metric_ci("encode")
        enc_p95_r, enc_p95_lo, enc_p95_hi = metric_ci("encode_p95")
        prep_r, prep_lo, prep_hi = metric_ci("prepare")
        frm_r, frm_lo, frm_hi = metric_ci("frame")
        gpu_r, gpu_lo, gpu_hi = metric_ci("gpu")
        cold_r, cold_lo, cold_hi = metric_ci("cold_frame")

        encA_med = statistics.median(pooled["A"][key]["encode"])
        encB_med = statistics.median(pooled["B"][key]["encode"])
        encA_p95 = percentile(pooled["A"][key]["encode"], 0.95)
        encB_p95 = percentile(pooled["B"][key]["encode"], 0.95)
        prepA_med = statistics.median(pooled["A"][key]["prepare"])
        prepB_med = statistics.median(pooled["B"][key]["prepare"])
        frmA_med = statistics.median(pooled["A"][key]["frame"])
        frmB_med = statistics.median(pooled["B"][key]["frame"])
        gpuA_med = statistics.median(pooled["A"][key]["gpu"]) if pooled["A"][key]["gpu"] else float("nan")
        gpuB_med = statistics.median(pooled["B"][key]["gpu"]) if pooled["B"][key]["gpu"] else float("nan")
        coldA_med = statistics.median(pooled["A"][key]["cold_frame"])
        coldB_med = statistics.median(pooled["B"][key]["cold_frame"])

        print(
            f"{wl:<22} {sc:>1}x {encA_med:>8.2f} {encB_med:>8.2f} {enc_r:>8.4f} [{enc_lo:.4f}, {enc_hi:.4f}] "
            f"{encA_p95:>7.2f} {encB_p95:>7.2f} {prep_r:>8.4f} {frm_r:>8.4f} {gpu_r:>8.4f} {cold_r:>8.4f}"
        )

        summary_rows.append(
            {
                "workload": wl,
                "scale": sc,
                "blocks": blocks,
                "samples_per_block": args.samples,
                "encode_A_med_us": encA_med,
                "encode_B_med_us": encB_med,
                "encode_A_p95_us": encA_p95,
                "encode_B_p95_us": encB_p95,
                "encode_ratio_med": enc_r,
                "encode_ratio_ci95": [enc_lo, enc_hi],
                "encode_p95_ratio_med": enc_p95_r,
                "encode_p95_ratio_ci95": [enc_p95_lo, enc_p95_hi],
                "prepare_A_med_us": prepA_med,
                "prepare_B_med_us": prepB_med,
                "prepare_ratio_med": prep_r,
                "prepare_ratio_ci95": [prep_lo, prep_hi],
                "frame_A_med_us": frmA_med,
                "frame_B_med_us": frmB_med,
                "frame_ratio_med": frm_r,
                "frame_ratio_ci95": [frm_lo, frm_hi],
                "gpu_A_med_us": gpuA_med,
                "gpu_B_med_us": gpuB_med,
                "gpu_ratio_med": gpu_r,
                "gpu_ratio_ci95": [gpu_lo, gpu_hi],
                "cold_frame_A_med_us": coldA_med,
                "cold_frame_B_med_us": coldB_med,
                "cold_frame_ratio_med": cold_r,
                "cold_frame_ratio_ci95": [cold_lo, cold_hi],
                "warm_meta_A": warm_meta_last["A"][key],
                "warm_meta_B": warm_meta_last["B"][key],
                "block_ratios_encode": [bb[i]["encode"] / ba[i]["encode"] for i in range(blocks)],
            }
        )

    out_json = {
        "hashes_a": hashes_a,
        "hashes_b": hashes_b,
        "diff_files": sorted([k for k in set(hashes_a) | set(hashes_b) if hashes_a.get(k) != hashes_b.get(k)]),
        "blocks": blocks,
        "warmup": args.warmup,
        "samples": args.samples,
        "results": summary_rows,
    }
    (RAVEN_DIR / "ab-summary.json").write_text(json.dumps(out_json, indent=2), encoding="utf-8")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Matched rich_paint benchmark & verification runner")
    sub = parser.add_subparsers(dest="cmd", required=True)

    for name in ("baseline", "ab", "pixels", "diag"):
        p = sub.add_parser(name)
        p.add_argument("--workload", default="all")
        p.add_argument("--scale", default="all")
        if name in ("ab", "pixels"):
            p.add_argument("--reuse", action="store_true", help="Reuse existing staged binaries after verifying exact source hashes")
        if name in ("baseline", "ab"):
            p.add_argument("--warmup", type=int, default=30)
            p.add_argument("--samples", type=int, default=200)
        if name == "ab":
            p.add_argument("--blocks", type=int, default=12)

    args = parser.parse_args()
    if args.cmd == "baseline":
        return cmd_baseline(args)
    if args.cmd == "pixels":
        return cmd_pixels(args)
    if args.cmd == "diag":
        return cmd_diag(args)
    if args.cmd == "ab":
        return cmd_ab(args)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
