"""Check that a standalone task's Lean proof or Quint model is covered by the formal suite."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[1]


def proved(path, *, report=None):
    source = (ROOT / path).resolve()
    if not source.is_relative_to(ROOT) or not source.is_file():
        raise ValueError(f"missing formal proof: {path}")
    relative = source.relative_to(ROOT)
    config = json.loads((ROOT / "raven.json").read_text())
    if any(relative.is_relative_to(skip) for skip in config.get("skip", [])):
        raise ValueError(f"proof is skipped in raven.json: {path}")
    if not re.search(r"(?m)^\s*(?:private\s+)?theorem\s+", source.read_text()):
        raise ValueError(f"file contains no theorem: {path}")
    tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
    if "verify:formal" not in tasks.get("test", {}).get("depends", []):
        raise ValueError("test must depend on verify:formal")
    notice = f"{relative}: proved by verify:formal; alone: bin/raven lean prove {relative}"
    if report is None:
        print(notice, flush=True)
    else:
        report(notice)


TABLE = "scripts/formal_parts.json"
# Match Raven's model discovery defaults.
MODEL_BASELINE = {"samples": 1000, "traces": 100, "steps": 60, "seed": 12345,
                  "init": "init", "step": "step", "invariant": "safe"}


def requirements():
    return json.loads((ROOT / TABLE).read_text())


def configs(path):
    found = json.loads((ROOT / "raven.json").read_text()).get("models", {}).get(path, {})
    return [{**MODEL_BASELINE, **item} for item in (found if isinstance(found, list) else [found])]


def covers(config, need):
    """At least as many samples, steps and traces, with the same seed and invariant."""
    need = {**MODEL_BASELINE, "samples": 0, "traces": 0, "steps": 0, **need}
    return (all(config[name] == need[name] for name in ("seed", "invariant", "init", "step"))
            and all(config[name] >= need[name] for name in ("samples", "traces", "steps")))


def modelled(path, *, report=None):
    """Refuse to leave a model to verify:formal unless raven.json gives it what the task needs."""
    source = (ROOT / path).resolve()
    if not source.is_relative_to(ROOT) or not source.is_file():
        raise ValueError(f"missing model: {path}")
    path = source.relative_to(ROOT).as_posix()
    row = requirements().get(path)
    if row is None:
        raise ValueError(f"{TABLE} has no row for {path}")
    skip = json.loads((ROOT / "raven.json").read_text()).get("skip", {})
    for part in filter(None, (path, row.get("replay"), row.get("codegen"))):
        if any(Path(part).is_relative_to(name) for name in skip):
            raise ValueError(f"skipped in raven.json: {part}")
    have = configs(path)
    if not have:
        raise ValueError(f"raven.json configures no runs for {path}")
    for need in row.get("simulate", []):
        if not any(covers(config, need) for config in have):
            raise ValueError(f"raven.json is weaker than {need} for {path}")
    # Raven replays the traces of the first configuration only.
    if row.get("replay") and not covers(have[0], row.get("replayed", {})):
        raise ValueError(f"the replayed configuration is weaker than {row.get('replayed', {})} for {path}")
    declared = set(re.findall(r"(?m)^\s*run\s+(\w+)", source.read_text()))
    chosen = have[:1] if row.get("replay") else have
    ran = {name for name in declared if any(re.search(c.get("runs", ""), name) for c in chosen)}
    missing = set(row.get("runs", [])) - ran
    if missing or len(ran) < row.get("min_runs", 0):
        raise ValueError(f"{path}: {len(ran)} runs, missing {sorted(missing)}")
    tested = {name for name in declared if any(re.search(c.get("runs", ""), name) for c in have)}
    if set(row.get("tested", [])) - tested:
        raise ValueError(f"{path}: not tested: {sorted(set(row['tested']) - tested)}")
    if "verify:formal" not in tomllib.loads((ROOT / "mise.toml").read_text())["tasks"].get("test", {}).get("depends", []):
        raise ValueError("test must depend on verify:formal")
    notice = f"{path}: checked by verify:formal; alone: bin/raven verify {Path(path).parent}"
    if report is None:
        print(notice, flush=True)
    else:
        report(notice)


def planned(listing):
    """Compare every row with the parts Raven really runs."""
    models, replays, codegen = {}, set(), set()
    for line in listing.splitlines():
        if found := re.match(r"model\s+(\S+\.qnt) \(simulate (\d+)x(\d+)", line):
            models.setdefault(found[1], []).append((int(found[2]), int(found[3])))
        elif found := re.match(r"replay\s+(\S+) \((\S+\.qnt)\)", line):
            replays.add((found[2], found[1]))
        elif found := re.match(r"codegen\s+(\S+) \((\S+\.qnt)\)", line):
            codegen.add((found[2], found[1]))
    wrong = []
    for path, row in requirements().items():
        expected = [(c["samples"], c["steps"]) for c in configs(path)]
        if sorted(models.get(path, [])) != sorted(expected):
            wrong.append(f"{path}: Raven plans {models.get(path)}, raven.json says {expected}")
        if row.get("replay") and (path, row["replay"]) not in replays:
            wrong.append(f"{path}: Raven does not replay it through {row['replay']}")
        if row.get("codegen") and (path, row["codegen"]) not in codegen:
            wrong.append(f"{path}: Raven does not check {row['codegen']}")
    return wrong


if __name__ == "__main__":
    if sys.argv[1] == "--plan":
        for name in requirements():
            modelled(name, report=lambda text: None)
        done = subprocess.run([ROOT / "bin/raven", "verify", "--list"], cwd=ROOT, stdout=subprocess.PIPE, text=True, timeout=1800)
        problems = planned(done.stdout) + ([f"raven verify --list: status {done.returncode}"] if done.returncode else [])
        if problems:
            sys.exit("\n".join(problems))
        print(f"{len(requirements())} models left to verify:formal are in Raven's plan")
    elif sys.argv[1].endswith(".qnt"):
        modelled(sys.argv[1])
    else:
        proved(sys.argv[1])
