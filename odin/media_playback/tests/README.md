# Regression traces

This directory holds only minimized ITF traces of real replay divergences, the broken
invariant and the repair. The trace `late-release-before-show.itf.json` ends at the first possible
unpinned late frame. At step 7 the provider releases slot 1 before showing slot 2.
The old replay lost the release whenever the same call returned Show. The replay
now checks that the candidate changed and exactly one release callback fired.

How a trace gets here:

1. `check.py` keeps every failing trace under its private `.raven/media-playback-check-*/itf`
   directory together with the replay command. The first divergence is reported with its
   step, operation, field, expected and actual value.
2. Re-run `odin/media_playback/replay` on that trace before and after the repair, then
   shrink it by deleting suffix and unrelated steps while the same field still diverges.
3. Copy the minimized `*.itf.json` here, named for the invariant it broke
   (for example `lookahead-eof-dropped-final-frame.itf.json`), with a line below naming
   the invariant and the repair.

`check.py` replays every `*.itf.json` in this directory in both build modes (`-o:none` and
`-o:speed`) and fails if any diverges. Mutated traces and the negative-control mutant live only
in the private run directory and are never checked in.

Deterministic Rust-reference regressions (1000/1001 ms at 10 Hz, seek 500/550/5000, paused
stop vs final EOF, pause/resume, recovery `[8,0]` and `[21,0,9]`, ...) are Odin tests in the
parent package, not traces.

`retired-recovery.itf.json` seeks to the last frame and steps past it, then
issues play while the step is recovering. At step 12 the retired job used to
set the new request's recovery count to 1. The count must stay at 0. Under
the session mutex, only the current request can record its recovery.
