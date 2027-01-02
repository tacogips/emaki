"""Check production closures, real external consumers and private widget seams."""
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path.cwd()
W = Path("odin/widgets")
G = Path("vendor/gekko")
HELPER = Path(".agents/skills/odin-package-design/scripts/deps.py")
COLLECTION = "-collection:emaki=odin"


def run(*args, reject=None):
    print(ROOT, shlex.join(map(str, args)), flush=True)
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=480)
    print(result.stdout, "exit", result.returncode, flush=True)
    if reject is None:
        result.check_returncode()
    else:
        errors = [line.split("Error: ", 1)[1].strip() for line in result.stdout.splitlines() if "Error: " in line]
        if result.returncode != 1 or errors != [reject]:
            raise ValueError(f"expected only {reject!r}, got {errors!r}")
    return result.stdout


def closures():
    base = {W, G / "ui", Path("odin/controls")}
    paint = base | {W / "paint", Path("odin/decor"), Path("odin/document"), Path("odin/controls/measure")} | {
        G / name for name in ("text", "text_index", "shapes", "atlas", "gpu", "metal")}
    example = paint | {W / "example", G / "gputest", G / "gputest/lifecycle"}
    banned = {W / "replay", W / "tests", G / "window", G / "scene_paint", Path("vendor/raven")}
    for entry, required in ((W, base), (W / "paint", paint), (W / "example", example)):
        cmd = [sys.executable, "-B", HELPER, entry, "--forbid-tests-under", "odin",
               "--forbid-tests-under", G]
        if entry == W / "example":
            cmd.extend(["--collection", "emaki=odin"])
        for path in sorted(required):
            cmd.extend(["--require", path])
        for path in sorted((example - required) | banned):
            if path.is_dir():
                cmd.extend(["--forbid", path])
        actual = {Path(line) for line in run(*cmd).splitlines()}
        if actual != required:
            raise ValueError(f"closure difference for {entry}: {actual ^ required}")


def clients(out):
    for mode in check_modes.modes():
        for name in ("state", "view", "example"):
            source = W / "example" if name == "example" else W / "tests" / name
            binary = out / f"{name}-{mode}"
            run("odin", "build", source, "-vet", COLLECTION, "-o:" + mode, f"-out:{binary}")
            links = run("otool", "-L", binary)
            if "libSystem" not in links:
                raise ValueError("missing linker output")
            forbidden = ("Metal", "AppKit", "CoreText") if name == "state" else ("AppKit",)
            for library in forbidden:
                if "/" + library + ".framework/" in links:
                    raise ValueError(f"{name} links {library}")
            run(binary)


def privacy(out):
    client = out / "external"
    client.mkdir()
    entry = client / "main.odin"
    entry.write_text('package main\nimport w "emaki:widgets"\nimport p "emaki:widgets/paint"\n'
                     'main :: proc() { _ = w.init; _ = p.init }\n')
    compile_client = ["odin", "build", client, COLLECTION, "-vet", f"-out:{out}/probe"]
    run(*compile_client)
    for pkg, name, reason in (("widgets", "build_scene", "exported"),
                              ("widgets/paint", "prepare_slot", "exported"),
                              ("widgets/paint", "test_failpoint", "declared")):
        entry.write_text(f'package main\nimport x "emaki:{pkg}"\nmain :: proc() {{ _ = x.{name} }}\n')
        run(*compile_client, reject=f"'{name}' is not {reason} by 'x'")

    isolated = out / "local/odin"
    shutil.copytree(W, isolated / "widgets", symlinks=True)
    for sibling in ("controls", "decor", "document", "gekko"):
        (isolated / sibling).symlink_to((ROOT / "odin" / sibling).resolve(strict=True), target_is_directory=True)
    (isolated.parent / "vendor").symlink_to((ROOT / "vendor").resolve(strict=True), target_is_directory=True)
    paint = isolated / "widgets/paint"
    probe = paint / "hook_probe.odin"
    with probe.open("x") as stream:
        stream.write("package paint\nuse_failpoint :: proc() -> int {return test_failpoint}\n")
    check = ["odin", "check", paint, "-vet", "-no-entry-point"]
    run(*check, reject="Undeclared name: test_failpoint")
    run(*check, "-define:WIDGETS_TEST_HOOKS=true")


if __name__ == "__main__":
    destination = Path(sys.argv[1]) / "boundary"
    destination.mkdir()
    closures()
    privacy(destination)
    clients(destination)
    print("verified widget dependencies, private probes and linked clients")
