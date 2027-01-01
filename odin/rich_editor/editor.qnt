// Independent model of odin/rich_editor, written from design.md and the Rust host
// (rich_editor.rs, view.rs, input.rs), not from the Odin code.
//
// Text is a list of scalar tokens:
//
//   token  scalar  bytes  UTF-16 units
//   0      "a"     1      1
//   1      "日"    3      1
//   2      "😀"    4      2   (supplementary: a surrogate pair)
//   3      "\n"    1      1
//
// Selections are directed token indices, so every cut is a scalar boundary. The replay
// maps token indices to bytes and UTF-16 offsets with the same table.
//
// What is modelled: focus, directed endpoints, an IME composition over a preview (the
// committed text is untouched while composing), undo/redo stacks of text snapshots (one
// entry per accepted edit), a clipboard with injected outcomes, hit/miss pointer capture,
// wheel scroll and reveal in whole lines (viewport of two lines), the panel generation, layout
// publication (`fresh`), the dirty flag, and the frame slots with their obligations.
//
// Undo cancels a live preview without committing it. Otherwise it restores the directed selection.
// Redo accepts a live preview first, then attempts to restore the post-edit caret.
//
// Every post-state records the operation and all of its inputs (op = "init" initially) plus
// the observable result: `res` (the event had its effect), `err` (a failure was reported)
// and `bumped` (the panel generation advanced).
module editor {
  val INIT_TEXTS: List[List[int]] = List(List(), List(0), List(1, 3, 2), List(0, 3, 0, 3, 2))
  val VIEW_LINES = 2
  val MAXTEXT = 8

  type EditRecord = { old: List[int], updated: List[int], anchor: int, headPos: int, caret: int }
  type World = {
    text: List[int], sa: int, sh: int, selk: bool, foc: bool,
    comp: bool, ofr: int, oto: int, mk: List[int],
    us: List[EditRecord], rs: List[EditRecord], clip: List[int],
    drag: bool, sc: int, rv: bool, fresh: bool, gen: int, dirty: bool, sx: int,
    fs: List[int], fg: List[int], cr: int, rel: int, dfd: bool,
    // Each slot's submission sequence and incarnation (zero when free), the last of each
    // issued, and the slots the step's reconcile confirmed and abandoned.
    fq: List[int], fi: List[int], sq: int, ni: int, cf: Set[int], ab: Set[int]
  }

  var op: str
  var i1: int
  var i2: int
  var f1: bool
  var f2: bool
  var res: bool
  var err: bool
  var bumped: bool
  var resolvedIme: bool
  var text: List[int]
  var vt: List[int]
  var sa: int
  var sh: int
  var vsa: int
  var vsh: int
  var selk: bool
  var foc: bool
  var comp: bool
  var ofr: int
  var oto: int
  var mk: List[int]
  var us: List[EditRecord]
  var rs: List[EditRecord]
  var clip: List[int]
  var drag: bool
  var sc: int
  var rv: bool
  var fresh: bool
  var gen: int
  var dirty: bool
  var sx: int
  var fs: List[int]
  var fg: List[int]
  var cr: int
  var rel: int
  var dfd: bool
  var fq: List[int]
  var fi: List[int]
  var sq: int
  var ni: int
  var cf: Set[int]
  var ab: Set[int]
  var rd: int

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def clampi(x: int, lo: int, hi: int): int = imax(lo, imin(x, hi))

  pure def splice(t: List[int], a: int, b: int, ins: List[int]): List[int] =
    t.slice(0, a).concat(ins).concat(t.slice(b, t.length()))
  pure def nl(t: List[int]): int = t.foldl(0, (n, x) => if (x == 3) n + 1 else n)
  pure def line_of(t: List[int], h: int): int = nl(t.slice(0, h))
  pure def max_scroll(t: List[int]): int = imax(0, nl(t) + 1 - VIEW_LINES)
  pure def reveal_at(s: int, hl: int): int =
    if (hl < s) hl else if (hl + 1 > s + VIEW_LINES) hl + 1 - VIEW_LINES else s

  pure def vtext(w: World): List[int] =
    if (w.comp) splice(w.text, w.ofr, w.oto, w.mk) else w.text
  pure def vcaret(w: World): int = w.ofr + w.mk.length()
  pure def vsa_of(w: World): int = if (w.comp) vcaret(w) else w.sa
  pure def vsh_of(w: World): int = if (w.comp) vcaret(w) else w.sh

  pure def bump(w: World): World = { ...w, gen: w.gen + 1, fresh: false, dirty: true }

  // A new edit of [a, b) with `ins` on the (not composing) document.
  pure def edit(w: World, a: int, b: int, ins: List[int]): World = {
    ...w, text: splice(w.text, a, b, ins), sa: a + ins.length(), sh: a + ins.length(), selk: true,
    us: w.us.append({ old: w.text, updated: splice(w.text, a, b, ins), anchor: w.sa, headPos: w.sh, caret: a + ins.length() }), rs: List(), rv: true
  }

  pure def accept_mark(w: World, ins: List[int]): World = {
    val idle = { ...w, comp: false, mk: List() }
    val caret = w.ofr + ins.length()
    if (ins == w.text.slice(w.ofr, w.oto))
      { ...idle, sa: caret, sh: caret, selk: true, rv: true }
    else edit(idle, w.ofr, w.oto, ins)
  }

  // Accept the preview, adding one history entry only when the text changes.
  pure def resolve(w: World): World = if (w.comp) accept_mark(w, w.mk) else w

  pure def sel_from(w: World): int = imin(w.sa, w.sh)
  pure def sel_to(w: World): int = imax(w.sa, w.sh)

  def cur: World = {
    text: text, sa: sa, sh: sh, selk: selk, foc: foc, comp: comp, ofr: ofr, oto: oto, mk: mk,
    us: us, rs: rs, clip: clip, drag: drag, sc: sc, rv: rv, fresh: fresh, gen: gen,
    dirty: dirty, sx: sx, fs: fs, fg: fg, cr: cr, rel: rel, dfd: dfd,
    fq: fq, fi: fi, sq: sq, ni: ni, cf: Set(), ab: Set()
  }

  action emit(o: str, a1: int, a2: int, b1: bool, b2: bool, w: World, ok: bool, bad: bool): bool = all {
    op' = o, i1' = a1, i2' = a2, f1' = b1, f2' = b2, res' = ok, err' = bad,
    bumped' = (w.gen != gen),
    resolvedIme' = (comp and not(w.comp) and w.text == vt and
      (if (vt == text) not(Set("undo", "cancel").contains(o)) and w.us == us and w.rs == rs
       else w.us.length() == us.length() + 1)),
    text' = w.text, vt' = vtext(w), sa' = w.sa, sh' = w.sh, vsa' = vsa_of(w), vsh' = vsh_of(w),
    selk' = w.selk, foc' = w.foc, comp' = w.comp, ofr' = w.ofr, oto' = w.oto, mk' = w.mk,
    us' = w.us, rs' = w.rs, clip' = w.clip, drag' = w.drag, sc' = w.sc, rv' = w.rv,
    fresh' = w.fresh, gen' = w.gen, dirty' = w.dirty, sx' = w.sx, fs' = w.fs, fg' = w.fg,
    cr' = w.cr, rel' = w.rel, dfd' = w.dfd,
    fq' = w.fq, fi' = w.fi, sq' = w.sq, ni' = w.ni, cf' = w.cf, ab' = w.ab, rd' = w.rel - rel,
  }

  // A disabled or rejected input: nothing changes.
  action nochange(o: str, a1: int, a2: int, b1: bool, b2: bool, ok: bool): bool =
    emit(o, a1, a2, b1, b2, cur, ok, false)

  action init_a(n: int): bool = all {
    INIT_TEXTS.indices().contains(n),
    op' = "init", i1' = n, i2' = 0, f1' = false, f2' = false, res' = false, err' = false,
    bumped' = false, resolvedIme' = false,
    text' = INIT_TEXTS.nth(n), vt' = INIT_TEXTS.nth(n), sa' = 0, sh' = 0, vsa' = 0, vsh' = 0,
    selk' = true, foc' = true, comp' = false, ofr' = 0, oto' = 0, mk' = List(),
    us' = List(), rs' = List(), clip' = List(), drag' = false, sc' = 0, rv' = false,
    fresh' = true, gen' = 1, dirty' = true, sx' = 1, fs' = List(0, 0), fg' = List(0, 0),
    cr' = 0, rel' = 0, dfd' = false,
    fq' = List(0, 0), fi' = List(0, 0), sq' = 0, ni' = 0, cf' = Set(), ab' = Set(), rd' = 0,
  }

  action init = {
    nondet n = INIT_TEXTS.indices().oneOf()
    init_a(n)
  }

  // Focus supplied by the client through configure. Losing focus releases capture and
  // accepts the composition.
  action focus_a(b: bool): bool =
    if (b == foc) nochange("focus", 0, 0, b, false, true)
    else {
      val lost = { ...resolve(cur), drag: false, foc: false }
      emit("focus", 0, 0, b, false, bump(if (b) { ...cur, foc: true } else lost), true, false)
    }

  action rescale_a(s: int): bool = all {
    s == 1 or s == 2,
    if (s == sx) nochange("rescale", s, 0, false, false, true)
    else emit("rescale", s, 0, false, false, bump({ ...cur, sx: s }), true, false),
  }

  action insert_a(t: int): bool = all {
    t >= 0 and t <= 3, selk, text.length() < MAXTEXT,
    if (not(foc)) nochange("insert", t, 0, false, false, false)
    else {
      val w = resolve(cur)
      emit("insert", t, 0, false, false, bump(edit(w, sel_from(w), sel_to(w), List(t))), true, false)
    },
  }

  action move_a(dir: int, ext: bool): bool = all {
    dir == 0 or dir == 1, selk,
    if (not(foc)) nochange("move", dir, 0, ext, false, false)
    else {
      val w = resolve(cur)
      val collapse = not(ext) and w.sa != w.sh
      val pos = if (dir == 0) { if (collapse) sel_from(w) else imax(0, w.sh - 1) }
                else { if (collapse) sel_to(w) else imin(w.text.length(), w.sh + 1) }
      val anchor = if (ext) w.sa else pos
      val w2 = { ...w, sa: anchor, sh: pos, rv: true, selk: true }
      val moved = (anchor != w.sa or pos != w.sh)
      emit("move", dir, 0, ext, false, if (cur.comp or moved) bump(w2) else w2, true, false)
    },
  }

  action select_a(a: int, h: int): bool = all {
    a >= 0 and a <= h and h <= text.length(), not(comp),
    if (not(foc)) nochange("select", a, h, false, false, false)
    else {
      val w2 = { ...cur, sa: a, sh: h, rv: true, selk: true }
      emit("select", a, h, false, false, if (a != sa or h != sh) bump(w2) else w2, true, false)
    },
  }

  action mark_a(t: int): bool = all {
    t >= 0 and t <= 2, selk, text.length() < MAXTEXT,
    if (not(foc)) nochange("mark", t, 0, false, false, false)
    else {
      val w = if (comp) { ...cur, mk: List(t), rv: true }
              else { ...cur, comp: true, ofr: sel_from(cur), oto: sel_to(cur), mk: List(t), rv: true }
      emit("mark", t, 0, false, false, bump(w), true, false)
    },
  }

  action commit_a(t: int): bool = all {
    t >= 0 and t <= 2, selk, text.length() < MAXTEXT,
    if (not(foc)) nochange("commit", t, 0, false, false, false)
    else {
      val w = if (comp) accept_mark(cur, List(t)) else edit(cur, sel_from(cur), sel_to(cur), List(t))
      emit("commit", t, 0, false, false, bump(w), true, false)
    },
  }

  // Cancel restores the committed document exactly: nothing but the preview changes.
  action cancel_a: bool =
    if (not(foc)) nochange("cancel", 0, 0, false, false, false)
    else if (not(comp)) nochange("cancel", 0, 0, false, false, false)
    else emit("cancel", 0, 0, false, false, bump({ ...cur, comp: false, mk: List(), rv: true }), true, false)

  action undo_a: bool =
    if (not(foc)) nochange("undo", 0, 0, false, false, false)
    else if (comp)
      emit("undo", 0, 0, false, false,
           bump({ ...cur, comp: false, mk: List(), sa: ofr, sh: ofr, rv: true }), true, false)
    else {
      val w = cur
      if (w.us.length() == 0)
        emit("undo", 0, 0, false, false, { ...w, rv: true }, false, false)
      else {
        val prev = w.us.nth(w.us.length() - 1)
        val w2 = { ...w, text: prev.old, us: w.us.slice(0, w.us.length() - 1), rs: w.rs.append(prev),
                   sa: prev.anchor, sh: prev.headPos, selk: true, rv: true }
        emit("undo", 0, 0, false, false, bump(w2), true, false)
      }
    }

  action redo_a: bool =
    if (not(foc)) nochange("redo", 0, 0, false, false, false)
    else {
      val w = resolve(cur)
      if (w.rs.length() == 0)
        emit("redo", 0, 0, false, false, if (cur.comp) bump({ ...w, rv: true }) else { ...w, rv: true }, false, false)
      else {
        val nxt = w.rs.nth(w.rs.length() - 1)
        val w2 = { ...w, text: nxt.updated, rs: w.rs.slice(0, w.rs.length() - 1), us: w.us.append(nxt),
                   sa: nxt.caret, sh: nxt.caret, selk: true, rv: true }
        emit("redo", 0, 0, false, false, bump(w2), true, false)
      }
    }

  // A pointer hit is generated on a current layout, on a visible line of the document.
  def on_screen(i: int): bool = fresh and line_of(text, i) >= sc and line_of(text, i) < sc + VIEW_LINES

  // A marked hit uses the accepted text. The generated hits keep both the
  // clicked boundary and the accepted caret in the current viewport.
  action down_a(i: int, ext: bool, hit: bool): bool = all {
    i >= 0 and i <= vt.length(), selk or not(ext),
    not(comp) or not(hit) or (line_of(vt, vsh) >= sc and line_of(vt, vsh) < sc + VIEW_LINES),
    not(hit) or (fresh and line_of(vt, i) >= sc and line_of(vt, i) < sc + VIEW_LINES),
    if (not(foc) or not(hit)) nochange("down", i, 0, ext, hit, true)
    else {
      val w = resolve(cur)
      val anchor = if (ext) w.sa else i
      val w2 = { ...w, sa: anchor, sh: i, drag: true, selk: true, rv: if (comp) false else w.rv }
      emit("down", i, 0, ext, hit, if (comp or anchor != sa or i != sh) bump(w2) else w2, true, false)
    }
  }

  action drag_a(i: int): bool = all {
    i >= 0 and i <= text.length(), selk, not(comp), on_screen(i),
    if (not(foc) or not(drag)) nochange("drag", i, 0, false, false, false)
    else {
      val w2 = { ...cur, sh: i }
      emit("drag", i, 0, false, false, if (i != sh) bump(w2) else w2, true, false)
    },
  }

  action up_a: bool = emit("up", 0, 0, false, false, { ...cur, drag: false }, true, false)

  // Clipboard actions: wok injects the write outcome, rok/present the read outcome.
  action copy_a(wok: bool): bool = all {
    selk,
    if (not(foc)) nochange("copy", 0, 0, wok, false, false)
    else {
      val w = resolve(cur)
      val empty = w.sa == w.sh
      val picked = w.text.slice(sel_from(w), sel_to(w))
      val failed = not(empty) and not(wok)
      val w2 = if (not(empty) and wok) { ...w, clip: picked } else w
      emit("copy", 0, 0, wok, false, if (cur.comp) bump(w2) else w2, not(empty) and wok, failed)
    },
  }

  action cut_a(wok: bool): bool = all {
    selk,
    if (not(foc)) nochange("cut", 0, 0, wok, false, false)
    else {
      val w = resolve(cur)
      val empty = w.sa == w.sh
      val picked = w.text.slice(sel_from(w), sel_to(w))
      if (empty) emit("cut", 0, 0, wok, false, if (cur.comp) bump(w) else w, false, false)
      else if (not(wok)) emit("cut", 0, 0, wok, false, if (cur.comp) bump(w) else w, false, true)
      else emit("cut", 0, 0, wok, false, bump(edit({ ...w, clip: picked }, sel_from(w), sel_to(w), List())), true, false)
    },
  }

  action paste_a(rok: bool, present: bool): bool = all {
    selk, text.length() + clip.length() <= MAXTEXT,
    if (not(foc)) nochange("paste", 0, 0, rok, present, false)
    else {
      val w = resolve(cur)
      if (not(rok)) emit("paste", 0, 0, rok, present, if (cur.comp) bump(w) else w, false, true)
      else if (not(present)) emit("paste", 0, 0, rok, present, if (cur.comp) bump(w) else w, false, false)
      else if (clip.length() == 0 and w.sa == w.sh) emit("paste", 0, 0, rok, present, bump({ ...w, rv: true }), true, false)
      else emit("paste", 0, 0, rok, present, bump(edit(w, sel_from(w), sel_to(w), clip)), true, false)
    },
  }

  // Layout publication: a stale plan is rebuilt, applying a pending reveal and the clamp.
  // A changed scroll bumps once (the second build then publishes).
  pure def build(w: World): World =
    if (w.fresh) w
    else {
      val vtx = vtext(w)
      val h = if (w.comp) vcaret(w) else w.sh
      val want0 = if (w.rv) reveal_at(w.sc, line_of(vtx, h)) else w.sc
      val want = clampi(want0, 0, max_scroll(vtx))
      val w1 = { ...w, rv: false, fresh: true, sc: want }
      if (want != w.sc) { ...w1, gen: w.gen + 1, dirty: true } else w1
    }

  action layout_a: bool = emit("layout", 0, 0, false, false, build(cur), true, false)

  // Wheel inside the viewport: dy lines, positive scrolls toward the top. The layout is
  // current first (a wheel cancels pending reveal before layout).
  action scroll_a(dy: int): bool = all {
    dy >= -2 and dy <= 2 and dy != 0,
    val w = build({ ...cur, rv: false })
    val vtx = vtext(w)
    val scrollPos = clampi(w.sc - dy, 0, max_scroll(vtx))
    val w2 = { ...w, rv: false, sc: scrollPos }
    emit("scroll", dy, 0, false, false, if (scrollPos != w.sc) bump(w2) else if (w.sc != sc) { ...w2, fresh: false } else w2, true, false),
  }

  // Frame slots (the pure Frames machine of lifecycle.odin).
  action fr_reserve: bool = {
    val free = cur.fs.indices().filter(i => cur.fs.nth(i) == 0)
    if (free.size() == 0) emit("reserve", 0, 0, false, false, { ...cur, dfd: true }, false, false)
    else {
      val i = free.fold(2, (m, x) => imin(m, x))
      emit("reserve", i, 0, false, false,
           { ...cur, fs: cur.fs.replaceAt(i, 1), fi: cur.fi.replaceAt(i, ni + 1), ni: ni + 1 }, true, false)
    }
  }

  // Encode only against a current layout; a stale one is never painted and the reserved
  // slot is cancelled with no obligation. Each encode takes the next submission sequence.
  action fr_encode(i: int): bool = all {
    fs.indices().contains(i), fs.nth(i) == 1,
    if (fresh)
      emit("encode", i, 0, false, false,
           { ...cur, fs: fs.replaceAt(i, 2), fg: fg.replaceAt(i, gen), fq: fq.replaceAt(i, sq + 1),
             sq: sq + 1, cr: cr + 1 }, true, false)
    else emit("encode", i, 0, false, false,
              { ...cur, fs: fs.replaceAt(i, 0), fi: fi.replaceAt(i, 0) }, false, false),
  }

  // Reconcile against the submitted count: an encoded sequence up to the cutoff was
  // committed, a later one was abandoned and its obligation ends here.
  action fr_reconcile(cut: int): bool = {
    val enc = cur.fs.indices().filter(i => cur.fs.nth(i) == 2)
    val done = enc.filter(i => cur.fq.nth(i) <= cut)
    val gone = enc.exclude(done)
    val fs2 = 0.to(1).fold(List(), (acc, i) =>
      acc.append(if (done.contains(i)) 3 else if (gone.contains(i)) 0 else cur.fs.nth(i)))
    val fq2 = 0.to(1).fold(List(), (acc, i) => acc.append(if (gone.contains(i)) 0 else cur.fq.nth(i)))
    val fi2 = 0.to(1).fold(List(), (acc, i) => acc.append(if (gone.contains(i)) 0 else cur.fi.nth(i)))
    emit("reconcile", cut, 0, false, false,
         { ...cur, fs: fs2, fq: fq2, fi: fi2, cf: done, ab: gone, rel: cur.rel + gone.size() },
         enc.size() > 0, false)
  }

  // One completion callback names a slot and the incarnation it was armed with. It confirms an
  // encoded frame it names, then retires it once. Any other callback changes nothing.
  // frame_finished acknowledges damage only for the live generation and a successful frame.
  action fr_complete(i: int, inc: int, ok: bool): bool = all {
    fs.indices().contains(i), inc >= 0,
    val named = inc != 0 and fi.nth(i) == inc and (fs.nth(i) == 2 or fs.nth(i) == 3)
    val live = fg.nth(i) == gen
    if (named)
      emit("complete", i, inc, ok, false,
           { ...cur, fs: fs.replaceAt(i, 0), fq: fq.replaceAt(i, 0), fi: fi.replaceAt(i, 0),
             rel: rel + 1, dirty: if (live and ok) false else dirty }, true, false)
    else nochange("complete", i, inc, ok, false, false),
  }

  action step = {
    nondet a = 0.to(MAXTEXT).oneOf()
    nondet b = 0.to(MAXTEXT).oneOf()
    nondet t = 0.to(3).oneOf()
    nondet flag1 = Bool.oneOf()
    nondet flag2 = Bool.oneOf()
    nondet d = Set(-2, -1, 1, 2).oneOf()
    nondet slot = 0.to(1).oneOf()
    // Cutoffs around the newest sequence, and both current and earlier incarnations.
    nondet cut = Set(0, imax(0, sq - 1), sq).oneOf()
    nondet inc = Set(fi.nth(0), fi.nth(1), ni, imax(0, ni - 1), imax(0, ni - 2)).oneOf()
    any {
      focus_a(flag1),
      rescale_a(if (flag1) 2 else 1),
      insert_a(t),
      move_a(slot, flag1),
      select_a(a, b),
      mark_a(imin(t, 2)),
      commit_a(imin(t, 2)),
      cancel_a,
      undo_a,
      redo_a,
      down_a(a, flag1, flag2),
      drag_a(a),
      up_a,
      copy_a(flag1),
      cut_a(flag1),
      paste_a(flag1, flag2),
      layout_a,
      scroll_a(d),
      fr_reserve,
      fr_encode(slot),
      fr_reconcile(cut),
      fr_complete(slot, inc, flag1),
    }
  }

  // ---------------------------------------------------------------------------
  // Invariants

  val slots_ok: bool = fs.indices().forall(i => fs.nth(i) >= 0 and fs.nth(i) <= 3 and fg.nth(i) <= gen
    and (fs.nth(i) == 0) == (fi.nth(i) == 0) and fi.nth(i) <= ni and fq.nth(i) <= sq)
  val oblig_ok: bool = cr >= rel and cr - rel == fs.indices().filter(i => fs.nth(i) == 2 or fs.nth(i) == 3).size()
  val cuts_ok: bool = sa >= 0 and sh >= 0 and sa <= text.length() and sh <= text.length()
                      and vsa >= 0 and vsh >= 0 and vsa <= vt.length() and vsh <= vt.length()
  val comp_ok: bool = if (comp) (foc and mk.length() == 1 and ofr <= oto and oto <= text.length()
                                 and vt == splice(text, ofr, oto, mk))
                      else (mk.length() == 0 and vt == text)
  val focus_ok: bool = (not(drag) or foc)
  val scroll_ok: bool = sc >= 0 and (not(fresh) or sc <= max_scroll(vt))
  val rejected_ok: bool = res or err or not(bumped) or (resolvedIme and Set("copy", "cut", "redo", "paste").contains(op))
  // Undo never commits a mark. The named run also checks both stacks and the caret.
  val undo_never_commits: bool = op != "undo" or not(resolvedIme)
  val safe: bool = slots_ok and oblig_ok and cuts_ok and comp_ok and focus_ok and scroll_ok and rejected_ok and undo_never_commits

  // ---------------------------------------------------------------------------
  // Named witnesses

  // tests/ime-copy.json. Resolving marked text changes history even if nothing is selected.
  run ime_copy_run = init_a(0)
    .then(mark_a(1))
    .then(copy_a(true))
    .then(all { assert(resolvedIme and bumped and not(res) and text == List(1)), layout_a })

  run ime_cancel_run = init_a(1)
    .then(select_a(1, 1))
    .then(mark_a(1))
    .then(all { assert(comp and vt == List(0, 1) and text == List(0) and vsh == 2), cancel_a })
    .then(all { assert(not(comp) and text == List(0) and vt == List(0) and us.length() == 0 and sh == 1), layout_a })

  run ime_commit_undo_run = init_a(1)
    .then(select_a(1, 1))
    .then(mark_a(1))
    .then(mark_a(2))
    .then(all { assert(comp and mk == List(2) and text == List(0) and us.length() == 0), commit_a(1) })
    .then(all { assert(not(comp) and text == List(0, 1) and us.length() == 1), undo_a })
    .then(all { assert(text == List(0) and rs.length() == 1 and us.length() == 0), redo_a })
    .then(all { assert(text == List(0, 1) and rs.length() == 0), layout_a })

  run ime_undo_preview_run = init_a(1)
    .then(insert_a(1))
    .then(insert_a(2))
    .then(undo_a)
    .then(select_a(0, 1))
    .then(mark_a(2))
    .then(undo_a)
    .then(all { assert(safe and res and not(comp) and text == List(1, 0) and sa == 0 and sh == 0
      and us.length() == 1 and rs.length() == 1), redo_a })

  run equal_reconversion_run = init_a(1)
    .then(insert_a(1))
    .then(undo_a)
    .then(select_a(0, 1))
    .then(mark_a(0))
    .then(commit_a(0))
    .then(all { assert(not(comp) and text == List(0) and sa == 1 and sh == 1
      and us.length() == 0 and rs.length() == 1), select_a(0, 1) })
    .then(mark_a(0))
    .then(focus_a(false))
    .then(all { assert(not(comp) and not(foc) and text == List(0) and sa == 1 and sh == 1
      and us.length() == 0 and rs.length() == 1), focus_a(true) })
    .then(select_a(0, 1))
    .then(mark_a(1))
    .then(layout_a)
    .then(down_a(0, false, true))
    .then(all { assert(not(comp) and text == List(1) and sa == 0 and sh == 0
      and us.length() == 1 and rs.length() == 0), up_a })

  run shift_drag_blur_run = init_a(3)
    .then(down_a(1, false, true))
    .then(layout_a)
    .then(all { assert(drag and sa == 1 and sh == 1), down_a(3, true, true) })
    .then(layout_a)
    .then(all { assert(sa == 1 and sh == 3 and drag), drag_a(2) })
    .then(all { assert(sa == 1 and sh == 2), focus_a(false) })
    .then(layout_a)
    .then(all { assert(not(drag) and not(foc) and sh == 2), drag_a(3) })
    .then(all { assert(sh == 2 and not(bumped)), layout_a })

  run clipboard_failure_run = init_a(2)
    .then(select_a(0, 2))
    .then(copy_a(false))
    .then(all { assert(err and clip == List() and text == List(1, 3, 2)), cut_a(false) })
    .then(all { assert(err and text == List(1, 3, 2) and us.length() == 0), cut_a(true) })
    .then(all { assert(res and text == List(2) and clip == List(1, 3) and us.length() == 1), paste_a(false, true) })
    .then(all { assert(err and text == List(2) and us.length() == 1), paste_a(true, true) })
    .then(all { assert(text == List(1, 3, 2) and us.length() == 2), layout_a })

  run scroll_reveal_run = init_a(3)
    .then(select_a(5, 5))
    .then(layout_a)
    .then(all { assert(sc == 1 and not(rv) and fresh), scroll_a(1) })
    .then(all { assert(sc == 0 and not(fresh)), layout_a })
    .then(all { assert(sc == 0 and fresh), select_a(0, 0) })
    .then(layout_a)
    .then(all { assert(sc == 0), scroll_a(-2) })
    .then(all { assert(sc == 1), layout_a })

  run stale_layout_run = init_a(1)
    .then(fr_reserve)
    .then(fr_encode(0))
    .then(insert_a(0))
    .then(all { assert(not(fresh) and dirty and fs == List(2, 0)), fr_reconcile(1) })
    .then(fr_complete(0, 1, true))
    .then(all { assert(dirty and cr == 1 and rel == 1), fr_reserve })
    .then(fr_encode(0))
    .then(all { assert(fs == List(0, 0) and cr == 1), layout_a })
    .then(fr_reserve)
    .then(fr_encode(0))
    .then(fr_reconcile(2))
    .then(fr_complete(0, 3, true))
    .then(all { assert(not(dirty) and cr == 2 and rel == 2), up_a })

  run abandon_retry_run = init_a(1)
    .then(fr_reserve)
    .then(fr_encode(0))
    .then(fr_reconcile(0))
    .then(all { assert(fs == List(0, 0) and cr == 1 and rel == 1 and dirty and ab == Set(0)), fr_reserve })
    .then(fr_encode(0))
    .then(fr_reconcile(2))
    .then(all { assert(fs == List(3, 0) and cf == Set(0)), fr_complete(0, 2, true) })
    .then(all { assert(not(dirty) and cr == 2 and rel == 2), up_a })

  // Two frames, only the first submitted. The abandoned slot is reused; its old callback retires
  // nothing and the new frame's own callback arrives before any reconcile.
  run frame_reuse_run = init_a(1)
    .then(fr_reserve)
    .then(fr_encode(0))
    .then(fr_reserve)
    .then(fr_encode(1))
    .then(fr_reconcile(1))
    .then(all { assert(fs == List(3, 0) and cf == Set(0) and ab == Set(1) and rd == 1 and cr == 2), insert_a(0) })
    .then(layout_a)
    .then(fr_reserve)
    .then(fr_encode(1))
    .then(all { assert(fs == List(3, 2) and fi == List(1, 3) and fq == List(1, 3)), fr_complete(1, 2, true) })
    .then(all { assert(not(res) and rd == 0 and fs == List(3, 2) and cr - rel == 2 and dirty), fr_complete(0, 1, true) })
    .then(all { assert(res and rd == 1 and fs == List(0, 2) and dirty), fr_complete(1, 3, true) })
    .then(all { assert(res and rd == 1 and fs == List(0, 0) and cr == rel and not(dirty)), fr_complete(1, 3, true) })
    .then(all { assert(not(res) and rd == 0 and cr == 3 and rel == 3), up_a })
}
