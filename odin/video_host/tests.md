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
outcome is returned by value from `outcome`/`progress`, and
mutating a returned copy never disturbs the stored outcome);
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


## Integrated replay verification

The earlier retries above document historical runs. The integrated consumer
uses Raven's shared `q.run_cli` with its tracking allocator, cleanup and
exit codes. The directed check requires the single eight-trace summary.
The random run requires exactly one video_host summary for 100 traces
with zero leaks and bad frees. The short success line from the earlier
local driver is rejected. Run the proof and verification commands again
when the pinned Gekko revision changes.
