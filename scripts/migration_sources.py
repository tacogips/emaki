"""Index historical evidence. Path hints never establish acceptance."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PINS = {
    "emaki": "6937479572a8e8fa83aecd514469fa73a44d409d",
    "bukko": "de61b845157554df4256c8b072f969d11df87072",
    "soko": "b3bc31fd55b53e565643ecd6ca0ede35b87aed96",
    "music-things": "e46eda87eac5fb8e0f9c5ac473569a68103bdc90",
}
ROUTES = {
    "emaki": {
        "editor": "vim|syntax|highlight|editor|input|decor|diff|language|keymap|ime|tauri|wails-p",
        "terminal": "terminal|/term/",
        "content": "rich|stream|compos|media|video|document|chat|markup|plugin|heightmap",
        "pages": "pdf|hayro|page|strip|carousel|catalog|reader",
        "drawing": "diagram|board|space|mind-map|chart|bento|canvas|lasso|shape|draw|camera",
        "host": "gpui-port|window|render|protocol|layout|paint|platform",
    },
    "bukko": {
        "library": "storage|managed|mlst|store|turso|config|import|workspace|soko|search|index",
        "reading": "reader|ingest|format|epub|markdown|pdf|capture|highligh|thumb|djot|/mf-|annotation",
        "knowledge": "kaiba|/kg-|knowledge|fusion|graph|tag|hub|connect|related|/thv-",
        "assistant": "ocr|chat|agent|/ai[/.\\-]|provenance|assistant|-ai\\.",
        "workspace": "popup|chrome|ui-|pane|canvas|overlay|nav|vim|settings|popover|/(mo|ux|mdp|ucp|crb|cmp|clh)-",
        "performance": "perf|pve-|pux-|idle|evict|cache|bench",
    },
    "soko": {
        "client": "client|s3|sigv4|tls|phase1-e2e",
        "filesystem": "storage|server|adapters|filesystem",
        "extras": "graphql|auth|console|gui|packed|tail-cache|derivative|sendfile|phase[23]",
    },
    "music-things": {
        "realtime": "scheduler|/rt/|transport|midi|spsc",
        "instruments": "soundfont|synth|pitch|/music-things-(fx|dsp)|behringer",
        "effects": "airwindows|aw-b1|behringer",
    },
}


# Cross-cutting concerns can be absent from the path and the checklist.
# Keep exact line references, including occurrences outside named sections.
GATES = {
    "recovery": r"crash|restart|recover|rollback|partial failure|atomic (?:write|replace)|再起動|復旧",
    "ordering": r"stale|duplicate|idempoten|out.of.order|late (?:result|event)|lease expir|重複",
    "lifetime": r"cancel|dispose|shutdown|use.after.free|in.flight|lifetime|drain|キャンセル",
    "authority": r"permission|authori[sz]|credential|redact|sandbox|denied|権限|認可",
    "interaction": r"focus|marked text|composition|\bime\b|pointer|clipboard|hit.test|フォーカス",
    "resources": r"backpressure|budget|evict|bounded|p9[59]|latency|allocat|メモリ",
    "fidelity": r"golden|fixture|tolerance|round.trip|pixel.diff|byte.exact|誤差",
    "scope": r"non.goals?|out.of.scope|defer(?:red)?\b|postpone|pending decision|unresolved|対象外|保留",
}
PATTERNS = {k: re.compile(v) for k, v in GATES.items()}


def ranges(numbers):
    result = []
    for n in numbers:
        if result and result[-1][1] + 1 == n:
            result[-1][1] = n
        else:
            result.append([n, n])
    return ",".join(str(a) if a == b else f"{a}-{b}" for a, b in result) or "-"


def gate_row(name, path, data):
    if Path(path).suffix.lower() in {".png", ".mp4"}:
        return "\t".join([name, path, "visual", *(["-"] * len(GATES))])
    lines = data.decode().lower().splitlines()
    refs = [ranges(i for i, line in enumerate(lines, 1) if pat.search(line))
            for pat in PATTERNS.values()]
    return "\t".join([name, path, str(len(lines)), *refs])


def analyze(path, data):
    if path.endswith(".json") and not path.endswith("dispatch.json"):
        json.loads(data)
    boxes, pending, checks = [], [], []
    for n, line in enumerate(data.decode().splitlines(), 1):
        box = re.match(r"\s*(?:[-*+]|\d+[.)])\s+\[([ xX])\]", line)
        if box:
            boxes.append(n)
            if box[1] == " ":
                pending.append(n)
        if re.search(r"^#+ .*(accept|criteri|test|verif|gate|evidence|regress|invariant|non.goal|defer|risk|検証|受入)", line, re.I):
            checks.append(n)
    return [",".join(map(str, seq)) or "-" for seq in (boxes, pending, checks)]


def dispatch_edges(name, manifests, paths):
    for path, manifest in manifests:
        plans = manifest["plans"]
        local = {p["planId"] for p in plans}
        if len(local) != len(plans):
            raise ValueError(path)
        for p in plans:
            old = p["planPath"]
            candidates = [old, old.replace("/active/", "/completed/")]
            actual = next((x for x in candidates if x in paths), "unresolved")
            deps = p["dependsOn"]
            external = [d for d in deps if d not in local]
            writes = [s.rstrip("/") for s in p.get("writePaths", [])
                      if not s.startswith(("impl-plans/", "design-docs/"))]
            hits = sum(any(s == f or f.startswith(s + "/") for s in writes) for f in paths)
            yield "\t".join([name, path, p["planId"], actual, ",".join(deps) or "-",
                             ",".join(external) or "-", str(hits)])


def read_blobs(git, objects):
    # One Git process per tree. Preserve embedded newlines and empty blobs.
    if any("\n" in obj for obj in objects):
        raise ValueError("unexpected newline in object name")
    payload = ("\n".join(objects) + "\n").encode()
    raw = subprocess.check_output(git + ["cat-file", "--batch"], input=payload)
    offset = 0
    for obj in objects:
        end = raw.index(b"\n", offset)
        fields = raw[offset:end].split()
        if len(fields) != 3 or fields[1] != b"blob":
            raise ValueError(obj)
        offset = end + 1
        end = offset + int(fields[2])
        if raw[end:end+1] != b"\n":
            raise ValueError(obj)
        yield raw[offset:end]
        offset = end + 1
    if offset != len(raw):
        raise ValueError("unexpected Git output")


def inventory(name, repo, edges, gates):
    git = ["git", "-C", str(repo)]
    counts = Counter()
    paths, manifests = set(), []
    yield "path\tobject\tkind\treview_routes\tchecklist_lines\tunchecked_lines\treview_headings"
    records = subprocess.check_output(git + ["ls-tree", "-rz", PINS[name]]).split(b"\0")
    docs = [r.split(b"\t", 1)[0].split()[2].decode() for r in records
            if r and r.split(b"\t", 1)[1].startswith((b"design-docs/", b"impl-plans/"))]
    blobs = dict(zip(docs, list(read_blobs(git, docs))))
    for record in records:
        if not record:
            continue
        meta, path = record.decode().split("\t", 1)
        _, kind, oid = meta.split()
        if any(c in path for c in "\n\t\r"):
            raise ValueError(path)
        category = path.split("/", 1)[0]
        fields = ["-"] * 3
        if category in ("design-docs", "impl-plans"):
            data = blobs[oid]
            fields = analyze(path, data)
            gates.append(gate_row(name, path, data))
            if path.endswith("dispatch.json"):
                manifests.append((path, json.loads(data)))
        else:
            category = Path(path).suffix[1:] or kind
        paths.add(path)
        counts[category] += 1
        routes = [k for k, pat in ROUTES[name].items() if re.search(pat, path, re.I)]
        yield "\t".join([path, oid, category, ",".join(routes or ["integration"]), *fields])
    edges.extend(dispatch_edges(name, manifests, paths))
    print(name, sum(counts.values()), "files", counts["design-docs"], "design",
          counts["impl-plans"], "plans", counts["rs"], "Rust")


def check_companions(root, gates):
    noko = "9b49a2e97e20a82a29d35dd043e07e15b766bca5"
    gauge = "3bb4ba5a25e06275aa6f4eeb1e774e663da7a951"
    for name, pin, owner, revision, table in [
        ("noko", "a5e62e1aa6e2420f1a24de437dcba95ebf516340", "noko", noko, "references"),
        ("riela", "627cecc50f3877a9713f8f1dfd81c9e1d657236b", "noko", noko, "riela"),
        ("ai-usage-gauge", "f30689398f1c79a65fde283a91ebb981c1e15643", "ai-usage-gauge", gauge, "sources"),
    ]:
        files = subprocess.check_output(["git", "-C", str(root / name), "ls-tree", "-rz",
                                         "--name-only", pin, "design-docs", "impl-plans"])
        expected = {p for p in files.decode().split("\0") if p and not p.endswith("/.gitkeep")}
        paths = sorted(expected)
        objects = [f"{pin}:{path}" for path in paths]
        for path, data in zip(paths, list(read_blobs(["git", "-C", str(root / name)], objects))):
            gates.append(gate_row(name, path, data))
        index = subprocess.check_output(["git", "-C", str(root / owner), "show",
                                         f"{revision}:docs/migration/{table}.tsv"])
        missing = expected - {s.split("\t", 1)[0] for s in index.decode().splitlines()[1:]}
        if missing:
            raise SystemExit(f"{name} missing references {sorted(missing)}")
        print(name, len(expected), "design and plan files indexed by", owner)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--siblings", type=Path, default=ROOT.parent)
    args = parser.parse_args()
    gates = ["\t".join(["project", "path", "lines", *GATES])]
    check_companions(args.siblings, gates)
    edges = ["project\tmanifest\tplan\tresolved_path\tdepends_on\toutside_manifest\tmatching_write_files"]
    tables = {}
    for name in PINS:
        repo = ROOT if name == "emaki" else args.siblings / name
        tables[name] = list(inventory(name, repo, edges, gates))
    tables["dispatch"] = edges
    tables["gates"] = gates
    for name, rows in tables.items():
        target = ROOT / "docs/migration" / (name + ".tsv")
        data = ("\n".join(rows) + "\n").encode()
        if args.check:
            if target.read_bytes() != data:
                raise SystemExit(f"stale inventory {target}")
        else:
            target.write_bytes(data)


if __name__ == "__main__":
    main()
