"""Decide the Odin optimization modes of checks. ODIN_CHECK_RELEASE=1 selects the release check."""
import os
import shlex
import sys

ENV = "ODIN_CHECK_RELEASE"
CONTROLS_ENV = "ODIN_CHECK_CONTROLS"


def _flag(name):
    value = os.environ.get(name, "")
    if value not in ("", "1"):
        print(f'{name} must be "1", empty or unset, not {value!r}', file=sys.stderr)
        raise SystemExit(2)
    return value == "1"


def release():
    """True in the release check."""
    return _flag(ENV)


def controls():
    """Validate both flags before deciding whether to run fault controls."""
    requested = _flag(CONTROLS_ENV)
    releasing = release()
    return requested or releasing


def select(checked, speed):
    """The unoptimized entry, followed by the optimized one in the release check."""
    return (checked, speed) if release() else (checked,)


def modes():
    return select("none", "speed")


def product():
    """Mode of a binary a check builds once: -o:none, or today's -o:speed in the release check."""
    return modes()[-1]


def main(argv):
    if argv[:1] == ["--release-only"] and len(argv) > 1:
        if release():
            os.execvp(argv[1], argv[1:])
        print("release check only, not run:", shlex.join(argv[1:]), flush=True)
    elif argv == ["--product"]:
        print(product())
    elif argv == ["controls"]:
        print("1" if controls() else "")
    elif not argv:
        print(*modes())
    elif len(argv) == 2 and "--release-only" not in argv:
        print(*select(*argv))
    else:
        print("usage: check_modes.py [--product | controls | CHECKED SPEED | --release-only COMMAND...]", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
