# Tests: video_host

Independent test coverage for the ordered video host. Execution is by the
Riela verify step (`verify.py`); this step records what exists and the
exact commands, with results pending that step's complete logs in
`.raven/video-host-verify.log`.

## In-package tests (`odin test odin/video_host`)

`decisions_test.odin` (package `video_host`, `#+test`):

* `lean_vectors_and_counts` — Lean contract over independently varying
  keys: stale supplied identities never advance/release/publish for any
  phase×fact pair; release only on drained from discarded/succeeded/
  failed, including maximum-u64 keys; count functions bound releases and
  publications to exactly one across repeated drains; publication
  conjunction (live authority, success phase, token, pass eligibility,
  open owner) fails closed on each single-field deviation; `admitDrain`
  truth table; exclusive-path spot checks.
* `quint_directed_sequences` — all eight directed `host.qnt` runs
  transcribed onto the production `decisions.State`: early completion,
  reuse after discard with sequence protection, stale seek veto, lost
  transfer token, delayed completion with wrong-component rejection,
  sticky fault, quarantine after submission, and discard-debt quarantine.

`independent_test.odin` (package `video_host`, `#+test`, oracle values
derived from `proofs/VideoHost.lean`/`host.qnt`, not from production):

* Numerical — `numerical_advance_table_exact`: literal 8×6 Lean
  `advance` table for `advance`/`step`/`releases` (exactly 3 releasing
  pairs), exclusive-path and enum-numbering checks.
  `numerical_key_boundaries_and_field_independence`: zero, all-max-u64,
  single-field-max, alternating-bit and consecutive keys; flipping any
  one of the seven `Key` fields makes the identity stale for all 48
  phase×fact pairs and blocks release/publication as supplied or live.
  `numerical_state_counters_and_op_names`: exact `initial_state`,
  `active`/`fresh` truth tables, exact layout/damage/surface counter
  arithmetic, all 14 op names round-trip with reject list.
  `numerical_count_storms_bounded`: 64-drain storms release/publish at
  most once (zero from Gone), stale drains do not consume the release,
  each publication flag independently blocks, empty/nil folds are 0.
  `numerical_count_oracle_fold_long_streams`: production
  `count_releases`/`count_publications` agree with an independent oracle
  fold (literal advance table plus the Lean release/publish conditions
  restated in the test) over 96-event deterministic streams, four per
  case, for ordinary, maximum-u64 and zero owners from Recording,
  Uncertain, Succeeded and Gone starts.
  `numerical_exclusive_and_committed_exhaustive` checks the full Lean
  `exclusive` theorem (committed preservation, discarded stays
  discarded/gone, succeeded has only the two legal predecessors) and
  `recording_excludes_submission` over all 8 phases × 6 facts.
  `regression_retry4_stale_live_drain_consumes_release` pins the
  retry-4 failed trace literally for every single-field stale key:
  single-step release/publish separation at Succeeded/Drained, the
  stale-live trace counts 0 publications and 1 release from Uncertain,
  the stale-supplied complement counts exactly 1, and a stale-live
  Drained directly from Succeeded still consumes.
  `numerical_global_counter_streams_exact` runs a 300-step edit/seek/
  resize stream with junk callback keys, checking exact
  layout/damage/surface arithmetic (101/201/101) at every step and that
  a later `begin` saves the grown counters exactly.
  `numerical_multi_field_stale_masks_never_release_or_publish` flips
  every nonempty subset of the seven `Key` fields (127 stale masks):
  each is stale for all 48 phase×fact pairs as supplied and as live
  authority, while the exact maximum-u64 twin still releases and
  publishes.
  `numerical_many_episodes_exact_final_state` runs 37 consecutive
  episodes (publishing/failing/discarded in rotation) on one machine
  and pins the exact final `State` (serial 37, seq/submitted 25,
  releases/creates 37, outcome 5, token held), with per-episode
  serial/seq/submitted/create/release counts checked throughout.
  `numerical_pending_and_close_idempotence_p8`: `pending` is a pure
  no-op (state-identical, no pulse) in all eight phases for exact and
  stale serials and both good flags on a rich literal state, and
  `close` is accepted exactly once before becoming state-identical.
* Counterexample searches — `counterexample_publish_unique_witness`
  enumerates all 1536 phase×fact×supplied×live×flag combinations and
  requires exactly one publishing witness (Succeeded, Drained, exact,
  exact, all flags). `counterexample_no_double_release_or_publish`
  enumerates every length-3 sequence over stale/exact keys (12-symbol
  release alphabet; 24-symbol publication alphabet varying live) from
  every start phase and requires ≤1 release/publication (0 from Gone),
  plus the `admitDrain` truth table.
  `counterexample_length4_exact_key_counts` extends the search to every
  exact-key length-4 fact sequence (6^4 per start phase, all eight
  starts), matching the independent oracle fold for releases and
  publications, never releasing twice (zero from Gone), with at least
  one releasing and publishing witness.
  `counterexample_length4_mixed_keys_oracle_counts` extends the search
  to every length-4 sequence over the 12-symbol mixed exact/stale-key
  alphabet (12^4 per start phase, all eight starts), matching the
  oracle fold for both counts with at least one releasing and one
  publishing witness.
  `counterexample_length5_restricted_alphabet_oracle_counts` extends
  the search to every length-5 sequence over the 8-symbol restricted
  alphabet (exact/stale × authorize/abandon/success/drained) from
  every start phase, matching the oracle fold and never releasing or
  publishing twice, with releasing and publishing witnesses present.
* Counterexample (retry 4) —
  `counterexample_stale_live_vs_supplied_exhaustive` runs the
  stale-live and stale-supplied three-observation traces from every
  start phase × every single-field stale key against the independent
  oracle fold, pins 0/1 for Uncertain and Succeeded starts, and
  requires one stale-supplied publishing witness and no stale-live
  witness anywhere.
  `counterexample_length7_no_success_never_publishes_p8` extends the
  search to depth seven over the no-success alphabet (exact Abandon /
  Authorize / Drained) from the five non-terminal starts: `Succeeded`
  is unreachable, so publications are 0 for every sequence (oracle
  agreement), while abandon→discarded→drained still releases once.
* Allocation failure — `allocation_failure_pure_decisions_unchanged`:
  the decisions walk runs under a zero-budget failing allocator
  (in-repo `runtime.Allocator` pattern) and inside a
  `mem.Tracking_Allocator`; results are unchanged, the failing
  allocator records 0 allocation attempts, and the tracking allocator
  records no allocations, leaks or bad frees. (The decisions package
  takes no allocator parameter; `verify.py` additionally runs the
  whole suite with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.)
  `allocation_failure_host_seam_pure_ops` extends the same zero-budget
  check to the host seam: `retire_record`, `save_last` and the
  nil/zero guards (`close`, `service`, `drive_resize`,
  `drive_shutdown`, `reconcile_demand`, `visual_snapshot`,
  `last_frame`) still retire/save exactly once and refuse with the
  documented errors while recording 0 allocation attempts.
  `allocation_failure_op_lookup_and_folds` extends the same zero-budget
  check to replay wire decoding: all 14 op names round-trip, three bad
  names reject, and both count folds plus the decisions walk stay exact
  with 0 allocation attempts.
  `allocation_failure_attach_client_and_outcome_guards` extends the
  zero-budget check to the remaining seam guards: `attach` (nil host,
  nil panel, empty allocator), `client` (nil and zero hosts) and
  `outcome`/`progress` (nil host) refuse before any allocation attempt
  and leave the zero host unchanged.
  `allocation_failure_retry4_traces_pure` runs the stale-live (0
  publications, 1 release) and stale-supplied (1 publication) retry-4
  traces under the zero-budget allocator with 0 allocation attempts.
  `allocation_failure_multi_episode_and_differential_pure` runs
  twelve publishing episodes plus a 3000-step differential stream
  against the Quint-text oracle under the zero-budget allocator:
  zero allocation attempts and zero oracle mismatches (assertions
  run after the real allocator is restored).
  `allocation_failure_copy_published_and_pass_ok_p8` runs the
  publication-matching seam (`copy_published` twice, `pass_ok_for`
  over all eight combinations) under the zero-budget allocator:
  identical single copy, exactly one passing combination, 0 attempts.
* Ownership — `ownership_stale_serial_and_mismatch_battery`: wrong
  serials (−1, 0, +1, 999, max int) and mismatches (−1, 1, 2, max int)
  reject callback ops with state identical; submitted cannot discard.
  `ownership_global_ops_ignore_callback_key`: begin/edit/seek/resize/
  close apply regardless of serial/mismatch; second close is refused.
  `ownership_token_transfer_rules`: Uncertain uses the callback flag,
  Submitted uses the stored token (bad callback flag still publishes,
  lost token never publishes). `ownership_retire_record_and_nil_guards`:
  `retire_record` clears ticket/key/counts once and idempotently,
  `save_last` copies phase/ticket/flag, and nil/zero `Host` guards
  (`last_frame`, `service`, `close`, `drive_resize`, `drive_shutdown`,
  `reconcile_demand`, `visual_snapshot`, `attach`, `client`,
  `outcome`, `progress`) refuse purely with the documented errors.
  `ownership_last_frame_copy_and_drive_resize_overflow`:
  `last_frame` returns an independent copy (mutating it never touches
  the stored record), and `drive_resize` advances the offscreen
  surface epoch to `max(u64)` once, then refuses `Overflow` with the
  epoch unchanged. `ownership_zero_host_close_is_pure_noop`: closing a
  zero `Host` returns `None` twice and changes nothing (self, panel,
  closed flag and the zero decisions state all preserved).
  `ownership_two_hosts_retire_independent`: two occupied hosts with
  distinct tickets, keys, loan serials and decisions phases — retiring
  and re-saving one leaves the other's ticket, key, counts, phase and
  last-frame record fully intact.
  `ownership_save_last_all_phases_and_retire_preserves_decisions`:
  `save_last` copies phase/ticket/stage/error/publish for all eight
  decisions phases × five errors (saved ticket immune to later
  mutation), and `retire_record` additionally clears the recorded
  command/target pointers while preserving the decisions state, last
  frame, sticky error and loan serial, idempotently.
  `ownership_copy_published_full_stamp_match_p8`: a decoded frozen
  place copies to `published` only on the full `Display_Stamp` —
  a non-decoded placeholder never steals the receipt, sequence-only
  and slot-only divergence each block the copy, a zero session never
  copies, duplicate issued stamps copy once, two decoded places copy
  in frozen order, and `frozen_count == 0` clears the count.
  `ownership_pass_ok_for_gates_p8`: `pass_ok_for` (held transfer, no
  sticky error, `stage == None`) passes exactly one of eight
  combinations; Transfer and every other stage fail closed.
* Replay — scripted production traces with hand-derived
  accepted/published and refusal postconditions (`post == pre`):
  `replay_stale_serial_drain_refused_then_exact_publishes` is the
  Quint-level counterpart of the retry-4 complement: drained with a
  stale serial or nonzero mismatch from Succeeded is refused
  state-identical with the release unconsumed, and the later exact
  drained publishes with exactly one release.
  `replay_scripted_happy_and_second_episode` (publish, double-drain
  refusal, second-episode sequence numbers, failure never publishes),
  `replay_scripted_refusals_battery` (inactive/vetoed/wrong-phase
  refusals, pinned permanence, closing freezes), and
  `replay_scripted_freshness_and_fault_gates` (seek/resize/fault gates,
  pre-terminal drain refusal, pending no-op). `replay_invariant_walk`
  drives a deterministic LCG stream (6000 steps, all 14 ops, perturbed
  serials/mismatches/good flags) through production `apply_event`,
  asserting the Quint `safe` invariants and the exact published
  characterization at every step. `replay_exact_full_state_trace`
  compares whole hand-derived `State` values after every step of a
  16-step trace (freshness veto, refused re-authorize, discard/drain,
  second episode with `seq` restarting from the unsubmitted counter,
  stored-token failure, fault, close).
  `replay_begin_resets_veto_outcome_and_freshness`: whole-State trace
  showing a new `begin` after a vetoed discard/drain resets veto, token
  and outcome and re-saves the freshness counters, with `seq` restarting
  from the unsubmitted counter.
  `replay_published_biconditional_and_bad_good_drain`: the converse
  direction of the published characterization — a `drained` step with
  `good=false` releases but never publishes, and over all 128
  token/veto/closing/freshness/serial/mismatch/good combinations from
  a Succeeded state, published holds exactly under the Quint
  conjunction; a pinned attempt refuses drained state-identical.
  `replay_exact_state_differential_walk`: a 3000-step deterministic
  stream through production `apply_event` compared step-by-step
  (whole `State`, accepted, published) against an oracle restated in
  the test from the `host.qnt` applyEvent text.
  `replay_seek_before_begin_publishes_after_representation` (retry-5
  ordering regression): counter movement before `begin` is saved by
  `begin` and its episode publishes; the same seek after `begin`
  vetoes authorization and drains unpublished; a further `begin`
  re-saves the grown damage and its episode publishes again, with
  whole hand-derived `State` values at every boundary.
  `replay_fault_between_success_and_drain_then_rebegin_p8`: a fault
  in the terminal `Succeeded` phase (stale-serial fault and `pending`
  refused state-identical first) vetoes publication but not the
  single release on drain; the next `begin` clears veto/token/outcome
  and that episode publishes, with whole-state literals at both drains.

## Replay and controls

* `replay/main.odin`: RAVEN_RUNNER replay of `host.qnt` (100 traces × 60
  steps, seed 12345) through production decisions, comparing every state
  field, accepted and published on init and each step, refusals included.
* `controls.py <fresh-evidence-dir>`: Python recomputation of the Lean
  vectors (including >u64 keys) against `vectors/main.odin` output,
  exact one-field corruption detection, directed-trace tamper rejection
  naming the `post` field, malformed-trace rejection, the two decision
  tests above, and isolated stale-publication / double-retirement
  mutation mirrors requiring clean → named failing → restored clean.
  Prints `VIDEO_HOST_CONTROLS_OK` alone on success.

## Consumer (`odin/video_host/consumer/main.odin`)

Real panel + generated H.264 through the public offscreen driver, both
compiler modes under Metal API validation: Ready → play → pause via the
visible toggle, seek to two distinct frame times with new requests and
new stamps, published decoded placements pixel-matched against an
independent software reference (bilinear, tolerance 48, widened to 96 at
pattern seams), exact clear corners, ordinary-image fallback pixels,
text ink, repeated placement, undo-in-flight publish veto with stale
acknowledgement, proven-discard abandonment retirement, viewport
scroll-clip clearing, staged shutdown and drained close. Prints
`VIDEO_HOST_CONSUMER_OK` alone only after all checks; any discrepancy
exits nonzero with a `VIDEO_HOST_CONSUMER_FAIL` diagnostic on stderr.

## Baseline preservation

`verify.py` also re-runs the unchanged `editor_video`, `rich_editor`,
`video_pass` and `video_pass/editor` suites in both modes. The plain
(no-delegate) editor window path, standalone composer path, independent
capture/region paths and finite reading sessions are behaviorally
unchanged; ordered-only code is gated on a non-zero `Client.delegate`.

## Reproducing

From the checkout root (the Riela verify step runs these in the
foreground and keeps the complete log; exit status and log path are
recorded there, results below remain pending that step):

    mise exec -- odin test odin/video_host -vet -o:none -collection:emaki=odin \
      -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_THREADS=1 \
      -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
    mise exec -- odin test odin/video_host -vet -o:speed -collection:emaki=odin \
      -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_THREADS=1 \
      -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
    mise exec -- .raven/raven quint test odin/video_host/host.qnt safe 100 60 12345
    mise exec -- python -B odin/video_host/controls.py <fresh-evidence-dir>

`verify.py` runs both compiler modes for the in-package and baseline
suites, the Metal-validation consumer, the 100-trace replay, and
`controls.py`, failing on any diagnostic, missing case, or changed
immutable input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`).

## Pending

All executable results are pending the verify step's foreground run;
no build or test commands were run in this test-writing step. The tests above
were audited by inspection against the production signatures and the
Quint invariants only; they are not compiled results until that run,
whose exit status and complete log path are recorded there. The
supervised native-window session through `run_window` remains the
separate live acceptance gate recorded in `dependency.md`.

The last verify log (`.raven/video-host-verify.log`, retry 2) stopped
at the consumer dependency closure with exit 1 after Lean and Quint
check passed; `implementation.md` ("Verification retry 2 repairs")
records the 17 production compiler errors from that log and their
repairs. Because the closure step precedes `odin test`, the in-package
test files have not been compiled yet; this pass re-audited every test
in `independent_test.odin` by inspection against the repaired
production signatures (allocator proc shape, `Frame_Ticket`/`Panel`
fields, error enum, host guards) and hand-verified each scripted
trace and oracle table, and hardened two vet-risk spots (a
self-comparison replaced by a fieldwise reconstruction check, and a
loop-body variable renamed to avoid shadowing an outer binding). No
production file was modified in this step.

Third test-writing pass (after the retry-3 compile repairs in
`implementation.md`): added `numerical_exclusive_and_committed_exhaustive`,
`numerical_global_counter_streams_exact`,
`counterexample_length4_mixed_keys_oracle_counts`,
`replay_published_biconditional_and_bad_good_drain`,
`replay_exact_state_differential_walk` (exact-State differential
against a Quint-text oracle restated in the test),
`allocation_failure_attach_client_and_outcome_guards` and
`ownership_two_hosts_retire_independent` to `independent_test.odin`,
closing the published-converse, pinned-drain identity, full-exclusive,
mixed-key depth-4, exact-state replay and attach/client allocation
guard gaps. Oracles were hand-derived from `proofs/VideoHost.lean`
and `host.qnt` and audited against the production signatures by
inspection only; no shell was run in this step, so compilation and
all executable results remain pending the separate verify step. No
production file was modified in this step.

Fourth test-writing pass (after the retry-4 production repairs in
`implementation.md`): the retry-4 verify log
(`$(.raven/raven home)/video-host-verify.log`,
exit 1) passed Lean (76 theorems, axiom audit ok), Quint check and the
consumer dependency closure, then failed only
`lean_vectors_and_counts` (32 tests ran): expected
`count_publications(k, .Uncertain, obs) == 1`, got 0. That expectation
was wrong against the immutable Lean contract — `publications`
advances by `step` on the supplied key alone, so the stale-live
`Drained` still retires Succeeded -> Gone without publishing — and the
implement step corrected it to 0 and added the stale-supplied
complement in `decisions_test.odin`. This pass adds the independent
regression backstop in `independent_test.odin`:
`regression_retry4_stale_live_drain_consumes_release` (numerical,
every stale field, literal 0/1 plus oracle agreement),
`counterexample_stale_live_vs_supplied_exhaustive` (all start
phases × all stale fields against the oracle fold),
`allocation_failure_retry4_traces_pure` (zero-budget allocator, exact
0/1 with 0 attempts) and
`replay_stale_serial_drain_refused_then_exact_publishes`
(protocol-level refused-drain identity). Oracles were hand-derived
from `proofs/VideoHost.lean` and `host.qnt` and cross-checked against
the `controls.py`/`vectors` enumeration of the same trace
(`count_pub` recomputes to 0). The consumer `wait_decoded` gate and
live toggle retry cap from the implement step were audited by
inspection only. No build or test commands were run in this step, so
compilation and all executable results remain pending the separate
verify step. No production file was modified in this step; `design.md`,
`proofs/VideoHost.lean` and `host.qnt` are untouched.

Fifth test-writing pass (after the retry-5 consumer repair in
`implementation.md`): the retry-5 verify log
(`$(.raven/raven home)/video-host-verify.log`,
exit 1) passed Lean, Quint check, the consumer dependency closure,
`odin test odin/video_host` (36 tests) and the baseline suites in
`none` mode, then stopped at the first offscreen consumer run with
`VIDEO_HOST_CONSUMER_FAIL no decoded stamp for scroll trial`. The
implement step repaired the consumer only (a seek re-presenting
frame 1 on the full viewport before the clip cut is configured);
no production decision changed. This pass adds, in
`independent_test.odin`: the numerical multi-field stale-mask sweep
(127 masks × 48 phase×fact pairs, supplied and live) and the
37-episode exact-final-state trace; the depth-5 restricted-alphabet
counterexample search against the oracle folds; the zero-budget
multi-episode plus 3000-step differential allocation-failure test;
the `save_last` all-phases ownership test including
`retire_record` pointer clearing with decisions/last-frame
preservation; and `replay_seek_before_begin_publishes_after_representation`,
the protocol-level ordering regression for the retry-5 failure
(counter movement before `begin` is saved and publishes; after
`begin` it vetoes; a further `begin` re-saves and publishes).
Oracles are literal states/tables hand-derived from
`proofs/VideoHost.lean` and `host.qnt` and audited by inspection
against the production signatures. No build or test commands were
run in this step, so compilation and all executable results remain
pending the separate verify step. No production file was modified
in this step; `design.md`, `proofs/VideoHost.lean` and `host.qnt`
are untouched.

Sixth test-writing pass (after the retry-6 repairs in
`implementation.md`): the sixth verify log
(`$(.raven/raven home)/video-host-verify.log`,
exit 1) passed Lean, Quint check, the consumer dependency closure
and the activation-helper build, then stopped at
`odin test odin/video_host` with exactly one compiler error,
the retry-5 stale-mask shift (`1 << field_m5` needs an unsigned
cast, now `1 << uint(field_m5)`). This pass adds, in
`independent_test.odin`: the numerical direct-terminal counter test
(a success/failure taken directly from Uncertain stamps
`submitted == seq` with the callback flag as transfer, whole-State
literals for good/bad success and failure);
`counterexample_length6_drain_success_alphabet_p6` (every length-6
sequence over exact Success / exact Drained / stale Drained from
every start phase against the oracle folds, never releasing or
publishing twice, with releasing and publishing witnesses);
`allocation_failure_bind_and_drive_guards_p6` (zero-budget
`bind`/`drive_authorize`/`drive_observe` nil and zero-host refusals
plus inert zero-host `visual_snapshot`, 0 allocation attempts, zero
host unchanged);
`ownership_client_second_install_and_run_window_guards_p6` (second
`client` installation is Busy; nil-viewport and already-delegated
base clients are Invalid without marking the host made;
`run_window` on nil/zero hosts refuses with the
thread-appropriate status and no state change);
`ownership_final_outcome_copy_preserved_p6` (the preserved final
outcome is returned by value from `outcome`, mutating a returned
copy never disturbs the stored outcome, and `progress` after Done
reports `Stale` with a zero result);
`replay_close_after_success_drain_releases_unpublished_p6`
(whole-State trace: close after terminal success still drains
exactly once but never publishes, since a closing machine is never
fresh); and `replay_fault_quarantine_idempotent_refusals_p6`
(repeated fault/quarantine are refused state-identical, and a
pinned attempt still refuses drained). Oracles are literal
states/tables hand-derived from `proofs/VideoHost.lean` and
`host.qnt` and audited by inspection against the production
signatures. No build or test commands were run in this step, so
compilation and all executable results remain pending the separate
verify step. No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean` and `host.qnt` are untouched.

Seventh test-writing pass (after the retry-7 repairs in
`implementation.md`): the seventh verify log
(`$(.raven/raven home)/video-host-verify.log`,
exit 1) passed Lean (76 theorems, axiom audit ok), Quint check, the
consumer dependency closure, `odin test odin/video_host` (50 tests)
and every baseline suite in both compiler modes, both offscreen
consumer runs (`VIDEO_HOST_CONSUMER_OK`) and both supervised live
runs (`VIDEO_HOST_WINDOW_OK first=0 second=3 submitted=7 finished=7
failed=0 detached=1`), then stopped only at the Quint replay step:
the replay passed but printed `Replayed 100 traces (video_host)
leaks=0 bad_frees=0`, which cannot match `verify.py`'s required
exact line `^Replayed 100 traces$`. The implement step repaired
`replay/main.odin` only (same driver under a tracking allocator,
exactly `Replayed <n> traces` on success, unchanged exit codes);
no production decision changed. The exact-line requirement itself
is a `verify.py` gate on the replay binary's stdout and cannot be
exercised from an in-package `odin test`, so it remains guarded by
that verify step; this pass adds the protocol-level backstop and
fresh coverage in every category, in `independent_test.odin`:
`numerical_singleton_count_totals_p7` (all 48 phase×fact singletons
against the literal advance table, exact totals 3 releases / 1
publication / 0 stale, nil and empty folds zero from every start);
`counterexample_length6_four_symbol_alphabet_p7` (every length-6
sequence over exact Success / exact Error / exact Drained / stale
Drained from every start phase against the oracle folds, never
releasing or publishing twice, with release, publication and
release-without-publication witnesses);
`allocation_failure_op_decode_and_walk_p7` (all 14 op names decode
to their ordinals and six malformed names — including `init`, the
replay action name that is not an op — reject, under the zero-budget
allocator with 0 attempts, plus the fixed count fold and a repeated
`apply_event` walk agreeing exactly);
`ownership_last_frame_places_copy_independence_p7` (mutating both
returned places, ticket identity, count, phase and publish flag
never disturbs the stored record; nil and zero hosts return the
empty record); and
`replay_global_movement_between_success_and_drain_p7` (edit, seek
and resize each with a junk callback key between terminal success
and drained release exactly once without publishing, whole-State
literals at both drains, and a fresh `begin` re-saving the grown
counters so the second episode publishes). Oracles are literal
states/tables hand-derived from `proofs/VideoHost.lean` and
`host.qnt` and audited by inspection against the production
signatures. No build or test commands were run in this step, so
compilation and all executable results remain pending the separate
verify step (50 existing tests plus these 5 new tests = 55). No
production file was modified in this step; `design.md`,
`proofs/VideoHost.lean` and `host.qnt` are untouched.

Eighth test-writing pass (after the retry-8 live-mode repair in
`implementation.md`): the eighth verify log
(`$(.raven/raven home)/video-host-verify.log`,
exit 1) passed Lean, Quint check, the consumer dependency closure,
`odin test odin/video_host` (55 tests) and every baseline suite in
`none` mode and the offscreen consumer, then stopped at the
supervised live invocation with `VIDEO_HOST_CONSUMER_FAIL live
distinct stamps first=0 second=0 have=false/false`. The implement
step repaired `consumer/main.odin` only (the §27 toggle/pause/seek
protocol in `live_service`); production publication matching in
`observe.odin` (`copy_published` full-stamp equality, unchanged) had
no direct in-package test, and the live protocol itself lives in a
separate `main` package that only the supervised verify invocation
can exercise. This pass adds, in `independent_test.odin` (plus one
`media_playback` import for `Display_Stamp`):
`ownership_copy_published_full_stamp_match_p8` (placeholder cannot
steal a receipt; sequence-only and slot-only stamp divergence block
the copy; zero session never copies; duplicate issued stamps copy
once; two decoded places copy in order; zero frozen count clears);
`ownership_pass_ok_for_gates_p8` (the transfer/sticky/stage
conjunction passes exactly one of eight combinations, Transfer
fails closed); `numerical_pending_and_close_idempotence_p8`;
`counterexample_length7_no_success_never_publishes_p8` (depth-seven
no-success alphabet, zero publications against the oracle, releases
bounded at one);
`allocation_failure_copy_published_and_pass_ok_p8` (the matching
seam under the zero-budget allocator, 0 attempts); and
`replay_fault_between_success_and_drain_then_rebegin_p8` (fault in
the terminal phase releases unpublished exactly once, re-`begin`
publishes). Oracles are hand-derived from `observe.odin`,
`proofs/VideoHost.lean` and `host.qnt` and audited by inspection
against the production signatures, including a self-caught
issued-stamp reset in the two-decoded-places phase. No build or
test commands were run in this step, so compilation and all
executable results remain pending the separate verify step (55
existing tests plus these 6 new tests = 61). No production file was
modified in this step; `design.md`, `proofs/VideoHost.lean` and
`host.qnt` are untouched.

## Review repair pass (directed tests)

New `odin/video_host/directed_test.odin` (package `video_host`):

* `directed_finish_retired_preserves_gpu_failure` /
  `directed_finish_retired_preserves_transfer_failure` /
  `directed_finish_retired_happy_path_publishes_once` — retirement
  preserves the primary `.GPU`/`.Paint` failure unpublished with
  exactly one release, while the exact happy path still publishes
  once through the `d.releases`/`d.publish` gates.
* `directed_unverified_report_rejected` — a mismatched composer
  report is refused as evidence with debt and phase unchanged.
* `directed_quarantine_retry_refused` — a pinned attempt refuses
  even `.Retry` with pins and phase intact.
* `directed_service_validation_and_recursion` — NaN coordinates,
  unknown action kinds, and clipped-out Down hits are all
  `.Invalid` with guards restored; recursive `service` from inside
  the callback is `.Busy` while the copied `last_frame` read works.
* `directed_reading_exclusions_and_admission_rollback` — finite
  reading refuses the attached panel (`.Busy`, observer untouched,
  no adapters taken), a decorated client with a reading handler is
  excluded before allocation, panel-busy pre-admission refusal
  rolls back run markers, and a copied host's `close` is `.Invalid`.
* `directed_last_frame_revalidation` — fresh authority preserves
  the copied publication; damage movement or closing invalidates it.
* `directed_off_thread_entry_untouched` — `progress_window`,
  `window_outcome`, and `video_host.progress` on a spawned thread
  all return `Wrong_Thread` with zero result/timeout and leave the
  continuation and host byte-identical.

New `odin/rich_editor/ordered_test.odin` (runs in the rich_editor
baseline suite): staged reconcile Busy-then-resume with the
delegate cleared only on success, positive-debt/occupied and
permanent-refusal reconcile (latched, never retried),
progress-after-Done is `Stale` with a zero result while the cached
outcome stays readable, and IME geometry refusal
(`bridge_caret`/`bridge_hit`) while the ordered host is busy with
`panel.busy == 0` and while closing, with no generation/layout
change.

Consumer additions (see `implementation.md` group 5): preloaded
poster pixels, controls-strip and matte/fallback pixels,
distinct-ID repeated source, sibling paint order, asserted
negative-origin clipping, removal in flight, post-issue GPU error,
stale/duplicate settlement, and counter balance; `--live` asserts
`!timed_out`, new `request_gen`, and `Service_View` playback state.
`controls.py` gains the production-path `fresh` mutation driven
through `apply_event` sequences. No shell was run in this step;
all results remain pending the separate verify step.


## Integrated replay verification

The earlier retries above document historical runs. The integrated consumer
uses Raven's shared `q.run_cli` with its tracking allocator, cleanup and
exit codes. The directed check requires the single eight-trace summary.
The random run requires exactly one video_host summary for 100 traces
with zero leaks and bad frees. The short success line from the earlier
local driver is rejected. Run the proof and verification commands again
when the pinned Gekko revision changes.

## Ninth test-writing pass (review-repair independent tests)

New `odin/video_host/review_test.odin` (package `video_host`, reuses
the `directed_attach` panel fabricator and the in-package
zero-budget `Indep_Fail_Allocator`; no production file modified):

* `counterexample_finish_retired_publish_iff_rv` — all 256
  combinations of pass_ok × fresh_now × report publish × token ×
  live-key axis (exact/layout/damage/surface) × closing axis
  (none/decisions/media/both) on a verified retired Succeeded
  report: publishes iff every gate holds, releases exactly once,
  no spurious error, phase Gone, ticket cleared.
* `numerical_finish_retired_error_preservation_rv` — sticky `.GPU`,
  `.GPU_Error` status with no sticky, and failed-transfer `.Paint`
  each retire exactly once unpublished with the primary error in
  the result, `h.sticky`, and `h.last.err`.
* `numerical_finish_retired_nonrelease_gates_rv` — verified-but-not-
  retired, pinned (`admitDrain` refusal, Fault+Quarantine latched),
  and Recording-phase (no release possible, no veto/pinned latched)
  refusals leave the attempt occupied with zero releases.
* `ownership_report_verified_matrix_rv` — exact triple accepted;
  unaccepted, host-key, batch-command, and record-command
  deviations and the zero report all rejected; a refusal preserves
  a pre-existing sticky `.GPU` and otherwise latches `.Paint`.
* `ownership_update_live_counter_events_rv` — Edit increments
  layout+damage and wins over Seek when both moved, Seek increments
  damage only, Resize increments surface only, no movement is
  identical, and closing sync refuses all further counter movement
  while live fields still track the caller.
* `ownership_last_frame_authority_axes_rv` — layout, surface, and
  media-closing axes each invalidate the copied publication and
  restoring the axis restores it verbatim; a non-published record
  passes through unchanged.
* `counterexample_close_never_publishes_rv` — every length-4
  sequence over {Close, Drained, Success} from Recording/Uncertain/
  Submitted/Succeeded starts: no publication at or after a Close,
  closing never clears, releases/publications bounded at one, with
  publishing and release-without-publication witnesses present.
* `allocation_failure_finish_and_update_live_rv` — report
  verification, a publishing `finish_retired`, and `update_live`
  under the zero-budget allocator: 0 attempts, exact results.
* `replay_finish_retired_second_episode_rv` — episode 1 publishes
  (1 release); episode 2 at serial 2 retires on `.GPU_Error`
  unpublished with `.GPU` preserved (2 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`,
and `design.md` and audited by inspection against the production
signatures in `observe.odin`/`adapter.odin`/`host.odin`. No shell
was run in this step, so compilation and all executable results
remain pending the separate Riela verify step. `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Tenth test-writing pass (after the retry-9 compile repairs)

The ninth verify log stopped at `odin test odin/video_host` with the
`.GPU` / `.Gpu` member error in `rich_editor/ordered_test.odin`
(already repaired in the implement step, outside this step's scope).
This pass adds `odin/video_host/pass10_test.odin` (package
`video_host`, reusing the `rv_*` fabricators and the in-package
zero-budget `Indep_Fail_Allocator`; no production file modified):

* `numerical_finish_retired_error_precedence_p10` — all 12
  sticky (None/GPU/Paint) × report-status (Ok/GPU_Error) ×
  transfer combinations on a verified Succeeded retirement:
  the preserved error follows sticky > GPU status > failed
  transfer, and publication occurs in exactly the one all-clean
  combination (1 release, phase Gone, in every case).
* `counterexample_finish_retired_error_axis_publish_iff_p10` —
  the 256-combination publication conjunction crossed with the
  error axis (sticky GPU, GPU_Error status, failed transfer):
  2048 combinations publish iff every gate holds and the
  preserved error is `.None`, releasing exactly once throughout.
* `ownership_double_finish_retired_refused_p10` — a second
  verified `finish_retired`, and then an unverified one, on the
  retired record refuse with `.Paint` latched, releases stuck
  at 1, no veto/pinned leakage into the Gone machine, and a
  fresh `Begin` still re-occupies serial 2.
* `ownership_ad_observe_unverified_paths_p10` — the
  `ad_observe_internal` branches on a zero composer (every
  report unverified via `vp.check` `.Stale`): Discard from
  Recording/Uncertain refuses state-identical with `.Paint`,
  Submitted from Uncertain records the failed transfer
  (Submitted, token lost, veto), Terminal_Ok/Terminal_Error
  never infer transfer or advance the phase, wrong-phase
  Discard/Submitted/Terminal/Retry are `.Invalid` with sticky
  and markers untouched, and unpinned Retry from Discarded
  refuses unverified without latching pinned.
* `allocation_failure_observe_and_service_guards_p10` — ten
  `ad_observe`/`ad_on_service` guard outcomes (nil, zero,
  copied, ticketless, panel-less, nil-callback Continue,
  host-busy and panel-busy) under the zero-budget allocator:
  exact errors/kinds, zero allocation attempts.
* `replay_discarded_episode_never_publishes_p10` — whole-State
  literal trace (Begin/Discard/Drained, outcome 4, one release,
  no publication) plus the production seam: a discarded episode
  with `transfer_ok = false` and every gate true retires
  unpublished with no error, then episode 2 publishes.
* `numerical_live_key_substitution_p10` — `live_key` substitutes
  exactly layout/damage from the live counters, preserves
  lifetime, surface, frame, batch and placements bit-for-bit at
  zero, mixed and maximum-u64 values (surface freshness is an
  explicit retirement gate in `finish_retired`).
* `numerical_begin_bad_good_vetoes_authorize_p10` — Begin with
  `good=false` latches the veto, Authorize refuses
  state-identical, the discarded drain releases unpublished,
  and a fresh good Begin clears the veto and publishes once.
* `counterexample_fault_veto_never_publishes_p10` — every
  length-4 sequence over {Fault, Submit, Success, Drained}
  from Uncertain: no publication once the veto is latched or
  after a fault in a live phase, releases/publications bounded
  at one, with publishing and faulted-release witnesses.

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`,
and `design.md` and audited by inspection against the production
signatures in `observe.odin`/`adapter.odin`/`host.odin` and the
`vp.check` rejection path in `odin/video_pass/composer.odin`. No
shell was run in this step, so compilation and all executable
results remain pending the separate Riela verify step. No
production file was modified in this step; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

Eleventh test-writing pass (after the retry-10 repairs in
`implementation.md`): the tenth verify log
(`.raven/video-host-verify.log`,
exit 1) passed Lean, Quint check, the consumer dependency closure
and the activation-helper build, then ran 88 `odin test
odin/video_host` tests with exactly three failures, repaired by
the implement step: `live_key` now preserves the captured surface
with surface freshness as an explicit `finish_retired` gate
(`live_surface == key.surface`); a refused service `.Down` returns
the zero action instead of the caller's raw Down; and
`counterexample_close_never_publishes_rv` now permits the sole
pulse strictly before the first Close per the immutable
`host.qnt` `safe` equivalence. This pass adds `pass11_test.odin`
(package `video_host`, reusing the `rv_*` fabricators,
`directed_attach` and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `numerical_finish_retired_surface_gate_p11` — surface offsets
  22/23/21/0/max-u64/44 with every other gate exact: the Lean
  `publish` predicate over `live_key` stays true (surface
  preserved), yet retirement publishes iff the offset is exact,
  always releasing once with no error; layout/damage offsets veto
  through `live_key` itself.
* `counterexample_close_timing_oracle_p11` — every length-5
  sequence over {Close, Success, Drained} from Uncertain and
  Succeeded starts against a per-step restated `host.qnt`
  published oracle: pulses only strictly before the first Close,
  closing monotonic, releases/publications bounded at one, with
  publish-before-close and release-without-publication witnesses.
* `ownership_ad_on_service_zero_action_p11` — NaN/Inf coordinates
  (Continue, Down, both axes), unknown kinds and a missed Down
  all return the zero `Service_Action` with `.Invalid` and both
  busy guards restored; valid Continue/Close offers return the
  caller's action verbatim.
* `allocation_failure_surface_and_service_p11` — the exact,
  surface-moved and layout-moved retirements plus the NaN-refused
  and valid-Continue service offers under the zero-budget
  allocator: exact results, 0 allocation attempts.
* `replay_close_timing_whole_state_p11` — whole-`State` literals:
  drain-then-close publishes and close-then-drain does not, both
  reaching the identical final state (further `Begin` refused
  state-identical); at the seam, closing before `finish_retired`
  releases unpublished with no error, and a publication recorded
  before Close stays in the stored last frame.

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
and `design.md` and audited by inspection against the production
signatures in `observe.odin`/`adapter.odin`/`host.odin`. No shell
was run in this step, so compilation and all executable results
remain pending the separate Riela verify step (88 existing tests
plus these 5 new tests = 93). No production file was modified in
this step; `design.md`, `proofs/VideoHost.lean`, and `host.qnt`
are untouched.

## Review-repair directed pass (current)

Test files only; no production decision changed. Oracles are
`design.md` §§59, 74, 91–94, 111–113, 136 and the production
signatures in `rich_editor/ordered.odin` and
`video_host/{adapter,host}.odin`:

* `ordered_early_completion_and_pairing`
  (`odin/rich_editor/ordered_test.odin`) — reserves/encodes a slot,
  marks it `SLOT_OK`, opens the pairing record as
  `host_draw_ordered` does, delivers one committed disposition:
  exactly one `Terminal_Ok` observation, slot drained, no failure.
  A duplicate disposition and a sequence-mismatched disposition
  each fail closed (`.GPU`) with no further observation.
* `ordered_service_offer_validation`
  (`odin/rich_editor/ordered_test.odin`) — reader failure
  (`on_service` error) ends the tick with the error latched and
  panel generation/layout untouched; valid Continue proceeds; a
  Down whose callback bumps generation and drops focus is dropped
  (generation bears only the callback's own bump, no failure);
  unknown kind and NaN fail closed with `.Invalid`; owned input is
  blocked while busy/in-draw and passes at idle.
* `directed_shutdown_stage_resume_and_latch`
  (`odin/video_host/directed_test.odin`) — composer already closed:
  Busy unbind (panel busy) holds stage 1 with the binding intact;
  the resume turn completes the unbind at stage 2 without
  re-closing; a latched `.Paint` destruction error returns
  verbatim with no stage advance.
* `directed_outcome_across_lifecycle`
  (`odin/video_host/directed_test.odin`) — pre-admission
  Invalid/zero on progress and outcome; invalidated token
  Stale/zero with first host error kept; recursive admission
  Busy/zero; after Done progress Stale/zero while `outcome`
  preserves timeout, first failure (`.Gpu`) and host error; copied
  host reads Invalid.

No shell was run in this step; compilation and all executable
results remain pending the separate Riela verify step.
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Twelfth test-writing pass (review-repair audit)

New `odin/video_host/pass12_test.odin` (package `video_host`,
reusing the `rv_*` fabricators, `directed_attach` patterns and the
in-package zero-budget `Indep_Fail_Allocator`; no production file
modified). The implement step's directed additions
(`ordered_early_completion_and_pairing`,
`ordered_service_offer_validation`,
`directed_shutdown_stage_resume_and_latch`,
`directed_outcome_across_lifecycle`) were audited by inspection
against `rich_editor/ordered.odin` (pairing record, `SLOT_OK`
early-terminal join in `consume_disposition`, fail-closed duplicate
and mismatched dispositions, service-offer freshness drop) and
`video_host/{host,adapter}.odin` (`progress_window` Stale/Invalid
paths, shutdown stage resume) and align with production; this pass
adds the remaining independent backstops:

* `numerical_update_live_vetoes_retirement_p12` — Edit/Seek/Resize
  movement on a terminally succeeded host moves the decisions
  counters by exactly one event step (caller jumps to 59/70 tracked
  on the live fields only), leaves the machine non-fresh, and the
  verified retirement releases once unpublished with no error.
* `counterexample_unverified_report_deviations_p12` — all six
  single-axis report deviations (unaccepted, report command, batch
  host/command/target, pass serial) × three sticky values refuse
  with the decisions state identical, ticket occupied, zero
  releases and the sticky (or freshly latched Paint) preserved;
  a verified-but-unretired report preserves even a None sticky.
* `allocation_failure_update_live_and_shutdown_guards_p12` —
  update_live coupling plus `ad_shutdown_internal` nil,
  uninitialised (latched error untouched), finished-stage and
  latched-error outcomes under the zero-budget allocator, 0
  attempts.
* `ownership_progress_final_valid_requires_done_p12` — with
  `final_valid` set but the continuation not done, `outcome` stays
  verbatim while `progress` falls through to Invalid/zero; after
  done `progress` reports Stale/zero with the first host error
  preserved while `outcome` still returns the stored copy, copies
  are independent, and a copied host reads Invalid on both
  surfaces.
* `replay_unverified_refusal_then_second_episode_p12` — an
  unverified refusal latches Paint, the verified retirement then
  releases unpublished with Paint preserved, and episode 2 with
  the sticky cleared publishes (2 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
and `design.md` and audited by inspection against the production
signatures in `observe.odin`/`adapter.odin`/`host.odin`. No shell
was run in this step, so compilation and all executable results
remain pending the separate Riela verify step. No production file
was modified in this step; `design.md`, `proofs/VideoHost.lean`,
and `host.qnt` are untouched.

## Thirteenth test-writing pass (after the retry-13 consumer repair)

The latest verify log
(`.raven/video-host-verify.log`,
exit 1) passed Lean (76 theorems, axiom audit ok), Quint check,
the consumer dependency closure, `odin test odin/video_host`
(100 tests) and every baseline suite in `none` mode, then stopped
at the first offscreen consumer run with `VIDEO_HOST_CONSUMER_FAIL
poster pixel must be magenta, got [20, 14, 10, 255]`. The
implement step repaired the consumer only (the video element now
carries `poster = {true, poster_path}` at
`consumer/main.odin:581` and the thumbnail is registered under
that exact poster path at `consumer/main.odin:596`; audited
present by inspection in this pass). That trial lives in the
separate consumer `main` package and can only be exercised by
the verify step's offscreen/live consumer invocations, so no
in-package regression can cover it; this pass adds the remaining
independent backstops in `pass13_test.odin` (package `video_host`,
reusing the `rv_*` fabricators and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `numerical_finish_retired_transfer_outcome_axis_p13` — the
  failed-transfer error axis across terminal outcomes with no
  sticky and an Ok report: `.Paint` is synthesised only on
  `Succeeded`; `Discarded` and `Failed` retire exactly once
  unpublished preserving no error (the direct-call axis; in the
  production flow `Terminal_Error` latches `.GPU` beforehand,
  pinned in pass10).
* `allocation_failure_transfer_outcome_axis_p13` — the
  discarded/failed/succeeded transfer rows under the zero-budget
  allocator: exact results, 0 allocation attempts.
* `counterexample_length6_full_alphabet_counts_p13` — every
  length-6 sequence over the full Lean fact alphabet (6^6 per
  start phase, all eight phases including identity `Idle`)
  against the literal-table oracle fold: releases bounded at one
  (zero from Idle/Gone), publications never exceed releases,
  with release, publication and release-without-publication
  witnesses.
* `ownership_interleaved_hosts_retire_independent_p13` — a
  transfer-failed host and an exact host retire interleaved at
  the production seam: the first releases unpublished with
  `.Paint` preserved while the second's ticket, key, phase,
  sticky and last record stay intact, then the second publishes
  once with no error.
* `replay_three_episodes_exact_state_p13` — whole-`State`
  literals over three episodes on one machine: discarded/drained
  (outcome 4, `seq == submitted + 1`), a second episode reusing
  `seq` 1 whose seek between submit and success makes the drain
  release unpublished, and a third episode after an edit that
  re-saves the grown counters and publishes exactly once (3
  releases total); global ops carry junk callback keys (999/5).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
and the production signatures in `observe.odin` and audited by
inspection (including the `Error.None == 0` zero-host assumption
in `rich_editor/panel.odin`). No shell was run in this step, so
compilation and all executable results remain pending the
separate Riela verify step (100 existing tests plus these 5 new
tests = 105). No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Fourteenth test-writing pass (after the retry-14 progress repair)

The latest verify log
(`.raven/video-host-verify.log`,
exit 1) passed Lean (76 theorems, axiom audit ok), Quint check,
the consumer dependency closure and the activation-helper build,
then stopped at `odin test odin/video_host` with the sole
compiler error `'pb' declared but not used` in
`pass13_test.odin`. The implement step removed that import
(audited present by inspection here) and aligned `progress` with
the review: `host.odin` `progress` now delegates to
`rich_editor.progress_window`, reporting `Stale` with a zero
result after Done while `outcome` keeps returning the pinned
final copy; the two older tests pinning the former
progress-after-Done behavior were updated in
`independent_test.odin` and `pass12_test.odin`. Those tests set
the continuation outcome equal to the final outcome, so they
cannot tell which stored copy a regression returns. This pass
adds `pass14_test.odin` (package `video_host`, reusing the
in-package zero-budget `Indep_Fail_Allocator`; no production
file modified), keeping the two sources divergent in every row:

* `numerical_progress_after_done_matrix_p14` — all 24
  timed_out × failure × continuation-host_err × final_valid
  combinations: progress is Stale/zero carrying the continuation
  host_err, installs nothing, and is stable on repetition;
  outcome returns the divergent pinned copy iff final_valid,
  else the continuation outcome.
* `counterexample_progress_sources_p14` — all 128 done ×
  admitted × final_valid × continuation-status × timed_out ×
  host_err combinations (owner stays zero): progress is
  Stale-after-Done, Stale-for-admitted-zero-owner, or
  Invalid-before-admission with the continuation error source
  pinned against a divergent sentinel; outcome follows
  final_valid, then done||admitted, then Invalid.
* `allocation_failure_progress_outcome_p14` — done/Stale,
  admitted-zero-owner, nil, copied and zero hosts on both
  surfaces under the zero-budget allocator: exact results,
  0 allocation attempts, stored outcomes unchanged.
* `ownership_progress_outcome_divergent_copies_p14` — mutating
  every field of returned progress/outcome copies never
  disturbs either stored copy; copied-host Invalid reads leave
  the original readable.
* `replay_progress_outcome_lifecycle_p14` — exact read values
  over one host's lifecycle: unadmitted Invalid, admitted
  zero-owner Stale, a divergent pinned copy taking over only
  `outcome`, Done making progress Stale/zero with the clean
  continuation error while `outcome` still returns the pinned
  copy, identically on repetition.

Oracles are hand-derived from `host.odin` (`progress` at line
229, `outcome` at line 250) and `rich_editor/ordered.odin`
(`progress_window`/`window_outcome`) and audited by inspection
against those signatures. No shell was run in this step, so
compilation and all executable results remain pending the
separate Riela verify step (105 existing tests plus these 5 new
tests = 110). No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Fifteenth test-writing pass (after the retry-15 consumer repair)

The latest implement repair removed the occluder trial's
`Scroll{dy=-10000}` in `consumer/main.odin` (the scroll pushed the
video slot above the frame, so the content check sampled 0/0
pixels) and replaced it with an on-screen slot assertion. That
trial lives in the separate consumer `main` package and is
exercised only by the verify step's offscreen/live consumer
invocations, so no in-package regression can cover it; this pass
adds `pass15_test.odin` (package `video_host`, reusing the `rv_*`
fabricators, `directed_attach` and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `counterexample_length7_mixed_live_flags_p15` — every length-7
  sequence over a four-symbol mixed alphabet (exact Success; exact
  Drained with exact live; exact Drained with stale live; stale-
  supplied Drained) from every start phase against the oracle
  folds: releases bounded at one (zero from Idle/Gone),
  publications never exceed releases, with release, publication
  and release-without-publication witnesses.
* `replay_closing_recording_global_ops_p15` — whole-State trace:
  close while Recording freezes Edit/Seek/Resize and further
  Begin/Close state-identical, authorize under closing latches
  the veto without advancing, a pre-terminal drain is refused
  state-identical, and discard/drain release exactly once
  unpublished (outcome 4, closing never clears).
* `numerical_drive_encode_guard_matrix_p15` — the `drive_encode`
  guard matrix on a genuinely attached host in production guard
  order: unattached/nil command or pass Invalid, host/panel busy
  Busy, uninitialised/closed composer or nil renderer Closed,
  occupied or decisions-active attempt Busy, saturated offscreen
  incarnation Overflow with the counter unchanged, and a
  non-current unfocused panel Stale; every refusal returns the
  zero ticket and installs nothing.
* `allocation_failure_drive_encode_guards_p15` — the same attached
  guard rows (nil command, busy, panel busy, uninitialised
  composer, occupied attempt) plus busy `drive_authorize`/
  `drive_observe` under the zero-budget allocator: exact results,
  0 allocation attempts, decisions still Idle.
* `ownership_ad_observe_stale_ticket_p15` — the internal entry
  refuses a wrong ticket, a ticketless host and a nil host with
  Stale before `update_live`, leaving decisions, live counters,
  last record, occupancy and sticky identical; the wrapper passes
  Stale through for a genuine host but refuses nil/copied hosts
  with Invalid, while the internal entry on a copied host with
  the exact ticket reaches the Discard phase gate (Invalid from
  Succeeded) with decisions identical and the original untouched.

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`,
`rich_editor/ordered.odin` and the production signatures in
`host.odin`/`observe.odin`/`adapter.odin` and audited by
inspection against them. No shell was run in this step, so
compilation and all executable results remain pending the separate
Riela verify step (110 existing tests plus these 5 new
tests = 115). No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Sixteenth test-writing pass (after the retry-16 phase-gate repair)

The retry-16 verify log (`.raven/video-host-verify.log`, exit 1,
115 tests, 1 failed) passed Lean, Quint check and the consumer
dependency closure, then failed only
`ownership_ad_observe_stale_ticket_p15`: the internal entry on a
copied host with the exact ticket reached the Discard phase gate
from `Succeeded` and refused `.Invalid`, but `update_live` had
already run — decisions counters moved 55/66/22 to 56/67/23 and
the live counters were rotated to 66/22/55 (the surface/layout/
damage arguments). The implement step moved the per-kind phase
gate in [observe.odin](odin/video_host/observe.odin:151)
to immediately after the ticket check and before `update_live`.
This pass adds `pass16_test.odin` (package `video_host`, reusing
the `rv_*` fabricators, `p10_rewind` and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `ownership_phase_gate_refusals_pure_p16` — the retry-16
  regression, exhaustive: a literal 6×8 allowed table (10 allowed
  cells, 38 refused) over the five `Observe_Kind` values plus an
  unknown kind (99) × all eight phases. Every refusal uses moved
  distinct counters (surface 9001, layout 9002, damage 9003), a
  preset `.GPU` sticky and `media.closing` on even phases, and
  asserts `.Invalid`, unpublished/unretired, and decisions, live
  counters, last record, ticket, sticky, transfer/terminal
  markers and both closing flags byte-identical.
* `numerical_phase_gate_allowed_updates_live_p16` — positive
  controls proving the gate does not suppress allowed rows: five
  pass10-pinned downstream rows (Discard@Recording with layout/
  surface moved, Submitted@Uncertain with damage moved,
  Terminal_Error@Submitted, Retry@Discarded, Retry@Succeeded)
  still run `update_live` (exact counter bumps: Edit 55/66→56/67,
  Seek 66→67, Resize 22→23) before the unverified-report refusal.
* `counterexample_length6_global_ops_p16` — every length-6
  sequence over {Edit, Seek, Resize, Close, Drained} from
  Succeeded, Discarded and Failed starts against an independent
  oracle fold for the global counters and the Quint published
  pulse: releases/publications bounded at one, publishing,
  release-without-publication and post-close frozen-counter
  witnesses all present.
* `allocation_failure_phase_gate_p16` — seven representative
  refusals (one per kind, unknown kind, Retry@Gone) with moved
  counters under the zero-budget allocator: exact `.Invalid`
  purity, 0 allocation attempts.
* `replay_impossible_discard_then_publish_p16` — whole-State
  trace: the impossible Discard is refused state-identical at
  the decisions level and at the host seam, neither refusal
  vetoes the later exact `finish_retired` publication to the
  Gone literal (releases 1, outcome 5), and the retired ticket
  is then `.Stale` and pure.

Oracles are hand-derived from `observe.odin`, `adapter.odin`
(`update_live`), `host.qnt` and the pass10 zero-composer rows and
audited by inspection against the production signatures. No shell
was run in this step, so compilation and all executable results
remain pending the separate Riela verify step (115 existing tests
plus these 5 new tests = 120). No production file was modified in
this step; `design.md`, `proofs/VideoHost.lean` and `host.qnt`
are untouched.

## Seventeenth test-writing pass (after the retry-17 consumer repair)

The latest implement repair was consumer-only in
`consumer/main.odin`: the occluder trial moved to right after
repeated placement (before reveal scrolling pushed the main slot
above the viewport, where `raw_media` excludes it), a new
`scroll_to_top` helper made the cut-clip and negative-origin
trials deterministic regardless of reveal scroll, and the
negative-origin shift grew from 160pt to 320pt. That geometry
lives in the separate consumer `main` package and is exercised
only by the verify step's offscreen/live consumer invocations, so
no in-package regression can cover it; this pass adds
`pass17_test.odin` (package `video_host`, reusing the `rv_*`
fabricators and the in-package zero-budget `Indep_Fail_Allocator`;
no production file modified):

* `numerical_direct_terminal_stamps_p17` — direct Success/Failure
  from Uncertain for both transfer flags: `submitted == seq`
  (1) stamped from the callback flag, whole-`State` literals
  with the veto latched exactly on a lost transfer and
  `outcome` 5/6.
* `counterexample_length9_success_drain_p17` — every length-9
  sequence over {exact Success; exact Drained with exact live;
  exact Drained with stale live} from every start phase against
  the oracle folds: releases bounded at one (zero from
  Idle/Gone), publications never exceed releases, with release,
  publication and release-without-publication witnesses.
* `ownership_phase_gate_refusal_interleaved_p17` — a
  phase-impossible Discard with moved distinct counters on one
  succeeded host is pure (decisions, live counters, ticket) and
  leaves an interleaved succeeded host's decisions, ticket, key,
  live counters, phase, releases and sticky fully intact; the
  second host then publishes while the first stays occupied,
  and the first publishes afterwards to the Gone literal.
* `allocation_failure_refusal_then_publish_p17` — the same
  moved-counter refusal on one host and an exact publishing
  `finish_retired` on another under the zero-budget allocator:
  exact `.Invalid` purity, publication to the Gone literal,
  0 allocation attempts.
* `replay_bad_submit_token_then_rebegin_p17` — whole-`State`
  trace: Submit with `good=false` loses the token, the later
  good Success takes the stored false token, the drain releases
  exactly once unpublished with the veto latched, and a fresh
  Begin (seq = submitted + 1 = 2) clears veto/token/outcome so
  the second episode publishes (2 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
applyEvent and the production signatures in `observe.odin` and
audited by inspection against them. No shell was run in this
step, so compilation and all executable results remain pending
the separate Riela verify step (120 existing tests plus these 5
new tests = 125). No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Eighteenth test-writing pass (after the retry-18 consumer repair)

The eighteenth verify log
(`.raven/video-host-verify.log`,
exit 1) passed Lean (76 theorems, axiom audit ok), Quint check,
the consumer dependency closure, `odin test odin/video_host`
(125 tests) and every baseline suite in `none` mode, then stopped
at the consumer build with the sole error
`'main_pre' declared but not used` in `consumer/main.odin`. The
implement step discarded that rect
(`_, mpre_ok := slot_of(...)`) with the liveness assertion
unchanged. That build error lives in the separate consumer
`main` package and is exercised only by the verify step's
consumer invocations, so no in-package regression can cover it;
this pass adds `pass18_test.odin` (package `video_host`, reusing
the `rv_*` fabricators and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `numerical_bad_begin_veto_p18` — Begin with `good=false`
  latches the veto at episode creation: Authorize is refused
  state-identical, discard/drain releases exactly once
  unpublished (outcome 4), and a fresh good Begin clears the
  veto so the reusing-`seq` episode publishes exactly once
  (whole-`State` literals throughout).
* `counterexample_length8_error_drain_mixed_p18` — every
  length-8 sequence over {exact Error; exact Drained with exact
  live; exact Drained with stale live; stale-supplied Error}
  from every start phase against the oracle folds: releases
  bounded at one (zero from Idle/Gone), publications never
  exceed releases, with release, publication and
  release-without-publication witnesses.
* `ownership_pinned_retirement_refused_p18` — a pinned
  succeeded host refuses `finish_retired` (Fault/Quarantine
  latch the veto, ticket stays occupied, no release, Paint
  preserved) while an interleaved succeeded host stays intact
  and then publishes to the Gone literal; the pinned host
  remains occupied.
* `allocation_failure_pinned_refusal_then_publish_p18` — the
  same pinned refusal and an exact publishing retirement on
  another host under the zero-budget allocator: exact Paint
  refusal with veto latched, publication to the Gone literal,
  0 allocation attempts.
* `replay_fault_between_authorize_and_success_p18` —
  whole-`State` trace: Fault in Uncertain latches the veto,
  the later good direct Success holds the token but drains
  exactly once unpublished, and a fresh Begin
  (`seq = submitted + 1 = 2`) clears veto/token/outcome so
  the second episode publishes (2 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
applyEvent and the production signatures in `observe.odin` and
audited by inspection against them. No shell was run in this
step, so compilation and all executable results remain pending
the separate Riela verify step (125 existing tests plus these 5
new tests = 130). No production file was modified in this step;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Nineteenth test-writing pass (after the retry-19 repairs)

The nineteenth verify log
(`.raven/video-host-verify.log`,
exit 1, evidence directory `video-host.6mxmu8d5`) passed Lean
(76 theorems, axiom audit ok), Quint check, the consumer
dependency closure, `odin test odin/video_host` (130 tests) and
every baseline suite in `none` mode, then stopped at the first
offscreen consumer run with `VIDEO_HOST_CONSUMER_FAIL pb upload
balance 0/0`. The implement step repaired the consumer check
only (upload leases are the checked copy path for sources
without an IOSurface; the AVFoundation frames here take the
zero-copy wrapper path, so balance is required without a nonzero
floor, with the input/command/wrapper nonzero floors kept) and
tightened one production edge in `host.odin`: `close` now rejects
a copied host before the `closed_ok` idempotence return, so a
copy inheriting a successfully closed original's flag is
`.Invalid`, never a silent `.None`. The upload-balance check
lives in the separate consumer `main` package and is exercised
only by the verify step's offscreen/live consumer invocations,
so no in-package regression can cover it; the copied-host edge
had no distinguishing in-package test either (the existing
copied-host case in `directed_test.odin` copies a host whose
`closed_ok` is still false, which cannot observe the gate
order). This pass adds `pass19_test.odin` (package `video_host`,
reusing the `rv_*` fabricators and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `ownership_copied_closed_ok_close_p19` — the retry-19
  regression: a copy of a genuinely closed original (inherited
  `closed_ok == true`) refuses `close` with `.Invalid` twice,
  flags and `self` identity untouched on both hosts; a copied
  host with `closed_ok == false` is likewise `.Invalid`; the
  genuine closed original still returns `.None` idempotently;
  a zero host is a pure `.None` no-op twice (decisions state
  zero preserved) and nil is `.None`.
* `numerical_close_acceptance_matrix_p19` — Close is accepted
  exactly once for all eight (serial, mismatch, good)
  combinations from a fresh initial state (junk keys ignored,
  counters untouched, freshness lost), a sequential run of all
  eight accepts exactly one, and from a literal terminal
  `Succeeded` state Close moves only the closing flag with a
  second Close state-identical.
* `counterexample_length9_stale_supplied_drain_p19` — every
  length-9 sequence over {exact Success; exact Drained with
  exact live; stale-supplied Drained with exact live} from
  every start phase against the oracle folds: releases bounded
  at one (zero from Idle/Gone), publications never exceed
  releases, with release, publication and
  release-without-publication witnesses.
* `allocation_failure_copied_close_p19` — the copied-closed,
  copied-open, genuine-closed, zero-host and nil close matrix
  under the zero-budget allocator: exact `.Invalid`/`.None`
  results, flags and identities unchanged, 0 allocation
  attempts.
* `replay_close_then_fault_then_drain_p19` — whole-`State`
  trace: Close (junk key) between terminal Success and Drained
  moves only `closing`, an exact-serial Fault still latches
  the veto, the drain releases exactly once unpublished
  (outcome 5, token held), and Edit/Begin under closing are
  refused state-identical.

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
applyEvent and the production signatures in
`host.odin`/`decisions.odin` and audited by inspection against
them. No shell was run in this step, so compilation and all
executable results remain pending the separate Riela verify step
(130 existing tests plus these 5 new tests = 135). No production
file was modified in this step; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Twentieth test-writing pass (after the retry-20 live repair)

The twentieth verify log
(`.raven/video-host-verify.log`,
exit 1, evidence directory `video-host.p1_leoas`) passed Lean
(76 theorems, axiom audit ok), Quint check, the consumer
dependency closure, `odin test odin/video_host` (135 tests) and
every baseline suite in both compiler modes, the offscreen
consumer in both modes, and the `none`-mode supervised live run
(`VIDEO_HOST_WINDOW_OK first=3 second=0 submitted=9 finished=9
failed=0 detached=1`), then stopped at the `speed`-mode live run
with `VIDEO_HOST_CONSUMER_FAIL live seek must carry a new
request_gen first=2 second=2`. The implement step repaired
`consumer/main.odin` only (`live_service` now promotes the first
stamp only from a stable `Paused`/`Ended` display and the second
only after an actually issued seek, while stable, on a distinct
slot, with `request_gen != first_req`). That promotion logic
lives in the separate consumer `main` package and is exercised
only by the verify step's supervised live invocations, so no
in-package regression can cover it directly; the production seam
it depends on is full `Display_Stamp` identity in
`copy_published` (`observe.odin`), where the eighth-pass test
varied sequence and slot but never the `request_gen` or
`binding_gen` axes distinguishing a free-running play frame from
a seek job. This pass adds `pass20_test.odin` (package
`video_host`, reusing the `rv_*` fabricators, `indep_key` /
`indep_oracle_counts` and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified):

* `numerical_stamp_identity_axes_p20` — flipping exactly one
  identity axis of the issued stamp (session, binding_gen,
  request_gen, sequence, slot, and wrapped-zero request_gen
  against a maximum-u64 frozen stamp) blocks `copy_published`;
  the exact stamps copy (including at maximum `request_gen`);
  two decoded places under the same `request_gen` on distinct
  slots both copy in frozen order, pinning that distinct slots
  alone are not evidence of a new job.
* `counterexample_length10_success_drain_stale_live_p20` — every
  length-10 sequence over {exact Success; exact Drained with
  exact live; exact Drained with stale live} from every start
  phase against the oracle folds: releases bounded at one (zero
  from Idle/Gone), publications never exceed releases, with
  release, publication and release-without-publication witnesses.
* `ownership_seek_request_gen_identity_p20` — the retry-20
  regression at the production seam: a frozen place bearing the
  play job's `request_gen` (2) does not copy against the seek
  job's issued stamp (3) with session/binding/sequence/slot all
  matching; re-freezing under the seek stamp copies with
  `request_gen` 3; an interleaved host's exact publication is
  untouched throughout.
* `allocation_failure_stamp_identity_p20` — the exact-copy,
  seek-issued refusal and re-frozen copy rows under the
  zero-budget allocator: exact counts and `request_gen` 3,
  0 allocation attempts.
* `replay_seeks_between_success_and_drain_p20` — whole-`State`
  trace: two Seek steps and a Resize (junk keys) between terminal
  Success and Drained move damage 1->3 and surface 1->2, so the
  drain releases exactly once unpublished; a fresh Begin
  re-saves the grown counters and the second episode publishes
  (2 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`, `host.qnt`
applyEvent and the production signatures in
`observe.odin`/`decisions.odin` and audited by inspection against
them. No shell was run in this step, so compilation and all
executable results remain pending the separate Riela verify step
(135 existing tests plus these 5 new tests = 140). No production
file was modified in this step; `design.md`, `proofs/VideoHost.lean`,
and `host.qnt` are untouched.

## Twenty-first test-writing pass (after the retry-21 live repair)

The twenty-first verify log
(`.raven/video-host-verify.log`,
exit 1, evidence directory `video-host.ep2l_7t9`) passed Lean
(76 theorems, axiom audit ok), Quint check, the consumer
dependency closure, `odin test odin/video_host` (140 tests) and
every baseline suite, and the offscreen consumer, then stopped
at the first supervised live run with `VIDEO_HOST_CONSUMER_FAIL
live seek must carry a new request_gen first=0 second=0`. Both
generations at their zero defaults show neither stamp was
promoted: the retry-20 repair in `consumer/main.odin` gated
first-stamp promotion on the offered state being
`Paused`/`Ended`, starving recording whenever the pause toggle
had not landed, and one shared 100-issue budget at 10-tick
spacing could be spent across all three phases. The implement
step repaired `consumer/main.odin` only: the first published
stamp is recorded directly (publication only occurs for a
copy-stable stamp), the second still requires an issued seek, a
distinct slot and a new `request_gen` in the same session, play/
pause/seek re-issues have separate 300-attempt budgets at
5-tick spacing, Downs are never offered outside the effective
clip (validation would fail the host with `.Invalid`), the
`live_main` progress loop no longer expires before the tick
deadline, and a missing-promotion exit prints one separate
`VIDEO_HOST_LIVE_DIAG` line before failing. That promotion
logic lives in the consumer `main` package and is exercised
only by the verify step's supervised live invocations, so no
in-package regression can cover it directly; the production
seam it depends on (full `Display_Stamp` identity in
`copy_published`, including `request_gen`) remains pinned by
the pass20 tests. No new test was warranted this pass: the
failure mode is consumer-side timing/clip geometry, not a
production decision, and every assertion in
`odin/video_host/consumer/main.odin` is unchanged or stricter.
No shell was run in this step, so compilation and all
executable results remain pending the separate Riela verify
step (140 tests). No production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Twenty-second test-writing pass (after the retry-21 live repair)

Re-audit of the twenty-first pass conclusion above ("no new
test was warranted"): that judgment covered the consumer
promotion logic only. The production seam it depends on —
`copy_published` in `observe.odin` — still had unpinned
behavior directly adjacent to the `first=0 second=0` failure:
an exact stamp with a legitimately zero axis, one issued
receipt satisfying two frozen places, value-copy/revocation
semantics on re-copy, and a quarantine-pinned replay. This
pass adds `pass21_test.odin` (package `video_host`; the file
suffix follows the retry-21 failure it answers) with five
tests, reusing `Indep_Fail_Allocator` and the `State` literal
style of the earlier passes. No production file was modified:

* `numerical_stamp_zero_axes_exact_copy_p21` — an exact issued
  stamp copies with any single axis zero except session:
  binding/request/sequence/slot at 0 each copy (a published
  `request_gen` of exactly 0, with session 7, is pinned as
  legitimate evidence — the zero defaults in a consumer log
  line are not by themselves proof that no publication
  occurred); session 0 and the all-zero stamp never copy; the
  all-maximum stamp copies; a non-decoded exact place never
  copies.
* `counterexample_copy_eligibility_exhaustive_p21` — all 36
  two-place configurations over six place variants (decoded
  matching issued0/issued1/neither, non-decoded matching,
  decoded zero-session, decoded all-zero) against an
  independent eligibility restatement from `design.md`:
  published entries are exactly the eligible places in frozen
  order, with count-0/1/2 witnesses; plus the named case of
  one issued receipt satisfying two places bearing its stamp
  (two copies, identical stamps, frozen order).
* `allocation_failure_stamp_zero_axes_p21` — the exact
  request_gen-0 copy, zero-session refusal, duplicate-stamp
  double copy and receipt-revocation rows under the
  zero-budget allocator: exact counts, stale entries zeroed
  on revocation, 0 allocation attempts.
* `ownership_copy_published_value_copy_and_revocation_p21` —
  published entries are value copies (mutating frozen id/slot/
  incarnation/decoded/stamp and the issued receipt after the
  copy changes nothing published); revoking the receipt and
  re-copying clears count and entries; an interleaved second
  host's publication is untouched in both directions;
  `frozen_count == 0` re-copy clears the count.
* `replay_quarantine_before_drain_blocks_episode_p21` —
  whole-`State` trace: a fresh, successful, token-holding
  episode is quarantined (pin + veto, freshness intact), the
  exact Drained is refused state-identical, a fresh Begin is
  refused while the pinned episode is active, and Close does
  not unpin — zero releases, no publication.

Oracles are hand-derived from `proofs/VideoHost.lean`,
`host.qnt` applyEvent, `design.md`, and the production
signatures in `observe.odin`/`decisions.odin`, audited by
inspection against them. No shell was run in this step, so
compilation and all executable results remain pending the
separate Riela verify step (140 existing tests plus these 5
new tests = 145). `design.md`, `proofs/VideoHost.lean`, and
`host.qnt` are untouched.

## Twenty-third test-writing pass (after the retry-22 live repair)

The twenty-second verify log (`.raven/video-host-verify.log`,
exit 1, evidence directory `video-host.n35q4i07`) passed Lean
(76 theorems, axiom audit ok), Quint check, the consumer
dependency closure, `odin test odin/video_host` (145 tests) and
every baseline suite in both compiler modes, both offscreen
consumer runs (`VIDEO_HOST_CONSUMER_OK`), and the `none`-mode
supervised live run (`VIDEO_HOST_WINDOW_OK first=0 second=3
submitted=9 finished=9 failed=0 detached=1`), then stopped at
the `speed`-mode live run with `VIDEO_HOST_LIVE_DIAG
ticks=2001 focused=22 rec=1998 publishes=1970 play=1 pause=0
seek=0 last_state=5 seek_issued=false have_first=true
have_second=false` and `VIDEO_HOST_CONSUMER_FAIL live distinct
stamps first=0 second=0 have=true/false`. The implement step
repaired `consumer/main.odin` only: the tick-count close
deadline became monotonic `core:time` deadlines (40s absolute,
25s from first focus, inside the supervisor's 60s budget),
because service ticks arrive unfocused on the 20ms timer; the
live fixture became 20 frames at 100ms spacing (2000ms) instead
of 400ms, so the single landed play Down cannot run playback to
Ended before pause/seek lands (design §27 sufficiently-long
clip; seek mapping 0.75 -> slot 15, 0.25 -> slot 5); and Down
re-issue spacing dropped from 5 ticks to 2. That timing,
deadline and fixture logic lives in the separate consumer
`main` package and is exercised only by the verify step's
supervised `--live` invocations, so no in-package regression can
cover it directly; every consumer assertion is unchanged or
stricter. This pass adds `pass22_test.odin` (package
`video_host`, reusing `indep_key`/`indep_flip`/`indep_oracle_counts`
and the in-package zero-budget `Indep_Fail_Allocator`; no
production file modified) pinning the production decision rows
the live play -> pause -> seek protocol depends on that no
earlier pass enumerated exhaustively:

* `numerical_authorize_matrix_p22` — the Authorize matrix from
  Recording over veto × good × fresh (exact counters, moved
  damage/surface, closing): advance to Uncertain only for
  good && fresh with no veto; otherwise the veto latches and
  the phase stays Recording; with the veto already latched,
  and for stale-serial/nonzero-mismatch calls, Authorize is
  refused state-identical. Whole-State literals.
* `counterexample_length8_success_error_drain_p22` — every
  length-8 sequence over {exact Success; exact Error; exact
  Drained with exact live; exact Drained with stale live} from
  every start phase against the oracle folds: releases bounded
  at one (zero from Idle/Gone), publications never exceed
  releases, with release, publication and
  release-without-publication (through Failed) witnesses.
* `allocation_failure_authorize_and_global_ops_p22` — the
  Authorize advance/veto rows plus Edit/Seek/Resize/Close
  global ops under the zero-budget allocator: exact accepted
  flags and counter/flag results, 0 allocation attempts.
* `ownership_global_ops_closing_matrix_p22` — Edit/Seek/Resize
  (junk callback keys) from every phase × closing on/off (48
  cases): accepted iff not closing, moving exactly
  layout+damage / damage / surface by one, never publishing,
  all other fields preserved; refused state-identical under
  closing.
* `replay_submit_bad_transfer_then_drain_p22` — whole-`State`
  trace: Submit with `good=false` stamps `submitted == seq`,
  drops the token and latches the veto; the following Success
  with `good=true` still ends tokenless (a Submitted terminal
  transfers the stored token, not the callback flag), so the
  fresh drain releases exactly once unpublished; episode 2
  with a held transfer then publishes exactly once
  (2 releases total, serial/seq 2).

Oracles are hand-derived from `proofs/VideoHost.lean`,
`host.qnt` applyEvent and the production signatures in
`decisions/decisions.odin`, audited by inspection against them
(including the retry-22 consumer repairs at
`consumer/main.odin:388`). No shell was run in this step, so
compilation and all executable results remain pending the
separate Riela verify step (145 existing tests plus these 5
new tests = 150), which must also rerun both supervised
`--live` invocations. No production file was modified;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Twenty-fourth test-writing pass (after the attempt-23 compile repair)

The attempt-23 verify run stopped at `odin test odin/video_host`
with the unhandled-switch compile error in `pass22_test.odin`
(an indexed `d.Op` does not narrow to the three array members);
the implement step fixed that one line to `#partial switch`
with the empty fallthrough and all whole-`State` assertions
unchanged, and no production file was modified. The retry-22
live-consumer repairs (monotonic 40s/25s deadlines, 2000ms
fixture, 2-tick re-issue spacing in `consumer/main.odin`) are
in the separate consumer `main` package and remain pending
the verify step's supervised `--live` invocations, so no
in-package regression can cover that timing directly. This
pass adds `pass23_test.odin` (package `video_host`, reusing
`indep_key`/`indep_oracle_counts` and the in-package
zero-budget `Indep_Fail_Allocator`; no production file
modified) pinning production decision rows no earlier pass
enumerated exhaustively as whole-`State` matrices:

* `numerical_fault_quarantine_phase_matrix_p23` — Fault
  (both good values) latches only veto in phases 2..6 and is
  refused state-identical in Idle/Recording/Gone; Quarantine
  latches pinned+veto only in phases 4..6 and is refused
  otherwise. Whole-`State` literals for all eight phases.
* `counterexample_length8_token_flag_drain_p23` — every
  length-8 sequence over {exact Abandon; exact Success; exact
  Drained with token held; exact Drained with token lost}
  from every start phase against the oracle folds: the fourth
  symbol isolates the publication token gate at depth eight,
  releases bounded at one (zero from Idle/Gone), publications
  never exceed releases, with release, publication and
  release-without-publication witnesses.
* `allocation_failure_fault_quarantine_discard_p23` — a Fault
  latch in Submitted, a Quarantine latch in Succeeded, a
  Discard from Uncertain, and a refused Fault in Recording
  under the zero-budget allocator: exact whole-`State`
  results, 0 allocation attempts.
* `ownership_begin_phase_matrix_p23` — Begin over every
  phase × closing × good flag (64 cases, junk callback key):
  accepted iff inactive (Idle/Gone) and not closing, then
  serial/creates +1, `seq = submitted + 1` (8, overwriting
  junk 41), counters 12/13/14 saved, veto exactly on
  `good=false`, token/outcome cleared, all else preserved;
  every other case refused state-identical, never publishing.
* `replay_discard_recording_uncertain_then_publish_p23` —
  whole-`State` trace: Discard directly from Recording
  (submitted stays 0, outcome 4) drains unpublished; `seq` 1
  is reused, Discard from Uncertain drains with `good=false`
  (veto latched on the drain step) unpublished; the third
  episode stamps `submitted = 1` at Submit, holds the stored
  token through Success, and publishes exactly once
  (3 releases total).

Oracles are hand-derived from `proofs/VideoHost.lean`,
`host.qnt` applyEvent and the production signatures in
`decisions/decisions.odin`, audited by inspection against
them. No shell was run in this step, so compilation and all
executable results remain pending the separate Riela verify
step (150 existing tests plus these 5 new tests = 155), which
must also rerun both supervised `--live` invocations. No
production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Review round 2, group 4 additions

* `directed_fake_backend_live_guards` — real retained run over
  `window.Fake` with an offscreen native view: idle
  `bridge_caret`/`bridge_hit` answer through the production bridge;
  under `in_draw` both refuse with generation/layout unchanged;
  inside the service offer the busy guard holds (`window_geom_blocked`
  and `window_ordered_blocked` true, caret refused); `Continue`
  tick proceeds, `Close` tick stops the window in the same tick
  with the panel generation unchanged.
* `directed_validate_down_valid_clipped_occluded` — production
  `ordered_validate_down` walk: valid toggle hit, clipped-out hit
  (inside slot, outside published clip), occluded hit (later
  sibling rect covering the strip refused without fall-through,
  uncovered seek point still valid).
* `directed_reading_exclusions_zero_alloc` — counting-allocator
  zero-allocation assertions for both reading exclusions; detach
  re-clears every finite-session preflight condition.
* `directed_reading_session_succeeds_after_detach` — over the fake
  backend (new trailing `backend` parameter on
  `run_reading_session`, `window_force_focus` seam, gt-backed
  frame begin/commit wrappers): refused `Busy` while attached,
  then `Success` after detach with one handler dispatch.
* Live-guards test additionally invokes the actual
  `run_action`/`key_equivalent` bodies over a
  rich_editor-installed view class (`ordered_view_class` seam):
  dispatch at idle, suppression in-draw and under busy.
* Consumer occluder trial now fabricates real plan-rect overlap:
  foreground pixels win on the same command, covered toggle does
  not toggle, restored toggle does.

All executable results remain pending the separate Riela verify
step.

## Twenty-fifth test-writing pass (review round-2 seams)

The last complete verify log (`.raven/video-host-verify.log`,
evidence directory `video-host.npgluzg3`, exit 0) predates the
review round-2 implement repairs, so those production rows have
no executable evidence yet; the implement step's directed tests
pin them only pointwise (one Bound ticket, one stale resident,
the mismatched renderer). This pass adds `pass24_test.odin`
(package `video_host`, reusing `directed_attach` and the
in-package zero-budget `Indep_Fail_Allocator`; no production file
modified) pinning the same seams exhaustively:

* `numerical_retry_quarantine_matrix_p24` — `retry_quarantines`
  over all 23 `pb.Status` values × stages {None, Cleanup} ×
  ticket-phase pairs {Vacant, Ready, Bound}² (414 cases):
  quarantine iff both tickets are `.Vacant` and the status is not
  `.Pending` (exactly 44 witnesses); stage/accepted/retired do
  not enter the predicate.
* `counterexample_frozen_fresh_axes_p24` — `frozen_fresh` over
  genuinely matched fabricated residents (the zero-visual
  `visual_pack` restated in-test): both layouts, id, incarnation,
  request, pin, binding, closing, slot range and visual-pack
  axes each veto at count 1; `.Failed` still matches while
  `.Draining` does not; at count 2 either resident stale vetoes.
* `ownership_ad_resolve_fallback_matrix_p24` — `ad_resolve` on a
  matched non-decoded resident returns unselected chrome (poster
  flag only when present and content-visible, slot -1, no
  bridge); stale resident, request deviation and layout
  deviation each refuse with the zero placement.
* `ownership_unbind_renderer_matrix_p24` — `ordered_unbind`:
  nil host/renderer and unbound host `.Invalid`, matched
  renderer with no debt clears binding+renderer exactly once,
  pinned resident and open loan hold `.Busy` with the binding
  retained (mismatch row already in `directed_test.odin`).
* `allocation_failure_retry_seams_p24` — the predicate rows,
  bare-host `frozen_fresh` rows and a Pending-continue/Drained
  decisions walk under the zero-budget allocator: exact results,
  0 allocation attempts.
* `replay_retry_pending_then_quarantine_p24` — whole-`State`
  trace: a discarded episode's repeated Pending observations
  (exact/stale serial, mismatch, failed good) are refused
  state-identical before the single unpublished release; a
  second token-holding Succeeded episode faulted and
  quarantined refuses its Drained state-identical (releases
  stay 1).

Oracles are hand-derived from `design.md`,
`proofs/VideoHost.lean`, `host.qnt` and the production
signatures in `observe.odin`, `adapter.odin` and
`editor_video/ordered.odin` and audited by inspection against
them, including the round-2 directed tests in
`directed_test.odin`/`directed2_test.odin` (their seam point
signatures were re-checked against `rich_editor/ordered.odin`).
No shell was run in this step, so compilation and all executable
results remain pending the separate Riela verify step (167
existing tests plus these 6 new tests = 173), which must rerun
the full check set including both consumer modes and
`controls.py`. No production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Twenty-sixth test-writing pass (adapter mapping/gate seams)

The last complete verify log (`.raven/video-host-verify.log`)
stopped at the dependency-closure step on the retry-25 compile
errors (assignment-count mismatch in `window_force_focus` and the
`fake_renderer` signature), since repaired in the implement step;
the review round-2 adapter seams (`map_pb`/`map_painter`/
`map_report`, `live_key`, `report_verified`, `pass_ok_for`,
`find_frozen`, `update_live`) had only pointwise directed coverage.
This pass adds `pass25_test.odin` (package `video_host`, bare-host
fixtures plus the in-package zero-budget `Indep_Fail_Allocator`;
no production file modified, GPU-free) pinning them exhaustively:

* `numerical_map_pb_matrix_p25` — `map_pb` over all 23
  `pb.Status` values with the hand-derived grouping table
  (GPU 10 including the seven fall-through statuses, Invalid 5,
  Busy 2, one each of None/Closed/Layout/Overflow/Stale/Paint).
* `numerical_map_painter_report_precedence_p25` — `map_painter`
  over all 21 `rp.Error` values (Paint 8, Invalid 3, Busy 2,
  Overflow 2, six singletons), then `map_report` over
  painter × stage {None, Cleanup} × status {Ok, Stale, Pending}
  (126 cases): a non-None painter error wins in both stage
  branches, stage/Ok with no painter error is Paint, other
  statuses go through `map_pb`.
* `counterexample_live_key_substitution_p25` — `live_key`
  substitutes only layout/damage, preserving lifetime, surface,
  frame, batch and placements at 0 and `max(u64)` boundaries;
  the live surface never enters; zero host gives the zero key.
* `ownership_verified_pass_ok_find_frozen_p25` —
  `report_verified` vetoes on each axis (accepted, `Batch_Key`
  host/command/target/pass.serial, report command vs key command)
  with the zero record verifying only against a zero host;
  `pass_ok_for` passes exactly 1 of 8
  transfer × sticky × stage combinations; `find_frozen` searches
  only `frozen[:frozen_count]`.
* `allocation_failure_mapping_gates_p25` — the mapping rows,
  `live_key`, `report_verified`, `pass_ok_for` and `find_frozen`
  under the zero-budget allocator: exact results, 0 attempts.
* `replay_update_live_counter_walk_p25` — whole-`State` walk of
  `update_live` through the production decisions events:
  no movement identical; a layout jump fires Edit once
  (layout+1 and damage+1) however far it jumps and stays
  drifted on repeat; damage-only fires Seek; layout+damage
  fires Edit only; surface fires Resize; closing latches Close
  and refuses further movements while live counters rewrite.

Oracles are hand-derived from `design.md`,
`proofs/VideoHost.lean`, `host.qnt` and the production signatures
and groupings in `adapter.odin`/`observe.odin`, audited by
inspection against them. No shell was run in this step, so
compilation and all executable results remain pending the
separate Riela verify step (173 existing tests plus these 6 new
tests = 179), which must rerun the full check set including both
consumer modes and `controls.py`. No production file was
modified; `design.md`, `proofs/VideoHost.lean`, and `host.qnt`
are untouched.

## Twenty-seventh test-writing pass (after the retry-26 syntax repair)

The twenty-sixth verify run stopped at the `odin/video_host`
none-mode test compile with three `cont: re.Window_Continuation{}`
declaration syntax errors in `directed2_test.odin`; the implement
step changed those to zeroed declarations with no test-body change
(audited present by inspection here). That compile lives in the
package test build the verify step runs, so no in-package
regression can cover the syntax itself; this pass adds
`pass27_test.odin` (package `video_host`, reusing `directed_attach`
and the in-package zero-budget `Indep_Fail_Allocator`; no
production file modified) pinning seams with no direct test before:

* `numerical_drive_encode_precedence_overflow_p27` — guard
  precedence with several refusal conditions held at once
  (Invalid > busy Busy > Closed > occupied Busy > unfocused Stale
  > Overflow), plus the off_seq and off_rev saturation rows (only
  off_inc was pinned in pass15), all zero-ticket with counters
  unchanged.
* `counterexample_authorize_veto_axes_p27` —
  `ad_authorize_internal` had no direct test: each single freshness
  axis (caller metrics_stale, surface mismatch, ticket
  metrics_stale, panel metrics mismatch, panel busy, failed freeze,
  media closing, decisions closing, layout drift, stale frozen
  resident) vetoes `.Stale` with the veto latched, phase Recording,
  and preset sticky/last sentinels preserved; a revision-only
  metrics difference falls through to the exact-commit row
  (zero-composer Owner -> `.Invalid`, sticky/save_last written);
  wrong/absent ticket is `.Stale` and wrong phase `.Invalid`
  before `update_live`, with decisions and live counters identical;
  the wrapper refuses nil/copied hosts `.Invalid`.
* `allocation_failure_authorize_current_paint_p27` — the veto row,
  exact-commit row, exact `ad_current`, and `ad_paint`
  Poster-miss/default-stage/nil-encoder rows under the zero-budget
  allocator: exact results, 0 allocation attempts.
* `ownership_authority_snapshot_and_paint_p27` —
  `make_authority`/`ad_current` (previously untested directly):
  authority fields are value copies while the callback re-reads the
  live ticket; nil/copied user, wrong panel/host/layout/damage,
  either closing flag, layout beyond damage and a non-current panel
  each fail closed; `ad_snapshot` clears freeze state on a genuine
  host outside the busy pass and is a no-op for copied/nil hosts;
  `ad_paint` gates on panel busy, encoder, renderer and copied host.
* `replay_authorize_veto_episodes_p27` — whole-`State` trace over
  three veto episodes on one seam (metrics_stale, surface mismatch
  with live surface pre-tracked, layout drift through Edit), each
  drained exactly once unpublished at outcome 4 with serial/creates
  advancing and seq staying 1 (submitted never stamped).

Oracles are hand-derived from `host.qnt` applyEvent,
`proofs/VideoHost.lean`, `design.md` and the production guard order
in `host.odin`/`adapter.odin`, audited by inspection against the
production signatures, including a self-caught drift in the
surface-mismatch case (`update_live` would fire Resize unless the
live surface is pre-tracked to the argument, as a real caller
surface would be). No shell was run in this step, so compilation
and all executable results remain pending the separate Riela verify
step (179 existing tests plus these 5 new tests = 184), which must
rerun the full check set including both consumer modes and
`controls.py`. No production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Twenty-eighth test-writing pass (after the retry-27 repairs)

The last verify log (`.raven/video-host-verify.log`, evidence
directory `video-host.nj_3r6je`, exit 1) stopped at the
`odin/video_host` none-mode test compile: the
`mem.arena_init_from_memory` and `rawptr(1)` errors in
`directed2_test.odin` and the doubled-brace array errors in
`pass25_test.odin`. The implement step repaired all three sites
(audited present by inspection here: `mem.arena_init` at
`directed2_test.odin:44`, `rawptr(uintptr(1))` at lines 201/248,
single-brace tables in `pass25_test.odin`). No in-package
regression can cover a declaration-syntax repair inside the
package test build itself, so this pass instead adds
`pass28_test.odin` (package `video_host`, reusing
`directed_attach`, `directed_viewport` and the in-package
zero-budget `Indep_Fail_Allocator`; no production file modified)
pinning host-seam axes with no direct exhaustive test before,
after hardening two predecessor risks found by inspection (the
`case_ix` switch in `pass27_test.odin` — hardened to `#partial`
there, then corrected by the retry-28 implement repair below to a
plain `switch` with an empty default, since `#partial` is rejected
on a non-enum tag — and
the vet warning on `r_run_client` in `directed_test.odin` is
cleared in the test's defer):

* `numerical_finite64_and_lifetime_saturation_p28` — `finite64`
  over 0/-0/±1/0.5/±1e308 (true) and NaN/±Inf (false, 3 of 9);
  `new_lifetime` successive returns and the `max(u64)` row
  (returns max, then 0, counter stays max; saved restored).
* `counterexample_attached_ok_and_client_gates_p28` —
  `attached_ok` vetoes on nil, zero, copied, panel-less,
  wrong-thread and self-less hosts; `client` refuses
  unattached/nil-viewport `.Invalid` then second install `.Busy`
  in production order; `attach` refuses nil host/panel and a
  nil-procedure allocator `.Invalid` and an attached host `.Busy`
  without disturbing it.
* `ownership_last_frame_revalidation_axes_p28` — a published
  frame is returned unpublished with places cleared when media
  closing, decisions closing, pub_damage, pub_layout or
  live_surface each diverge alone; panel-less and unpublished
  rows return the copy verbatim; nil/copied hosts return the
  zero frame; the stored record is untouched by vetoed reads.
* `allocation_failure_host_gates_p28` — `attached_ok`, the
  `client`/`attach` refusal rows, `finite64`, `new_lifetime`
  and `last_frame` under the zero-budget allocator: exact
  results, 0 allocation attempts.
* `replay_attach_lifetime_episodes_p28` — two consecutive
  attaches take lifetimes 101/102 from a seeded counter, each
  with the fresh-decisions whole `State`; after both close, a
  saturated counter refuses the next attach `.Overflow` leaving
  the host zeroed; the saved counter is restored.

Oracles are hand-derived from the production gate order in
`host.odin`/`adapter.odin` and `design.md`, audited by inspection
against the production signatures (including `pass27_test.odin`'s
authorize/current/paint rows, re-checked against
`adapter.odin`/`composer.odin`). No shell was run in this step,
so compilation and all executable results remain pending the
separate Riela verify step (the pass27 total above plus these
5 new tests), which must rerun the full check set including
both consumer modes and `controls.py`. No production file was
modified; `design.md`, `proofs/VideoHost.lean`, and `host.qnt`
are untouched.

## Retry-28 implement repairs (test compile and directed gaps)

The twenty-eighth verify log (evidence directory
`video-host.74gaf58s`, exit 1) stopped at the `odin/video_host`
test compile with exactly one error:
`pass27_test.odin(170:19) Error: #partial switch statement can be
only used with an enum type`. The switch over the integer
`case_ix` is now a plain `switch` with an explicit empty default
case; no assertion in `counterexample_authorize_veto_axes_p27`
changed. Two directed tests were added in the same repair:

* `directed_retry_quarantine_transition` (`directed_test.odin`) —
  drives `ad_observe_internal` `.Retry` against a fabricated
  composer in the permanent-cleanup-failure state: `.Bound` ticket
  continues independent drain with sticky latched and no pin;
  `.Vacant` tickets quarantine (`pinned`); further `.Retry`
  refused with phase/pins intact.
* `directed_fake_backend_service_order_and_error`
  (`directed2_test.odin`) — counting media observer on the fake
  panel proves the `on_service` offer precedes the same-tick
  observer service (Show/pump ordering), and a delegate-error tick
  stops the window in-tick with no dispatch and no further
  observer service; the run finishes `Done` via `progress_window`
  and the observer detaches.

No shell was run in this step; compilation and all executable
results remain pending the separate Riela verify step, which must
rerun the full check set including both consumer modes and
`controls.py`. No production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Pass 29 (after the retry-28 repairs)

The latest complete verify log (`.raven/video-host-verify.log`,
evidence directory `video-host.74gaf58s`, exit 1) stopped at the
`odin/video_host` none-mode test compile with the single
`pass27_test.odin` integer-switch error; Lean (76 theorems,
axiom audit ok), Quint check, the dependency closure and the
activation-helper build had passed. The implement step repaired
that switch and added the two directed tests recorded above
(both audited present by inspection here). This pass adds
`pass29_test.odin` (package `video_host`, reusing
`directed_attach` and the in-package zero-budget
`Indep_Fail_Allocator`; no production file modified) pinning
axes that had only indirect or predicate-level coverage:

* `numerical_publish_permutations_and_empty_folds_p29` — all
  eight (owner, supplied, live) assignments from {exact, stale}
  at Succeeded/Drained with all flags true publish exactly
  twice (the two all-equal assignments, all-exact and
  all-stale; corrected in retry 29 — see `implementation.md`);
  releases over the four (owner, supplied) assignments is true
  exactly twice; the owner-odd key never advances `step`; empty
  `count_releases` / `count_publications` folds are 0 from all
  eight phases.
* `counterexample_service_bind_reconcile_precedence_p29` — on
  genuinely attached hosts, each Busy axis (host busy,
  `run_active`, admitted-not-done continuation, panel busy)
  refuses `service`, `bind` and `reconcile_demand` alone; a
  copied busy host is `.Invalid` on all three seams
  (attached_ok beats Busy); refusals preserve the
  reconciliation pending from the focused attach; a
  non-current panel is `.Stale` with Busy taking precedence;
  bind never reaches composer init and the decisions state
  is the initial state throughout.
* `ownership_visual_snapshot_attached_unknown_p29` —
  `visual_snapshot` on an attached host with no residents
  returns the zero read (`.Unloaded`, 0/0, zero stamp fields)
  for unknown and zero ids, deterministically on repetition,
  and zero for a copied host; decisions state, ticket
  occupancy and sticky error are untouched.
* `allocation_failure_seams_and_publish_count_p29` — the busy
  service and reconcile refusals, the nil-painter bind
  refusal, the unknown-id visual snapshot and the
  eight-assignment publish count (exactly 2; corrected in
  retry 29) under the zero-budget allocator with 0 allocation
  attempts.
* `replay_permuted_drained_observations_p29` — count-fold
  replays from Uncertain: a stale-supplied Drained probe
  followed by the exact Drained publishes once (1 release,
  1 publication); the same probe followed by an
  exact-supplied/stale-live Drained retires unpublished
  (1 release, 0 publications, later exact Drained a no-op);
  a stale owner counts zero on the same streams. Step phases
  are asserted per transition (2 -> 5 -> 5 -> 7 -> 7).

Oracles are hand-derived from `proofs/VideoHost.lean`
(`publish` = release from `Succeeded` with owner == live and
all flags) and the production guard order in `host.odin`,
audited by inspection against the production signatures. No
executable checks were run for this pass in this file-only
step, so compilation and all results remain pending the
separate Riela verify step, which must rerun the full check
set from the test compile onward (both compiler modes,
baseline suites, both consumer modes including supervised
`--live`, the 100-trace Quint replay, and `controls.py`). No
production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Pass 30 (test step after the retry-29 repairs)

The retry-29 verify run (196 tests, 10 failed) is repaired in
the implement step by inspection here: the permanent-refusal
scenario runs in a forked child in `directed2_test.odin`
(`perm_refusal_scenario`, `directed_fake_backend_permanent_refusal`
waitpids its verdict) so the process-wide run guard is no
longer poisoned for later retained runs; the pass29 publish
oracle now counts both all-equal assignments (2, see the
corrected pass-29 entries above); fabricated residents in
`pass24_test.odin`/`directed_test.odin` are restored before
the deferred close; and the live-guards idle probe uses a
plain typed key. No production file was changed by those
repairs, and this pass changes none either.

This pass adds `pass30_test.odin` (pure `decisions` only,
reusing the in-package zero-budget `Indep_Fail_Allocator`),
pinning axes pass29 enumerated only for frame-stale keys:

* `numerical_publish_field_axes_p30` — for each of the seven
  `Key` fields, mutating that field in live alone, in supplied
  alone, or in supplied+live with a different owner vetoes
  publication, while mutating it consistently in all three
  keys still publishes and releases (equality only).
* `counterexample_publish_phase_fact_flag_axes_p30` — every
  non-`Succeeded` phase, every non-`Drained` fact, and each
  false flag alone vetoes publication at exact keys;
  `releases` is true exactly from `Discarded`/`Succeeded`/
  `Failed` under `Drained`; a stale supplied key never
  advances `step` from any of the 8 phases under any of the
  6 facts.
* `replay_consistent_stale_owner_and_zero_alloc_p30` — the
  all-stale owner publishes exactly once (1 release) on
  Success then Drained under its own key and zero under the
  exact key, with per-step phases Uncertain -> Succeeded ->
  Gone, unchanged under the zero-budget allocator with 0
  allocation attempts.

Oracles are hand-derived from `proofs/VideoHost.lean` and
audited by inspection against `decisions.odin`. No shell was
run in this file-only step, so compilation and all executable
results (test compile onward: both modes, baselines,
consumer offscreen + `--live`, 100-trace replay,
`controls.py`) remain pending the separate Riela verify step.
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Retry-31 repairs (directed2 runtime failures)

The retry-30 verify log (evidence directory
`video-host.8uhs6o4d`, exit 1) passed Lean, Quint check and the
dependency closure, then stopped at the `odin/video_host`
none-mode tests: `directed_fake_backend_live_guards` failed its
idle-dispatch witness, `directed_fake_backend_permanent_refusal`
saw child status 256, and `directed_reading_session_succeeds_after_detach`
trapped in `render_frame.release`. The implement step repaired
all three by inspection (recorded in `implementation.md`):
synthesized effective focus now flows through `host_focus` so
the idle plain-key probe dispatches into a focused panel; the
permanent-refusal scenario runs in a marked fresh `execl` of
the test binary instead of a plain fork child (which cannot
create a Metal command queue after fork); and the reading
harness waits submitted gt work to terminal before release.
No assertion was weakened and no new test was added in this
repair. No shell was run in this file-only step, so compilation
and all executable results remain pending the separate Riela
verify step, which must rerun the full check set from the test
compile onward (both modes, baselines, consumer offscreen +
`--live`, 100-trace replay, `controls.py`).
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Pass 31 (test step after the retry-31 repairs)

The retry-30 verify log (evidence directory
`video-host.8uhs6o4d`, exit 1) passed Lean, Quint check and the
dependency closure, then stopped at the `odin/video_host`
none-mode tests (199 tests): the directed2 idle-focus,
execl-isolated permanent-refusal and reading-session gt.wait
failures repaired in the implement step (see
`implementation.md`, "Verification retry 31 repairs"). This
pass adds `pass31_test.odin` (pure `decisions` only, reusing
the in-package zero-budget `Indep_Fail_Allocator`) as
regression backstop and fresh coverage in every category:

* `numerical_four_stream_count_totals_p31` — four hand-derived
  count streams (discard 1/0, submitted success 1/1, lost-token
  drain 1/0, stale-interleaved exact pair 1/1) with exact
  totals of 4 releases and 2 publications, plus the
  Uncertain/Authorize no-op literal.
* `counterexample_length6_authorize_abandon_alphabet_p31` —
  every length-6 sequence over {exact Authorize, exact
  Abandon, stale Authorize} from all eight start phases
  (5832 sequences) against an independent restatement of the
  Lean advance table: per-step phase agreement, `Gone`
  unreachable, both counts 0 throughout, with Recording
  witnesses reaching both `Uncertain` and `Discarded`.
* `allocation_failure_two_episode_walk_p31` — the
  discard-then-publish two-episode whole-State walk and a
  stale-interleaved count fold under the zero-budget
  allocator: unchanged literals, 0 allocation attempts.
* `ownership_interleaved_two_machines_p31` — two protocol
  machines interleaved step by step: the publishing machine
  is unaffected by the faulted machine's quarantine, whose
  pinned Drained and repeated Quarantine are refused
  state-identical; a stale-serial Success on the retired
  machine changes nothing.
* `replay_lost_transfer_then_publish_p31` — whole-State trace
  of a Submit with `good=false` (stored false token retained
  through Success, one unpublished release) followed by a
  fresh episode at `seq = submitted+1 = 2` publishing exactly
  once; every step accepted, only the final Drained pulses.

Oracles are hand-derived from `proofs/VideoHost.lean` and
`host.qnt` and audited by inspection against the production
signatures. No shell was run in this file-only step, so
compilation and all executable results (test compile onward:
both modes, baselines, consumer offscreen + `--live`,
100-trace replay, `controls.py`) remain pending the separate
Riela verify step. No production file was modified;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Pass 32 (test step after the retry-32 repairs)

The retry-32 verify log (evidence directory
`video-host.dl5vguda`, exit 1) passed Lean, Quint check and
the dependency closure, then stopped at the `odin/video_host`
none-mode test compile: `directed2_test.odin(621:14) Error:
Redeclaration of foreign procedure 'execl' with different
type signatures`. The implement step aligned the test-local
`vh_execl` declaration with the `core:sys/posix` signature;
this pass removes the duplicate foreign declaration
entirely — `directed2_test.odin` now calls `posix.execl`
directly (and drops the then-unused `core:c` import), so no
redeclaration of the already-linked symbol remains possible.
No assertion changed. This is the regression repair for the
last failed case; the permanent-refusal scenario's
exec-isolated child path is otherwise unchanged.

This pass adds `pass32_test.odin` (pure `decisions` only,
reusing the in-package zero-budget `Indep_Fail_Allocator`),
covering the global-op axes — `Edit`/`Seek`/`Resize`/
`Close`/`Pending`, which ignore the callback serial and
mismatch key — and their interaction with the saved-counter
freshness gate:

* `numerical_global_ops_stale_saved_authorize_p32` —
  Begin saves (1,1,1); Edit/Seek/Resize move live counters
  to (2,3,2); a good Authorize then fails freshness, vetoes
  and stays Recording; Discard + Drained release exactly
  once unpublished (whole-State literals at both ends).
* `counterexample_length3_global_ops_p32` — every length-3
  sequence over the five global ops (125 sequences) with
  junk serial/mismatch, against an independent oracle fold:
  per-step accepted pulse and counters agree, no episode
  begins, saved counters stay 0, `fresh` stays false, with
  closed and pristine witnesses present.
* `allocation_failure_global_ops_walk_p32` — the numerical
  trace under the zero-budget allocator: unchanged literal,
  0 allocation attempts.
* `ownership_divergent_saved_counters_p32` — machine A
  edits before Begin (saved 2,3,2, stays fresh, publishes
  exactly once); machine B begins pristine then edits
  (saved 1,1,1, freshness-vetoed, drains unpublished);
  closing B leaves A's whole State identical.
* `replay_mismatch_refusals_p32` — Authorize/Success/
  Discard/Drained with mismatch=1 are refused
  state-identical, while a global Edit with junk
  serial/mismatch still applies; exact-key retries then
  land the discard and the single unpublished release.

Oracles are hand-derived from `host.qnt` `applyEvent`/`act`
and audited by inspection against `decisions.odin`. No
shell was run in this file-only step, so compilation and
all executable results (test compile onward: both modes,
baselines, consumer offscreen + `--live`, 100-trace
replay, `controls.py`) remain pending the separate Riela
verify step. No production file was modified;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Retry-33 repairs (pass32 vet)

The retry-32 verify log (evidence directory `video-host.tlr_09b2`,
exit 1) passed Lean, Quint check, the dependency closure and the
activation-helper build, then stopped at the `odin/video_host`
none-mode test compile: `pass32_test.odin(66:7) Error: 'ix_p32'
declared but not used`. The loop index is now explicitly discarded
(`_ = ix_p32`); the oracle fold in
`counterexample_length3_global_ops_p32` derives each digit from
the running remainder, so every asserted counter and pulse is
unchanged. No shell was run in this file-only step, so compilation
and all executable results remain pending the separate Riela
verify step. `design.md`, `proofs/VideoHost.lean`, and `host.qnt`
are untouched.

## Pass 33 (test step after the retry-33 repairs)

The retry-32 verify log (evidence directory
`video-host.tlr_09b2`, exit 1; complete log
`.raven/video-host-verify.log`) passed Lean, Quint check, the
dependency closure and the activation-helper build, then
stopped at the `odin/video_host` none-mode test compile:
`pass32_test.odin(66:7) Error: 'ix_p32' declared but not used`.
The implement step discarded the loop index (`_ = ix_p32`)
with no assertion change (recorded above). This pass adds
`pass33_test.odin` (pure `decisions` only, reusing
`indep_key`/`indep_flip`/`indep_oracle_counts` and the
in-package zero-budget `Indep_Fail_Allocator`; no production
file modified) covering the Failure/Error terminal axis and
phase-impossible callback refusals:

* `numerical_failure_drain_good_matrix_p33` — direct Failure
  from Uncertain drained with `good=false` (veto latched on
  the drain step, one unpublished release, outcome 6) and
  with `good=true` (veto-free yet still unpublished); Failure
  from Submitted takes the stored token regardless of the
  callback flag in both directions (held true with
  `good=false`; lost false with `good=true`).
* `counterexample_length5_error_drained_alphabet_p33` —
  every length-5 sequence over {exact Error; exact Success;
  exact Drained/exact live; exact Drained/stale live} from
  every start phase (8192 sequences) against the oracle
  folds: releases bounded at one (zero from Idle/Gone),
  publications never exceed releases, with release,
  publication and release-without-publication witnesses.
* `allocation_failure_failure_episode_p33` — the
  veto-at-drain and stored-token Failure walks plus the
  Error-then-Drained count fold (1 release, 0 publications)
  under the zero-budget allocator: unchanged whole-State
  literals, 0 allocation attempts.
* `ownership_failure_success_machines_p33` — interleaved
  Failure (outcome 6, unpublished) and Success (outcome 5,
  published) machines: each drain leaves the other's whole
  State identical, both ending at one release.
* `replay_submit_refusals_then_failure_p33` — Submit from
  Recording, stale-serial Submit from Uncertain, and
  Discard/Authorize from Submitted are refused
  state-identical; exact Submit, Failure on the stored
  token and one unpublished Drained follow, and a second
  Drained on the retired machine is refused identical.

Oracles are hand-derived from `proofs/VideoHost.lean`,
`host.qnt` applyEvent and audited by inspection against
`decisions.odin`. No shell was run in this file-only step,
so compilation and all executable results (test compile
onward: both modes, baselines, consumer offscreen +
`--live`, 100-trace replay, `controls.py`) remain pending
the separate Riela verify step. No production file was
modified; `design.md`, `proofs/VideoHost.lean`, and
`host.qnt` are untouched.

## Pass 34 (test step after the retry-34 repairs)

The retry-34 verify log (evidence directory
`video-host.9bg6mc69`, exit 1; complete log
`.raven/video-host-verify.log`) passed Lean, Quint check,
the dependency closure and the activation-helper build,
then stopped at the `odin/video_host` none-mode tests
(214 tests, 2 failed). The implement step repaired both
failures in `directed2_test.odin` (the exec-isolated child
resolves its binary through `os.get_executable_path`, and
the validate-down deferred close sleeps between attempts),
recorded as retry 34 in implementation.md. This pass adds
`pass34_test.odin` (pure `decisions` only, reusing
`indep_key`/`indep_oracle_counts`/`indep_oracle_step` and
the in-package zero-budget `Indep_Fail_Allocator`; no
production file modified) covering the direct
early-terminal transfer rows and the drain-step flag
evaluation of the Lean fold:

* `numerical_early_terminal_transfer_matrix_p34` — direct
  Success/Failure from Uncertain with a lost transfer
  (token false, veto latched, submitted stamped 1,
  outcomes 5/6, unpublished drains, next Begin at seq 2),
  the held-transfer Success control (publishes), and the
  flag-ignored Discard row (veto-free unpublished drain).
  Whole-State literals throughout.
* `numerical_publish_flags_evaluated_at_drain_p34` — from
  Uncertain, each of token/pass_ok/open_now low at the
  Success observation and high at the Drained still
  publishes exactly once, and high-then-low in each axis
  does not; literal counts plus oracle agreement.
* `counterexample_length6_token_positions_p34` — every
  length-6 sequence over {Success/Drained × token held/
  lost} from every start phase (32768 sequences) against
  the oracle folds: releases bounded at one, publications
  never exceed releases, with release, publication,
  unpublished-release, and publication-after-a-token-lost-
  Success witnesses.
* `allocation_failure_early_terminal_walks_p34` — the
  lost-transfer Success walk and the flag-ignored Discard
  walk under the zero-budget allocator: unchanged
  whole-State literals, 0 allocation attempts.
* `ownership_early_terminal_vs_discard_seq_p34` —
  interleaved machines: the early-terminal machine stamps
  submitted (next seq 2) while the discarded machine reuses
  seq 1; each drain leaves the other's whole State
  identical, both second episodes publish.
* `replay_early_terminal_refusal_battery_p34` — on the
  vetoed Succeeded machine, Discard/Submit/Authorize/
  Failure/second Success and Fault (already latched) are
  refused state-identical; Quarantine latches pinned, after
  which both Drained forms and Begin are refused identical.

Oracles are hand-derived from `proofs/VideoHost.lean`
(advance/publish definitions), `host.qnt` applyEvent and
audited by inspection against `decisions.odin`. No shell
was run in this file-only step, so compilation and all
executable results (test compile onward: both modes,
baselines, consumer offscreen + `--live`, 100-trace
replay, `controls.py`) remain pending the separate Riela
verify step. No production file was modified;
`design.md`, `proofs/VideoHost.lean`, and `host.qnt` are
untouched.

## Pass 35 (test step after the retry-35 repairs)

The retry-35 implement step repaired the consumer
covered-toggle trial (a one-shot snapshot read `Unloaded`
after the covered Down revoked the resident via caret
selection; the trial now polls boundedly until the resident
is live again in a non-`Playing` state, failing immediately
if `Playing` is ever observed). That polling lives in the
consumer `main` package and is exercised by the verify
step's consumer runs, not by unit tests. This pass adds
`pass35_test.odin` (pure `decisions` only, reusing the
in-package zero-budget `Indep_Fail_Allocator`; no
production file modified) covering the Close revocation
axis and the Pending no-op inside an active episode, which
no earlier pass pinned as whole-State rows:

* `numerical_close_revocation_matrix_p35` — a held-token
  Succeeded machine closed before its drain releases
  exactly once unpublished (outcome 5, token held, veto
  free, `fresh` false while closing) while the identical
  no-Close control publishes; Close from Recording makes
  the next good Authorize freshness-veto (veto latched,
  phase stays Recording) with Edit refused while closing;
  a second Close and a Begin on the closed Gone machine
  are refused state-identical. Whole-State literals.
* `counterexample_length5_close_revocation_p35` — every
  length-5 sequence over {Close; Drained/good;
  Drained/bad; Pending} (1024 sequences) on a held-token
  Succeeded machine against an independent invariant
  oracle: publications/releases bounded at one, a
  publication requires not closing before its step with
  no veto, token held and outcome 5, Pending always
  state-identical, with publication, post-Close
  unpublished-release and bad-drain unpublished-release
  witnesses.
* `allocation_failure_close_revocation_walks_p35` — the
  close-before-drain and close-from-Recording walks under
  the zero-budget allocator: unchanged whole-State
  literals, 0 allocation attempts.
* `ownership_close_divergence_p35` — interleaved machines
  reaching identical held-token Succeeded States; the
  closing machine drains unpublished, the other still
  publishes afterwards, and each step leaves the other's
  whole State identical. Final States differ only in
  `closing`.
* `replay_pending_close_refusals_then_drain_p35` — Pending
  with exact and stale serials from Uncertain are refused
  state-identical; after Close, Edit/Pending/second Close
  are refused identical, yet Submit still transfers on
  its good flag and Success takes the stored token
  (closing gates publication through freshness, not the
  transitions), and the Drained releases once
  unpublished.

Oracles are hand-derived from `host.qnt` applyEvent/act
(`fresh` = not closing with live counters equal to saved)
and audited by inspection against `decisions.odin`. No
shell was run in this file-only step, so compilation and
all executable results (test compile onward: both modes,
baselines, consumer offscreen + `--live` including the
retry-35 covered-toggle polling, 100-trace replay,
`controls.py`) remain pending the separate Riela verify
step. No production file was modified; `design.md`,
`proofs/VideoHost.lean`, and `host.qnt` are untouched.

## Retry-36 tests (appended to `pass35_test.odin`)

The retry-35 verify log (complete log
`.raven/video-host-verify.log`, evidence directory
`video-host.4gyr0ogc`, exit 1; see `implementation.md`
"Verification retry 36 repairs") passed Lean (76 theorems),
Quint check, the dependency closure, `odin test
odin/video_host` (225 tests) and every baseline in both
modes plus both consumer modes in `-o:none`, then the
`-o:speed` offscreen consumer segfaulted (`exit -11`) with
no `VIDEO_HOST_CONSUMER_FAIL` diagnostic. The implement
step diagnosed a consumer-only use-after-free (cached
`plan_view` slices written through after layout rebuilds
freed their backing), re-queries the view and re-finds the
occluder indices by id before restoring, adds
`VIDEO_HOST_STAGE` stderr markers, and bounds-guards `px`
in `consumer/main.odin`; no assertion was loosened, live
playback is unchanged, and no production file changed.
That restore/`px`/stage logic lives in the separate
consumer `main` package and is exercised only by the
verify step's offscreen/live consumer invocations in both
compiler modes (including the previously crashing
`-o:speed` offscreen run), so no in-package regression can
cover it directly. Per the retry instruction, no new
pass-numbered file was created; five focused tests were
appended to the existing `pass35_test.odin` (pure
`decisions` only, reusing the in-package zero-budget
`Indep_Fail_Allocator`) pinning the production analogue —
a stale identity after counter movement must never act,
and only an exact drain on a re-saved episode publishes:

* `numerical_movement_then_stale_drains_p36` — Edit after
  held-token Success moves layout/damage to 2/2;
  stale-serial and mismatched drains are refused
  state-identical (release unconsumed); the exact drain
  releases once unpublished (outcome 5, token held). The
  no-Edit control with the same stale attempts publishes.
* `counterexample_length5_movement_stale_drains_p36` —
  every length-5 sequence over {Edit; exact Drained; stale-
  serial Drained; mismatched Drained} (1024 sequences) on a
  held-token Succeeded machine against an independent
  invariant oracle: stale drains always state-identical,
  publication only on an exact drain with no prior counter
  movement, releases/publications bounded at one, with
  publication, publication-after-stale,
  unpublished-after-movement and release-after-stale
  witnesses.
* `allocation_failure_movement_stale_drains_p36` — the
  movement walk (unpublished) and the no-movement control
  (published) under the zero-budget allocator: unchanged
  whole-State literals, 0 allocation attempts.
* `ownership_movement_stale_drains_independent_p36` —
  interleaved machines at identical Succeeded states: the
  moved machine's Edit and stale attempts leave the other
  identical, the other's exact drain publishes, and the
  moved machine then releases unpublished; final States
  differ only in layout/damage.
* `replay_movement_stale_drains_then_rebegin_p36` —
  whole-State trace: movement, two refused stale drains,
  one unpublished release, a further Edit, and a fresh
  `Begin` re-saving counters (3,3,1) whose second episode
  publishes exactly once (2 releases total).

Oracles are hand-derived from `host.qnt` applyEvent/act
(`fresh` = not closing with live counters equal to saved;
stale serial/mismatch refused before any transition) and
audited by inspection against `decisions.odin`, including
every whole-State literal above. No shell was run in this
file-only step, so compilation and all executable results
(test compile onward: both modes, baselines, consumer
offscreen + `--live` including the retry-36 stale-plan
restore and `px` guard in `-o:speed`, 100-trace replay,
`controls.py`) remain pending the separate Riela verify
step (225 existing tests plus these 5 new tests = 230,
unconfirmed until that run). No production file was
modified; `design.md`, `proofs/VideoHost.lean`, and
`host.qnt` are untouched.

## Review-repair test additions

The reviewed invariant is that an admitted owner stays pinned until the
concrete delegate has closed the composer and unbound its media bridge;
a quarantined continuation must preserve its cached failure without
advancing or releasing that owner. The existing numerical,
counterexample, allocation-failure, ownership and replay tests remain in
place. This retry adds two focused cases to `directed2_test.odin`:

- `directed_real_host_shutdown_resumes_after_unbind_busy` uses the
  retained fake backend with the actual video host delegate. It holds the
  panel busy across the first zero-debt shutdown, checks that composer
  close succeeded while unbind, native release and adapter release remain
  pending, then allows progress and checks completion and detachment.
- `directed_quarantined_continuation_is_inert` checks repeated progress
  and cached reads with a nonzero token, preserving Pending, timeout,
  failure, host and adapter ownership.

The latest prior complete verification log is
`.raven/video-host-verify.log`, evidence `video-host.34xsi2io`; its
checks exited 0 for the earlier revision, before the current production
repairs and these tests. No executable checks were run in this file-only
step. Compilation, both optimization modes, baseline suites, offscreen and
supervised live consumer, Lean/Quint checks, 100-trace replay, controls,
and `mise run test` remain pending the separate verification step.
The real positive-debt and timeout lifecycle, early completion, valid
control hit followed by nested focus loss, direct inconsistent-report
injection, positive-debt snapshot mutation, and fatal bridge setup failure
still require directed coverage. The existing service guard case invokes
both IME geometry queries during service. No production or immutable
contract file was modified by this test step.
