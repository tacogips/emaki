"""Comparator for the Djot differential. See odin/markup/djot-differential.md."""

import copy
import hashlib
import json
from pathlib import Path

import cases as manifest

HERE = Path(__file__).resolve().parent
SOURCE = HERE / "reference/src/djot.rs"
REFERENCE = HERE / "reference.txt"
PINS = HERE / "pins.json"
CRATE_SHA256 = "206bf4773a58f2a051a24fb77cb6c5eeaa84403c0dc5d072ec460ed1648db594"


class Failure(Exception):
    pass


def digest(data):
    return hashlib.sha256(data).hexdigest()


def case_lines():
    return "".join(f"case {c['id']} {c['mode']} {c['source'].encode().hex() or '-'}\n" for c in manifest.CASES)


def validate_manifest():
    cases = manifest.CASES
    ids = [c["id"] for c in cases]
    if len(ids) != len(set(ids)):
        raise Failure("duplicate case ID")
    strict = [c for c in cases if c["class"] == "strict"]
    for family in manifest.FAMILIES:
        if not any(c["family"] == family for c in strict):
            raise Failure(f"family {family} has no strict case")
    controls = {c["control"] for c in strict}
    for ident in manifest.DIVERGENCES:
        declared = [c for c in cases if c["class"] == ident]
        if not declared or ident not in controls:
            raise Failure(f"{ident} needs a divergence case and a strict control")
        for case in declared:
            if not difference(case["rust"], case["odin"]):
                raise Failure(f"{case['id']}: the declared difference is empty")
    unknown = {c["class"] for c in cases} - {"strict", *manifest.DIVERGENCES}
    if unknown:
        raise Failure(f"unknown classes {sorted(unknown)}")


def parse_records(text):
    records, current = {}, None
    for number, line in enumerate(text.splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        name, _, value = line.partition(" ")
        if name == "case":
            if current is not None or value in records:
                raise Failure(f"line {number}: duplicate or unterminated case {value}")
            current, fields = value, {}
        elif current is None:
            raise Failure(f"line {number}: field outside a case")
        elif name == "end":
            records[current], current = fields, None
        elif name in fields:
            raise Failure(f"line {number}: duplicate field {current} {name}")
        else:
            fields[name] = value
    if current is not None:
        raise Failure(f"unterminated case {current}")
    return records


def difference(left, right):
    """(path, left value, right value) for every path that differs, in path order."""
    return [(path, left.get(path, "absent"), right.get(path, "absent"))
            for path in sorted(left.keys() | right.keys()) if left.get(path) != right.get(path)]


def check_inventory(records, what):
    want = [c["id"] for c in manifest.CASES]
    if list(records) != want:
        missing = sorted(set(want) - set(records))
        extra = sorted(set(records) - set(want))
        raise Failure(f"{what}: case inventory differs, missing {missing}, extra {extra}")
    for case in manifest.CASES:
        encoded = case["source"].encode().hex() or "-"
        if records[case["id"]].get("source") != encoded:
            raise Failure(f"{what}: {case['id']} field source differs from the manifest")


def fields_of(record):
    return {k: v for k, v in record.items() if k != "source"}


def check_contracts(odin, cases=None):
    """Odin against the hand written contract records. Needs no Rust observation."""
    problems = []
    for case in cases or manifest.CASES:
        if case["class"] == "strict":
            continue
        for path, want, got in difference(case["odin"], fields_of(odin[case["id"]])):
            problems.append(f"{case['id']} {path}: contract {want} actual {got}")
    return problems


def compare(reference, odin, cases=None):
    cases = cases or manifest.CASES
    problems = check_contracts(odin, cases)
    for case in cases:
        name = case["id"]
        rust = fields_of(reference[name])
        if case["class"] == "strict":
            for path, want, got in difference(rust, fields_of(odin[name])):
                problems.append(f"{name} {path}: rust {want} odin {got}")
            continue
        declared = difference(case["rust"], case["odin"])
        observed = difference(rust, case["odin"])
        for path, want, got in sorted(set(declared) - set(observed)):
            problems.append(f"{name} {path}: declared rust {want} odin {got} was not observed")
        for path, want, got in sorted(set(observed) - set(declared)):
            problems.append(f"{name} {path}: undeclared rust {want} odin {got}")
    return problems


def load_reference(data=None, pins=None):
    if data is None:
        if not REFERENCE.is_file() or not PINS.is_file():
            raise Failure(
                "the frozen Rust observations have not been generated and reviewed (tests/markup_djot/reference.txt "
                "and pins.json). No differential parity has been checked. Run "
                "`python3 -B tests/markup_djot/regen.py`, review its candidate and commit both files")
        data, pins = REFERENCE.read_bytes(), json.loads(PINS.read_text())
        if digest(SOURCE.read_bytes()) != pins["djot.rs"]:
            raise Failure("pinned djot.rs digest differs")
    if pins["jotdown"] != CRATE_SHA256:
        raise Failure("jotdown pin differs")
    if digest(data) != pins["reference.txt"]:
        raise Failure("frozen reference digest differs")
    records = parse_records(data.decode())
    check_inventory(records, "reference")
    return records, data, pins


def expect(problems, case_id, path, what):
    if not any(p.startswith(f"{case_id} {path}:") for p in problems):
        raise Failure(f"control {what} did not fail at {case_id} {path}: {problems}")


def controls(reference, data, pins, odin):
    """Tampers isolated copies. Call only after the baseline comparison passed."""
    count = 0
    for family in manifest.FAMILIES:
        name = next(c["id"] for c in manifest.CASES if c["family"] == family and c["class"] == "strict")
        bad = copy.deepcopy(odin)
        bad[name]["blocks"] += "0"
        expect(compare(reference, bad), name, "blocks", f"{family} value")
        keys = list(odin)
        dropped = {k: odin[k] for k in keys if k != name}
        doubled = data.decode() + f"case {name}\nend\n"
        for what, action in (("dropped", lambda: check_inventory(dropped, "control")),
                             ("duplicated", lambda: parse_records(doubled))):
            try:
                action()
            except Failure as error:
                if name not in str(error):
                    raise Failure(f"control {family} {what} did not name {name}: {error}")
            else:
                raise Failure(f"control {family} {what} passed")
        count += 3
    for case in manifest.CASES:
        if case["class"] == "strict":
            continue
        name = case["id"]
        path, rust_value, _ = difference(case["rust"], case["odin"])[0]
        # Rust tamper: digest first, then the declared difference with a recomputed digest.
        bad = copy.deepcopy(reference)
        bad[name][path] = rust_value + "0"
        text = "".join(f"case {k}\n" + "".join(f"{p} {v}\n" for p, v in r.items()) + "end\n" for k, r in bad.items())
        try:
            load_reference(text.encode(), pins)
        except Failure as error:
            if "digest" not in str(error):
                raise
        else:
            raise Failure(f"control {name} rust tamper passed the digest check")
        reread = load_reference(text.encode(), {**pins, "reference.txt": digest(text.encode())})[0]
        expect(compare(reread, odin), name, path, "rust")
        for side in ("odin", "rust"):
            tampered = copy.deepcopy(manifest.CASES)
            target = next(c for c in tampered if c["id"] == name)
            target[side][path] = target[side].get(path, "") + "0"
            expect(compare(reference, odin, tampered), name, path, "contract" if side == "odin" else "declaration")
        bad = copy.deepcopy(odin)
        bad[name][path] = bad[name].get(path, "") + "0"
        expect(compare(reference, bad), name, path, "actual")
        count += 4
    return count


def counts():
    strict = sum(c["class"] == "strict" for c in manifest.CASES)
    return strict, len(manifest.CASES) - strict
