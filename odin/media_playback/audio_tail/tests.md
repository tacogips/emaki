# Audio-tail test evidence

Test-step record (second strengthening pass). This pass changed only
`audio_tail/controls.py` and this file. Production
(`avfoundation/provider.odin`, timing policy), `audio_tail/design.md`, and
`audio_tail/proofs/Tail.lean` are untouched: SHA-256 of both contract files
still matches `.raven/audio-tail-contract.json` (recomputed this pass:
design `f042053e…c250`, proof `d1774d09…9218`), and the provider diff is
empty. All runs below were foreground with complete logs retained by the
run harness; no failure was skipped or converted into a pass.

## Verifier log inspected

`.raven/audio-tail-verify.log` is complete and terminal with exit 0
(Lean audit, Quint, `native.py` with `AUDIO_TAIL_NATIVE_OK` and 129 checks
in both modes, `controls.py` with `AUDIO_TAIL_CONTROLS_OK`, and `check.py`
with `steps=52 failures=0`). It is nevertheless stale evidence for the
current tree: that run predates the second implement pass addressing
`review.md` and this pass. Its generated movies under
`.raven/audio-tail.bz_vc583/{none,speed}/` were used here only as probe
fixtures for the pure-Python metadata controls (below); they are not
evidence that the current tree passes. The earlier failure in that log's
history (`audio tail: track durations` on the pre-fix semantics) remains
superseded by the implement fix described in `implementation.md`.

## Strengthenings in this pass (`audio_tail/controls.py` only)

Every accepted movie must now also match exact metadata that the workflow
`inspect_movie` does not check (it bounds movie/audio durations below and
ignores `stts`, `edts`, and the `stsz` sample-size field). Values were
probed by atom walking both verifier-generated movies and matched exactly
in both modes:

- movie `mvhd` duration exactly `11/5` s (raw `1320/600`);
- per-track `stts` entries: video `[(10, 60)]`, audio `[(105600, 1)]`;
- per-track edit-list entries: video `[(600, 0)]`, audio `[(1320, 0)]`
  (duration, media_time; movie timescale units);
- `stsz` sample sizes: video `0` (per-entry table), audio `2`;
- accepted movie must be a regular non-symlink file of at most 32 MiB
  (the size bound was previously only in the workflow script).

Rejection controls grew from 12 to 20 cases, all located by atom walking
with fail-closed checks of the original field values. Timing rejections by
the workflow inspector: (1) video-only `a.mov`, (2) copy truncated inside
`moov`, (3) copy truncated inside `mdat`, (4–6) video/audio `mdhd` and
movie `mvhd` shortened one tick, (7) video `mdhd` lengthened one tick,
(8) video `mdhd` timescale decremented (600→599), (9) audio `mdhd`
timescale incremented (48000→48001, duration drops below 11/5),
(10) video `stsz` count 10→9. Message-anchored rejections:
(11) video `stsz` count zeroed, (12) audio `stsz` count zeroed (both
`empty or duplicate`), (13) audio handler rewritten to `vide`
(`empty or duplicate`), (14) video `mdhd` version byte 2
(`unsupported time header`), (15) empty input. Exact-only rejections
(accepted by the workflow inspector, rejected by the exact track table /
exact metadata above): (16) audio `mdhd` lengthened one tick,
(17) `mvhd` lengthened one tick, (18) video `stts` first delta 60→61,
(19) video edit-list duration 600→599, (20) audio `stsz` count
105600→105599. Originals remain hash-checked byte-identical and the good
movie is re-accepted afterwards.

Deliberately not strengthened further: video per-sample format
description and video timing-info availability in
`native_smoke/audio_tail.odin`. This sandbox denies the VideoToolbox
decoder, so those reader values cannot be observed here; asserting them
unprobed would risk a spurious verifier failure. The prior pass's
metadata, audio-decode, and fixture strengthenings (exact geometry,
transforms, ASBD flags, trailing-empty bound, timing/DTS checks,
pointer guard, off-grid PTS rejection) are unchanged and were not
weakened.

## Observed evidence (foreground, this sandbox)

| Check | Result |
| --- | --- |
| Atom walk of both verifier movies | exit 0. Exact metadata matches the new expectations in both modes; inspector tracks `{vide: (1, 10), soun: (11/5, 105600)}`. |
| Strengthened `rejection_controls` standalone on the verifier fixtures | exit 0, all 20 cases behave as classified; originals hash-identical; good movie re-accepted. A synthetic `mvhd`-lengthened copy is additionally rejected by `inspect_ok` with the exact-metadata diagnostic. |
| `odin build odin/media_playback/native_smoke -vet`, `-o:none` and `-o:speed` | exit 0 both modes, clean. |
| `.riela/workflows/audio-tail/native.py` (fresh directory) | exit 1 at the pre-existing `a.mov: startWriting` fixture, before the audio-tail stage; no `AUDIO_TAIL_NATIVE_OK`. Complete log retained; see Failures. |
| `audio_tail/controls.py` (fresh directory) | exit 1, failing closed at `pristine none: baseline exit 1, want 0` after a clean isolated `-vet` build; `AUDIO_TAIL_CONTROLS_OK` absent (count 0). Complete log retained; see Failures. |
| Parent tests `odin test odin/media_playback`, both modes | 58 of 59 pass both modes. `test_lean_vectors` fails with `MEDIA_PLAYBACK_VECTORS is not set`: the vector file is generated by `check.py`, which cannot run here (see Failures). Not skipped; supplied by the gate on the verifier host. |
| Adapter tests `odin test odin/media_playback/avfoundation`, both modes | 25 of 26 pass both modes. `test_decoder_failure_recovery` fails at `fixture: startWriting`; see Failures. Not skipped. |
| `odin/media_playback/check.py` | exit 1 before any step: sandbox `PermissionError` creating its run directory under the build root. Recorded as an environment block, not a pass; see Failures. |

## Failures observed here (not skipped, not passing evidence)

- Full native runs exit 1 at the pre-existing `a.mov` fixture
  (`clip …/a.mov: startWriting`) in both the workflow `native.py` and the
  isolated controls pristine run. This is the untouched baseline
  `write_clip` path (sandbox VideoToolbox encoder denial, OSStatus -12903
  class), confirmed identical on the unmodified baseline by prior passes.
  No audio-tail label is reached, so no native pass is claimed.
- Adapter `test_decoder_failure_recovery` fails at fixture generation
  (`fixture: startWriting`) in both modes, same cause.
- Parent `test_lean_vectors` fails only because `MEDIA_PLAYBACK_VECTORS`
  is unset outside `check.py`; the other 58 tests pass in both modes.
- `check.py` exits 1 in its constructor when the sandbox denies creating
  its run directory; no gate step ran. This is an environment block, and
  the gate must be re-run unsandboxed rather than inferred.

No native pass is claimed from this sandbox.

## Not verified here (unsandboxed verifier host required)

- Full native smoke in either mode with the current tree, including all
  four `audio tail:` labels and the workflow movie inspection
  (`AUDIO_TAIL_NATIVE_OK`) — the current tree differs from the tree in
  the stale verifier log by the second implement pass plus this pass.
- The runtime pristine/mutant/restored cycles of `controls.py` and its
  `AUDIO_TAIL_CONTROLS_OK` line, including the new exact-metadata
  assertions and the eight new rejection cases against freshly generated
  movies (the rejection section was exercised here against the verifier
  movies only; fixture generation is sandbox-denied).
- Full `odin/media_playback/check.py` gate, including the Lean oracle
  vectors step that supplies `MEDIA_PLAYBACK_VECTORS`.
- Video per-sample format/timing-info availability (see above).

## Reproduce (unsandboxed host, foreground)

    mise exec -- python -B .riela/workflows/audio-tail/native.py <fresh-dir>
    mise exec -- python -B odin/media_playback/audio_tail/controls.py <fresh-dir>
    mise exec -- python -B odin/media_playback/check.py

Pass means `AUDIO_TAIL_NATIVE_OK`, `AUDIO_TAIL_CONTROLS_OK`, and a
`summary: … failures=0 …` line from `check.py`.
