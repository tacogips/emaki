"""Isolated negative controls for cache protection and partial GPU encoding."""
import re
from pathlib import Path

import pixel_controls as mirror

READER = Path("odin/pdf_reader")
PEER = "test_unpainted_peer_window_protects_resident"


def peer_errors(phase):
    return (f"unpainted resident protected, during={phase}",
            "pc.inspect(core, p).lookup to be Ready, got Missing",
            "pc.inspect(core, p).generation to be 2, got 0",
            "pc.inspect(core, c).lookup to be Deferred, got Ready")


EDITS = {
    "generation": (
        "test_catalog_generation_replacement", READER / "frame.odin",
        "obs.lookup == .Ready && obs.generation == pc.image_generation(rec.lease)",
        "obs.lookup == .Ready",
        ("old ticket must not mark replacement",)),
    "prefetch": (
        "test_incoming_prefetch_survives_catalog_then_yields_to_visible_page",
        READER / "reader.odin",
        "registry_protect_incoming(r.registry, keys)",
        "registry_protect_incoming(r.registry, nil)",
        ("prefetch protection must precede visible dispatch",)),
    "incoming": (
        PEER, mirror.VIEW,
        "registry_protect_incoming(v.registry, v.staged[:])",
        "registry_protect_incoming(v.registry, nil)",
        peer_errors(1) + peer_errors(2)),
    "retained": (
        PEER, READER / "registry.odin",
        "for key in sub.mailbox.protected_keys {",
        "for key in sub.mailbox.protected_keys[:0] {",
        peer_errors(0)),
    "partial": (
        "test_catalog_gpu_failure_recovery", READER / "frame.odin",
        "return .Injected, i > 0", "return .Injected, false",
        ("partial span must require command discard",)),
}


def origin(name):
    if name in ("test_catalog_generation_replacement", "test_catalog_gpu_failure_recovery"):
        return "run_gpu_recovery"
    return name


def check_result(text, name, diagnostics):
    errors = [line for line in text.splitlines() if line.startswith("[ERROR]")]
    if ("Memory tracking is enabled" not in text or
            not re.search(r"^Finished 1 test in .* The test failed\.$", text, re.M) or
            " - catalog_view." + name not in text or
            len(errors) != len(diagnostics) or
            any(f":{origin(name)}()]" not in line or msg not in line
                for line, msg in zip(errors, diagnostics))):
        raise ValueError(f"unexpected failure for {name}: {errors}")
    return errors


def exercise(g, root):
    _, compiler, _ = g.run("lifecycle-compiler", ["odin", "root"])
    compiler = Path(compiler.strip()).resolve(strict=True)
    staged = g.evidence / "lifecycle-control"
    staged.mkdir()
    original = mirror.sources(root)
    for rel, data in original.items():
        path = staged / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        path.chmod(0o444)

    def run(label, name, rel, expected, diagnostics=(), cwd=staged):
        report = g.evidence / (label + "-sources.json")
        _, out, err = g.run("lifecycle-" + label, [
            "odin", "test", "odin/catalog_view", "-vet", "-debug", "-o:none",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_NAMES=catalog_view." + name,
            "-export-dependencies:json", f"-export-dependencies-file:{report}",
            f"-out:{g.evidence / 'lifecycle-tests'}"], cwd=cwd,
            extra_env={"MTL_DEBUG_LAYER": "1"}, ok=(1,) if diagnostics else (0,))
        if mirror.sources(staged) != expected or mirror.sources(root) != original:
            raise ValueError("lifecycle control source drift")
        digests = mirror.inventory(cwd, report, compiler, expected)
        text = out + err
        if (text.count("Memory tracking is enabled") != 1 or
                len(re.findall(r"^Finished ", text, re.M)) != 1 or
                re.search(r"^\s*\[FATAL\]|\b(skipped|ignored)\b", text, re.M | re.I) or
                (rel.name == "frame.odin" and "Metal API Validation Enabled" not in text)):
            raise ValueError(f"incomplete lifecycle evidence for {label}")
        if diagnostics:
            errors = check_result(text, name, diagnostics)
        else:
            if "[ERROR]" in text or not re.search(
                    r"^Finished 1 test in .* The test was successful\.$", text, re.M):
                raise ValueError(f"invalid lifecycle baseline for {label}")
            errors = []
        g.facts["lifecycle-" + label] = dict(sha256=digests[str(rel)], errors=errors)
        return digests

    for tag, (name, rel, old, new, diagnostics) in EDITS.items():
        before = original[rel]
        if before.count(old.encode()) != 1:
            raise ValueError(f"ambiguous lifecycle edit {tag}")
        clean = run(tag + "-clean", name, rel, original, cwd=root)
        if run(tag + "-base", name, rel, original) != clean:
            raise ValueError(f"staged compiler inputs differ for {tag}")
        changed = before.replace(old.encode(), new.encode())
        path = staged / rel
        try:
            path.chmod(0o644)
            path.write_bytes(changed)
            path.chmod(0o444)
            mutant = run(tag + "-mutant", name, rel, {**original, rel: changed}, diagnostics)
            if mutant.keys() != clean.keys() or {p for p in clean if clean[p] != mutant[p]} != {str(rel)}:
                raise ValueError(f"wrong compiler inputs for {tag}")
        finally:
            path.chmod(0o644)
            path.write_bytes(before)
            path.chmod(0o444)
        if run(tag + "-restored", name, rel, original) != clean:
            raise ValueError(f"restored compiler inputs differ for {tag}")
        if run(tag + "-after", name, rel, original, cwd=root) != clean:
            raise ValueError(f"clean compiler inputs changed for {tag}")
