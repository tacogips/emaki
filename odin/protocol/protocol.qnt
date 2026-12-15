// Bounded, implementation-independent model of the headless protocol engine.
//
// The text is a list of scalar tokens with byte widths; markers are tokens with
// a nonzero identity. The model keeps its own saved images, directed selection,
// monotone issue counters and a latest-seek map, and it never reads any
// implementation procedure. The replay runner (replay/main.odin) feeds only the
// decoded inputs to the real public API and compares every modeled field.
//
//   token k  text        bytes
//   0        "a"         1
//   1        "漢"        3
//   2        "b"         1
//   3        U+FFFC      3   (id 0: raw character; id > 0: registered marker)
//   4        "\n"        1   (one line break; the line count is 1 + #breaks)
//
// Stream chunks and the composer use the same catalog (only keys 0 and 2 are
// ASCII; the draft/entries use keys 0 and 1 of CHUNKS: "a" and "b").
//
// Groups (the res.groups list holds the indices of changed groups):
//   0 Document, 1 Selection, 2 Scroll, 3 Rich, 4 Canvas, 5 Composer,
//   6 Entries, 7 Lasso.
// Domains of issued IDs: 0 rich, 1 canvas, 2 stream.
//
// Scroll. The headless surface has uniform rows of LINE = 20 and a viewport of
// VIEW = 600 (the editor defaults). The effective top is clamped to
// [0, max(0, lines*LINE - VIEW)] after every document change, and the head row
// is revealed after text insertion, deletion and history traversal (not after
// selection changes or inline insertion): a row above the top scrolls to its
// top, a row whose bottom passes the viewport scrolls to its bottom. Scroll_To
// sets the clamped value. A document of 31 or more lines is needed before the
// maximum is positive, so the named runs scroll_run and all_tags_run build one
// (the random simulation reaches it only rarely and still obeys the model).
//
// Lasso. The model has a table of seven fixtures (FX). Each is described by
// what a human derives from its geometry, never by running the engine:
//   fx 0  polygon of 4 samples, target box far away       -> no hit: clears
//   fx 1  polygon of 2 samples                            -> fewer than three: clears
//   fx 2  text span [0,2) in box 1                        -> crop 1
//   fx 3  the same span in box 2                          -> same text, crop 2
//   fx 4  text spans [1,3) and [2,4) plus media 1, box 3  -> one merged range [1,4)
//   fx 5  text span of block 7 in a hit box               -> Missing_Block, no change
//   fx 6  media 1 only, box 4                             -> empty ranges and text
// Text spans are token index ranges of block 0 (the whole text), clipped to
// the document length and converted to byte offsets. The stored result is a
// historical value: later edits never change it. Selecting an equal result is
// a miss; a different crop with the same text is a change.
//
// Bounds (inputs are disabled, never truncated): doc <= 48 tokens, history <= 64,
// <= 3 shapes, <= 3 entries, entry <= 4 chunks, draft <= 3 chunks.
module protocol {
  type Tok = { k: int, id: int }
  type Img = { doc: List[Tok], sa: int, sh: int }
  type Hist = { b: Img, a: Img }
  type CHist = { b: List[int], a: List[int] }
  type Entry = { id: int, role: int, content: List[int], streaming: bool }
  type Lz = { has: bool, lo: int, hi: int, text: List[int], media: List[int], crop: int }
  type Fx = { poly: bool, hit: bool, bad: bool, spans: List[{ f: int, t: int }], media: List[int], crop: int }
  type St = {
    doc: List[Tok],
    sa: int,
    sh: int,
    rev: int,
    undo: List[Hist],
    redo: List[Hist],
    next_id: int,
    seeks: int -> int,
    scroll: int,
    lz: Lz,
    shapes: List[int],
    next_cid: int,
    cundo: List[CHist],
    credo: List[CHist],
    entries: List[Entry],
    next_sid: int,
    draft: List[int],
    has_nav: bool,
    nav: int,
    mode: int,
  }
  type In = { a: int, h: int, k: int, id: int, t: int, anchor: int, idx: int, top: int, fx: int }
  type Res = { issued: bool, dom: int, rid: int, groups: List[int], fail: bool }

  pure val WIDTH: List[int] = [1, 3, 1, 3, 1]
  pure val DURATION = 100
  pure val LINE = 20
  pure val VIEW = 600
  pure val GIDS: List[int] = [0, 1, 2, 3, 4, 5, 6, 7]
  pure val MAXDOC = 48
  pure val MAXHIST = 64
  pure val MAXSHAPES = 3
  pure val MAXENT = 3
  pure val MAXCONTENT = 4
  pure val MAXDRAFT = 3

  pure val NO_LZ: Lz = { has: false, lo: 0, hi: 0, text: [], media: [], crop: 0 }
  pure val FX: List[Fx] = [
    { poly: true, hit: false, bad: false, spans: [], media: [], crop: 0 },
    { poly: false, hit: true, bad: false, spans: [{ f: 0, t: 2 }], media: [], crop: 1 },
    { poly: true, hit: true, bad: false, spans: [{ f: 0, t: 2 }], media: [], crop: 1 },
    { poly: true, hit: true, bad: false, spans: [{ f: 0, t: 2 }], media: [], crop: 2 },
    { poly: true, hit: true, bad: false, spans: [{ f: 1, t: 3 }, { f: 2, t: 4 }], media: [1], crop: 3 },
    { poly: true, hit: true, bad: true, spans: [{ f: 0, t: 1 }], media: [], crop: 5 },
    { poly: true, hit: true, bad: false, spans: [], media: [1], crop: 4 }
  ]

  pure val EMPTY: St = {
    doc: [], sa: 0, sh: 0, rev: 0, undo: [], redo: [], next_id: 1, seeks: Map(),
    scroll: 0, lz: NO_LZ,
    shapes: [], next_cid: 1, cundo: [], credo: [],
    entries: [], next_sid: 0, draft: [], has_nav: false, nav: 0, mode: 1,
  }
  pure val NO_IN: In = { a: 0, h: 0, k: 0, id: 0, t: 0, anchor: 0, idx: 0, top: 0, fx: 0 }
  pure val NO_RES: Res = { issued: false, dom: 0, rid: 0, groups: [], fail: false }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var res: Res

  // ----- pure helpers -----

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def selFrom(s: St): int = min2(s.sa, s.sh)
  pure def selTo(s: St): int = max2(s.sa, s.sh)
  pure def bytePos(d: List[Tok], i: int): int = d.slice(0, i).foldl(0, (a, t) => a + WIDTH.nth(t.k))
  pure def splice(l: List[Tok], f: int, t: int, ins: List[Tok]): List[Tok] =
    l.slice(0, f).concat(ins).concat(l.slice(t, length(l)))
  pure def img(s: St): Img = { doc: s.doc, sa: s.sa, sh: s.sh }
  pure def vpos(s: St, id: int): int = if (s.seeks.keys().contains(id)) s.seeks.get(id) else 0
  pure def hasId(d: List[Tok], id: int): bool = d.foldl(false, (a, t) => a or (id > 0 and t.id == id))
  pure def selected(s: St): List[Tok] = s.doc.slice(selFrom(s), selTo(s))

  // ----- scroll -----

  pure def nlCount(d: List[Tok]): int = d.foldl(0, (a, t) => a + (if (t.k == 4) 1 else 0))
  pure def lineOf(d: List[Tok], i: int): int = nlCount(d.slice(0, i))
  pure def maxTop(d: List[Tok]): int = max2(0, (1 + nlCount(d)) * LINE - VIEW)
  pure def clampTop(d: List[Tok], v: int): int = min2(max2(v, 0), maxTop(d))

  // Re-clamp after a document change and, when `reveal`, bring the head row into view.
  pure def settle(s: St, reveal: bool): St = {
    val top = clampTop(s.doc, s.scroll)
    val rt = lineOf(s.doc, s.sh) * LINE
    val rb = rt + LINE
    val t2 =
      if (not(reveal)) top
      else if (rt < top) clampTop(s.doc, rt)
      else if (rb > top + VIEW) clampTop(s.doc, rb - VIEW)
      else top
    { ...s, scroll: t2 }
  }

  pure def doScroll(s: St, top: int): St = { ...s, scroll: clampTop(s.doc, top) }

  // Rows of the Rich group: identity, byte position and current video position.
  pure def elems(s: St): List[{ id: int, pos: int, vp: int }] =
    range(0, s.doc.length()).foldl([], (acc, i) =>
      if (s.doc.nth(i).id > 0) acc.append({ id: s.doc.nth(i).id, pos: bytePos(s.doc, i), vp: vpos(s, s.doc.nth(i).id) })
      else acc)

  // Commit one text edit: push the paired image, clear redo, advance revision.
  pure def commit(s: St, nd: List[Tok], c: int): St = {
    val after = { doc: nd, sa: c, sh: c }
    {
      ...s,
      doc: nd, sa: c, sh: c, rev: s.rev + 1,
      undo: s.undo.append({ b: img(s), a: after }),
      redo: [],
    }
  }

  pure def doIns(s: St, k: int): St =
    settle(commit(s, splice(s.doc, selFrom(s), selTo(s), [{ k: k, id: 0 }]), selFrom(s) + 1), true)

  pure def delRange(s: St, back: bool): { f: int, t: int } =
    if (s.sa != s.sh) { f: selFrom(s), t: selTo(s) }
    else if (back) { f: if (s.sh > 0) s.sh - 1 else 0, t: s.sh }
    else { f: s.sh, t: min2(s.sh + 1, length(s.doc)) }

  pure def doDel(s: St, back: bool): St = {
    val r = delRange(s, back)
    if (r.f == r.t) s else settle(commit(s, splice(s.doc, r.f, r.t, []), r.f), true)
  }

  pure def delChanges(s: St, back: bool): bool = delRange(s, back).f != delRange(s, back).t

  pure def doSel(s: St, a: int, h: int): St =
    { ...s, sa: min2(a, length(s.doc)), sh: min2(h, length(s.doc)) }

  pure def elemBase(s: St, anchor: int): St = {
    val p = min2(anchor, length(s.doc))
    val nd = splice(s.doc, p, p, [{ k: 3, id: s.next_id }])
    {
      ...s,
      doc: nd, sa: p + 1, sh: p + 1, rev: s.rev + 1, next_id: s.next_id + 1,
      undo: s.undo.append({ b: img(s), a: { doc: nd, sa: p + 1, sh: p + 1 } }),
      redo: [],
    }
  }

  // Inline insertion re-clamps the scroll but never reveals.
  pure def doElem(s: St, anchor: int): St = settle(elemBase(s, anchor), false)

  pure def doUndo(s: St): St =
    if (length(s.undo) == 0) s
    else {
      val h = s.undo.nth(length(s.undo) - 1)
      settle({
        ...s,
        doc: h.b.doc, sa: h.b.sa, sh: h.b.sh, rev: s.rev + 1,
        undo: s.undo.slice(0, length(s.undo) - 1),
        redo: s.redo.append(h),
      }, true)
    }

  pure def doRedo(s: St): St =
    if (length(s.redo) == 0) s
    else {
      val h = s.redo.nth(length(s.redo) - 1)
      settle({
        ...s,
        doc: h.a.doc, sa: h.a.sa, sh: h.a.sh, rev: s.rev + 1,
        redo: s.redo.slice(0, length(s.redo) - 1),
        undo: s.undo.append(h),
      }, true)
    }

  pure def seekHit(s: St, id: int, t: int): bool =
    hasId(s.doc, id) and min2(t, DURATION) != vpos(s, id)

  pure def doSeek(s: St, id: int, t: int): St =
    if (seekHit(s, id, t)) { ...s, seeks: s.seeks.put(id, min2(t, DURATION)) } else s

  // ----- lasso -----

  pure def clipTok(d: List[Tok], i: int): int = min2(i, length(d))
  pure def spanLo(f: Fx): int = f.spans.foldl(1000, (a, x) => min2(a, x.f))
  pure def spanHi(f: Fx): int = f.spans.foldl(0, (a, x) => max2(a, x.t))
  pure def kinds(l: List[Tok]): List[int] = l.foldl([], (acc, t) => acc.append(t.k))

  // LF is the only sentence terminator in the token alphabet. Extend the
  // clipped envelope back to the start of its line and through the first
  // LF at or after its last selected token. A collapsed span starts at t.
  pure def sentenceLo(d: List[Tok], f: int): int =
    f - d.slice(0, f).foldl(0, (n, x) => if (x.k == 4) 0 else n + 1)
  pure def sentenceHi(d: List[Tok], f: int, t: int): int = {
    val startIdx = if (f < t) t - 1 else t
    val tailLen = d.slice(startIdx, length(d)).foldr(0, (x, n) => if (x.k == 4) 1 else n + 1)
    startIdx + tailLen
  }
  pure def lzResult(s: St, f: Fx): Lz =
    if (length(f.spans) == 0) { has: true, lo: 0, hi: 0, text: [], media: f.media, crop: f.crop }
    else {
      val fromIdx = clipTok(s.doc, spanLo(f))
      val lo = sentenceLo(s.doc, fromIdx)
      val hi = sentenceHi(s.doc, fromIdx, clipTok(s.doc, spanHi(f)))
      { has: true, lo: bytePos(s.doc, lo), hi: bytePos(s.doc, hi), text: kinds(s.doc.slice(lo, hi)), media: f.media, crop: f.crop }
    }

  // A hit on an unavailable block fails atomically; no hit clears the result.
  pure def lzFail(f: Fx): bool = f.poly and f.hit and f.bad
  pure def doLasso(s: St, fx: int): St = {
    val f = FX.nth(fx)
    if (lzFail(f)) s
    else if (f.poly and f.hit) { ...s, lz: lzResult(s, f) }
    else { ...s, lz: NO_LZ }
  }

  // ----- canvas -----

  pure def cpush(s: St, nl: List[int], nid: int): St =
    { ...s, shapes: nl, next_cid: nid, cundo: s.cundo.append({ b: s.shapes, a: nl }), credo: [] }

  pure def doCAdd(s: St): St = cpush(s, s.shapes.append(s.next_cid), s.next_cid + 1)
  pure def doCDel(s: St, id: int): St =
    if (s.shapes.foldl(false, (a, x) => a or x == id)) cpush(s, s.shapes.select(x => x != id), s.next_cid) else s
  pure def doCUndo(s: St): St =
    if (length(s.cundo) == 0) s
    else {
      val h = s.cundo.nth(length(s.cundo) - 1)
      { ...s, shapes: h.b, cundo: s.cundo.slice(0, length(s.cundo) - 1), credo: s.credo.append(h) }
    }
  pure def doCRedo(s: St): St =
    if (length(s.credo) == 0) s
    else {
      val h = s.credo.nth(length(s.credo) - 1)
      { ...s, shapes: h.a, credo: s.credo.slice(0, length(s.credo) - 1), cundo: s.cundo.append(h) }
    }

  // ----- composer and entries -----

  pure def liveMatch(e: Entry, id: int): bool = e.id == id and e.streaming
  pure def anyLive(es: List[Entry], id: int): bool = es.foldl(false, (a, e) => a or liveMatch(e, id))
  pure def anyId(es: List[Entry], id: int): bool = es.foldl(false, (a, e) => a or e.id == id)

  pure def doCins(s: St, c: int): St = { ...s, draft: s.draft.append(c) }
  pure def doSubmit(s: St): St =
    if (length(s.draft) == 0) s
    else {
      ...s,
      entries: s.entries.append({ id: s.next_sid, role: 1, content: s.draft, streaming: false }),
      next_sid: s.next_sid + 1,
      draft: [],
    }
  pure def doStart(s: St): St =
    { ...s, entries: s.entries.append({ id: s.next_sid, role: 2, content: [], streaming: true }), next_sid: s.next_sid + 1 }
  pure def doAppend(s: St, id: int, c: int): St =
    { ...s, entries: s.entries.foldl([], (acc, e) => acc.append(if (liveMatch(e, id)) { ...e, content: e.content.append(c) } else e)) }
  pure def doFinish(s: St, id: int): St =
    { ...s, entries: s.entries.foldl([], (acc, e) => acc.append(if (liveMatch(e, id)) { ...e, streaming: false } else e)) }
  pure def doNav(s: St, idx: int): St =
    if (length(s.entries) == 0) s
    else { ...s, has_nav: true, nav: min2(idx, length(s.entries) - 1), mode: 0 }

  // ----- the public projection and the patch -----

  pure def changed(g: int, p: St, n: St): bool =
    if (g == 0) p.doc != n.doc or p.rev != n.rev or length(p.undo) != length(n.undo) or length(p.redo) != length(n.redo)
    else if (g == 1) bytePos(p.doc, p.sa) != bytePos(n.doc, n.sa) or bytePos(p.doc, p.sh) != bytePos(n.doc, n.sh) or selected(p) != selected(n)
    else if (g == 2) p.scroll != n.scroll
    else if (g == 3) elems(p) != elems(n) or p.next_id != n.next_id
    else if (g == 4) p.shapes != n.shapes or p.next_cid != n.next_cid or length(p.cundo) != length(n.cundo) or length(p.credo) != length(n.credo)
    else if (g == 5) p.draft != n.draft or p.has_nav != n.has_nav or p.nav != n.nav or p.mode != n.mode
    else if (g == 6) p.entries != n.entries or p.next_sid != n.next_sid
    else p.lz != n.lz

  pure def groupsOf(p: St, n: St): List[int] = GIDS.select(g => changed(g, p, n))

  // ----- actions -----

  action post(o: str, i: In, n: St, issued: bool, dom: int, rid: int): bool = all {
    op' = o,
    inp' = i,
    st' = n,
    pre' = st,
    res' = { issued: issued, dom: dom, rid: rid, groups: groupsOf(st, n), fail: false },
  }

  // A refused command: no state change, no groups, the engine reports an error.
  action postFail(o: str, i: In): bool = all {
    op' = o,
    inp' = i,
    st' = st,
    pre' = st,
    res' = { issued: false, dom: 0, rid: 0, groups: [], fail: true },
  }

  action init = all {
    op' = "init",
    inp' = NO_IN,
    st' = EMPTY,
    pre' = EMPTY,
    res' = NO_RES,
  }

  action insA(k: int): bool = all {
    length(st.doc) - (selTo(st) - selFrom(st)) + 1 <= MAXDOC,
    length(st.undo) < MAXHIST,
    post("ins", { ...NO_IN, k: k }, doIns(st, k), false, 0, 0),
  }
  action delA(back: bool): bool = all {
    length(st.undo) < MAXHIST,
    post(if (back) "delb" else "delf", NO_IN, doDel(st, back), false, 0, 0),
  }
  action selA(a: int, h: int): bool =
    post("sel", { ...NO_IN, a: a, h: h }, doSel(st, a, h), false, 0, 0)
  action undoA: bool = post("undo", NO_IN, doUndo(st), false, 0, 0)
  action redoA: bool = post("redo", NO_IN, doRedo(st), false, 0, 0)
  action elemA(anchor: int): bool = all {
    length(st.doc) < MAXDOC,
    length(st.undo) < MAXHIST,
    post("elem", { ...NO_IN, anchor: anchor }, doElem(st, anchor), true, 0, st.next_id),
  }
  action seekA(id: int, t: int): bool =
    post("seek", { ...NO_IN, id: id, t: t }, doSeek(st, id, t), false, 0, 0)

  action caddA: bool = all {
    length(st.shapes) < MAXSHAPES,
    post("cadd", NO_IN, doCAdd(st), true, 1, st.next_cid),
  }
  action cdelA(id: int): bool = post("cdel", { ...NO_IN, id: id }, doCDel(st, id), false, 0, 0)
  action cundoA: bool = post("cundo", NO_IN, doCUndo(st), false, 0, 0)
  action credoA: bool = post("credo", NO_IN, doCRedo(st), false, 0, 0)

  action cinsA(c: int): bool = all {
    length(st.draft) < MAXDRAFT,
    post("cins", { ...NO_IN, k: c }, doCins(st, c), false, 0, 0),
  }
  action submitA: bool = all {
    length(st.draft) == 0 or length(st.entries) < MAXENT,
    post("submit", NO_IN, doSubmit(st), length(st.draft) > 0, 2, st.next_sid),
  }
  action startA: bool = all {
    length(st.entries) < MAXENT,
    post("start", NO_IN, doStart(st), true, 2, st.next_sid),
  }
  action appendA(id: int, c: int): bool = all {
    st.entries.foldl(true, (a, e) => a and (not(liveMatch(e, id)) or length(e.content) < MAXCONTENT)),
    post("append", { ...NO_IN, id: id, k: c }, doAppend(st, id, c), false, 0, 0),
  }
  action finishA(id: int): bool = post("finish", { ...NO_IN, id: id }, doFinish(st, id), false, 0, 0)
  action navA(idx: int): bool = post("nav", { ...NO_IN, idx: idx }, doNav(st, idx), false, 0, 0)

  action scrollA(top: int): bool =
    post("scroll", { ...NO_IN, top: top }, doScroll(st, top), false, 0, 0)

  action lassoA(fx: int): bool =
    if (lzFail(FX.nth(fx))) postFail("lasso", { ...NO_IN, fx: fx })
    else post("lasso", { ...NO_IN, fx: fx }, doLasso(st, fx), false, 0, 0)

  action step = {
    nondet k = 0.to(4).oneOf()
    nondet c = 0.to(1).oneOf()
    nondet a = 0.to(7).oneOf()
    nondet h = 0.to(7).oneOf()
    nondet id = Set(0, 1, 2, 3, 99).oneOf()
    nondet t = Set(0, 5, 100, 500).oneOf()
    nondet idx = Set(0, 1, 2, 1000).oneOf()
    nondet top = Set(-5, 0, 100, 5000).oneOf()
    nondet fx = 0.to(6).oneOf()
    any {
      scrollA(top),
      lassoA(fx),
      insA(k),
      delA(true),
      delA(false),
      selA(a, h),
      undoA,
      redoA,
      elemA(a),
      seekA(id, t),
      caddA,
      cdelA(id),
      cundoA,
      credoA,
      cinsA(c),
      submitA,
      startA,
      appendA(id, c),
      finishA(id),
      navA(idx),
    }
  }

  // ----- invariants -----

  pure def idsOf(d: List[Tok]): List[int] = d.select(t => t.id > 0).foldl([], (acc, t) => acc.append(t.id))
  pure def uniq(l: List[int]): bool = l.indices().forall(i => l.indices().forall(j => i == j or l.nth(i) != l.nth(j)))
  pure def below(l: List[int], n: int): bool = l.foldl(true, (a, x) => a and x < n)
  pure def imgOk(i: Img, n: int): bool =
    uniq(idsOf(i.doc)) and below(idsOf(i.doc), n) and i.sa <= length(i.doc) and i.sh <= length(i.doc)

  // Live and saved identities are unique within each image and below the issue
  // counter, so an abandoned branch can never be revived by a later issue.
  pure def reachInv(s: St): bool =
    imgOk(img(s), s.next_id) and
    s.undo.foldl(true, (a, h) => a and imgOk(h.b, s.next_id) and imgOk(h.a, s.next_id)) and
    s.redo.foldl(true, (a, h) => a and imgOk(h.b, s.next_id) and imgOk(h.a, s.next_id)) and
    s.seeks.keys().forall(id => id > 0 and id < s.next_id and s.seeks.get(id) >= 0 and s.seeks.get(id) <= DURATION) and
    s.scroll >= 0 and s.scroll <= maxTop(s.doc) and
    s.lz.lo <= s.lz.hi and (s.lz.has or s.lz == NO_LZ) and
    uniq(s.shapes) and below(s.shapes, s.next_cid) and
    s.entries.indices().forall(i => s.entries.nth(i).id == i) and
    length(s.entries) == s.next_sid and
    s.nav >= 0

  // Per-operation transition facts, independent of the generic patch derivation.
  pure def transOk(o: str, i: In, p: St, n: St, r: Res): bool =
    if (o == "init") n == EMPTY and r == NO_RES
    else if (o == "ins") {
      n.rev == p.rev + 1 and length(n.undo) == length(p.undo) + 1 and n.redo == [] and n.next_id == p.next_id and
      n.sa == n.sh and n.undo.nth(length(n.undo) - 1).b == img(p) and not(r.issued) and
      r.groups.foldl(false, (a, g) => a or g == 0) and n.seeks == p.seeks
    }
    else if (o == "elem") {
      n.rev == p.rev + 1 and n.next_id == p.next_id + 1 and r.issued and r.dom == 0 and r.rid == p.next_id and
      length(n.doc) == length(p.doc) + 1 and n.redo == [] and
      n.undo.nth(length(n.undo) - 1).b == img(p) and n.sa == n.sh and
      hasId(n.doc, p.next_id) and not(hasId(p.doc, p.next_id)) and r.groups.foldl(false, (a, g) => a or g == 3)
    }
    else if (o == "undo" or o == "redo") {
      n.next_id == p.next_id and n.seeks == p.seeks and
      (if ((o == "undo" and length(p.undo) == 0) or (o == "redo" and length(p.redo) == 0)) n == p and r.groups == []
       else n.rev == p.rev + 1 and (o == "undo" implies n.sa == p.undo.nth(length(p.undo) - 1).b.sa) and
         r.groups.foldl(false, (a, g) => a or g == 0))
    }
    else if (o == "seek") {
      n.doc == p.doc and n.sa == p.sa and n.sh == p.sh and n.rev == p.rev and n.undo == p.undo and n.redo == p.redo and
      n.next_id == p.next_id and not(r.issued) and
      (if (seekHit(p, i.id, i.t)) r.groups == [3] else r.groups == [] and n == p)
    }
    else if (o == "sel") {
      n.doc == p.doc and n.rev == p.rev and n.undo == p.undo and n.redo == p.redo and r.groups.foldl(true, (a, g) => a and g == 1)
    }
    else if (o == "delb" or o == "delf") {
      (if (delChanges(p, o == "delb")) n.rev == p.rev + 1 and length(n.doc) < length(p.doc) else n == p and r.groups == [])
    }
    else if (o == "cadd") {
      n.next_cid == p.next_cid + 1 and r.issued and r.dom == 1 and r.rid == p.next_cid and r.groups == [4] and
      n.doc == p.doc and n.entries == p.entries
    }
    else if (o == "cdel" or o == "cundo" or o == "credo") {
      n.next_cid >= p.next_cid and n.doc == p.doc and n.entries == p.entries and not(r.issued) and
      r.groups.foldl(true, (a, g) => a and g == 4)
    }
    else if (o == "cins") {
      n.draft == p.draft.append(i.k) and n.entries == p.entries and r.groups == [5]
    }
    else if (o == "submit") {
      n.next_sid == p.next_sid + (if (length(p.draft) > 0) 1 else 0) and
      (if (length(p.draft) == 0) n == p and r.groups == []
       else r.issued and r.dom == 2 and r.rid == p.next_sid and n.draft == [] and r.groups == [5, 6] and
         n.entries.nth(length(p.entries)).streaming == false and n.entries.nth(length(p.entries)).role == 1)
    }
    else if (o == "start") {
      r.issued and r.dom == 2 and r.rid == p.next_sid and n.next_sid == p.next_sid + 1 and
      n.draft == p.draft and r.groups == [6] and n.entries.nth(length(p.entries)).streaming
    }
    else if (o == "append") {
      n.next_sid == p.next_sid and n.draft == p.draft and not(r.issued) and
      r.groups == (if (anyLive(p.entries, i.id)) [6] else []) and
      p.entries.indices().forall(j => {
        val pe = p.entries.nth(j)
        val ne = n.entries.nth(j)
        if (liveMatch(pe, i.id)) ne == { ...pe, content: pe.content.append(i.k) } else ne == pe
      })
    }
    else if (o == "finish") {
      n.next_sid == p.next_sid and n.draft == p.draft and not(r.issued) and
      r.groups == (if (anyLive(p.entries, i.id)) [6] else []) and
      p.entries.indices().forall(j => {
        val pe = p.entries.nth(j)
        val ne = n.entries.nth(j)
        if (liveMatch(pe, i.id)) ne == { ...pe, streaming: false } else ne == pe
      })
    }
    else if (o == "scroll") {
      n.doc == p.doc and n.sa == p.sa and n.sh == p.sh and n.rev == p.rev and n.undo == p.undo and n.redo == p.redo and
      n.lz == p.lz and n.seeks == p.seeks and not(r.issued) and not(r.fail) and
      n.scroll == min2(max2(i.top, 0), maxTop(p.doc)) and
      r.groups == (if (n.scroll == p.scroll) [] else [2])
    }
    else if (o == "lasso") {
      n.doc == p.doc and n.sa == p.sa and n.sh == p.sh and n.rev == p.rev and n.undo == p.undo and n.redo == p.redo and
      n.scroll == p.scroll and n.seeks == p.seeks and n.entries == p.entries and not(r.issued) and
      (if (i.fx == 5) n == p and r.fail and r.groups == []
       else not(r.fail) and
         (if (i.fx == 0 or i.fx == 1) n.lz == NO_LZ and r.groups == (if (p.lz == NO_LZ) [] else [7])
          else n.lz.has and r.groups == (if (p.lz == n.lz) [] else [7]) and
            (if (i.fx == 2) n.lz.crop == 1 and n.lz.lo == 0 and n.lz.hi == bytePos(p.doc, sentenceHi(p.doc, 0, clipTok(p.doc, 2))) and n.lz.media == []
             else if (i.fx == 3) n.lz.crop == 2 and n.lz.lo == 0 and n.lz.hi == bytePos(p.doc, sentenceHi(p.doc, 0, clipTok(p.doc, 2))) and n.lz.media == []
             else if (i.fx == 4) n.lz.crop == 3 and n.lz.media == [1] and n.lz.lo == bytePos(p.doc, sentenceLo(p.doc, clipTok(p.doc, 1))) and n.lz.hi == bytePos(p.doc, sentenceHi(p.doc, clipTok(p.doc, 1), clipTok(p.doc, 4)))
             else n.lz.crop == 4 and n.lz.media == [1] and n.lz.text == [] and n.lz.lo == 0 and n.lz.hi == 0)))
    }
    else if (o == "nav") {
      n.entries == p.entries and n.draft == p.draft and n.next_sid == p.next_sid and not(r.issued) and
      (if (length(p.entries) == 0) n == p and r.groups == []
       else n.has_nav and n.nav == min2(i.idx, length(p.entries) - 1) and n.mode == 0 and
         r.groups == (if (p.has_nav and p.nav == n.nav and p.mode == 0) [] else [5]))
    }
    else false

  val safe = reachInv(st) and reachInv(pre) and transOk(op, inp, pre, st, res)

  // ----- deterministic witnesses -----

  // Identical replacement, undo, seek, undo of the insertion, stale seek, redo.
  run identical_run = init
    .then(insA(0)).then(insA(2)).then(insA(0)) // "aba"
    .then(selA(0, 0))
    .then(elemA(0))
    .expect(res.issued and res.rid == 1 and st.sa == 1 and st.sh == 1 and bytePos(st.doc, 1) == 3)
    .then(selA(1, 2))
    .then(insA(0)) // replace "a" by "a"
    .expect(st.doc.nth(1) == { k: 0, id: 0 } and hasId(st.doc, 1) and length(st.undo) == 5)
    .then(undoA)
    .expect(hasId(st.doc, 1) and st.sa == 1 and st.sh == 2)
    .then(seekA(1, 5))
    .expect(res.groups == [3] and vpos(st, 1) == 5)
    .then(undoA)
    .expect(not(hasId(st.doc, 1)))
    .then(seekA(1, 9))
    .expect(res.groups == [])
    .then(redoA)
    .expect(hasId(st.doc, 1) and vpos(st, 1) == 5)

  // A branch after undo never revives an abandoned identity.
  run branch_run = init
    .then(insA(0))
    .then(elemA(0))
    .then(undoA)
    .then(elemA(0))
    .expect(res.rid == 2 and hasId(st.doc, 2) and not(hasId(st.doc, 1)) and st.redo == [])
    .then(seekA(1, 5))
    .expect(res.groups == [])
    .then(redoA)
    .expect(res.groups == [])
    .then(seekA(2, 5))
    .expect(res.groups == [3])

  // Reversed selection is restored exactly by undo of an inline insertion.
  run reversed_run = init
    .then(insA(0)).then(insA(0)).then(insA(0))
    .then(selA(3, 1))
    .then(elemA(0))
    .expect(st.sa == 1 and st.sh == 1)
    .then(undoA)
    .expect(st.sa == 3 and st.sh == 1)

  // Stacked anchors, deletion of a marker, restoration by undo.
  run stacked_run = init
    .then(insA(0))
    .then(elemA(1))
    .then(elemA(1))
    .expect(idsOf(st.doc) == [2, 1])
    .then(selA(1, 2))
    .then(insA(3)) // replace the marker of id 2 by a raw U+FFFC
    .expect(idsOf(st.doc) == [1] and res.groups.foldl(false, (a, g) => a or g == 3))
    .then(undoA)
    .expect(idsOf(st.doc) == [2, 1])
    .then(delA(false))
    .then(undoA)

  run stream_run = init
    .then(startA)
    .then(appendA(0, 0))
    .then(submitA)
    .expect(not(res.issued) and st.entries.nth(0).streaming)
    .then(cinsA(1))
    .then(submitA)
    .expect(res.issued and res.rid == 1 and st.entries.nth(1).role == 1)
    .then(startA)
    .then(appendA(2, 1))
    .then(appendA(0, 1))
    .then(appendA(1, 0))
    .expect(res.groups == [] and st.entries.nth(1).content == [1])
    .then(finishA(2))
    .then(finishA(2))
    .expect(res.groups == [])
    .then(appendA(2, 0))
    .expect(res.groups == [] and st.entries.nth(2).content == [1])
    .then(navA(1000))
    .expect(st.nav == 2 and st.mode == 0 and res.groups == [5])
    .then(navA(1000))
    .expect(res.groups == [])

  run canvas_run = init
    .then(caddA)
    .then(caddA)
    .then(startA)
    .expect(res.rid == 0 and res.dom == 2)
    .then(cdelA(1))
    .then(cdelA(1))
    .expect(res.groups == [])
    .then(cundoA)
    .expect(st.shapes == [1, 2])
    .then(credoA)
    .then(credoA)
    .expect(res.groups == [] and st.shapes == [2])
    .then(cundoA).then(cundoA).then(cundoA)
    .expect(st.shapes == [])
    .then(caddA)
    .expect(res.rid == 3 and st.next_cid == 4)

  run selection_run = init
    .then(insA(1)).then(insA(0))
    .then(selA(0, 0))
    .then(selA(7, 7))
    .expect(st.sa == 2 and st.sh == 2 and res.groups == [1])
    .then(selA(7, 7))
    .expect(res.groups == [])
    .then(delA(true))
    .then(delA(true))
    .then(delA(true))
    .expect(st.doc == [] and res.groups == [])

  // ----- scroll and lasso witnesses (added in review round 2) -----

  // Forty line breaks, built from the plain insertion action (not named *_run).
  run nl5 = insA(4).then(insA(4)).then(insA(4)).then(insA(4)).then(insA(4))
  run nl10 = nl5.then(nl5)
  run nl40 = nl10.then(nl10).then(nl10).then(nl10)

  // A short document cannot scroll. Forty breaks make 41 lines (maximum 220);
  // every insertion reveals the caret row, so the scroll follows it to 220.
  // Explicit scrolling clamps, repeats are misses, an edit at the top reveals
  // row 0, deleting down to 31 lines re-clamps to 20, undo reveals the caret row
  // again and inline insertion re-clamps without revealing.
  run scroll_run = init
    .then(scrollA(100))
    .expect(res.groups == [] and st.scroll == 0)
    .then(nl40)
    .expect(st.scroll == 220 and nlCount(st.doc) == 40)
    .then(scrollA(0))
    .expect(res.groups == [2] and st.scroll == 0)
    .then(scrollA(0))
    .expect(res.groups == [])
    .then(scrollA(100000))
    .expect(res.groups == [2] and st.scroll == 220)
    .then(scrollA(100000))
    .expect(res.groups == [])
    .then(scrollA(-5))
    .expect(res.groups == [2] and st.scroll == 0)
    .then(scrollA(100))
    .expect(res.groups == [2] and st.scroll == 100)
    .then(selA(0, 0))
    .expect(res.groups == [1] and st.scroll == 100)
    .then(insA(0))
    .expect(res.groups == [0, 1, 2] and st.scroll == 0)
    .then(scrollA(100000))
    .expect(res.groups == [2] and st.scroll == 220)
    .then(selA(31, 41))
    .expect(res.groups == [1] and st.scroll == 220)
    .then(delA(true))
    .expect(res.groups == [0, 1, 2] and length(st.doc) == 31 and st.scroll == 20)
    .then(undoA)
    .expect(res.groups == [0, 1, 2] and length(st.doc) == 41 and st.scroll == 220)
    .then(redoA)
    .expect(res.groups == [0, 1, 2] and st.scroll == 20)
    .then(elemA(0))
    .expect(res.groups == [0, 1, 3] and st.scroll == 20)

  // Fixed lasso fixtures with hand-derived outcomes over the text "a漢ba".
  run lasso_run = init
    .then(insA(0)).then(insA(1)).then(insA(2)).then(insA(0))
    .then(lassoA(2))
    .expect(res.groups == [7] and st.lz.has and st.lz.lo == 0 and st.lz.hi == 6 and st.lz.text == [0, 1, 2, 0] and st.lz.crop == 1)
    .then(lassoA(2))
    .expect(res.groups == [])
    .then(lassoA(3))
    .expect(res.groups == [7] and st.lz.text == [0, 1, 2, 0] and st.lz.crop == 2)
    .then(lassoA(5))
    .expect(res.fail and res.groups == [] and st.lz.crop == 2)
    .then(selA(0, 0))
    .then(insA(2))
    .expect(st.lz.text == [0, 1, 2, 0] and st.lz.hi == 6)
    .then(lassoA(2))
    .expect(res.groups == [7] and st.lz.text == [2, 0, 1, 2, 0] and st.lz.lo == 0 and st.lz.hi == 7)
    .then(lassoA(4))
    .expect(res.groups == [7] and st.lz.lo == 0 and st.lz.hi == 7 and st.lz.text == [2, 0, 1, 2, 0] and st.lz.media == [1] and st.lz.crop == 3)
    .then(lassoA(6))
    .expect(res.groups == [7] and st.lz.text == [] and st.lz.lo == 0 and st.lz.hi == 0 and st.lz.media == [1] and st.lz.crop == 4)
    .then(lassoA(1))
    .expect(res.groups == [7] and st.lz == NO_LZ)
    .then(lassoA(1))
    .expect(res.groups == [])
    .then(lassoA(0))
    .expect(res.groups == [])
    .then(undoA).then(undoA).then(undoA)
    .expect(length(st.doc) == 2)
    .then(lassoA(4))
    .expect(res.groups == [7] and st.lz.lo == 0 and st.lz.hi == 4 and st.lz.text == [0, 1] and st.lz.media == [1])

  // All 20 tags with a real effect each, in canonical tag order where the
  // state allows it (the long document gives Scroll_To a real effect).
  run all_tags_run = init
    .then(nl40)
    .then(insA(0))                         //  1 Insert_Text
    .then(selA(0, 1))                      //  4 Set_Selection
    .then(delA(true))                      //  2 Delete_Backward
    .then(undoA)                           //  5 Undo
    .then(redoA)                           //  6 Redo
    .then(scrollA(100))                    //  7 Scroll_To
    .expect(res.groups == [2] and st.scroll == 100)
    .then(delA(false))                     //  3 Delete_Forward
    .then(elemA(0))                        //  8 Insert_Element
    .expect(res.issued and res.dom == 0 and res.rid == 1)
    .then(seekA(1, 5))                     //  9 Seek_Video
    .expect(res.groups == [3])
    .then(caddA)                           // 10 Canvas_Add_Rect
    .expect(res.issued and res.dom == 1 and res.rid == 1 and res.groups == [4])
    .then(cdelA(1))                        // 11 Canvas_Delete
    .expect(res.groups == [4])
    .then(cundoA)                          // 12 Canvas_Undo
    .expect(res.groups == [4])
    .then(credoA)                          // 13 Canvas_Redo
    .expect(res.groups == [4])
    .then(cinsA(0))                        // 14 Composer_Insert
    .expect(res.groups == [5])
    .then(submitA)                         // 15 Submit
    .expect(res.issued and res.dom == 2 and res.rid == 0 and res.groups == [5, 6])
    .then(startA)                          // 16 Start_Stream
    .expect(res.issued and res.rid == 1 and res.groups == [6])
    .then(appendA(1, 1))                   // 17 Append_Stream
    .expect(res.groups == [6] and st.entries.nth(1).content == [1])
    .then(finishA(1))                      // 18 Finish_Stream
    .expect(res.groups == [6] and not(st.entries.nth(1).streaming))
    .then(navA(0))                         // 19 Navigate_History
    .expect(res.groups == [5] and st.has_nav and st.nav == 0)
    .then(lassoA(2))                       // 20 Lasso_Select
    .expect(res.groups == [7] and st.lz.crop == 1 and st.lz.text == [3, 4])
}
