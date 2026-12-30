// Bounded model of the native terminal lifetime, ownership and authority machine
// (odin/terminal/process ledger, view, app host). It is independent of the Odin
// implementation and of Lifetime.lean's encoding (it adds identities, generations,
// kinds, owners, stream captures and failures) but agrees with it on the semantics:
//
//   * a job that completes normally is APPLIED (session Running); a job the user
//     cancelled is RETIRED (session Cancelling). The two are mutually exclusive per key
//   * every delivery credit is spent by a start, spent by a refused start, withdrawn by
//     close, or still unused: started + rejects + credit + withdrawn == minted
//   * a refused Runner.start leaves the session running without a ledger job; it is
//     completed, or retired from the rejection when cancelled (no stranded Cancelling)
//   * a held result or a refused start that fails to apply is served again (service_fail);
//     failure 65 asks the host to fail and close, teardown stays a separate step, and a
//     held result is released only after it is resolved or the session is closed
//   * two generations; the serial counter RESTARTS with each generation, so the same
//     serial value is reused across generations (identity = generation, serial, kind)
//   * both kinds: Run and Change_Dir
//   * small stream cap (CAP) and bounded frame counter (MAX_GPU)
//   * input ownership: ordinary, composing (IME) and hop; at most one owner
//   * callbacks (refs), GPU frames, spawn failure, close and destroy
//
// Every transition is a pure function St => St that records `op` and ALL its inputs in
// the post-state (`op`, `in_gen`, `in_serial`, `in_kind`, `in_n`). Refused transitions
// are recorded with `ok = false` and leave every other variable unchanged. The state
// variables stay FLAT so ITF rows are exactly the variable list the replay driver reads.
module native {
  val CAP = 4
  val MAX_GPU = 2
  val MAX_REFS = 2
  val MAX_MINT = 2
  // terminal_process.MAX_HELD_FAILS: one result's failures the host tolerates.
  val LIMIT = 64
  val GENS = Set(1, 2)
  val KINDS = Set("run", "cd")

  type St = {
    op: str, ok: bool, in_gen: int, in_serial: int, in_kind: str, in_n: int,
    gen: int, next_serial: int, stage: int,
    key_gen: int, key_serial: int, key_kind: str,
    stopped: bool, cancelling: bool, rej: bool,
    minted: int, credit: int, withdrawn: int, rejects: int, started: int, released: int,
    child: int, signals: int,
    applied: int, key_applied: bool, retired: int, key_retired: bool, retries: int,
    held: bool, polls: int, failed: bool, close_intent: bool,
    out: List[int], err: List[int], out_trunc: bool, err_trunc: bool,
    out_omitted: int, err_omitted: int,
    refs: int, gpu: int, closed: bool, destroyed: bool,
    owner: str, failures: int
  }

  var op: str
  var ok: bool
  var in_gen: int
  var in_serial: int
  var in_kind: str
  var in_n: int

  var gen: int            // current generation (1 or 2)
  var next_serial: int    // next serial within the generation (restarts at 1)
  var stage: int          // 0 idle, 1 queued, 2 working, 3 published or held
  var key_gen: int
  var key_serial: int
  var key_kind: str
  var stopped: bool
  var cancelling: bool    // session phase Cancelling for the live job
  var rej: bool           // session Running on a refused start (no ledger job)
  var minted: int
  var credit: int
  var withdrawn: int      // unused credits revoked by close
  var rejects: int        // credits spent by a refused Runner.start
  var started: int
  var released: int
  var child: int
  var signals: int
  var applied: int
  var key_applied: bool
  var retired: int
  var key_retired: bool
  var retries: int        // failed applications of the held result or refused start
  var held: bool          // the host has polled the live result and keeps it
  var polls: int          // results taken from the ledger
  var failed: bool        // the host gave up on a result
  var close_intent: bool  // and asked its window to close
  var out: List[int]      // bytes retained from the live job's stdout
  var err: List[int]      // and from its stderr, each with its own CAP
  var out_trunc: bool
  var err_trunc: bool
  var out_omitted: int    // bytes delivered past CAP, per stream
  var err_omitted: int
  var refs: int
  var gpu: int
  var closed: bool
  var destroyed: bool
  var owner: str          // "ordinary" | "composing" | "hop"
  var failures: int       // injected spawn failures

  // The current state as one record, and the commit of a next record to the variables.
  val cur: St = {
    op: op, ok: ok, in_gen: in_gen, in_serial: in_serial, in_kind: in_kind, in_n: in_n,
    gen: gen, next_serial: next_serial, stage: stage,
    key_gen: key_gen, key_serial: key_serial, key_kind: key_kind,
    stopped: stopped, cancelling: cancelling, rej: rej,
    minted: minted, credit: credit, withdrawn: withdrawn, rejects: rejects,
    started: started, released: released, child: child, signals: signals,
    applied: applied, key_applied: key_applied, retired: retired,
    key_retired: key_retired, retries: retries, held: held, polls: polls, failed: failed,
    close_intent: close_intent, out: out, err: err, out_trunc: out_trunc, err_trunc: err_trunc,
    out_omitted: out_omitted, err_omitted: err_omitted,
    refs: refs, gpu: gpu, closed: closed, destroyed: destroyed, owner: owner,
    failures: failures
  }

  action commit(n: St): bool = all {
    op' = n.op, ok' = n.ok, in_gen' = n.in_gen, in_serial' = n.in_serial,
    in_kind' = n.in_kind, in_n' = n.in_n,
    gen' = n.gen, next_serial' = n.next_serial, stage' = n.stage,
    key_gen' = n.key_gen, key_serial' = n.key_serial, key_kind' = n.key_kind,
    stopped' = n.stopped, cancelling' = n.cancelling, rej' = n.rej,
    minted' = n.minted, credit' = n.credit, withdrawn' = n.withdrawn,
    rejects' = n.rejects, started' = n.started, released' = n.released,
    child' = n.child, signals' = n.signals,
    applied' = n.applied, key_applied' = n.key_applied, retired' = n.retired,
    key_retired' = n.key_retired, retries' = n.retries,
    held' = n.held, polls' = n.polls, failed' = n.failed, close_intent' = n.close_intent,
    out' = n.out, err' = n.err, out_trunc' = n.out_trunc, err_trunc' = n.err_trunc,
    out_omitted' = n.out_omitted, err_omitted' = n.err_omitted,
    refs' = n.refs, gpu' = n.gpu, closed' = n.closed, destroyed' = n.destroyed,
    owner' = n.owner, failures' = n.failures,
  }

  action init = commit({
    op: "init", ok: true, in_gen: 0, in_serial: 0, in_kind: "", in_n: 0,
    gen: 1, next_serial: 1, stage: 0, key_gen: 0, key_serial: 0, key_kind: "",
    stopped: false, cancelling: false, rej: false,
    minted: 0, credit: 0, withdrawn: 0, rejects: 0, started: 0, released: 0,
    child: 0, signals: 0, applied: 0, key_applied: false, retired: 0, key_retired: false,
    retries: 0, held: false, polls: 0, failed: false, close_intent: false,
    out: [], err: [], out_trunc: false, err_trunc: false, out_omitted: 0, err_omitted: 0, refs: 0, gpu: 0, closed: false, destroyed: false,
    owner: "ordinary", failures: 0
  })

  // --- recording helpers --------------------------------------------------------------
  pure def rec(s: St, o: str, g: int, sr: int, k: str, n: int): St =
    { ...s, op: o, ok: true, in_gen: g, in_serial: sr, in_kind: k, in_n: n }

  pure def refuse(s: St, o: str, g: int, sr: int, k: str, n: int): St =
    { ...s, op: o, ok: false, in_gen: g, in_serial: sr, in_kind: k, in_n: n }

  // --- transitions --------------------------------------------------------------------
  // A fresh delivery: allowed only when no unused credit exists, below the mint bound.
  // A duplicate delivery while a credit is unused is refused.
  pure def t_mint(s: St): St =
    if (s.credit == 0 and not(s.closed) and s.minted < MAX_MINT)
      { ...rec(s, "mint", 0, 0, "", 0), minted: s.minted + 1, credit: 1 }
    else refuse(s, "mint", 0, 0, "", 0)

  // Dispatch consumes the credit and keys the job (gen, serial, kind).
  pure def t_start(s: St, kind: str): St =
    if (s.stage == 0 and s.credit == 1 and not(s.closed) and not(s.rej) and s.owner == "ordinary")
      { ...rec(s, "start", s.gen, s.next_serial, kind, 0),
        stage: 1, credit: 0, started: s.started + 1, key_gen: s.gen,
        key_serial: s.next_serial, key_kind: kind, next_serial: s.next_serial + 1,
        stopped: false, cancelling: false, key_applied: false, key_retired: false,
        retries: 0, out: [], err: [], out_trunc: false, err_trunc: false, out_omitted: 0, err_omitted: 0 }
    else refuse(s, "start", s.gen, s.next_serial, kind, 0)

  // Runner.start refused: the credit is spent, the session is Running, no ledger job.
  pure def t_reject_start(s: St, kind: str): St =
    if (s.stage == 0 and s.credit == 1 and not(s.closed) and not(s.rej) and s.owner == "ordinary")
      { ...rec(s, "reject_start", s.gen, s.next_serial, kind, 0),
        credit: 0, rejects: s.rejects + 1, rej: true, retries: 0, next_serial: s.next_serial + 1 }
    else refuse(s, "reject_start", s.gen, s.next_serial, kind, 0)

  pure def t_take(s: St): St =
    if (s.stage == 1) { ...rec(s, "take", 0, 0, "", 0), stage: 2 }
    else refuse(s, "take", 0, 0, "", 0)

  // Spawn only for kind run; refused when a stop is already recorded (stop before spawn).
  pure def t_spawn(s: St): St =
    if (s.stage == 2 and s.child == 0 and not(s.stopped) and s.key_kind == "run")
      { ...rec(s, "spawn", s.key_gen, s.key_serial, s.key_kind, 0), child: 1 }
    else refuse(s, "spawn", s.key_gen, s.key_serial, s.key_kind, 0)

  // A signal requires an unreaped child.
  pure def t_signal(s: St): St =
    if (s.child == 1)
      { ...rec(s, "signal", s.key_gen, s.key_serial, s.key_kind, 0), signals: s.signals + 1 }
    else refuse(s, "signal", s.key_gen, s.key_serial, s.key_kind, 0)

  pure def t_reap(s: St): St =
    if (s.child == 1) { ...rec(s, "reap", s.key_gen, s.key_serial, s.key_kind, 0), child: 2 }
    else refuse(s, "reap", s.key_gen, s.key_serial, s.key_kind, 0)

  // The chunks a stream can deliver: nothing, "abc", "XYZ" and "de".
  pure def chunk(n: int): List[int] =
    if (n == 1) [97, 98, 99] else if (n == 2) [88, 89, 90] else if (n == 3) [100, 101] else []

  // The part of a chunk one stream still has room for.
  pure def fits(kept: List[int], c: List[int]): int =
    if (c.length() < CAP - kept.length()) c.length() else CAP - kept.length()

  // Bounded prefix capture of one chunk from one stream of the live job.
  pure def t_capture(s: St, stream: str, n: int): St =
    if (s.stage != 2 or n < 0 or n > 3 or not(stream == "out" or stream == "err"))
      refuse(s, "capture", s.key_gen, s.key_serial, stream, n)
    else
      val c = chunk(n)
      val kept = if (stream == "out") s.out else s.err
      val more = kept.concat(c.slice(0, fits(kept, c)))
      val cut = fits(kept, c) < c.length()
      val r = rec(s, "capture", s.key_gen, s.key_serial, stream, n)
      val lost = c.length() - fits(kept, c)
      if (stream == "out") { ...r, out: more, out_trunc: s.out_trunc or cut, out_omitted: s.out_omitted + lost }
      else { ...r, err: more, err_trunc: s.err_trunc or cut, err_omitted: s.err_omitted + lost }

  // Publication requires the child reaped (or never spawned).
  pure def t_publish(s: St): St =
    if (s.stage == 2 and s.child != 1)
      { ...rec(s, "publish", s.key_gen, s.key_serial, s.key_kind, 0), stage: 3 }
    else refuse(s, "publish", s.key_gen, s.key_serial, s.key_kind, 0)

  // Spawn failure publishes a diagnostic for the same key without a child.
  pure def t_fail_spawn(s: St): St =
    if (s.stage == 2 and s.child == 0 and s.key_kind == "run" and s.failures < 1)
      { ...rec(s, "fail_spawn", s.key_gen, s.key_serial, s.key_kind, 0),
        stage: 3, failures: s.failures + 1 }
    else refuse(s, "fail_spawn", s.key_gen, s.key_serial, s.key_kind, 0)

  // The session decides to cancel (session_cancel): phase Cancelling. The stop is
  // forwarded to the runner later (t_stop) and may be overtaken by publication.
  pure def t_cancel(s: St): St =
    if ((s.stage != 0 or s.rej) and not(s.closed) and not(s.cancelling)
        and not(s.key_applied) and not(s.key_retired))
      { ...rec(s, "cancel", s.key_gen, s.key_serial, s.key_kind, 0), cancelling: true }
    else refuse(s, "cancel", s.key_gen, s.key_serial, s.key_kind, 0)

  // A stop names an identity; only the live key's identity records a stop, only before
  // publication (Late/Stale otherwise), and only after the session decided (cancel/close).
  pure def t_stop(s: St, g: int, sr: int, k: str): St =
    if ((s.stage == 1 or s.stage == 2) and g == s.key_gen and sr == s.key_serial
        and (s.cancelling or s.closed))
      { ...rec(s, "stop", g, sr, k, 0), stopped: true }
    else refuse(s, "stop", g, sr, k, 0)

  // Apply: session Running, exact identity, a published result, open session.
  pure def t_apply(s: St, g: int, sr: int, k: str): St =
    if (s.stage == 3 and not(s.cancelling) and not(s.closed) and not(s.key_applied)
        and not(s.key_retired) and g == s.key_gen and sr == s.key_serial and k == s.key_kind)
      { ...rec(s, "apply", g, sr, k, 0), applied: s.applied + 1, key_applied: true, retries: 0,
        held: true, polls: s.polls + (if (s.held) 0 else 1) }
    else refuse(s, "apply", g, sr, k, 0)

  // Serving a result failed (allocation). "held" is a published envelope, "rej" the
  // completion of a refused start. Each failure counts; beyond LIMIT the host fails and
  // asks to close, and keeps serving until the close arrives.
  pure def t_service_fail(s: St, source: str): St =
    val held_result = source == "held" and s.stage == 3 and not(s.key_applied) and not(s.key_retired)
    val refused_start = source == "rej" and s.rej
    if ((held_result or refused_start) and not(s.closed))
      val give_up = s.retries + 1 > LIMIT
      { ...rec(s, "service_fail", s.key_gen, s.key_serial, source, 0), retries: s.retries + 1,
        failed: s.failed or give_up, close_intent: s.close_intent or give_up,
        held: s.held or held_result,
        polls: s.polls + (if (held_result and not(s.held)) 1 else 0) }
    else refuse(s, "service_fail", s.key_gen, s.key_serial, source, 0)

  // Retire: session Cancelling and the matching terminal result arrived. The cancelled
  // job is retired INSTEAD of applied; the session returns to Ready.
  pure def t_retire(s: St, g: int, sr: int, k: str): St =
    if (s.stage == 3 and s.cancelling and not(s.closed) and not(s.key_applied)
        and not(s.key_retired) and g == s.key_gen and sr == s.key_serial and k == s.key_kind)
      { ...rec(s, "retire", g, sr, k, 0), retired: s.retired + 1, key_retired: true,
        cancelling: false, retries: 0, held: true, polls: s.polls + (if (s.held) 0 else 1) }
    else refuse(s, "retire", g, sr, k, 0)

  // A refused start completes as a diagnostic, unless the user cancelled meanwhile.
  pure def t_complete_rej(s: St): St =
    if (s.rej and not(s.cancelling) and not(s.closed))
      { ...rec(s, "complete_rej", s.key_gen, s.key_serial, s.key_kind, 0), rej: false, retries: 0 }
    else refuse(s, "complete_rej", s.key_gen, s.key_serial, s.key_kind, 0)

  // A cancelled refused start retires from the rejection itself: no worker envelope will
  // ever arrive, so waiting for one would strand the session in Cancelling.
  pure def t_retire_rej(s: St): St =
    if (s.rej and s.cancelling and not(s.closed))
      { ...rec(s, "retire_rej", s.key_gen, s.key_serial, s.key_kind, 0),
        rej: false, cancelling: false, retries: 0 }
    else refuse(s, "retire_rej", s.key_gen, s.key_serial, s.key_kind, 0)

  // Release returns the slot. A key is released only after it was resolved (applied or
  // retired) or the session closed; the per-key flags end with the key.
  pure def t_release(s: St): St =
    if (s.stage == 3 and (s.key_applied or s.key_retired or s.closed))
      { ...rec(s, "release", s.key_gen, s.key_serial, s.key_kind, 0),
        stage: 0, released: s.released + 1, stopped: false, cancelling: false,
        key_applied: false, key_retired: false, retries: 0, child: 0, held: false,
        polls: s.polls + (if (s.held) 0 else 1) }
    else refuse(s, "release", s.key_gen, s.key_serial, s.key_kind, 0)

  // A new generation restarts serials (reusing serial 1) once the ledger is idle.
  pure def t_new_generation(s: St): St =
    if (s.stage == 0 and s.gen == 1 and not(s.closed) and not(s.rej))
      { ...rec(s, "new_generation", 2, 0, "", 0), gen: 2, next_serial: 1 }
    else refuse(s, "new_generation", 2, 0, "", 0)

  // Native callbacks: bounded reentrancy; none can enter after destroy.
  pure def t_enter(s: St): St =
    if (not(s.destroyed) and s.refs < MAX_REFS) { ...rec(s, "enter", 0, 0, "", 0), refs: s.refs + 1 }
    else refuse(s, "enter", 0, 0, "", 0)

  pure def t_exit(s: St): St =
    if (s.refs > 0) { ...rec(s, "exit", 0, 0, "", 0), refs: s.refs - 1 }
    else refuse(s, "exit", 0, 0, "", 0)

  pure def t_submit(s: St): St =
    if (not(s.closed) and s.gpu < MAX_GPU) { ...rec(s, "submit", 0, 0, "", 0), gpu: s.gpu + 1 }
    else refuse(s, "submit", 0, 0, "", 0)

  pure def t_finish(s: St): St =
    if (s.gpu > 0) { ...rec(s, "finish", 0, 0, "", 0), gpu: s.gpu - 1 }
    else refuse(s, "finish", 0, 0, "", 0)

  // Input ownership: composition and Hop exclude each other and ordinary dispatch.
  pure def t_own(s: St, o: str): St =
    if (s.owner == "ordinary" and (o == "composing" or o == "hop") and not(s.closed))
      { ...rec(s, "own", 0, 0, o, 0), owner: o }
    else refuse(s, "own", 0, 0, o, 0)

  pure def t_disown(s: St): St =
    if (s.owner != "ordinary") { ...rec(s, "disown", 0, 0, s.owner, 0), owner: "ordinary" }
    else refuse(s, "disown", 0, 0, "", 0)

  // Close is absorbing: it ends ownership, WITHDRAWS any unused credit (so the authority
  // sum stays exact) and records the ledger_shutdown stop for a live key.
  pure def t_close(s: St): St =
    { ...rec(s, "close", 0, 0, "", 0),
      closed: true, cancelling: false, owner: "ordinary", credit: 0, withdrawn: s.withdrawn + s.credit,
      stopped: (if (s.stage == 1 or s.stage == 2) true else s.stopped) }

  pure def t_destroy(s: St): St =
    if (s.closed and s.refs == 0 and s.gpu == 0 and s.stage == 0 and s.child == 0)
      { ...rec(s, "destroy", 0, 0, "", 0), destroyed: true }
    else refuse(s, "destroy", 0, 0, "", 0)

  // --- actions ------------------------------------------------------------------------
  action mint: bool = commit(t_mint(cur))
  action start(kind: str): bool = commit(t_start(cur, kind))
  action reject_start(kind: str): bool = commit(t_reject_start(cur, kind))
  action take: bool = commit(t_take(cur))
  action spawn: bool = commit(t_spawn(cur))
  action signal: bool = commit(t_signal(cur))
  action reap: bool = commit(t_reap(cur))
  action capture(stream: str, n: int): bool = commit(t_capture(cur, stream, n))
  action publish: bool = commit(t_publish(cur))
  action fail_spawn: bool = commit(t_fail_spawn(cur))
  action cancel: bool = commit(t_cancel(cur))
  action stop(g: int, s: int, k: str): bool = commit(t_stop(cur, g, s, k))
  action apply(g: int, s: int, k: str): bool = commit(t_apply(cur, g, s, k))
  action service_fail(source: str): bool = commit(t_service_fail(cur, source))
  action retire(g: int, s: int, k: str): bool = commit(t_retire(cur, g, s, k))
  action complete_rej: bool = commit(t_complete_rej(cur))
  action retire_rej: bool = commit(t_retire_rej(cur))
  action release: bool = commit(t_release(cur))
  action new_generation: bool = commit(t_new_generation(cur))
  action enter: bool = commit(t_enter(cur))
  action exit_cb: bool = commit(t_exit(cur))
  action submit: bool = commit(t_submit(cur))
  action finish: bool = commit(t_finish(cur))
  action own(o: str): bool = commit(t_own(cur, o))
  action disown: bool = commit(t_disown(cur))
  action close: bool = commit(t_close(cur))
  action destroy: bool = commit(t_destroy(cur))

  action step = any {
    mint,
    nondet k = KINDS.oneOf()
    start(k),
    nondet k = KINDS.oneOf()
    reject_start(k),
    take, spawn, signal, reap, publish, fail_spawn, cancel,
    nondet source = Set("held", "rej").oneOf()
    service_fail(source),
    complete_rej, retire_rej,
    nondet stream = Set("out", "err").oneOf()
    nondet n = Set(0, 1, 2, 3).oneOf()
    capture(stream, n),
    nondet g = GENS.oneOf()
    nondet s = Set(1, 2).oneOf()
    nondet k = KINDS.oneOf()
    stop(g, s, k),
    nondet g = GENS.oneOf()
    nondet s = Set(1, 2).oneOf()
    nondet k = KINDS.oneOf()
    apply(g, s, k),
    nondet g = GENS.oneOf()
    nondet s = Set(1, 2).oneOf()
    nondet k = KINDS.oneOf()
    retire(g, s, k),
    release, new_generation, enter, exit_cb, submit, finish,
    nondet o = Set("composing", "hop").oneOf()
    own(o),
    disown, close, destroy,
  }

  // --- invariants -------------------------------------------------------------------
  val stage_ok = stage >= 0 and stage <= 3
  val conserved = started == released + (if (stage == 0) 0 else 1)
  // Every credit is spent, refused, withdrawn or unused: close can no longer break this.
  val authority = started + rejects + credit + withdrawn == minted and credit <= 1
  val stop_excludes_apply = (stopped implies not(key_applied))
  val stop_live = (stopped implies stage != 0)
  val stop_cause = (stopped implies (cancelling or key_retired or closed))
  val apply_retire_exclusive = not(key_applied and key_retired)
  val resolution_live = ((key_applied or key_retired) implies stage == 3)
  val resolved_le_started = applied + retired <= started
  val resolved_ok = applied + retired + (if (stage != 0 and not(key_applied) and not(key_retired)) 1 else 0) <= started
  val cancel_ok = (cancelling implies ((stage != 0 or rej) and not(key_applied) and not(key_retired)))
  val rej_ok = (rej implies stage == 0)
  val retries_ok = retries >= 0 and (retries > 0 implies (stage == 3 or rej))
  val failed_ok = (retries > LIMIT implies failed) and failed == close_intent
  val polls_ok = polls == released + (if (held) 1 else 0) and (held implies stage == 3)
  val child_ok = child <= 2 and (child == 1 implies stage == 2)
  val signals_need_child = signals == 0 or started > 0
  val capture_bounded = out.length() <= CAP and err.length() <= CAP
  val owner_ok = owner == "ordinary" or owner == "composing" or owner == "hop"
  val destroyed_ok = (destroyed implies (closed and refs == 0 and gpu == 0 and stage == 0 and child == 0))
  val closed_no_credit = (closed implies credit == 0)
  val refs_ok = refs >= 0 and refs <= MAX_REFS and gpu >= 0 and gpu <= MAX_GPU
  val serial_ok = next_serial >= 1 and (stage != 0 implies key_serial >= 1 and key_serial < next_serial)

  // Identity reuse across generations is allowed but never confuses an application:
  // an applied key always carries the current ledger identity.
  val key_identity_ok = ((key_applied or key_retired) implies (key_gen >= 1 and key_gen <= gen))

  // --- transition properties on a single state (op and inputs are recorded) --------
  val start_recorded = (op == "start" and ok) implies (
    stage == 1 and key_gen == in_gen and key_serial == in_serial and key_kind == in_kind
  )
  val reject_recorded = (op == "reject_start" and ok) implies (rej and stage == 0 and credit == 0)
  val apply_recorded = (op == "apply" and ok) implies (
    key_applied and not(stopped) and not(cancelling) and not(key_retired) and
    key_gen == in_gen and key_serial == in_serial
  )
  val retire_recorded = (op == "retire" and ok) implies (
    key_retired and not(key_applied) and not(cancelling) and
    key_gen == in_gen and key_serial == in_serial
  )
  // A successful signal needs an unreaped child (the child is unchanged by signal).
  val signal_recorded = (op == "signal" and ok) implies (child == 1 and stage == 2)
  val release_recorded = (op == "release" and ok) implies (stage == 0 and released == started)
  val refused_recorded = (not(ok)) implies (op != "init")
  val transition_safe = and {
    start_recorded, reject_recorded, apply_recorded, retire_recorded, signal_recorded,
    release_recorded, refused_recorded,
  }

  val safe = and {
    stage_ok, conserved, authority, stop_excludes_apply, stop_live, stop_cause,
    apply_retire_exclusive, resolution_live, resolved_le_started, resolved_ok, cancel_ok,
    rej_ok, retries_ok, failed_ok, polls_ok, child_ok, signals_need_child, capture_bounded, owner_ok,
    destroyed_ok, closed_no_credit, refs_ok, serial_ok, key_identity_ok, transition_safe,
  }

  // --- named interleavings (deterministic tests) -----------------------------------
  // `.expect(p)` checks p on the current state WITHOUT appending a transition row, so
  // each ITF state is one recorded action and replay executes it exactly once.

  // A duplicate delivery while a credit is unused is refused; a second fresh delivery
  // while the first job is busy yields a credit that cannot start.
  run duplicate_return_Test = {
    init.then(mint).then(mint)
      .expect(minted == 1 and credit == 1 and not(ok) and op == "mint")
      .then(start("run"))
      .expect(started == 1 and credit == 0 and ok)
      .then(mint).then(start("run"))
      .expect(started == 1 and credit == 1 and not(ok) and op == "start")
  }

  run stop_before_spawn_Test = {
    init.then(mint).then(start("run")).then(cancel).then(take)
      .then(stop(1, 1, "run")).then(spawn)           // refused: stop recorded
      .expect(child == 0 and stopped and not(ok))
      .then(publish).then(apply(1, 1, "run"))        // refused: cancelling
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "run"))
      .expect(retired == 1 and key_retired and not(cancelling) and ok)
      .then(release)
      .expect(released == 1 and stage == 0 and not(key_retired))
  }

  // Minimized from seed 12345, trace 16. A closed session is no longer cancelling.
  run close_cancelling_Test = {
    init.then(mint).then(start("run")).then(cancel)
      .expect(cancelling and not(closed))
      .then(close)
      .expect(closed and not(cancelling) and stopped and stage == 1)
  }

  run stop_during_spawn_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn).then(cancel)
      .then(stop(1, 1, "run")).then(signal).then(reap).then(publish)
      .then(apply(1, 1, "run"))
      .expect(signals == 1 and applied == 0 and not(ok))
      .then(retire(1, 1, "run")).then(release)
      .expect(retired == 1 and released == 1)
  }

  // The result is published before the cancel's stop arrives: the stop is late, and the
  // cancelled job is retired, not applied.
  run publish_first_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn).then(reap).then(publish)
      .then(cancel)
      .then(stop(1, 1, "run"))                       // late: refused by stage
      .expect(not(stopped) and not(ok))
      .then(apply(1, 1, "run"))                      // refused: cancelling
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "run")).then(release)
      .expect(applied == 0 and retired == 1 and released == 1)
  }

  run cancel_repeated_1_Test = {
    init.then(mint).then(start("run")).then(take).then(publish).then(cancel)
      .then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "run")).then(release)
      .expect(released == 1 and stage == 0)
  }

  run cancel_repeated_16_Test = {
    init.then(mint).then(start("run")).then(take).then(publish).then(cancel)
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "run")).then(release)
      .expect(released == 1 and stage == 0)
  }

  run close_repeated_1_Test = {
    init.then(mint).then(start("run")).then(take).then(publish).then(close)
      .then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(release)
      .expect(released == 1 and stage == 0)
  }

  run close_repeated_16_Test = {
    init.then(mint).then(start("run")).then(take).then(publish).then(close)
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(release)
      .expect(released == 1 and stage == 0)
  }

  run close_published_Test = {
    init.then(mint).then(start("run")).then(take).then(publish).then(close)
      .then(apply(1, 1, "run"))
      .expect(closed and applied == 0 and not(ok))
      .then(release)
      .expect(released == 1 and stage == 0)
  }

  // Every apply that must not take the result: before publication, stale, wrong kind, on a
  // held result, already resolved and after release. Only the valid Published one may poll.
  run poll_attempts_Test = {
    init.then(mint).then(start("run")).then(take)
      .then(apply(1, 1, "run"))
      .expect(not(ok) and polls == 0)
      .then(publish)
      .then(apply(2, 1, "run")).then(apply(1, 1, "cd"))
      .expect(not(ok) and polls == 0 and not(held))
      .then(service_fail("held"))
      .expect(held and polls == 1)
      .then(apply(2, 1, "run"))
      .expect(not(ok) and polls == 1)
      .then(apply(1, 1, "cd"))
      .expect(not(ok) and polls == 1)
      .then(service_fail("held"))
      .then(apply(1, 1, "run"))
      .expect(ok and applied == 1 and polls == 1)
      .then(apply(1, 1, "run"))
      .expect(not(ok) and applied == 1 and polls == 1)
      .then(release)
      .then(apply(1, 1, "run"))
      .expect(not(ok) and applied == 1 and polls == 1 and released == 1)
  }

  run cancel_first_Test = {
    init.then(mint).then(start("cd")).then(cancel).then(stop(1, 1, "cd")).then(take)
      .then(publish).then(apply(1, 1, "cd"))
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "cd")).then(release)
      .expect(retired == 1 and released == 1)
  }

  // Applied normally: a later cancel and a stop are refused, and so is a retirement.
  run apply_first_Test = {
    init.then(mint).then(start("cd")).then(take).then(publish).then(apply(1, 1, "cd"))
      .then(cancel)                                  // refused: already applied
      .expect(not(ok) and not(cancelling))
      .then(stop(1, 1, "cd"))                        // late
      .expect(key_applied and not(stopped) and not(ok))
      .then(retire(1, 1, "cd"))                      // refused: not cancelling
      .expect(retired == 0 and not(ok))
      .then(release)
      .expect(applied == 1 and retired == 0 and released == 1 and not(key_applied))
  }

  run stale_identity_across_generations_Test = {
    init.then(mint).then(start("run")).then(take).then(publish)
      .then(apply(1, 1, "run")).then(release)
      .then(new_generation).then(mint).then(start("run"))      // serial 1 reused in generation 2
      .expect(key_gen == 2 and key_serial == 1 and stage == 1)
      .then(take).then(publish)
      .then(apply(1, 1, "run"))                      // stale generation: refused
      .expect(applied == 1 and not(ok))
      .then(apply(2, 1, "cd"))                      // current identity, wrong kind
      .expect(applied == 1 and not(ok))
      .then(apply(2, 1, "run"))
      .expect(applied == 2 and ok)
  }

  // A held result that fails to apply is retried; cancelling while it is held retires
  // it (application refused) instead of applying it.
  run retry_then_cancel_Test = {
    init.then(mint).then(start("run")).then(take).then(fail_spawn)
      .then(service_fail("held"))
      .expect(retries == 1 and stage == 3 and ok)
      .then(release)                                 // refused: unresolved
      .expect(released == 0 and stage == 3 and not(ok))
      .then(cancel).then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(retire(1, 1, "run")).then(release)
      .expect(released == 1 and applied == 0 and retired == 1 and retries == 0)
  }

  // A refused Runner.start followed by Ctrl-C retires from the rejection.
  run rejected_start_cancel_Test = {
    init.then(mint).then(reject_start("run"))
      .expect(rej and stage == 0 and credit == 0 and rejects == 1 and started == 0)
      .then(mint).then(start("run"))                 // refused: session still running
      .expect(stage == 0 and not(ok) and credit == 1)
      .then(cancel)
      .expect(cancelling and ok)
      .then(complete_rej)                            // refused: cancelling
      .expect(rej and not(ok))
      .then(retire_rej)
      .expect(not(rej) and not(cancelling) and ok)
      .then(start("run"))
      .expect(stage == 1 and ok and started == 1)
  }

  // Close withdraws an unused credit: the authority sum stays exact.
  run close_withdraws_credit_Test = {
    init.then(mint).then(close)
      .expect(credit == 0 and withdrawn == 1 and started == 0 and minted == 1 and ok)
      .then(mint)
      .expect(minted == 1 and not(ok))
      .then(destroy)
      .expect(destroyed and ok)
  }

  run close_during_callback_Test = {
    init.then(enter).then(submit).then(close).then(destroy)   // refused: callback + frame live
      .expect(not(destroyed) and not(ok))
      .then(exit_cb).then(destroy)                           // refused: frame live
      .expect(not(destroyed))
      .then(finish).then(destroy)
      .expect(destroyed and ok)
      .then(enter)                                           // refused after destroy
      .expect(refs == 0 and not(ok))
  }

  run owner_exclusion_Test = {
    init.then(own("composing")).then(own("hop"))             // refused
      .expect(owner == "composing" and not(ok))
      .then(mint).then(start("run"))                         // refused: not ordinary
      .expect(stage == 0 and not(ok))
      .then(disown).then(start("run"))
      .expect(stage == 1 and ok)
  }

  run one_spawn_per_dispatch_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn).then(reap)
      .then(spawn).expect(not(ok))
      .then(fail_spawn).expect(not(ok))
      .then(publish).then(apply(1, 1, "run")).then(release)
      .then(mint).then(start("run")).then(take).then(spawn)
      .expect(ok and child == 1)
  }

  // At cap 4 both streams keep three bytes; two more on stdout truncate stdout alone.
  run capture_cap_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn)
      .then(capture("out", 1)).then(capture("err", 2))
      .expect(out == [97, 98, 99] and err == [88, 89, 90] and not(out_trunc) and not(err_trunc))
      .then(capture("out", 3))
      .expect(out == [97, 98, 99, 100] and err == [88, 89, 90] and out_trunc and not(err_trunc))
  }

  // Nine bytes of stdout at cap 4: the third chunk arrives whole on a full stream.
  run capture_full_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn)
      .then(capture("out", 1)).then(capture("out", 1))
      .expect(out == [97, 98, 99, 97] and out_trunc and out_omitted == 2)
      .then(capture("out", 1))
      .expect(out == [97, 98, 99, 97] and out_trunc and out_omitted == 5
              and err == [] and not(err_trunc) and err_omitted == 0)
  }

  run held_exhaust_Test = {
    init.then(mint).then(start("run")).then(take).then(publish)
      .then(63.reps(_ => service_fail("held")))
      .expect(retries == 63 and not(failed))
      .then(service_fail("held"))
      .expect(retries == 64 and not(failed) and not(close_intent))
      .then(service_fail("held"))
      .expect(retries == 65 and failed and close_intent and not(closed) and polls == 1 and released == 0)
      .then(close).then(apply(1, 1, "run"))
      .expect(applied == 0 and not(ok))
      .then(release)
      .expect(released == 1 and polls == 1)
  }

  run rej_exhaust_Test = {
    init.then(mint).then(reject_start("run"))
      .then(63.reps(_ => service_fail("rej")))
      .expect(retries == 63 and not(failed))
      .then(service_fail("rej"))
      .expect(retries == 64 and not(failed) and not(close_intent))
      .then(service_fail("rej"))
      .expect(retries == 65 and failed and close_intent and not(closed) and polls == 0)
      .then(close).then(service_fail("rej"))
      .expect(retries == 65 and not(ok))
  }

  // A later success resets the count; a cancelled result is retired once, not applied.
  run retry_recover_Test = {
    init.then(mint).then(start("run")).then(take).then(publish)
      .then(service_fail("held")).then(service_fail("held"))
      .then(apply(1, 1, "run"))
      .expect(applied == 1 and retries == 0 and polls == 1 and ok)
      .then(release)
      .expect(released == 1 and polls == 1)
      .then(mint).then(reject_start("run")).then(service_fail("rej"))
      .expect(retries == 1)
      .then(complete_rej)
      .expect(retries == 0 and not(rej) and ok)
  }

  run rej_cancel_recover_Test = {
    init.then(mint).then(reject_start("run")).then(service_fail("rej")).then(cancel)
      .then(service_fail("rej"))
      .expect(retries == 2 and ok)
      .then(retire_rej)
      .expect(retries == 0 and not(rej) and not(cancelling))
      .then(service_fail("rej"))
      .expect(not(ok) and retries == 0)
  }
}
