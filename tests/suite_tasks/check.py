"""Every mise task is reached by `mise run test` or listed below with the reason it is not.

Reached means: a dependency of `test`, direct or not, or a `mise run NAME` in the run script of a
reached task. The check fails for a task that is neither, a listed task that is reached and a
listed name that no longer exists."""
import json
import re
import subprocess
import sys

WINDOW = "shows a window or takes the focus"
FEEDS = "only builds the program of such a task"
COMMAND = "command or wrapper for people, checks nothing itself"
MEASURE = "measurement, its result depends on the load of the machine"

UNREACHED = {}
for reason, names in {
    WINDOW: ("smoke:mac smoke:mac-vim smoke:mac-hop smoke:diagram-watch smoke:diagram-window smoke:drawing-window "
             "smoke:strip-window smoke:chart-metal smoke:terminal-native smoke:bento-view live:rich-editor "
             "manual:workspace-host"),
    FEEDS: "build:mac-check build:strip-window-check",
    COMMAND: ("odin build builds:migrate build:ir build:mac build:drawing-window "
              "build:strip-window example:rich-editor reference:strip"),
    MEASURE: "bench:sprites bench:diagram-interleave bench:drawing-metal",
    "aliases verification already reached through verify:formal": "prove replay",
    "shows Raven help": "run",
    "developer wrapper adds the standalone product build": "verify",
    "runs `test` itself": "test:release test:controls test:timed verify:sprite-cache",
    "writes reference replies, `parity:vim` compares them": "oracle:vim",
    "repeats `verify:video-source`, which runs its stages": "verify:video-region",
}.items():
    UNREACHED.update(dict.fromkeys(names.split(), reason))


def closure(tasks, root="test"):
    seen, todo = set(), [root]
    while todo:
        name = todo.pop()
        if name in seen or name not in tasks:
            continue
        seen.add(name)
        depends, run = tasks[name]
        todo += depends + re.findall(r"\bmise run (?:--jobs \d+ )?([\w:.-]+)", "\n".join(run))
    return seen


def problems(tasks, listed):
    reached = closure(tasks)
    return ([f"{n}: not reached by test and not listed" for n in sorted(set(tasks) - reached - set(listed))]
            + [f"{n}: listed but reached by test" for n in sorted(set(listed) & reached)]
            + [f"{n}: listed but no such task" for n in sorted(set(listed) - set(tasks))])


def load():
    out = subprocess.run(["mise", "tasks", "ls", "--local", "--json"], check=True, capture_output=True, text=True).stdout
    return {t["name"]: ([d if isinstance(d, str) else d[0] for d in t["depends"]], t["run"]) for t in json.loads(out)}


def controls():
    base = {"test": (["a"], ["mise run b"]), "a": ([], []), "b": ([], []), "c": ([], [])}
    assert problems(base, {"c": "x"}) == []
    assert problems(base, {}) == ["c: not reached by test and not listed"]
    assert problems(base, {"c": "x", "a": "x"}) == ["a: listed but reached by test"]
    assert problems(base, {"c": "x", "d": "x"}) == ["d: listed but no such task"]


if __name__ == "__main__":
    controls()
    tasks = load()
    found = problems(tasks, UNREACHED)
    if found:
        sys.exit("\n".join(found))
    print(f"suite tasks: {len(tasks) - len(UNREACHED)} reached, {len(UNREACHED)} listed")
