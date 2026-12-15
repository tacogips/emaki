// Bounded model of the native terminal lifetime, ownership and authority machine
// (odin/terminal/process ledger, view, app host). It is independent of the Odin
// implementation and of Lifetime.lean's encoding (it adds identities, generations,
// kinds, owners, stream captures and failures).
//
//   * two generations; the serial counter RESTARTS with each generation, so the same
//     serial value is reused across generations (identity = generation, serial, kind)
//   * both kinds: Run and Change_Dir
//   * two fresh deliveries may be minted over a run; a delivery credit is consumed by
//     exactly one start
//   * small stream cap (CAP) and bounded frame counter (MAX_GPU)
//   * input ownership: ordinary, composing (IME) and hop; at most one owner
//   * callbacks (refs), GPU frames, spawn failure, refusal, close and destroy
//
// Every transition records `op` and ALL its inputs in the post-state, from init on:
// `op`, `in_gen`, `in_serial`, `in_kind`, `in_n`. Refused transitions are recorded with
// `ok = false` and leave every other variable unchanged.
module native {
  val CAP = 4
  val MAX_GPU = 2
  val MAX_REFS = 2
  val MAX_MINT = 2
  val GENS = Set(1, 2)
  val KINDS = Set("run", "cd")

  var op: str
  var ok: bool
  var in_gen: int
  var in_serial: int
  var in_kind: str
  var in_n: int

  var gen: int            // current generation (1 or 2)
  var next_serial: int    // next serial within the generation (restarts at 1)
  var stage: int          // 0 idle, 1 queued, 2 working, 3 published
  var key_gen: int
  var key_serial: int
  var key_kind: str
  var stopped: bool
  var minted: int
  var credit: int
  var started: int
  var released: int
  var child: int
  var signals: int
  var applied: int
  var key_applied: bool
  var retired: int
  var key_retired: bool
  var captured: int       // bytes retained by the capped capture of the live job
  var dropped: int        // bytes dropped (cap reached) for the live job
  var refs: int
  var gpu: int
  var closed: bool
  var destroyed: bool
  var owner: str          // "ordinary" | "composing" | "hop"
  var failures: int       // injected spawn failures

  def stage_live = stage != 0

  action init = all {
    op' = "init", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
    gen' = 1, next_serial' = 1, stage' = 0, key_gen' = 0, key_serial' = 0, key_kind' = "",
    stopped' = false, minted' = 0, credit' = 0, started' = 0, released' = 0, child' = 0,
    signals' = 0, applied' = 0, key_applied' = false, retired' = 0, key_retired' = false,
    captured' = 0, dropped' = 0, refs' = 0, gpu' = 0, closed' = false, destroyed' = false,
    owner' = "ordinary", failures' = 0,
  }

  // --- helper: a refused transition changes nothing but the recorded op and inputs
  action refuse(o: str, g: int, s: int, k: str, n: int): bool = all {
    op' = o, ok' = false, in_gen' = g, in_serial' = s, in_kind' = k, in_n' = n,
    gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
    key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
    credit' = credit, started' = started, released' = released, child' = child,
    signals' = signals, applied' = applied, key_applied' = key_applied, retired' = retired,
    key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
    gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner, failures' = failures,
  }

  // A fresh delivery: allowed only when no unused credit exists, below the mint bound.
  action mint: bool =
    if (credit == 0 and not(closed) and minted < MAX_MINT) all {
      op' = "mint", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      minted' = minted + 1, credit' = 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped,
      started' = started, released' = released, child' = child, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("mint", 0, 0, "", 0)

  // Dispatch consumes the credit and keys the job (gen, serial, kind).
  action start(kind: str): bool =
    if (stage == 0 and credit == 1 and not(closed) and owner == "ordinary") all {
      op' = "start", ok' = true, in_gen' = gen, in_serial' = next_serial, in_kind' = kind,
      in_n' = 0,
      stage' = 1, credit' = 0, started' = started + 1, key_gen' = gen,
      key_serial' = next_serial, key_kind' = kind, next_serial' = next_serial + 1,
      stopped' = false, key_applied' = false, key_retired' = false, captured' = 0,
      dropped' = 0,
      gen' = gen, minted' = minted, released' = released, child' = child,
      signals' = signals, applied' = applied, retired' = retired, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("start", gen, next_serial, kind, 0)

  action take: bool =
    if (stage == 1) all {
      op' = "take", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      stage' = 2,
      gen' = gen, next_serial' = next_serial, key_gen' = key_gen, key_serial' = key_serial,
      key_kind' = key_kind, stopped' = stopped, minted' = minted, credit' = credit,
      started' = started, released' = released, child' = child, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("take", 0, 0, "", 0)

  // Spawn only for kind run; refused when a stop is already recorded (stop before spawn).
  action spawn: bool =
    if (stage == 2 and child == 0 and not(stopped) and key_kind == "run") all {
      op' = "spawn", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      child' = 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("spawn", key_gen, key_serial, key_kind, 0)

  // A signal requires an unreaped child.
  action signal: bool =
    if (child == 1) all {
      op' = "signal", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      signals' = signals + 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("signal", key_gen, key_serial, key_kind, 0)

  action reap: bool =
    if (child == 1) all {
      op' = "reap", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      child' = 0,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("reap", key_gen, key_serial, key_kind, 0)

  // Bounded prefix capture of n bytes from the live job's streams.
  action capture(n: int): bool =
    if (stage == 2 and n >= 0 and n <= 3) all {
      op' = "capture", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = n,
      captured' = captured + (if (n < CAP - captured) n else CAP - captured),
      dropped' = dropped + (if (n < CAP - captured) 0 else n - (CAP - captured)),
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, refs' = refs, gpu' = gpu,
      closed' = closed, destroyed' = destroyed, owner' = owner, failures' = failures,
    } else refuse("capture", key_gen, key_serial, key_kind, n)

  // Publication requires the child reaped (or never spawned).
  action publish: bool =
    if (stage == 2 and child == 0) all {
      op' = "publish", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      stage' = 3,
      gen' = gen, next_serial' = next_serial, key_gen' = key_gen, key_serial' = key_serial,
      key_kind' = key_kind, stopped' = stopped, minted' = minted, credit' = credit,
      started' = started, released' = released, child' = child, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("publish", key_gen, key_serial, key_kind, 0)

  // Spawn failure publishes a diagnostic for the same key without a child.
  action fail_spawn: bool =
    if (stage == 2 and child == 0 and key_kind == "run" and failures < 1) all {
      op' = "fail_spawn", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      stage' = 3, failures' = failures + 1,
      gen' = gen, next_serial' = next_serial, key_gen' = key_gen, key_serial' = key_serial,
      key_kind' = key_kind, stopped' = stopped, minted' = minted, credit' = credit,
      started' = started, released' = released, child' = child, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
    } else refuse("fail_spawn", key_gen, key_serial, key_kind, 0)

  // A stop names an identity; only the live key's identity records a stop, and only
  // before publication (Late/Stale otherwise).
  action stop(g: int, s: int, k: str): bool =
    if ((stage == 1 or stage == 2) and g == key_gen and s == key_serial) all {
      op' = "stop", ok' = true, in_gen' = g, in_serial' = s, in_kind' = k, in_n' = 0,
      stopped' = true,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, minted' = minted, credit' = credit,
      started' = started, released' = released, child' = child, signals' = signals,
      applied' = applied, key_applied' = key_applied, retired' = retired,
      key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
      gpu' = gpu, closed' = closed, destroyed' = destroyed, owner' = owner,
      failures' = failures,
    } else refuse("stop", g, s, k, 0)

  // Apply requires the exact identity, a published, non-stopped result, open session.
  action apply(g: int, s: int, k: str): bool =
    if (stage == 3 and not(stopped) and not(key_applied) and not(closed)
        and g == key_gen and s == key_serial and k == key_kind) all {
      op' = "apply", ok' = true, in_gen' = g, in_serial' = s, in_kind' = k, in_n' = 0,
      applied' = applied + 1, key_applied' = true,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, retired' = retired, key_retired' = key_retired,
      captured' = captured, dropped' = dropped, refs' = refs, gpu' = gpu,
      closed' = closed, destroyed' = destroyed, owner' = owner, failures' = failures,
    } else refuse("apply", g, s, k, 0)

  // Retirement consumes the identity at most once.
  action retire(g: int, s: int, k: str): bool =
    if (key_applied and not(key_retired) and g == key_gen and s == key_serial and k == key_kind) all {
      op' = "retire", ok' = true, in_gen' = g, in_serial' = s, in_kind' = k, in_n' = 0,
      retired' = retired + 1, key_retired' = true,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      captured' = captured, dropped' = dropped, refs' = refs, gpu' = gpu,
      closed' = closed, destroyed' = destroyed, owner' = owner, failures' = failures,
    } else refuse("retire", g, s, k, 0)

  action release: bool =
    if (stage == 3) all {
      op' = "release", ok' = true, in_gen' = key_gen, in_serial' = key_serial,
      in_kind' = key_kind, in_n' = 0,
      stage' = 0, released' = released + 1, stopped' = false,
      gen' = gen, next_serial' = next_serial, key_gen' = key_gen, key_serial' = key_serial,
      key_kind' = key_kind, minted' = minted, credit' = credit, started' = started,
      child' = child, signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, gpu' = gpu, closed' = closed,
      destroyed' = destroyed, owner' = owner, failures' = failures,
    } else refuse("release", key_gen, key_serial, key_kind, 0)

  // A new generation restarts serials (reusing serial 1) once the ledger is idle.
  action new_generation: bool =
    if (stage == 0 and gen == 1 and not(closed)) all {
      op' = "new_generation", ok' = true, in_gen' = 2, in_serial' = 0, in_kind' = "", in_n' = 0,
      gen' = 2, next_serial' = 1,
      stage' = stage, key_gen' = key_gen, key_serial' = key_serial, key_kind' = key_kind,
      stopped' = stopped, minted' = minted, credit' = credit, started' = started,
      released' = released, child' = child, signals' = signals, applied' = applied,
      key_applied' = key_applied, retired' = retired, key_retired' = key_retired,
      captured' = captured, dropped' = dropped, refs' = refs, gpu' = gpu,
      closed' = closed, destroyed' = destroyed, owner' = owner, failures' = failures,
    } else refuse("new_generation", 2, 0, "", 0)

  // Native callbacks: bounded reentrancy; none can enter after destroy.
  action enter: bool =
    if (not(destroyed) and refs < MAX_REFS) all {
      op' = "enter", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      refs' = refs + 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, gpu' = gpu, closed' = closed, destroyed' = destroyed,
      owner' = owner, failures' = failures,
    } else refuse("enter", 0, 0, "", 0)

  action exit_cb: bool =
    if (refs > 0) all {
      op' = "exit", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      refs' = refs - 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, gpu' = gpu, closed' = closed, destroyed' = destroyed,
      owner' = owner, failures' = failures,
    } else refuse("exit", 0, 0, "", 0)

  action submit: bool =
    if (not(closed) and gpu < MAX_GPU) all {
      op' = "submit", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      gpu' = gpu + 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, closed' = closed, destroyed' = destroyed,
      owner' = owner, failures' = failures,
    } else refuse("submit", 0, 0, "", 0)

  action finish: bool =
    if (gpu > 0) all {
      op' = "finish", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      gpu' = gpu - 1,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, closed' = closed, destroyed' = destroyed,
      owner' = owner, failures' = failures,
    } else refuse("finish", 0, 0, "", 0)

  // Input ownership: composition and Hop exclude each other and ordinary dispatch.
  action own(o: str): bool =
    if (owner == "ordinary" and (o == "composing" or o == "hop") and not(closed)) all {
      op' = "own", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = o, in_n' = 0,
      owner' = o,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, gpu' = gpu, closed' = closed,
      destroyed' = destroyed, failures' = failures,
    } else refuse("own", 0, 0, o, 0)

  action disown: bool =
    if (owner != "ordinary") all {
      op' = "disown", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = owner, in_n' = 0,
      owner' = "ordinary",
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, gpu' = gpu, closed' = closed,
      destroyed' = destroyed, failures' = failures,
    } else refuse("disown", 0, 0, "", 0)

  // Close is absorbing: it ends ownership and withdraws any unused credit.
  action close: bool = all {
    op' = "close", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
    closed' = true, owner' = "ordinary", credit' = 0,
    stopped' = (if (stage == 1 or stage == 2) true else stopped),   // ledger_shutdown records a stop
    gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
    key_serial' = key_serial, key_kind' = key_kind, minted' = minted,
    started' = started, released' = released, child' = child, signals' = signals,
    applied' = applied, key_applied' = key_applied, retired' = retired,
    key_retired' = key_retired, captured' = captured, dropped' = dropped, refs' = refs,
    gpu' = gpu, destroyed' = destroyed, failures' = failures,
  }

  action destroy: bool =
    if (closed and refs == 0 and gpu == 0 and stage == 0 and child == 0) all {
      op' = "destroy", ok' = true, in_gen' = 0, in_serial' = 0, in_kind' = "", in_n' = 0,
      destroyed' = true,
      gen' = gen, next_serial' = next_serial, stage' = stage, key_gen' = key_gen,
      key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped, minted' = minted,
      credit' = credit, started' = started, released' = released, child' = child,
      signals' = signals, applied' = applied, key_applied' = key_applied,
      retired' = retired, key_retired' = key_retired, captured' = captured,
      dropped' = dropped, refs' = refs, gpu' = gpu, closed' = closed, owner' = owner,
      failures' = failures,
    } else refuse("destroy", 0, 0, "", 0)

  action step = any {
    mint,
    nondet k = KINDS.oneOf()
    start(k),
    take, spawn, signal, reap, publish, fail_spawn,
    nondet n = Set(0, 1, 2, 3).oneOf()
    capture(n),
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
  val conserved = started == released + (if (stage == 0) 0 else 1)
  val authority = started + credit == minted and credit <= 1
  val stop_excludes_apply = (stopped implies not(key_applied))
  val stop_live = (stopped implies stage != 0)
  val applied_ok = applied + (if (stage != 0 and not(key_applied)) 1 else 0) <= started
  val retired_ok = retired + (if (key_applied and not(key_retired)) 1 else 0) <= applied
  val retired_implies_applied = (key_retired implies key_applied)
  val child_ok = child <= 1 and (child == 1 implies stage == 2)
  val signals_need_child = signals == 0 or started > 0
  val capture_bounded = captured <= CAP and captured >= 0 and dropped >= 0
  val owner_ok = owner == "ordinary" or owner == "composing" or owner == "hop"
  val destroyed_ok = (destroyed implies (closed and refs == 0 and gpu == 0 and stage == 0 and child == 0))
  val closed_no_credit = (closed implies credit == 0)
  val refs_ok = refs >= 0 and refs <= MAX_REFS and gpu >= 0 and gpu <= MAX_GPU
  val serial_ok = next_serial >= 1 and (stage != 0 implies key_serial >= 1 and key_serial < next_serial)

  // Identity reuse across generations is allowed but never confuses an application:
  // an applied key always carries the current ledger identity.
  val key_identity_ok = (key_applied implies (key_gen >= 1 and key_gen <= gen))

  val safe = and {
    conserved, authority, stop_excludes_apply, stop_live, applied_ok, retired_ok,
    retired_implies_applied, child_ok, signals_need_child, capture_bounded, owner_ok,
    destroyed_ok, closed_no_credit, refs_ok, serial_ok, key_identity_ok,
  }

  // --- transition properties on a single state (op and inputs are recorded) --------
  // A successful start always follows a credit and a quiescent ledger; a recorded start
  // carries the current generation and the previous next_serial.
  val start_recorded = (op == "start" and ok) implies (
    stage == 1 and key_gen == in_gen and key_serial == in_serial and key_kind == in_kind
  )
  val apply_recorded = (op == "apply" and ok) implies (
    key_applied and not(stopped) and key_gen == in_gen and key_serial == in_serial
  )
  val refused_recorded = (not(ok)) implies (op != "init")
  val transition_safe = and { start_recorded, apply_recorded, refused_recorded }

  // --- named interleavings (deterministic tests) -----------------------------------
  run duplicate_return_Test = {
    init.then(mint).then(start("run")).then(mint)   // second credit while live
      .then(start("run"))                            // refused: ledger busy
      .then(all { assert(started == 1 and credit == 1 and not(ok) and op == "start"), step_hold })
  }

  action step_hold: bool = all {
    op' = op, ok' = ok, in_gen' = in_gen, in_serial' = in_serial, in_kind' = in_kind,
    in_n' = in_n, gen' = gen, next_serial' = next_serial, stage' = stage,
    key_gen' = key_gen, key_serial' = key_serial, key_kind' = key_kind, stopped' = stopped,
    minted' = minted, credit' = credit, started' = started, released' = released,
    child' = child, signals' = signals, applied' = applied, key_applied' = key_applied,
    retired' = retired, key_retired' = key_retired, captured' = captured,
    dropped' = dropped, refs' = refs, gpu' = gpu, closed' = closed, destroyed' = destroyed,
    owner' = owner, failures' = failures,
  }

  run stop_before_spawn_Test = {
    init.then(mint).then(start("run")).then(take)
      .then(stop(1, 1, "run")).then(spawn)           // refused: stop recorded
      .then(all { assert(child == 0 and stopped and not(ok)), step_hold })
      .then(publish).then(apply(1, 1, "run"))        // refused: stopped
      .then(all { assert(applied == 0 and not(ok)), step_hold })
      .then(release)
      .then(all { assert(released == 1 and stage == 0), step_hold })
  }

  run stop_during_spawn_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn)
      .then(stop(1, 1, "run")).then(signal).then(reap).then(publish)
      .then(apply(1, 1, "run"))
      .then(all { assert(signals == 1 and applied == 0 and not(ok)), step_hold })
      .then(release)
  }

  run publish_first_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn).then(reap).then(publish)
      .then(stop(1, 1, "run"))                       // late: refused
      .then(all { assert(not(stopped) and not(ok)), step_hold })
      .then(apply(1, 1, "run")).then(retire(1, 1, "run")).then(release)
      .then(all { assert(applied == 1 and retired == 1 and released == 1), step_hold })
  }

  run cancel_first_Test = {
    init.then(mint).then(start("cd")).then(stop(1, 1, "cd")).then(take)
      .then(publish).then(apply(1, 1, "cd"))
      .then(all { assert(applied == 0 and not(ok)), step_hold })
      .then(release)
  }

  run apply_first_Test = {
    init.then(mint).then(start("cd")).then(take).then(publish).then(apply(1, 1, "cd"))
      .then(stop(1, 1, "cd"))                        // late
      .then(all { assert(key_applied and not(stopped)), step_hold })
      .then(retire(1, 1, "cd")).then(retire(1, 1, "cd"))  // second retirement refused
      .then(all { assert(retired == 1 and not(ok)), step_hold })
      .then(release)
  }

  run stale_identity_across_generations_Test = {
    init.then(mint).then(start("run")).then(take).then(publish)
      .then(apply(1, 1, "run")).then(retire(1, 1, "run")).then(release)
      .then(new_generation).then(mint).then(start("run"))      // serial 1 reused in generation 2
      .then(all { assert(key_gen == 2 and key_serial == 1 and stage == 1), step_hold })
      .then(take).then(publish)
      .then(apply(1, 1, "run"))                      // stale generation: refused
      .then(all { assert(applied == 1 and not(ok)), step_hold })
      .then(apply(2, 1, "run"))
      .then(all { assert(applied == 2 and ok), step_hold })
  }

  run retry_then_cancel_Test = {
    init.then(mint).then(start("run")).then(take).then(fail_spawn)
      .then(apply(1, 1, "run")).then(retire(1, 1, "run")).then(release)
      .then(mint).then(start("run")).then(stop(1, 2, "run")).then(take)
      .then(spawn)                                   // refused
      .then(publish).then(release)
      .then(all { assert(released == 2 and applied == 1), step_hold })
  }

  run close_during_callback_Test = {
    init.then(enter).then(submit).then(close).then(destroy)   // refused: callback + frame live
      .then(all { assert(not(destroyed) and not(ok)), step_hold })
      .then(exit_cb).then(destroy)                           // refused: frame live
      .then(all { assert(not(destroyed)), step_hold })
      .then(finish).then(destroy)
      .then(all { assert(destroyed and ok), step_hold })
      .then(enter)                                           // refused after destroy
      .then(all { assert(refs == 0 and not(ok)), step_hold })
  }

  run owner_exclusion_Test = {
    init.then(own("composing")).then(own("hop"))             // refused
      .then(all { assert(owner == "composing" and not(ok)), step_hold })
      .then(mint).then(start("run"))                         // refused: not ordinary
      .then(all { assert(stage == 0 and not(ok)), step_hold })
      .then(disown).then(start("run"))
      .then(all { assert(stage == 1 and ok), step_hold })
  }

  run capture_cap_Test = {
    init.then(mint).then(start("run")).then(take).then(spawn)
      .then(capture(3)).then(capture(3)).then(capture(3))
      .then(all { assert(captured == CAP and dropped == 5), step_hold })
  }
}
