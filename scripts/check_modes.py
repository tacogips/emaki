"""Decide the Odin optimization modes of checks. ODIN_CHECK_RELEASE=1 selects the release check."""
import os
import shlex
import sys

ENV = "ODIN_CHECK_RELEASE"


def release():
    """True in the release check. Unset or empty is the default; other values are an error."""
    value = os.environ.get(ENV, "")
    if value not in ("", "1"):
        print(f'{ENV} must be "1", empty or unset, not {value!r}', file=sys.stderr)
        raise SystemExit(2)
    return value == "1"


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
    elif not argv:
        print(*modes())
    elif len(argv) == 2 and "--release-only" not in argv:
        print(*select(*argv))
    else:
        print("usage: check_modes.py [--product | CHECKED SPEED | --release-only COMMAND...]", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
