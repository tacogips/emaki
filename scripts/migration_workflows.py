"""Snapshot consumer pins, library contracts and Riela routing from committed trees."""
import argparse
import json
import subprocess
from pathlib import Path

from migration_sources import ROOT, read_blobs

PINS = {
    "emaki": "946d9275dc898f0a654c7bdd2cb9ae75d118e5a5",
    "bukko": "6e523a6879c4c496fba9d15784de4289333830bd",
    "noko": "dcba9e92b388ffcacbd424f3f0ce660bb32192b4",
    "music-things": "7f2db47e592c5be3ed6c255df27098a65ca5615f",
    "ai-usage-gauge": "73786eabf7507b58ef75bff4f7f00e7749b55797",
    "soko": "6d8597284176b4c664f716b97617a6131fc1bbff",
    "gekko": "2bff5b7417805a32e6468aef122d9e79beb8c1dd",
    "hako": "a673afc5316fa076fdb0840bbb46bcb5e596d20c",
    "miko": "1b03aa626dd9d3158758f82a9a3f8d5094f17a8d",
    "odin-graphql": "89aa2f409c0e746b14848046db2ab73f81666494",
    "odin-http-client": "463d334123a35e95257c5643333d5cc285baddbb",
    "riela": "627cecc50f3877a9713f8f1dfd81c9e1d657236b",
}


def routes(path, files):
    flow = json.loads(files[path])
    base = path.rsplit("/", 1)[0]
    nodes = {}
    for ref in flow.get("nodes", []):
        node = ref
        if ref.get("nodeFile"):
            node = json.loads(files[base + "/" + ref["nodeFile"]])
        nodes[ref["id"]] = node.get("model") or node.get("nodeType") or node.get("addon", {}).get("name") or "unspecified"
    edges = []
    for step in flow.get("steps", []):
        targets = [t.get("toStepId", "?") for t in step.get("transitions", [])]
        edges.append(step["id"] + ">" + (",".join(targets) or "-"))
    return [base, " ".join(k + "=" + v for k, v in nodes.items()),
            " ".join(edges), " ".join(flow.get("description", "").split())]


def snapshot(siblings):
    tables = {
        "routes": [["repo", "workflow", "nodes", "transitions", "description"]],
        "consumers": [["repo", "revision", "dependency", "gitlink"]],
        "contracts": [["repo", "folder", "documents", "design_headings"]],
    }
    for name, pin in PINS.items():
        git = ["git", "-C", str(ROOT if name == "emaki" else siblings / name)]
        listing = subprocess.check_output(git + ["ls-tree", "-rz", pin]).decode()
        paths = []
        for entry in listing.split("\0"):
            if not entry:
                continue
            meta, path = entry.split("\t", 1)
            mode, kind, sha = meta.split()
            if kind == "commit":
                tables["consumers"].append([name, pin, path, sha])
            elif ((path.startswith(".riela/workflows/") or name == "riela" and path.startswith("examples/")) and path.endswith(".json")
                  or not path.startswith(".") and path.endswith(".md")):
                paths.append(path)
        blobs = read_blobs(git, [pin + ":" + p for p in paths])
        files = dict(zip(paths, blobs))
        for path in paths:
            if path.endswith("/workflow.json"):
                tables["routes"].append([name, *routes(path, files)])
            if path.endswith("/design.md") and not path.startswith("."):
                base = path.rsplit("/", 1)[0]
                docs = [d for d in ("design", "design-review", "implementation", "tests", "review")
                        if base + "/" + d + ".md" in files]
                headings = [" ".join(line.strip("# ").split())
                            for line in files[path].decode().splitlines() if line.startswith(("# ", "## "))]
                tables["contracts"].append([name, base, " ".join(docs), " | ".join(headings)])
    return tables


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--siblings", type=Path, default=ROOT.parent)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    for key, rows in snapshot(args.siblings).items():
        target = ROOT / "docs/migration" / (key + ".tsv")
        data = "".join("\t".join(row) + "\n" for row in rows)
        print(key, len(rows) - 1)
        if args.check:
            if target.read_text() != data:
                raise SystemExit("stale " + str(target))
        else:
            target.write_text(data)
