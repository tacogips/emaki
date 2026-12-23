// Bounded, implementation-independent model of the odin/rich_paint ownership ledger
// (ledger.odin, driven by painter.odin, plan.odin and encode.odin).
//
// Two frame slots, at most two panels per frame, three cache pages of which at most two
// may be resident. The transition function `tx` is written from the rules in the header of
// ledger.odin and from design.md "Batching and ownership", not from the Odin procedures.
// replay/main.odin feeds the same decoded inputs to the production ledger procedures and
// compares every field after every step, including a witness copy of the pre-state.
//
// Handles are chosen by selector: "live" uses the slot's current generation, "stale" the
// previous one and "foreign" another owner. Inputs that stand for real GPU or CoreText
// outcomes are injected: `injectFailure` is a media callback or encoder failure while encoding.
// Page sets include duplicates and an out of range page. The generation ceiling CEIL is
// small so that exhaustion (a Dead slot, never reused) is reachable.
//
// Replay covers transitions only. It never exercises Metal, CoreText or the cache payload.
module paint {
  type Panel = { phase: str, pages: List[int] }
  type Frame = { phase: str, gen: int, panels: List[Panel] }
  type Led = {
    frames: List[Frame], pins: List[int], resident: List[bool], epochs: List[int], writes: List[int],
    submitted: int, retired: int, aborted: int, alive: bool
  }
  type Res = { err: str, slot: int, panel: int }
  type Step = { s: Led, r: Res }

  pure val FRAMES: int = 2
  pure val MAXP: int = 2
  pure val PAGES: int = 3
  pure val CAP: int = 2
  pure val CEIL: int = 3

  pure val FRAME_IDX: List[int] = List(0, 1)
  pure val OPS: Set[str] = Set("begin", "prepare", "encode", "submit", "abort", "complete", "load", "evict", "reset", "write", "destroy")
  // Lists with repeats weight the random choice toward the live, successful path.
  pure val SELS: List[str] = List("live", "live", "live", "live", "live", "stale", "foreign")
  pure val FAILS: List[bool] = List(false, false, false, true)
  pure val PAGE_SETS: List[List[int]] = List(
    List(), List(0), List(1), List(2), List(0, 1), List(1, 2), List(0, 1, 2), List(0, 0), List(5)
  )

  pure val F0: Frame = { phase: "free", gen: 1, panels: List() }
  pure val L0: Led = {
    frames: List(F0, F0), pins: List(0, 0, 0), resident: List(false, false, false), epochs: List(0, 0, 0),
    writes: List(0, 0, 0), submitted: 0, retired: 0, aborted: 0, alive: true
  }

  var op: str
  var a_frame: int
  var a_sel: str
  var a_panel: int
  var a_pages: List[int]
  var a_fail: bool
  var a_page: int
  var r_err: str
  var r_slot: int
  var r_panel: int
  var led: Led
  var pre: Led
  // Painter font lookup (weight-identity.md). Resident faces in font id order.
  var a_face: int
  var r_face: int
  var fonts: List[int]
  var pre_fonts: List[int]

  // Faces 0, 1, 2 share a name and size at three coordinates, 3 has no axis, 4 has
  // another name and 5 carries an invalid coordinate. MAXF forces the capacity error.
  pure val MAXF: int = 3
  pure val BAD_FACE: int = 5
  pure val FACE_OPS: List[str] = List("face", "face", "face", "face", "face", "forget")

  type Lookup_Step = { list: List[int], err: str, id: int }

  pure def find_face(fs: List[int], f: int): int =
    range(0, fs.length()).foldl(-1, (at, k) => if (at == -1 and fs.nth(k) == f) k else at)

  pure def tx_face(fs: List[int], o: str, f: int): Lookup_Step =
    if (o == "forget") { list: List(), err: "none", id: 0 }
    else if (f == BAD_FACE) { list: fs, err: "bad_face", id: 0 }
    else {
      val at = find_face(fs, f)
      if (at >= 0) { list: fs, err: "none", id: at }
      else if (length(fs) >= MAXF) { list: fs, err: "limit", id: 0 }
      else { list: fs.append(f), err: "none", id: length(fs) }
    }

  pure def live(f: Frame): bool = or {
    f.phase == "open", f.phase == "poisoned", f.phase == "submitted"
  }

  pure def rej(s: Led, e: str): Step = { s: s, r: { err: e, slot: 0, panel: 0 } }

  pure def okay(s: Led, slot: int, panel: int): Step = { s: s, r: { err: "none", slot: slot, panel: panel } }

  pure def count_resident(rs: List[bool]): int = rs.foldl(0, (n, b) => if (b) n + 1 else n)

  // ledger_frame: owner first, then generation and Free/Dead slots.
  pure def frame_err(s: Led, i: int, sel: str): str =
    if (not(s.alive)) "not_ready"
    else if (sel == "foreign") "foreign"
    else if (sel == "stale") "stale"
    else if (s.frames.nth(i).phase == "free" or s.frames.nth(i).phase == "dead") "stale"
    else "none"

  // ledger_check_open: additionally the frame must be Open.
  pure def open_err(s: Led, i: int, sel: str): str = {
    val e = frame_err(s, i, sel)
    if (e != "none") e
    else {
      val ph = s.frames.nth(i).phase
      if (ph == "open") "none" else if (ph == "poisoned") "poisoned" else "wrong_phase"
    }
  }

  // Retire a slot: unpin every page of every panel, then raise the generation or, at the
  // ceiling, make the slot Dead so an identity is never reused.
  pure def retire(s: Led, i: int): Led = {
    val f = s.frames.nth(i)
    val pins2 = f.panels.foldl(s.pins, (ps, p) => p.pages.foldl(ps, (qs, pg) => qs.replaceAt(pg, qs.nth(pg) - 1)))
    val nf: Frame =
      if (f.gen >= CEIL) { phase: "dead", gen: f.gen, panels: List() }
      else { phase: "free", gen: f.gen + 1, panels: List() }
    { ...s, frames: s.frames.replaceAt(i, nf), pins: pins2 }
  }

  // The first failing page, in order: range, then residency, then duplicates.
  pure def page_err(s: Led, pages: List[int]): str =
    range(0, pages.length()).foldl("none", (e, k) =>
      if (e != "none") e
      else {
        val pg = pages.nth(k)
        if (pg < 0 or pg >= PAGES) "bad_input"
        else if (not(s.resident.nth(pg))) "stale"
        else if (pages.slice(0, k).foldl(false, (d, q) => d or q == pg)) "bad_input"
        else "none"
      })

  pure def tx_begin(s: Led): Step =
    if (not(s.alive)) rej(s, "not_ready")
    else {
      val frees = FRAME_IDX.select(k => s.frames.nth(k).phase == "free")
      if (length(frees) > 0) {
        val i = frees.head()
        okay({ ...s, frames: s.frames.replaceAt(i, { ...s.frames.nth(i), phase: "open", panels: List() }) }, i, 0)
      } else if (FRAME_IDX.select(k => s.frames.nth(k).phase == "dead").length() == FRAMES) rej(s, "exhausted")
      else rej(s, "busy")
    }

  pure def tx_prepare(s: Led, i: int, sel: str, pages: List[int]): Step = {
    val e = open_err(s, i, sel)
    val f = s.frames.nth(i)
    if (e != "none") rej(s, e)
    else if (length(f.panels) >= MAXP) rej(s, "limit")
    else {
      val pe = page_err(s, pages)
      if (pe != "none") rej(s, pe)
      else {
        val pins2 = pages.foldl(s.pins, (ps, pg) => ps.replaceAt(pg, ps.nth(pg) + 1))
        val nf = { ...f, panels: f.panels.append({ phase: "prepared", pages: pages }) }
        okay({ ...s, frames: s.frames.replaceAt(i, nf), pins: pins2 }, i, length(f.panels))
      }
    }
  }

  pure def tx_encode(s: Led, i: int, sel: str, pn: int, injectFailure: bool): Step = {
    val e = open_err(s, i, sel)
    val f = s.frames.nth(i)
    if (e != "none") rej(s, e)
    else if (pn >= length(f.panels)) rej(s, "stale")
    else if (f.panels.nth(pn).phase != "prepared") rej(s, "wrong_phase")
    else if (injectFailure) {
      // The encoder state is unknown: the frame is poisoned and the panel stays prepared.
      val nf = { ...f, phase: "poisoned" }
      { s: { ...s, frames: s.frames.replaceAt(i, nf) }, r: { err: "callback", slot: 0, panel: 0 } }
    } else {
      val np = { ...f.panels.nth(pn), phase: "encoded" }
      val nf = { ...f, panels: f.panels.replaceAt(pn, np) }
      okay({ ...s, frames: s.frames.replaceAt(i, nf) }, 0, 0)
    }
  }

  pure def tx_submit(s: Led, i: int, sel: str): Step = {
    val e = open_err(s, i, sel)
    if (e != "none") rej(s, e)
    else {
      val nf = { ...s.frames.nth(i), phase: "submitted" }
      okay({ ...s, frames: s.frames.replaceAt(i, nf), submitted: s.submitted + 1 }, 0, 0)
    }
  }

  pure def tx_abort(s: Led, i: int, sel: str): Step = {
    val e = frame_err(s, i, sel)
    if (e != "none") rej(s, e)
    else {
      val ph = s.frames.nth(i).phase
      if (ph != "open" and ph != "poisoned") rej(s, "wrong_phase")
      else okay({ ...retire(s, i), aborted: s.aborted + 1 }, 0, 0)
    }
  }

  pure def tx_complete(s: Led, i: int, sel: str): Step = {
    val e = frame_err(s, i, sel)
    if (e != "none") rej(s, e)
    else if (s.frames.nth(i).phase != "submitted") rej(s, "wrong_phase")
    else okay({ ...retire(s, i), retired: s.retired + 1 }, 0, 0)
  }

  pure def tx_load(s: Led, pg: int): Step =
    if (not(s.alive)) rej(s, "not_ready")
    else if (pg < 0 or pg >= PAGES) rej(s, "bad_input")
    else if (s.resident.nth(pg)) okay(s, 0, 0)
    else if (count_resident(s.resident) >= CAP) rej(s, "limit")
    else okay({ ...s, resident: s.resident.replaceAt(pg, true) }, 0, 0)

  pure def tx_evict(s: Led, pg: int): Step =
    if (not(s.alive)) rej(s, "not_ready")
    else if (pg < 0 or pg >= PAGES) rej(s, "bad_input")
    else if (not(s.resident.nth(pg))) rej(s, "stale")
    else if (s.pins.nth(pg) != 0) rej(s, "pinned")
    else okay({ ...s, resident: s.resident.replaceAt(pg, false), epochs: s.epochs.replaceAt(pg, s.epochs.nth(pg) + 1) }, 0, 0)

  // Atlas page reset (ledger_reset): the page stays resident but its contents are replaced,
  // so a new epoch starts. Only an unpinned resident page may be reset.
  pure def tx_reset(s: Led, pg: int): Step =
    if (not(s.alive)) rej(s, "not_ready")
    else if (pg < 0 or pg >= PAGES) rej(s, "bad_input")
    else if (not(s.resident.nth(pg))) rej(s, "stale")
    else if (s.pins.nth(pg) != 0) rej(s, "pinned")
    else okay({ ...s, epochs: s.epochs.replaceAt(pg, s.epochs.nth(pg) + 1) }, 0, 0)

  // References of submitted frames only: the pages a pending command buffer may be reading.
  pure def sub_refs(s: Led, pg: int): int =
    s.frames.foldl(0, (n, f) =>
      if (f.phase == "submitted") n + f.panels.foldl(0, (m, p) => m + p.pages.foldl(0, (c, q) => if (q == pg) c + 1 else c))
      else n)

  // CPU texel write into a resident page (atlas_write): refused while a submitted frame
  // references the page, even though pages of open frames stay writable.
  pure def tx_write(s: Led, pg: int): Step =
    if (not(s.alive)) rej(s, "not_ready")
    else if (pg < 0 or pg >= PAGES) rej(s, "bad_input")
    else if (not(s.resident.nth(pg))) rej(s, "stale")
    else if (sub_refs(s, pg) != 0) rej(s, "pinned")
    else okay({ ...s, writes: s.writes.replaceAt(pg, s.writes.nth(pg) + 1) }, 0, 0)

  // Destroy is terminal: while any frame is pending it fails and changes nothing.
  pure def tx_destroy(s: Led): Step =
    if (not(s.alive)) okay(s, 0, 0)
    else if (s.frames.foldl(false, (b, f) => b or live(f))) rej(s, "pinned")
    else okay({ ...L0, alive: false }, 0, 0)

  pure def tx(s: Led, o: str, fi: int, sel: str, pn: int, pages: List[int], injectFailure: bool, pg: int): Step =
    if (o == "begin") tx_begin(s)
    else if (o == "prepare") tx_prepare(s, fi, sel, pages)
    else if (o == "encode") tx_encode(s, fi, sel, pn, injectFailure)
    else if (o == "submit") tx_submit(s, fi, sel)
    else if (o == "abort") tx_abort(s, fi, sel)
    else if (o == "complete") tx_complete(s, fi, sel)
    else if (o == "load") tx_load(s, pg)
    else if (o == "evict") tx_evict(s, pg)
    else if (o == "reset") tx_reset(s, pg)
    else if (o == "write") tx_write(s, pg)
    else tx_destroy(s)

  action init: bool = all {
    op' = "init",
    a_frame' = 0,
    a_sel' = "live",
    a_panel' = 0,
    a_pages' = List(),
    a_fail' = false,
    a_page' = 0,
    r_err' = "none",
    r_slot' = 0,
    r_panel' = 0,
    led' = L0,
    pre' = L0,
    a_face' = 0,
    r_face' = 0,
    fonts' = List(),
    pre_fonts' = List(),
  }

  action act(o: str, fi: int, sel: str, pn: int, pages: List[int], injectFailure: bool, pg: int): bool = {
    val st = tx(led, o, fi, sel, pn, pages, injectFailure, pg)
    all {
      op' = o,
      a_frame' = fi,
      a_sel' = sel,
      a_panel' = pn,
      a_pages' = pages,
      a_fail' = injectFailure,
      a_page' = pg,
      r_err' = st.r.err,
      r_slot' = st.r.slot,
      r_panel' = st.r.panel,
      led' = st.s,
      pre' = led,
      a_face' = 0,
      r_face' = 0,
      fonts' = fonts,
      pre_fonts' = fonts,
    }
  }

  action face_act(o: str, f: int): bool = {
    val st = tx_face(fonts, o, f)
    all {
      op' = o,
      a_frame' = 0,
      a_sel' = "live",
      a_panel' = 0,
      a_pages' = List(),
      a_fail' = false,
      a_page' = 0,
      r_err' = st.err,
      r_slot' = 0,
      r_panel' = 0,
      led' = led,
      pre' = led,
      a_face' = f,
      r_face' = st.id,
      fonts' = st.list,
      pre_fonts' = fonts,
    }
  }

  action ledger_step = {
    nondet o = OPS.oneOf()
    nondet fi = Set(0, 1).oneOf()
    nondet si = 0.to(length(SELS) - 1).oneOf()
    nondet pn = Set(0, 1, 2).oneOf()
    nondet pi = 0.to(length(PAGE_SETS) - 1).oneOf()
    nondet fl = 0.to(length(FAILS) - 1).oneOf()
    nondet pg = Set(0, 1, 2, 3).oneOf()
    act(o, fi, SELS.nth(si), pn, PAGE_SETS.nth(pi), FAILS.nth(fl), pg)
  }

  action face_step = {
    nondet k = 0.to(length(FACE_OPS) - 1).oneOf()
    nondet f = 0.to(BAD_FACE).oneOf()
    face_act(FACE_OPS.nth(k), f)
  }

  action step = any {
    ledger_step,
    face_step,
  }

  // ----- independent invariants -----

  pure def refs(s: Led, pg: int): int =
    s.frames.foldl(0, (n, f) =>
      if (live(f)) n + f.panels.foldl(0, (m, p) => m + p.pages.foldl(0, (c, q) => if (q == pg) c + 1 else c))
      else n)

  pure def distinct(l: List[int]): bool = range(0, l.length()).foldl(true, (b, k) => b and not(l.slice(0, k).foldl(false, (d, q) => d or q == l.nth(k))))

  pure def frame_ok(s: Led, f: Frame): bool = and {
    Set("free", "open", "poisoned", "submitted", "dead").contains(f.phase),
    f.gen >= 1,
    f.gen <= CEIL,
    (f.phase == "dead") implies f.gen == CEIL,
    not(live(f)) implies length(f.panels) == 0,
    length(f.panels) <= MAXP,
    f.panels.foldl(true, (b, p) => and {
      b,
      Set("prepared", "encoded").contains(p.phase),
      distinct(p.pages),
      p.pages.foldl(true, (c, q) => c and q >= 0 and q < PAGES and s.resident.nth(q)),
    }),
  }

  val before: Frame = pre.frames.nth(a_frame)
  val after: Frame = led.frames.nth(a_frame)

  val inv_frames: bool = led.frames.foldl(true, (b, f) => b and frame_ok(led, f))

  // pins equal the live references; nothing pinned is ever evicted or reused.
  val inv_pins: bool = and {
    Set(0, 1, 2).forall(pg => led.pins.nth(pg) == refs(led, pg)),
    Set(0, 1, 2).forall(pg => led.pins.nth(pg) > 0 implies led.resident.nth(pg)),
    count_resident(led.resident) <= CAP,
  }

  // Every submission is retired at most once: pending submissions are exactly the difference.
  val inv_counts: bool = and {
    led.retired <= led.submitted,
    led.frames.foldl(0, (n, f) => if (f.phase == "submitted") n + 1 else n) == led.submitted - led.retired,
  }

  // A rejected operation changes nothing; the only accepted-looking failure is the poisoned encode.
  val inv_atomic: bool =
    (op != "init" and r_err != "none" and not(op == "encode" and r_err == "callback")) implies led == pre

  // Generations only move when a slot is retired, and then by exactly one (or Dead at the ceiling).
  val inv_gen: bool = (op != "init" and led.alive and pre.alive) implies Set(0, 1).forall(k => and {
    led.frames.nth(k).gen >= pre.frames.nth(k).gen,
    led.frames.nth(k).gen <= pre.frames.nth(k).gen + 1,
    (led.frames.nth(k).gen > pre.frames.nth(k).gen) implies (
      (op == "abort" or op == "complete") and r_err == "none" and k == a_frame
    ),
  })

  val inv_evict: bool = (op == "evict" and r_err == "none") implies and {
    pre.pins.nth(a_page) == 0,
    pre.resident.nth(a_page),
    not(led.resident.nth(a_page)),
  }

  // Page lifetimes. Atlas pages are the ledger pages. A page that is pinned before a step has
  // the same epoch after it (nothing a pending frame samples is ever reset or released); an
  // epoch rises only by a successful reset or evict of an unpinned resident page, by one.
  val inv_epoch: bool = (op != "init" and led.alive and pre.alive) implies and {
    Set(0, 1, 2).forall(k => (pre.pins.nth(k) > 0) implies led.epochs.nth(k) == pre.epochs.nth(k)),
    Set(0, 1, 2).forall(k => led.epochs.nth(k) >= pre.epochs.nth(k)),
    Set(0, 1, 2).forall(k => (led.epochs.nth(k) > pre.epochs.nth(k)) implies and {
      op == "reset" or op == "evict",
      r_err == "none",
      k == a_page,
      pre.pins.nth(k) == 0,
      pre.resident.nth(k),
      led.epochs.nth(k) == pre.epochs.nth(k) + 1,
    }),
    (op == "reset" and r_err == "none") implies led.resident == pre.resident,
  }

  // Write safety. A write succeeds only into a resident page no submitted frame references,
  // and the write counter of a page rises only by such a write, by one.
  val inv_write: bool = (op != "init" and led.alive and pre.alive) implies and {
    (op == "write" and r_err == "none") implies and {
      pre.resident.nth(a_page),
      sub_refs(pre, a_page) == 0,
      led.writes.nth(a_page) == pre.writes.nth(a_page) + 1,
    },
    Set(0, 1, 2).forall(k => (led.writes.nth(k) != pre.writes.nth(k)) implies and {
      op == "write",
      r_err == "none",
      k == a_page,
    }),
    // pages referenced by a submitted frame are resident, so a refused write is never a stale one
    Set(0, 1, 2).forall(k => sub_refs(led, k) > 0 implies led.resident.nth(k)),
  }

  val inv_phase: bool = and {
    (op == "submit" and r_err == "none") implies (before.phase == "open" and after.phase == "submitted"),
    (op == "complete" and r_err == "none") implies (before.phase == "submitted" and after.phase != "submitted"),
    (op == "abort" and r_err == "none") implies (before.phase == "open" or before.phase == "poisoned"),
    (op == "encode" and r_err == "callback") implies (before.phase == "open" and after.phase == "poisoned"),
    (op == "destroy" and r_err == "none" and pre.alive) implies pre.frames.foldl(true, (b, f) => b and not(live(f))),
  }

  // Resident faces never repeat, keep their ids until the painter forgets them and
  // change only by a lookup. A successful lookup returns the id of the asked face.
  val inv_faces: bool = and {
    distinct(fonts),
    length(fonts) <= MAXF,
    fonts.foldl(true, (b, f) => b and f != BAD_FACE),
    (r_err != "none") implies fonts == pre_fonts,
    (op == "face" and r_err == "none") implies fonts.nth(r_face) == a_face,
    (op != "init" and op != "forget") implies and {
      length(fonts) >= length(pre_fonts),
      fonts.slice(0, length(pre_fonts)) == pre_fonts,
    },
    (op != "face" and op != "forget") implies fonts == pre_fonts,
  }

  val safe: bool = and {
    inv_faces,
    inv_frames,
    inv_pins,
    inv_counts,
    inv_atomic,
    inv_gen,
    inv_evict,
    inv_epoch,
    inv_write,
    inv_phase,
  }

  // ----- deterministic traces (replayable witnesses) -----

  // Two panels sharing a page, two frames, out of order completion and eviction.
  run lifecycle_run = init
    .then(act("load", 0, "live", 0, List(), false, 0))
    .then(act("load", 0, "live", 0, List(), false, 1))
    .then(act("load", 0, "live", 0, List(), false, 2))
    .expect(r_err == "limit")
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and r_slot == 0)
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and r_slot == 1)
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .expect(r_err == "busy")
    .then(act("prepare", 0, "live", 0, List(0, 1), false, 0))
    .expect(r_err == "none" and r_panel == 0 and led.pins == List(1, 1, 0))
    .then(act("prepare", 0, "live", 0, List(1), false, 0))
    .expect(r_err == "none" and r_panel == 1 and led.pins == List(1, 2, 0))
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .expect(r_err == "limit")
    .then(act("prepare", 1, "live", 0, List(0, 0), false, 0))
    .expect(r_err == "bad_input" and led.pins == List(1, 2, 0))
    .then(act("prepare", 1, "live", 0, List(2), false, 0))
    .expect(r_err == "stale")
    .then(act("prepare", 1, "live", 0, List(1), false, 0))
    .expect(r_err == "none" and led.pins == List(1, 3, 0))
    .then(act("evict", 0, "live", 0, List(), false, 1))
    .expect(r_err == "pinned")
    .then(act("encode", 0, "live", 1, List(), false, 0))
    .expect(r_err == "none")
    .then(act("encode", 0, "live", 1, List(), false, 0))
    .expect(r_err == "wrong_phase")
    .then(act("encode", 0, "foreign", 0, List(), false, 0))
    .expect(r_err == "foreign")
    .then(act("submit", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.submitted == 1)
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .expect(r_err == "wrong_phase")
    .then(act("abort", 1, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.pins == List(1, 2, 0) and led.frames.nth(1).gen == 2)
    .then(act("complete", 0, "stale", 0, List(), false, 0))
    .expect(r_err == "stale")
    .then(act("complete", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.pins == List(0, 0, 0) and led.retired == 1)
    .then(act("complete", 0, "live", 0, List(), false, 0))
    .expect(r_err == "stale")
    .then(act("evict", 0, "live", 0, List(), false, 1))
    .expect(r_err == "none")
    .then(act("destroy", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none")
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .expect(r_err == "not_ready")

  // Atlas page lifetimes: a pinned page refuses reset, an unpinned one starts a new epoch,
  // eviction ends the lifetime too, and a rejected reset changes nothing.
  run reset_run = init
    .then(act("load", 0, "live", 0, List(), false, 0))
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .then(act("reset", 0, "live", 0, List(), false, 0))
    .expect(r_err == "pinned" and led.epochs == List(0, 0, 0))
    .then(act("evict", 0, "live", 0, List(), false, 0))
    .expect(r_err == "pinned" and led.epochs == List(0, 0, 0))
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .then(act("reset", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.epochs == List(1, 0, 0) and led.resident == List(true, false, false))
    .then(act("reset", 0, "live", 0, List(), false, 1))
    .expect(r_err == "stale" and led.epochs == List(1, 0, 0))
    .then(act("reset", 0, "live", 0, List(), false, 3))
    .expect(r_err == "bad_input")
    .then(act("evict", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.epochs == List(2, 0, 0))
    .then(act("reset", 0, "live", 0, List(), false, 0))
    .expect(r_err == "stale")

  // Write safety: an open frame's page stays writable, a submitted frame's page does not
  // until the frame completes (a second page stays writable throughout).
  run write_run = init
    .then(act("load", 0, "live", 0, List(), false, 0))
    .then(act("load", 0, "live", 0, List(), false, 1))
    .then(act("write", 0, "live", 0, List(), false, 2))
    .expect(r_err == "stale" and led.writes == List(0, 0, 0))
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .then(act("write", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.writes == List(1, 0, 0))
    .then(act("encode", 0, "live", 0, List(), false, 0))
    .then(act("submit", 0, "live", 0, List(), false, 0))
    .then(act("write", 0, "live", 0, List(), false, 0))
    .expect(r_err == "pinned" and led.writes == List(1, 0, 0))
    .then(act("write", 0, "live", 0, List(), false, 1))
    .expect(r_err == "none" and led.writes == List(1, 1, 0))
    .then(act("write", 0, "live", 0, List(), false, 3))
    .expect(r_err == "bad_input")
    .then(act("complete", 0, "live", 0, List(), false, 0))
    .then(act("write", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.writes == List(2, 1, 0))

  // Colliding faces keep separate ids, A/B/A restores A, invalid and over capacity
  // requests change nothing, and a new painter assigns ids in its own order.
  run face_run = init
    .then(face_act("face", 0))
    .expect(r_err == "none" and r_face == 0)
    .then(face_act("face", 1))
    .expect(r_err == "none" and r_face == 1)
    .then(face_act("face", 0))
    .expect(r_face == 0 and fonts == List(0, 1))
    .then(face_act("face", 5))
    .expect(r_err == "bad_face" and fonts == List(0, 1))
    .then(face_act("face", 3))
    .expect(r_err == "none" and r_face == 2)
    .then(face_act("face", 2))
    .expect(r_err == "limit" and fonts == List(0, 1, 3))
    .then(face_act("face", 4))
    .expect(r_err == "limit")
    .then(face_act("face", 1))
    .expect(r_err == "none" and r_face == 1)
    .then(face_act("forget", 0))
    .expect(fonts == List())
    .then(face_act("face", 1))
    .expect(r_face == 0)
    .then(face_act("face", 0))
    .expect(r_face == 1)
    .then(face_act("face", 1))
    .expect(r_face == 0 and fonts == List(1, 0))

  // A failed encode poisons the frame; only abort works; the generation ceiling kills slots.
  run poison_run = init
    .then(act("load", 0, "live", 0, List(), false, 0))
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .then(act("encode", 0, "live", 0, List(), true, 0))
    .expect(r_err == "callback" and after.phase == "poisoned" and led.pins == List(2, 0, 0))
    .then(act("encode", 0, "live", 1, List(), false, 0))
    .expect(r_err == "poisoned")
    .then(act("submit", 0, "live", 0, List(), false, 0))
    .expect(r_err == "poisoned")
    .then(act("prepare", 0, "live", 0, List(0), false, 0))
    .expect(r_err == "poisoned")
    .then(act("destroy", 0, "live", 0, List(), false, 0))
    .expect(r_err == "pinned")
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and led.pins == List(0, 0, 0) and after.gen == 2)
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .then(act("begin", 0, "live", 0, List(), false, 0))
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .expect(r_err == "none" and after.phase == "dead" and after.gen == 3)
    .then(act("abort", 0, "live", 0, List(), false, 0))
    .expect(r_err == "stale")
}
