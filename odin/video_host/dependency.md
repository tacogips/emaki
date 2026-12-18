# Window retirement dependency

The Gekko integration pin now includes the
[retained window implementation](../../vendor/gekko/window/retained.odin)
at `dc548df`. Check the [public contract](../../vendor/gekko/window/retirement/design.md)
and the [native consumer](../../vendor/gekko/window/retirement/consumer/main.odin)
against the editor hooks. This replaces the design-only pin `f176a3d`.
Carry the exact disposition, retirement status, owner and timeout flag
through the editor. Keep the renderer alive until reconcile consents.

The standalone consumer passed Metal validation with the debug build,
including deferral across the return from run_retained. Both directed
retirement scenarios and 100 Quint traces passed. These checks do not
establish editor integration. Keep the live-window acceptance gate closed
until framework review and the real video editor session both pass.
Never infer command completion from a timeout or discard from the
return value of the draw hook.

## Why the first model was rejected

At `c13ba3b`, all five directed scenarios passed. A separate Quint run
with seed 12345, 100 traces and 60 steps per trace satisfied `safe`.
Counting traces with at least one accepted transition exposed a coverage
gap. Only 41 started a batch, 11 reached authorization, one submitted and
none published. All 100 closed. An invariant pass cannot establish that
the simulation exercised the publication path.

Reproduce with the checked-in model from that revision and a fresh
directory from Raven. The counts exclude the initial state and rejected
attempts. A trace is counted at most once for each operation.

```sh
set -eu
home=$(.raven/raven home)
d=$(mktemp -d "$home/video-host-initial.XXXXXXXX")
git show c13ba3b:odin/video_host/host.qnt >"$d/host.qnt"
mise exec -- sh -c 'cd "$1" && exec quint run host.qnt --backend rust --init init --step step --invariant safe --seed 12345 --max-samples 100 --n-traces 100 --max-steps 60 --out-itf video.itf.json' model "$d"
python3 -B - "$d" <<'PY'
import collections, json, pathlib, sys
files = list(pathlib.Path(sys.argv[1]).glob("video*.itf.json"))
assert len(files) == 100
counts = collections.Counter()
for path in files:
    trace = json.loads(path.read_text())["states"][1:]
    assert len(trace) == 60
    counts.update({s["op"] for s in trace if s["accepted"]})
    counts["publication"] += any(s["published"] for s in trace)
print(counts)
PY
```

Recheck the revised model with reached-state counts and directed
witnesses for publication, rejection, stale outcomes and pending debt.
Keep these historical counts separate from acceptance of a new model.

## Revised model coverage

For host.qnt SHA-256
`4ea068169f2754636b1d177e1a7fe254e4edd9b954a14b14f2d13ecd55e8331e`,
repeat the command above with the revised file copied into a fresh
directory. Of 100 traces, 98 began a frame, 97 authorized one, 90
submitted one, 80 published one and 18 reached quarantine. The groups
overlap. All 6,000 steps satisfied `safe`. The eight directed tests
passed, including delayed completion, sticky failure, quarantine and
discard with debt. Lean checked 76 theorems. These checks concern the
model only. Native retirement and actual frame publication still need
separate evidence.
