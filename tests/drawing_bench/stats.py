"""Summarize three complete alternating Metal runs, keeping pan cycles together."""
import csv
import math
from collections import defaultdict
from random import Random
from statistics import median
import sys

SCENES = ("visible-control", "visible-rects", "dense-misses", "dense-fills-only",
          "dense-labels-only", "scroll", "ready-reencode-dense", "ready-reencode-visible")


def read_run(path):
    rows = defaultdict(list)
    with open(path, newline="") as f:
        for r in csv.DictReader(f):
            rows[int(r["scale"]), r["case"]].append(r)
    if set(rows) != {(scale, scene) for scale in (1, 2) for scene in SCENES}:
        raise ValueError(f"Incomplete scene matrix in {path}")
    for (_, scene), group in rows.items():
        cycles, positions = (10, 32) if scene == "scroll" else (30, 1)
        if len(group) != cycles * positions:
            raise ValueError(f"Unexpected pair count for {scene}")
        for index, r in enumerate(group):
            if (int(r["cycle"]), int(r["pos"])) != divmod(index, positions):
                raise ValueError(f"Unpaired sample for {scene}")
            if r["order"] not in ("AB","BA") or (index and group[index-1]["order"] == r["order"]):
                raise ValueError(f"Unbalanced order for {scene}")
    return rows


def sample(row, side, metric):
    fields = ("prep", "enc") if metric == "cpu" else (metric,)
    ms = sum(float(row[f"{side}_{field}_ms"]) for field in fields)
    if not math.isfinite(ms) or ms <= 0:
        raise ValueError(f"Invalid timing in {row}")
    return ms


def summarize(paths):
    if len(paths) != 3:
        raise ValueError("Supply three CSV files")
    runs = [read_run(path) for path in paths]
    rng = Random(79)
    print("scale scene metric base_ms candidate_ms base_p95 candidate_p95 paired_pct ci_low ci_high per_run_pct")
    for key in sorted(runs[0]):
        if len({run[key][0]["order"] for run in runs}) != 2:
            raise ValueError(f"Identical starting orders for {key}")
        for metric in ("cpu", "enc", "gpu"):
            clusters = defaultdict(list)
            per_run, base, cand = [], [], []
            for index, run in enumerate(runs):
                changes = []
                for row in run[key]:
                    b, c = (sample(row, side, metric) for side in ("base", "cand"))
                    base.append(b)
                    cand.append(c)
                    changes.append(c-b)
                    clusters[index, row["cycle"]].append(changes[-1])
                per_run.append(100 * median(changes) / median(base[-len(changes):]))
            groups = list(clusters.values())
            # Report the median paired difference as a percentage of the
            # observed baseline median. Keep this denominator fixed in the CI.
            factor = 100 / median(base)
            paired = factor * median(v for group in groups for v in group)
            draws = sorted(factor * median(v for group in rng.choices(groups, k=len(groups))
                                  for v in group) for _ in range(2000))
            rank = math.ceil(0.95 * len(base)) - 1
            print(*key, metric, *(f"{x:.4f}" for x in
                  (median(base), median(cand), sorted(base)[rank], sorted(cand)[rank])),
                  *(f"{x:+.2f}" for x in (paired, draws[49], draws[1949], *per_run)))


if __name__ == "__main__":
    summarize(sys.argv[1:])
