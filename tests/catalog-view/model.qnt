// Independent finite model of the public catalog replay contract
// (tests/catalog-view/replay-spec/design.md). No Odin output, production helper,
// timing choice or trace expectation feeds a transition: every post-state is
// computed from the decoded op and args alone.
//
// Fixture: sources A=1, B=2 (12 pages each, 600x800, aspect 3/4, fitted rect is
// the full 120x160 card at card=120, stride 168 vertical / 128 horizontal),
// card set to 120 before any geometry-computing setter in random exploration,
// owner generations 1 then 2 (one replace), max_points=3, max_live_frames=2,
// two host frame slots, one real reader on A at range [7,8) Single page 7.
//
// Encodings (all integers; driver in replay/main.odin):
//   err: cv.Error None0 Bad_Input1 Stale2 Capacity3 Allocation4 Overflow5
//        Cache6 Geometry7 Device8 Paths9 Text10 Injected11 (frame submit maps
//        rd.Bad_Input to 1 as well).
//   reason: grid.Reason None0 Escape1 Document_Changed2 Mode_Changed3
//        Stale_Frame4 Serial_Exhausted5 Storage_Full6 Uninitialized7
//        Bad_Document8 Bad_Mode9 Bad_Layout10 Document_Mismatch11
//        Bad_Aspect_Count12 Bad_Point13.
//   evkind: None0 Page_Activated1 Lasso_Done2.  mode: Browse0 Select1.
//   rangesel: 0=[0,12) 1=[7,12) 2=[7,8) 3=[9,7) 4=[7,10).
//   panesel: 0=248x200 full 1=120x200 2=248x112 3=248x0 4=248x200 empty-clip
//        5=120x112 (target logical+pixels equal pane, clip full or empty).
//   key: Left0 Right1 Up2 Down3 Enter4 Escape5 Other6 invalid7.
//   dy: 0,1,-1,40,-40,1000,-1000,NaN=7.  unit: Pixels0 Lines1 invalid2.
//   point: XS index*9+YS index over XS=[-1,0,30,60,120,124,128,188,248],
//        YS=[-1,0,40,80,160,168,180,200,240]; 81=NaN x, 82=NaN y.
//   hsel: 0 latest handle, 1 first handle, 2 zero handle.
//   capsel: 0 zero capture, 1 active/latest capture, 2 first issued capture,
//        3 malformed zero-serial capture (owner set, serial 0).
//   fsel: 0 slot0 current, 1 slot1 current, 2 slot0 previous, 3 slot1 previous,
//        4 zero frame id.
//   toksel: 0 catalog current token, 1 catalog first token, 2 reader token,
//        3 zero token.
//   Keys are {src,page,w} with w=120 thumbnail or 600 full reader page.
//   Cache entry st: Missing0 Pending1 Ready2.  Frame phase: free0 prepared1
//   submitted2; signal -1 none, 0 false, 1 true.  Worker phase 0 idle, 1 entered.
// Unused args stay at A0 defaults and are validated by check.py and the driver.
module catalog {
  type Pt = { x: int, y: int }
  type Cell = { page: int, ok: bool, l: int, t: int, r: int, b: int }
  type Key = { src: int, page: int, w: int }
  type Task = { key: Key, gen: int, ord: int }
  type Entry = { key: Key, st: int, gen: int, ord: int }
  type Slot = { present: bool, id: int, prev: int, phase: int, signal: int, leases: int }
  type Args = {
    hsel: int, capsel: int, fsel: int, point: int, key: int, focused: bool,
    dy: int, unit: int, hovered: bool, rangesel: int, panesel: int,
    modesel: int, vis: bool, srcsel: int, toksel: int, succ: bool,
  }
  type Res = {
    err: int, out: int, consumed: bool, reqfocus: bool, invalidate: bool,
    capsym: int, releasecap: bool, reason: int, evkind: int, evgen: int,
    evsrc: int, evpage: int, evserial: int, points: List[Pt],
    hitok: bool, hitpage: int, frameslot: int,
  }
  type View = {
    gen: int, closed: bool, src: int, card: int, haspane: bool, pw: int, ph: int,
    clipfull: bool, rstart: int, rend: int, mode: int, visible: bool,
    scroll: int, maxscroll: int, hasfocus: bool, focus: int,
    hashover: bool, hover: int, frame: int, haslayout: bool,
    spans: int, spane: int, cells: List[Cell], dirty: bool, dirtymb: bool,
    notif: int, layouts: int, prepares: int, metareads: int, metastale: bool,
    capactive: bool, capsym: int, cappage: int, capl: int, capt: int,
    capr: int, capb: int, capframe: int, lastserial: int, samples: List[Pt],
    wanted: List[Key], published: List[Key], docid: int, laydocid: int, laypw: int, layph: int, laycard: int,
  }
  type Peer = {
    rnotif: int, rdirty: bool, rdemand: List[Key],
  }
  type Cache = { entries: List[Entry], attempts: int, clock: int, nextord: int }
  type Frames = { slots: List[Slot], issuance: int }
  type Counters = {
    deliveries: int, stale: int, polls: int, processed: int,
    tprep: int, tsub: int, tret: int, tabt: int,
    liveleases: int, acquired: int, released: int,
  }
  type Worker = {
    phase: int, entered: Task, queue: List[Task], returned: List[Task], coopnext: bool,
  }
  type St = {
    view: View, peer: Peer, cache: Cache, frames: Frames, counters: Counters, worker: Worker,
  }
  type All = { st: St, res: Res }

  pure val DKEY: Key = { src: 0, page: 0, w: 0 }
  pure val DTASK: Task = { key: DKEY, gen: 0, ord: 0 }
  pure val DENTRY: Entry = { key: DKEY, st: 0, gen: 0, ord: 0 }
  pure val DSLOT: Slot = { present: false, id: 0, prev: 0, phase: 0, signal: -1, leases: 0 }
  pure val RES0: Res = {
    err: 0, out: 0, consumed: false, reqfocus: false, invalidate: false,
    capsym: 0, releasecap: false, reason: 0, evkind: 0, evgen: 0, evsrc: 0,
    evpage: 0, evserial: 0, points: [], hitok: false, hitpage: 0, frameslot: -1,
  }
  pure val A0: Args = {
    hsel: 0, capsel: 0, fsel: 0, point: 0, key: 0, focused: false, dy: 0,
    unit: 0, hovered: false, rangesel: 0, panesel: 0, modesel: 0, vis: false,
    srcsel: 0, toksel: 0, succ: false,
  }

  // ----- list helpers -----
  pure def hasKey(l: List[Key], k: Key): bool = l.foldl(false, (a, x) => a or x == k)
  pure def dedupe(l: List[Key]): List[Key] = l.foldl([], (a, x) => if (hasKey(a, x)) a else a.append(x))
  pure def keyLess(a: Key, b: Key): bool =
    if (a.src != b.src) a.src < b.src
    else if (a.page != b.page) a.page < b.page
    else if (a.w != b.w) a.w < b.w
    else false
  type InsSt = { out: List[Key], done: bool }
  pure def insKey(acc: List[Key], k: Key): List[Key] = {
    val r = acc.foldl({ out: [], done: false }, (st, e) =>
      if (st.done) { ...st, out: st.out.append(e) }
      else if (e == k) { out: st.out, done: true }
      else if (keyLess(k, e)) { out: st.out.append(k).append(e), done: true }
      else { ...st, out: st.out.append(e) })
    if (r.done) r.out else r.out.append(k)
  }
  pure def sortKeys(l: List[Key]): List[Key] = dedupe(l).foldl([], (a, x) => insKey(a, x))
  pure def idxOf(l: List[int], v: int): int =
    l.indices().fold(-1, (a, i) => if (l[i] == v and a < 0) i else a)
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def minI(a: int, b: int): int = if (a < b) a else b
  pure def clampI(lo: int, hi: int, x: int): int = minI(hi, maxI(lo, x))

  pure val XS: List[int] = [-1, 0, 30, 60, 120, 124, 128, 188, 248]
  pure val YS: List[int] = [-1, 0, 40, 80, 160, 168, 180, 200, 240]
  pure def ptOf(sel: int): Pt =
    if (sel == 81) { x: -999999, y: 80 }
    else if (sel == 82) { x: 60, y: -999999 }
    else { x: XS[sel / 9], y: YS[sel % 9] }
  pure def ptSel(x: int, y: int): int = idxOf(XS, x) * 9 + idxOf(YS, y)
  pure def finitePt(p: Pt): bool = p.x != -999999 and p.y != -999999
  pure def dyOf(sel: int): int =
    if (sel == 0) 0 else if (sel == 1) 1 else if (sel == 2) -1
    else if (sel == 3) 40 else if (sel == 4) -40 else if (sel == 5) 1000
    else if (sel == 6) -1000 else 0

  // ----- geometry (card 120 in every geometry-computing state) -----
  pure def colsOf(w: int): int = maxI(1, (w + 8) / 128)
  pure def nOf(v: View): int = maxI(0, v.rend - v.rstart)
  pure def rowsOf(v: View, cols: int): int =
    if (nOf(v) == 0) 0 else (nOf(v) + cols - 1) / cols
  pure def maxOf(v: View): int = {
    val w = if (v.haspane and v.pw > 0) v.pw else 160
    val h = if (v.haspane) v.ph else 0
    val cols = colsOf(w)
    maxI(0, 168 * rowsOf(v, cols) - h)
  }
  pure def outerOk(v: View): bool = v.haspane and v.pw > 0 and v.ph > 0 and v.clipfull
  pure def inputLive(v: View): bool = v.visible and v.haslayout and outerOk(v)
  pure def spanOf(v: View, scroll: int): Pt = {
    val cols = colsOf(v.pw)
    val rows = rowsOf(v, cols)
    if (v.ph == 0 or rows == 0) { x: v.rstart, y: v.rstart }
    else {
      val a = clampI(0, rows, scroll / 168)
      val b = clampI(0, rows, (scroll + v.ph + 167) / 168)
      val f = maxI(0, a - 1)
      val lim = minI(rows, b + 1)
      { x: v.rstart + minI(nOf(v), f * cols), y: v.rstart + minI(nOf(v), lim * cols) }
    }
  }
  pure def cellsOf(v: View, scroll: int): List[Cell] = {
    val sp = spanOf(v, scroll)
    val cols = colsOf(v.pw)
    range(0, sp.y - sp.x).foldl([], (a, ii) => {
      val pg = sp.x + ii
      val li = pg - v.rstart
      val col = li % cols
      val row = li / cols
      val l = col * 128
      val t = row * 168 - scroll
      a.append({ page: pg, ok: true, l: l, t: t, r: l + 120, b: t + 160 })
    })
  }
  pure def rectHit(v: View, p: Pt, pg: int): bool =
    v.cells.foldl(false, (a, c) => a or (c.page == pg and p.x >= c.l and p.x <= c.r and p.y >= c.t and p.y <= c.b))
  // Candidate page at a pane-local point, if any (hit_candidate + page_hit).
  pure def hitAt(v: View, p: Pt): int = {
    val cols = colsOf(v.pw)
    val rows = rowsOf(v, cols)
    if (not(v.haslayout) or not(finitePt(p)) or p.x < 0 or p.x >= v.pw or p.y < 0 or p.y >= v.ph or rows == 0) -1
    else {
      val col = p.x / 128
      val row = (p.y + v.scroll) / 168
      val idx = row * cols + col
      if (col >= cols or row >= rows or idx >= nOf(v)) -1
      else {
        val pg = v.rstart + idx
        if (rectHit(v, p, pg)) pg else -1
      }
    }
  }
  pure def inOuter(v: View, p: Pt): bool =
    finitePt(p) and v.haspane and outerOk(v) and p.x >= 0 and p.x < v.pw and p.y >= 0 and p.y < v.ph
  pure def nearest(scroll: int, row: int, h: int, mx: int): int = {
    val a = row * 168
    val b = (row + 1) * 168 - h
    val lo = clampI(0, mx, minI(a, b))
    val hi = clampI(0, mx, maxI(a, b))
    clampI(lo, hi, scroll)
  }
  pure def normOf(dx: int, dy: int): Pt = {
    x: clampI(0, 120, dx) * 10000 / 120,
    y: clampI(0, 160, dy) * 10000 / 160,
  }

  // ----- cache entries, withdrawal, layout commit -----
  pure def entryOf(c: Cache, k: Key): Entry =
    c.entries.foldl(DENTRY, (a, e) => if (e.key == k) e else a)
  pure def setEntry(c: Cache, e: Entry): Cache = {
    val rest = c.entries.select(x => x.key != e.key)
    { ...c, entries: rest.append(e) }
  }
  pure def disarmV(v: View): View =
    { ...v, capactive: false, capsym: 0, cappage: 0, capl: 0, capt: 0, capr: 0, capb: 0, capframe: 0, samples: [] }
  pure def withdrawCat(s: St): St = {
    val pub = s.view.published
    val ents = s.cache.entries.foldl([], (a, e) => {
      val gone = e.st == 1 and hasKey(pub, e.key) and not(hasKey(s.peer.rdemand, e.key))
      if (gone) a.append({ ...e, st: 0 }) else a.append(e)
    })
    { ...s, cache: { ...s.cache, entries: ents }, view: { ...s.view, wanted: [], published: [] } }
  }
  pure def commit(s0: St, scroll: int): St = {
    val v = s0.view
    if (not(v.haspane) or v.pw == 0) {
      val s1 =
        if (v.haslayout or length(v.cells) > 0)
          withdrawCat({ ...s0, view: { ...v, haslayout: false, cells: [], spans: 0, spane: 0, hashover: false, frame: v.frame + 1 } })
        else s0
      val vv = s1.view
      val mx = maxOf(vv)
      { ...s1, view: { ...vv, maxscroll: mx, scroll: clampI(0, mx, scroll), dirty: true } }
    } else {
      val mx = maxOf(v)
      val sc = clampI(0, mx, scroll)
      val defer = not(v.visible) or not(outerOk(v))
      val sp = spanOf(v, sc)
      val same = v.haslayout and v.docid == v.laydocid and v.laypw == v.pw and v.layph == v.ph and v.laycard == v.card and v.spans == sp.x and v.spane == sp.y and v.scroll == sc and not(v.metastale and not(defer))
      if (same) { ...s0, view: { ...v, scroll: sc, maxscroll: mx } }
      else {
        val cells = cellsOf(v, sc)
        val reads = if (defer) 0 else length(cells)
        val base = { ...v, haslayout: true, frame: v.frame + 1, spans: sp.x, spane: sp.y, cells: cells, scroll: sc, maxscroll: mx, hashover: false, dirty: true, layouts: v.layouts + 1, metareads: v.metareads + reads, metastale: defer, laydocid: v.docid, laypw: v.pw, layph: v.ph, laycard: v.card }
        withdrawCat({ ...s0, view: base })
      }
    }
  }

  // ----- worker / dispatch / poll -----
  pure def promote(w: Worker): Worker =
    if (w.phase == 1 or length(w.queue) == 0) w
    else { ...w, phase: 1, entered: w.queue[0], queue: w.queue.slice(1, length(w.queue)) }
  pure def dispatch(s0: St, ks: List[Key]): St =
    sortKeys(ks).foldl(s0, (s, k) => {
      val e = entryOf(s.cache, k)
      if (e.st != 0) s
      else {
        val gen = s.cache.clock + 1
        val ord = s.cache.nextord
        val t = { key: k, gen: gen, ord: ord }
        val w1 = promote({ ...s.worker, queue: s.worker.queue.append(t), coopnext: false })
        { ...s, cache: { ...s.cache, entries: setEntry(s.cache, { key: k, st: 1, gen: gen, ord: ord }).entries, clock: gen, nextord: ord + 1 }, worker: w1 }
      }
    })
  pure def dispatchUnion(s: St): St =
    dispatch(s, s.view.published.concat(s.peer.rdemand))
  pure def anyPending(c: Cache): bool = c.entries.foldl(false, (a, e) => a or e.st == 1)
  pure def quiescent(s: St): bool =
    not(anyPending(s.cache)) and s.peer.rdemand.foldl(true, (a, k) => a and entryOf(s.cache, k).st == 2)
  pure def readyCount(c: Cache): int = c.entries.foldl(0, (a, e) => a + (if (e.st == 2) 1 else 0))
  pure def pollTask(s0: St, t: Task): St = {
    val e = entryOf(s0.cache, t.key)
    val hit = e.st == 1 and e.gen == t.gen
    val s1 =
      if (hit) { ...s0, cache: { ...setEntry(s0.cache, { ...e, st: 2 }), attempts: s0.cache.attempts + 1 } }
      else s0
    val subCat = not(s1.view.closed)
    val ct = s1.counters
    val ct1 = { ...ct, processed: ct.processed + 1, deliveries: ct.deliveries + (if (subCat) 1 else 0) + 1 }
    val v1 = if (subCat) { ...s1.view, notif: s1.view.notif + 1, dirtymb: true } else s1.view
    { ...s1, counters: ct1, view: v1, peer: { ...s1.peer, rnotif: s1.peer.rnotif + 1, rdirty: true } }
  }
  pure def releaseEntered(s: St): St =
    if (s.worker.phase == 1)
      { ...s, worker: promote({ ...s.worker, phase: 0, entered: DTASK, returned: s.worker.returned.append(s.worker.entered) }) }
    else s
  pure def pollOldest(s0: St): St =
    if (length(s0.worker.returned) == 0) s0
    else {
      val t = s0.worker.returned[0]
      val s1 = { ...s0, worker: { ...s0.worker, returned: s0.worker.returned.slice(1, length(s0.worker.returned)) } }
      pollTask(s1, t)
    }
  pure def notifyPoll(s0: St, processedNow: int): St =
    { ...s0, counters: { ...s0.counters, polls: s0.counters.polls + 1 } }
  pure def evictSource(s0: St, src: int): St = {
    val ents = s0.cache.entries.select(e => not(e.key.src == src and e.st == 2))
    val ents2 = ents.foldl([], (a, e) => a.append(if (e.key.src == src) { ...e, st: 0 } else e))
    val w = s0.worker
    val entered2 = if (w.phase == 1 and w.entered.key.src == src) DTASK else w.entered
    val phase2 = if (w.phase == 1 and w.entered.key.src == src) 0 else w.phase
    val w1 = promote({ ...w, phase: phase2, entered: entered2, queue: w.queue.select(t => t.key.src != src), returned: w.returned.select(t => t.key.src != src) })
    { ...s0, cache: { ...s0.cache, entries: ents2 }, worker: w1 }
  }
  pure def thumbKey(src: int, pg: int): Key = { src: src, page: pg, w: 120 }
  pure def fullKey(src: int, pg: int): Key = { src: src, page: pg, w: 600 }
  pure def rangeOf(sel: int): Pt =
    if (sel == 0) { x: 0, y: 12 }
    else if (sel == 1) { x: 7, y: 12 }
    else if (sel == 2) { x: 7, y: 8 }
    else if (sel == 3) { x: 7, y: 7 }
    else { x: 7, y: 10 }
  pure val ZVIEW: View = {
    gen: 0, closed: false, src: 0, card: 0, haspane: false, pw: 0, ph: 0,
    clipfull: false, rstart: 0, rend: 0, mode: 0, visible: false,
    scroll: 0, maxscroll: 0, hasfocus: false, focus: 0, hashover: false,
    hover: 0, frame: 0, haslayout: false, spans: 0, spane: 0, cells: [],
    dirty: false, dirtymb: false, notif: 0, layouts: 0, prepares: 0,
    metareads: 0, metastale: false, capactive: false, capsym: 0, cappage: 0,
    capl: 0, capt: 0, capr: 0, capb: 0, capframe: 0, lastserial: 0,
    samples: [], wanted: [], published: [], docid: 0, laydocid: -1, laypw: 0, layph: 0, laycard: 0,
  }
  pure def withPane(v: View, sel: int): View =
    if (sel == 0) { ...v, haspane: true, pw: 248, ph: 200, clipfull: true }
    else if (sel == 1) { ...v, haspane: true, pw: 120, ph: 200, clipfull: true }
    else if (sel == 2) { ...v, haspane: true, pw: 248, ph: 112, clipfull: true }
    else if (sel == 3) { ...v, haspane: true, pw: 248, ph: 0, clipfull: true }
    else if (sel == 4) { ...v, haspane: true, pw: 248, ph: 200, clipfull: false }
    else { ...v, haspane: true, pw: 120, ph: 112, clipfull: true }
  pure def handleGen(hsel: int, v: View): int =
    if (hsel == 1) 1 else if (hsel == 2) 0 else v.gen
  pure def handleLive(a: Args, v: View): bool =
    not(v.closed) and handleGen(a.hsel, v) == v.gen and v.gen != 0

  // ----- shared op helpers -----
  type HRes = { st: St, changed: bool }
  pure def setHover(s0: St, p: Pt, inClip: bool): HRes = {
    val v = s0.view
    val pg = if (inClip) hitAt(v, p) else -1
    val nh = pg >= 0
    val changed = nh != v.hashover or (nh and v.hover != pg)
    val nv = { ...v, hashover: nh, hover: if (nh) pg else 0, dirty: v.dirty or changed }
    { st: { ...s0, view: nv }, changed: changed }
  }
  pure def cellOf(v: View, pg: int): Cell =
    v.cells.foldl({ page: 0, ok: false, l: 0, t: 0, r: 0, b: 0 }, (a, c) => if (c.page == pg) c else a)
  pure def capSerial(a: Args, v: View): int =
    if (a.capsel == 0 or a.capsel == 3) 0
    else if (a.capsel == 2) (if (v.lastserial >= 1) 1 else 0)
    else if (v.capactive) v.capsym
    else v.lastserial
  pure def capLive(a: Args, v: View): bool = {
    val s = capSerial(a, v)
    s != 0 and v.capactive and s == v.capsym and (a.capsel != 2 or v.gen == 1)
  }
  pure def slotIdxOf(fsel: int): int =
    if (fsel == 0 or fsel == 2) 0 else if (fsel == 1 or fsel == 3) 1 else -1
  pure def slotIdOf(s: St, fsel: int): int = {
    val i = slotIdxOf(fsel)
    if (i < 0) 0
    else if (fsel <= 1) (if (s.frames.slots[i].present) s.frames.slots[i].id else 0)
    else s.frames.slots[i].prev
  }
  pure def slotLive(s: St, fsel: int): bool = {
    val i = slotIdxOf(fsel)
    i >= 0 and fsel <= 1 and s.frames.slots[i].present and s.frames.slots[i].id == slotIdOf(s, fsel) and s.frames.slots[i].id != 0
  }
  pure def freeSlot(s0: St, i: int): St =
    { ...s0, frames: { ...s0.frames, slots: s0.frames.slots.replaceAt(i, { ...s0.frames.slots[i], present: false, prev: s0.frames.slots[i].id, phase: 0, signal: -1, leases: 0 }) } }
  pure def staleRes(s: St): All = { st: s, res: { ...RES0, err: 2 } }

  pure def opCard(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val nv = { ...v, card: 120 }
      val s1 =
        if (v.card == 120 and (not(v.metastale) or not(v.visible) or not(v.haspane) or v.pw == 0 or not(outerOk(v))))
          { ...s, view: nv }
        else commit({ ...s, view: nv }, v.scroll)
      { st: s1, res: RES0 }
    }
  pure def opRange(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val r = rangeOf(a.rangesel)
      val hasf = r.x < r.y
      val fv = if (hasf) clampI(r.x, r.y - 1, if (v.hasfocus) v.focus else r.x) else 0
      val nv = { ...v, rstart: r.x, rend: r.y, docid: if (r.x == v.rstart and r.y == v.rend) v.docid else v.docid + 1, hasfocus: hasf, focus: fv }
      val s1 = commit({ ...s, view: nv }, v.scroll)
      val s2 = { ...s1, view: { ...disarmV(s1.view), dirty: true } }
      val s3 = if (v.rstart != r.x or v.rend != r.y) withdrawCat(s2) else s2
      { st: s3, res: RES0 }
    }
  pure def opViewport(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val nv0 = withPane(v, a.panesel)
      val identical = v.haspane and nv0.pw == v.pw and nv0.ph == v.ph and nv0.clipfull == v.clipfull
      if (identical and (not(v.metastale) or not(v.visible) or v.pw == 0 or not(outerOk(v))))
        { st: s, res: RES0 }
      else {
        val oldframe = v.frame
        val clipchg = not(v.haspane) or nv0.pw != v.pw or nv0.ph != v.ph or nv0.clipfull != v.clipfull
        val s1 = commit({ ...s, view: nv0 }, v.scroll)
        val s2 =
          if (s1.view.frame == oldframe and clipchg)
            withdrawCat({ ...s1, view: { ...s1.view, frame: s1.view.frame + 1, hashover: false } })
          else s1
        val s3 = { ...s2, view: { ...s2.view, dirty: true } }
        val s4 = if (not(outerOk(s3.view))) withdrawCat(s3) else s3
        { st: s4, res: RES0 }
      }
    }
  pure def opMode(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else if (a.modesel > 1) { st: s, res: { ...RES0, err: 1 } }
    else {
      val nv = { ...disarmV(s.view), mode: a.modesel, dirty: true }
      { st: { ...s, view: nv }, res: RES0 }
    }
  pure def opVisible(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else if (a.vis == s.view.visible) { st: s, res: RES0 }
    else {
      val v = s.view
      val s1 =
        if (a.vis and v.metastale and not(v.visible))
          commit({ ...s, view: { ...v, visible: true } }, v.scroll)
        else { ...s, view: { ...v, visible: a.vis } }
      val s2 = { ...s1, view: { ...s1.view, visible: a.vis, dirty: true } }
      val s3 =
        if (not(a.vis)) withdrawCat({ ...s2, view: { ...disarmV(s2.view), hashover: false } })
        else s2
      { st: s3, res: RES0 }
    }
  pure def opKey(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      if (not(a.focused) or not(v.visible) or a.key == 6) { st: s, res: RES0 }
      else if (a.key > 6) { st: s, res: { ...RES0, err: 1 } }
      else if (a.key == 5) {
        if (v.capactive) {
          val nv = { ...disarmV(v), dirty: true }
          { st: { ...s, view: nv }, res: { ...RES0, consumed: true, invalidate: true, releasecap: true, reason: 1 } }
        } else { st: s, res: RES0 }
      } else if (a.key == 4) {
        if (not(v.hasfocus) or v.mode != 0) { st: s, res: RES0 }
        else {
          val had = v.capactive
          val nv = { ...disarmV(v), dirty: true }
          { st: { ...s, view: nv }, res: { ...RES0, consumed: true, invalidate: true, releasecap: had, evkind: 1, evgen: v.gen, evsrc: v.src, evpage: v.focus, evserial: 0 } }
        }
      } else if (not(v.hasfocus)) { st: s, res: RES0 }
      else {
        val w = if (v.haspane and v.pw > 0) v.pw else 160
        val cols = colsOf(w)
        val d = if (a.key == 0 or a.key == 2) -1 else 1
        val k = if (a.key == 0 or a.key == 1) 1 else cols
        val li = v.focus - v.rstart
        val nj = if (d < 0) maxI(0, li - k) else minI(nOf(v) - 1, li + k)
        val nf = v.rstart + nj
        val h = if (v.haspane) v.ph else 0
        val mx = maxOf(v)
        val sc = if (v.haslayout and h > 0) nearest(v.scroll, nj / cols, h, mx) else v.scroll
        val s1 = if (sc != v.scroll) commit(s, sc) else s
        val nv = { ...s1.view, focus: nf, dirty: true }
        { st: { ...s1, view: nv }, res: { ...RES0, consumed: true, invalidate: true } }
      }
    }
  pure def opWheel(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val p = ptOf(a.point)
      val dy = dyOf(a.dy)
      if (not(inputLive(v)) or not(a.hovered) or not(inOuter(v, p)) or a.dy == 7) { st: s, res: RES0 }
      else if (a.unit > 1) { st: s, res: { ...RES0, err: 1 } }
      else {
        val delta = if (a.unit == 1) dy * 40 else dy
        val consumes = v.maxscroll > 0 and ((delta > 0 and v.scroll > 0) or (delta < 0 and v.scroll < v.maxscroll))
        if (not(consumes)) { st: s, res: RES0 }
        else {
          val s1 = commit(s, clampI(0, v.maxscroll, v.scroll - delta))
          { st: s1, res: { ...RES0, consumed: true, invalidate: true } }
        }
      }
    }
  pure def opDown(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val p = ptOf(a.point)
      if (not(inputLive(v))) { st: s, res: RES0 }
      else if (not(inOuter(v, p))) {
        val had = v.capactive
        val bad = not(finitePt(p))
        val s1 = { ...s, view: disarmV(v) }
        val hr = setHover(s1, p, false)
        val dirty = hr.st.view.dirty or had or bad
        val nv = { ...hr.st.view, dirty: dirty }
        { st: { ...hr.st, view: nv }, res: { ...RES0, consumed: bad, invalidate: bad or had or hr.changed, releasecap: had, reason: if (bad) 13 else 0 } }
      } else {
        val had = v.capactive
        val cols = colsOf(v.pw)
        val reqf = p.y >= 0 and (p.y + v.scroll) < rowsOf(v, cols) * 168
        val hit = hitAt(v, p)
        val base = disarmV(v)
        if (hit >= 0) {
          val c = cellOf(v, hit)
          val serial = v.lastserial + 1
          val samples = if (v.mode == 1) [normOf(p.x - c.l, p.y - c.t)] else []
          val nv0 = { ...base, capactive: true, capsym: serial, cappage: hit, capl: c.l, capt: c.t, capr: c.r, capb: c.b, capframe: v.frame, lastserial: serial, samples: samples, hasfocus: true, focus: hit, dirty: true }
          val hr = setHover({ ...s, view: nv0 }, p, true)
          { st: hr.st, res: { ...RES0, consumed: true, reqfocus: reqf, invalidate: true, capsym: serial } }
        } else {
          val hr = setHover({ ...s, view: base }, p, true)
          val dirty = hr.st.view.dirty or had
          val nv = { ...hr.st.view, dirty: dirty }
          { st: { ...hr.st, view: nv }, res: { ...RES0, reqfocus: reqf, invalidate: had or hr.changed, releasecap: had } }
        }
      }
    }
  pure def opMove(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val p = ptOf(a.point)
      if (a.capsel == 3) { st: s, res: RES0 }
      else if (capSerial(a, v) == 0) {
        if (not(inputLive(v)) or v.capactive) { st: s, res: RES0 }
        else {
          val hr = setHover(s, p, inOuter(v, p))
          { st: hr.st, res: { ...RES0, invalidate: hr.changed } }
        }
      } else if (not(capLive(a, v))) { st: s, res: RES0 }
      else if (not(finitePt(p))) {
        val nv = { ...disarmV(v), dirty: true }
        { st: { ...s, view: nv }, res: { ...RES0, consumed: true, invalidate: true, releasecap: true, reason: 13 } }
      } else if (v.mode == 0) { st: s, res: RES0 }
      else if (length(v.samples) >= 3) {
        val nv = { ...disarmV(v), dirty: true }
        { st: { ...s, view: nv }, res: { ...RES0, consumed: true, invalidate: true, releasecap: true, reason: 6 } }
      } else {
        val smp = normOf(p.x - v.capl, p.y - v.capt)
        val nv = { ...v, samples: v.samples.append(smp), dirty: true }
        { st: { ...s, view: nv }, res: { ...RES0, invalidate: true } }
      }
    }
  pure def opUp(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val p = ptOf(a.point)
      if (not(capLive(a, v))) { st: s, res: RES0 }
      else {
        val fin = finitePt(p)
        val base = { ...s, view: disarmV(v) }
        val occl: All =
          if (not(fin)) { st: base, res: { ...RES0, consumed: true, releasecap: true, reason: 13 } }
          else if (v.mode == 0) {
            if (v.capframe != v.frame) { st: base, res: { ...RES0, consumed: true, releasecap: true, reason: 4 } }
            else if (p.x >= v.capl and p.x <= v.capr and p.y >= v.capt and p.y <= v.capb) {
              val sup = not(inOuter(v, p))
              // Suppressed activation (inside saved rect, outside outer clip)
              // returns a fully zero event, as production does (view.odin:1428).
              if (sup) { st: base, res: { ...RES0, consumed: true, releasecap: true } }
              else { st: base, res: { ...RES0, consumed: true, releasecap: true, evkind: 1, evgen: v.gen, evsrc: v.src, evpage: v.cappage, evserial: v.capsym } }
            } else { st: base, res: { ...RES0, releasecap: true } }
          } else if (length(v.samples) >= 3) {
            { st: base, res: { ...RES0, consumed: true, releasecap: true, reason: 6 } }
          } else {
            val pts = v.samples.append(normOf(p.x - v.capl, p.y - v.capt))
            { st: base, res: { ...RES0, consumed: true, releasecap: true, evkind: 2, evgen: v.gen, evsrc: v.src, evpage: v.cappage, evserial: v.capsym, points: pts } }
          }
        val hr = setHover(occl.st, p, inOuter(v, p))
        val nv = { ...hr.st.view, dirty: true }
        { st: { ...hr.st, view: nv }, res: { ...occl.res, invalidate: true } }
      }
    }
  pure def opLeave(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else if (not(s.view.visible) or not(s.view.hashover)) { st: s, res: RES0 }
    else {
      val nv = { ...s.view, hashover: false, hover: 0, dirty: true }
      { st: { ...s, view: nv }, res: { ...RES0, invalidate: true } }
    }
  pure def opCancel(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else if (not(s.view.visible)) { st: s, res: RES0 }
    else if (s.view.capactive) {
      val nv = { ...disarmV(s.view), dirty: true }
      { st: { ...s, view: nv }, res: { ...RES0, consumed: true, invalidate: true, releasecap: true, reason: 1 } }
    } else { st: s, res: RES0 }
  pure def opTakdirty(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val out = if (s.view.dirty or s.view.dirtymb) 1 else 0
      val nv = { ...s.view, dirty: false, dirtymb: false }
      { st: { ...s, view: nv }, res: { ...RES0, out: out } }
    }
  pure def opHit(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      val p = ptOf(a.point)
      val pg = if (inputLive(v) and inOuter(v, p)) hitAt(v, p) else -1
      { st: s, res: { ...RES0, hitok: pg >= 0, hitpage: if (pg >= 0) pg else 0 } }
    }
  pure def cellOnScreen(v: View, c: Cell): bool =
    c.l < v.pw and c.r > 0 and c.t < v.ph and c.b > 0
  pure def opPrepare(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else {
      val v = s.view
      if (not(v.haspane)) {
        { st: { ...s, view: { ...v, dirty: true } }, res: { ...RES0, err: 1 } }
      } else {
        val liveframes = s.frames.slots.foldl(0, (n, sl) => n + (if (sl.present) 1 else 0))
        if (liveframes >= 2) {
          { st: { ...s, view: { ...v, dirty: true } }, res: { ...RES0, err: 3 } }
        } else {
          val active = inputLive(v)
          val descs = if (active) v.cells.select(c => cellOnScreen(v, c)) else []
          val leases = descs.foldl(0, (n, c) => n + (if (entryOf(s.cache, thumbKey(v.src, c.page)).st == 2) 1 else 0))
          val slotIdx = if (not(s.frames.slots[0].present)) 0 else 1
          val iss = s.frames.issuance + 1
          val slots2 = s.frames.slots.replaceAt(slotIdx, { ...s.frames.slots[slotIdx], present: true, id: iss, phase: 1, signal: -1, leases: leases })
          val s1 = { ...s, frames: { ...s.frames, slots: slots2, issuance: iss }, counters: { ...s.counters, tprep: s.counters.tprep + 1, liveleases: s.counters.liveleases + leases, acquired: s.counters.acquired + leases } }
          val onKeys = descs.foldl([], (acc, c) => acc.append(thumbKey(v.src, c.page)))
          val restKeys = v.cells.select(c => not(cellOnScreen(v, c))).foldl([], (acc, c) => acc.append(thumbKey(v.src, c.page)))
          val staged = if (active) onKeys.concat(restKeys) else []
          val allReady = staged.foldl(true, (ok, k) => ok and entryOf(s1.cache, k).st == 2)
          val s2 =
            if (not(active)) (if (length(v.published) > 0) withdrawCat(s1) else s1)
            else if (length(staged) == 0) withdrawCat(s1)
            else if (staged == v.published and allReady) s1
            else if (quiescent(s1)) {
              // A catalog gets one launch credit. Search in viewport order
              // before the cache can reorder the physical demand by key.
              val missing = staged.select(k => entryOf(s1.cache, k).st == 0)
              if (length(missing) == 0) s1
              else dispatchUnion({ ...s1, view: { ...s1.view, published: [missing[0]] } })
            }
            else {
              val retained = v.published.select(k => hasKey(staged, k))
              val extras = staged.select(k => entryOf(s1.cache, k).st == 1 and not(hasKey(retained, k)))
              { ...s1, view: { ...s1.view, published: retained.concat(extras) } }
            }
          val s3 = { ...s2, view: { ...s2.view, wanted: staged, dirty: false, dirtymb: false, prepares: v.prepares + 1 } }
          { st: s3, res: { ...RES0, out: leases, frameslot: slotIdx } }
        }
      }
    }
  pure def opRprepare(s: St, a: Args): All = {
    val tk = thumbKey(1, 7)
    val fk = fullKey(1, 7)
    val leases = if (entryOf(s.cache, fk).st == 2) 1 else if (entryOf(s.cache, tk).st == 2) 1 else 0
    val s1 = { ...s, peer: { ...s.peer, rdemand: [tk, fk], rdirty: false } }
    val s2 = dispatchUnion(s1)
    { st: { ...s2, counters: { ...s2.counters, tprep: s2.counters.tprep + 1, tabt: s2.counters.tabt + 1, acquired: s2.counters.acquired + leases, released: s2.counters.released + leases } }, res: { ...RES0, out: leases } }
  }
  pure def opAbortf(s: St, a: Args): All =
    if (slotLive(s, a.fsel) and s.frames.slots[slotIdxOf(a.fsel)].phase == 1) {
      val i = slotIdxOf(a.fsel)
      val lv = s.frames.slots[i].leases
      val s1 = freeSlot(s, i)
      { st: { ...s1, counters: { ...s1.counters, tabt: s1.counters.tabt + 1, liveleases: s1.counters.liveleases - lv, released: s1.counters.released + lv } }, res: { ...RES0, out: 1, frameslot: i } }
    } else { st: s, res: { ...RES0, out: 0, frameslot: slotIdxOf(a.fsel) } }
  pure def opSubmitf(s: St, a: Args): All =
    if (slotLive(s, a.fsel) and s.frames.slots[slotIdxOf(a.fsel)].phase == 1) {
      val i = slotIdxOf(a.fsel)
      val slots2 = s.frames.slots.replaceAt(i, { ...s.frames.slots[i], phase: 2, signal: -1 })
      { st: { ...s, frames: { ...s.frames, slots: slots2 }, counters: { ...s.counters, tsub: s.counters.tsub + 1 } }, res: { ...RES0, out: 1, frameslot: i } }
    } else { st: s, res: { ...RES0, err: 1, frameslot: slotIdxOf(a.fsel) } }
  pure def opSignalf(s: St, a: Args): All =
    if (slotLive(s, a.fsel) and s.frames.slots[slotIdxOf(a.fsel)].phase == 2 and s.frames.slots[slotIdxOf(a.fsel)].signal == -1) {
      val i = slotIdxOf(a.fsel)
      val slots2 = s.frames.slots.replaceAt(i, { ...s.frames.slots[i], signal: if (a.succ) 1 else 0 })
      { st: { ...s, frames: { ...s.frames, slots: slots2 } }, res: { ...RES0, out: 1, frameslot: i } }
    } else { st: s, res: { ...RES0, out: 0, frameslot: slotIdxOf(a.fsel) } }
  pure def opRetiref(s: St, a: Args): All = {
    val idxs = [0, 1].select(i => s.frames.slots[i].present and s.frames.slots[i].phase == 2 and s.frames.slots[i].signal != -1)
    val s1 = idxs.foldl(s, (acc, i) => freeSlot(acc, i))
    val lv = idxs.foldl(0, (n, i) => n + s.frames.slots[i].leases)
    { st: { ...s1, counters: { ...s1.counters, tret: s1.counters.tret + length(idxs), liveleases: s1.counters.liveleases - lv, released: s1.counters.released + lv } }, res: { ...RES0, out: length(idxs) } }
  }
  pure def opClose(s: St, a: Args): All =
    if (not(s.view.closed) and handleGen(a.hsel, s.view) == s.view.gen and s.view.gen != 0) {
      val s1 = withdrawCat({ ...s, view: disarmV(s.view) })
      val s2 = if (s.view.src == 2) evictSource(s1, 2) else s1
      { st: { ...s2, view: { ...s2.view, closed: true } }, res: { ...RES0, out: 1 } }
    } else { st: s, res: { ...RES0, out: 0 } }
  // Excluded replacement (second replace, or srcsel outside
  // {1,2}) is outside the finite protocol: random exploration guards it out
  // (stepReplace), the driver rejects it before dispatch, and check.py
  // rejects any trace containing it. The err:1 arm is unreachable in valid
  // traces and must never be modelled as an accepted outcome.
  pure def replaceExcluded(s: St, a: Args): bool =
    handleLive(a, s.view) and (s.view.gen >= 2 or a.srcsel < 1 or a.srcsel > 2)
  pure def opReplace(s: St, a: Args): All =
    if (not(handleLive(a, s.view))) staleRes(s)
    else if (replaceExcluded(s, a)) { st: s, res: { ...RES0, err: 1 } }
    else {
      val v = s.view
      val s0 = withdrawCat(s)
      val fresh = { ...ZVIEW, gen: v.gen + 1, src: a.srcsel, card: v.card, haspane: v.haspane, pw: v.pw, ph: v.ph, clipfull: v.clipfull, visible: v.visible, mode: v.mode, rstart: 0, rend: 12, hasfocus: true, focus: 0, dirty: true, docid: 1 }
      val s1 = commit({ ...s0, view: fresh }, 0)
      val s2 = if (v.src == 2) evictSource(s1, 2) else s1
      { st: s2, res: { ...RES0, out: v.gen + 1 } }
    }
  pure def opDeliver(s: St, a: Args): All = {
    val catLive = not(s.view.closed) and (a.toksel == 0 or (a.toksel == 1 and s.view.gen == 1))
    if (a.toksel == 2) {
      { st: { ...s, peer: { ...s.peer, rnotif: s.peer.rnotif + 1, rdirty: true }, counters: { ...s.counters, deliveries: s.counters.deliveries + 1 } }, res: { ...RES0, out: 1 } }
    } else if (catLive) {
      val nv = { ...s.view, notif: s.view.notif + 1, dirtymb: true }
      { st: { ...s, view: nv, counters: { ...s.counters, deliveries: s.counters.deliveries + 1 } }, res: { ...RES0, out: 1 } }
    } else {
      { st: { ...s, counters: { ...s.counters, stale: s.counters.stale + 1 } }, res: { ...RES0, out: 0 } }
    }
  }
  pure def opWpoll(s: St, a: Args): All = {
    val before = s.counters.processed
    val s1 = pollOldest(s)
    val s2 = { ...s1, counters: { ...s1.counters, polls: s1.counters.polls + 1 } }
    { st: s2, res: { ...RES0, out: s2.counters.processed - before } }
  }
  pure def opWrelease(s: St, a: Args): All = {
    val was = s.worker.phase == 1
    { st: releaseEntered(s), res: { ...RES0, out: if (was) 1 else 0 } }
  }
  pure def opWdrain(s: St, a: Args): All = {
    val before = s.counters.processed
    val s1 = pollOldest(releaseEntered(s))
    val s2 = { ...s1, counters: { ...s1.counters, polls: s1.counters.polls + 1 } }
    { st: s2, res: { ...RES0, out: s2.counters.processed - before } }
  }
  pure def trans(op: str, a: Args, s: St): All =
    if (op == "card") opCard(s, a)
    else if (op == "range") opRange(s, a)
    else if (op == "viewport") opViewport(s, a)
    else if (op == "mode") opMode(s, a)
    else if (op == "visible") opVisible(s, a)
    else if (op == "key") opKey(s, a)
    else if (op == "wheel") opWheel(s, a)
    else if (op == "down") opDown(s, a)
    else if (op == "move") opMove(s, a)
    else if (op == "up") opUp(s, a)
    else if (op == "leave") opLeave(s, a)
    else if (op == "cancel") opCancel(s, a)
    else if (op == "takdirty") opTakdirty(s, a)
    else if (op == "hit") opHit(s, a)
    else if (op == "prepare") opPrepare(s, a)
    else if (op == "rprepare") opRprepare(s, a)
    else if (op == "abortf") opAbortf(s, a)
    else if (op == "submitf") opSubmitf(s, a)
    else if (op == "signalf") opSignalf(s, a)
    else if (op == "retiref") opRetiref(s, a)
    else if (op == "close") opClose(s, a)
    else if (op == "replace") opReplace(s, a)
    else if (op == "deliver") opDeliver(s, a)
    else if (op == "wpoll") opWpoll(s, a)
    else if (op == "wrelease") opWrelease(s, a)
    else if (op == "wdrain") opWdrain(s, a)
    else if (op == "coop") { st: { ...s, worker: { ...s.worker, coopnext: true } }, res: RES0 }
    else { st: s, res: { ...RES0, err: 1 } }

  pure val INITVIEW: View = { ...ZVIEW, gen: 1, src: 1, card: 160, rstart: 0, rend: 12, hasfocus: true, focus: 0, visible: true, dirty: true, docid: 1 }
  pure val INIT: St = {
    view: INITVIEW,
    peer: { rnotif: 0, rdirty: true, rdemand: [] },
    cache: { entries: [], attempts: 0, clock: 0, nextord: 1 },
    frames: { slots: [DSLOT, DSLOT], issuance: 0 },
    counters: { deliveries: 0, stale: 0, polls: 0, processed: 0, tprep: 0, tsub: 0, tret: 0, tabt: 0, liveleases: 0, acquired: 0, released: 0 },
    worker: { phase: 0, entered: DTASK, queue: [], returned: [], coopnext: false },
  }

  // ----- variables and actions -----
  var seq: int
  var op: str
  var args: Args
  var result: Res
  var view: View
  var peer: Peer
  var cache: Cache
  var frames: Frames
  var counters: Counters
  var worker: Worker

  val cur: St = { view: view, peer: peer, cache: cache, frames: frames, counters: counters, worker: worker }

  action init = all {
    seq' = 0, op' = "init", args' = A0, result' = RES0,
    view' = INIT.view, peer' = INIT.peer, cache' = INIT.cache,
    frames' = INIT.frames, counters' = INIT.counters, worker' = INIT.worker,
  }
  action postR(name: str, a: Args, r: All): bool = all {
    seq' = seq + 1, op' = name, args' = a, result' = r.res,
    view' = r.st.view, peer' = r.st.peer, cache' = r.st.cache,
    frames' = r.st.frames, counters' = r.st.counters, worker' = r.st.worker,
  }
  action actCard(a: Args): bool = postR("card", a, trans("card", a, cur))
  action actRange(a: Args): bool = postR("range", a, trans("range", a, cur))
  action actViewport(a: Args): bool = postR("viewport", a, trans("viewport", a, cur))
  action actMode(a: Args): bool = postR("mode", a, trans("mode", a, cur))
  action actVisible(a: Args): bool = postR("visible", a, trans("visible", a, cur))
  action actKey(a: Args): bool = postR("key", a, trans("key", a, cur))
  action actWheel(a: Args): bool = postR("wheel", a, trans("wheel", a, cur))
  action actDown(a: Args): bool = postR("down", a, trans("down", a, cur))
  action actMove(a: Args): bool = postR("move", a, trans("move", a, cur))
  action actUp(a: Args): bool = postR("up", a, trans("up", a, cur))
  action actLeave(a: Args): bool = postR("leave", a, trans("leave", a, cur))
  action actCancel(a: Args): bool = postR("cancel", a, trans("cancel", a, cur))
  action actTakdirty(a: Args): bool = postR("takdirty", a, trans("takdirty", a, cur))
  action actHit(a: Args): bool = postR("hit", a, trans("hit", a, cur))
  action actPrepare(a: Args): bool = postR("prepare", a, trans("prepare", a, cur))
  action actRprepare(a: Args): bool = postR("rprepare", a, trans("rprepare", a, cur))
  action actAbortf(a: Args): bool = postR("abortf", a, trans("abortf", a, cur))
  action actSubmitf(a: Args): bool = postR("submitf", a, trans("submitf", a, cur))
  action actSignalf(a: Args): bool = postR("signalf", a, trans("signalf", a, cur))
  action actRetiref(a: Args): bool = postR("retiref", a, trans("retiref", a, cur))
  action actClose(a: Args): bool = postR("close", a, trans("close", a, cur))
  action actReplace(a: Args): bool = postR("replace", a, trans("replace", a, cur))
  action actDeliver(a: Args): bool = postR("deliver", a, trans("deliver", a, cur))
  action actWpoll(a: Args): bool = postR("wpoll", a, trans("wpoll", a, cur))
  action actWrelease(a: Args): bool = postR("wrelease", a, trans("wrelease", a, cur))
  action actWdrain(a: Args): bool = postR("wdrain", a, trans("wdrain", a, cur))
  action actCoop(a: Args): bool = postR("coop", a, trans("coop", a, cur))

  // ----- invariant -----
  pure def slotCount(f: Frames, phase: int): int =
    f.slots.foldl(0, (n, sl) => n + (if (sl.present and sl.phase == phase) 1 else 0))
  pure def slotLeases(f: Frames): int =
    f.slots.foldl(0, (n, sl) => n + (if (sl.present) sl.leases else 0))
  // Per-step evidence (checked at every row: random runs use `safe` as the
  // invariant, directed runs assert safeOf on the post-state after every
  // step via the act*S wrappers below, and check.py mirrors these predicates
  // per ITF row): bounded cells, no hidden wanted/published demand, distinct
  // fresh live frame ids, dispatched-generation cache entries with unique
  // ordinals, and ghost evidence that a terminal event is current-generation
  // and current-source, ends any capture (one terminal result per press),
  // and that a zero-kind result carries a fully zero event.
  pure def safeOf(s: St, r: Res): bool =
    val fslotsDistinct: bool = if (s.frames.slots[0].present and s.frames.slots[1].present)
      s.frames.slots[0].id != s.frames.slots[1].id and s.frames.slots[0].id != 0 and s.frames.slots[1].id != 0
    else true
    val fslotsFresh: bool = [0, 1].foldl(true, (ok, i) =>
      if (s.frames.slots[i].present)
        s.frames.slots[i].id >= 1 and s.frames.slots[i].id <= s.frames.issuance and
        (s.frames.slots[i].prev == 0 or s.frames.slots[i].id != s.frames.slots[i].prev) and
        (s.frames.slots[i].phase == 1 or s.frames.slots[i].phase == 2)
      else s.frames.slots[i].phase == 0)
    val fentriesBounded: bool = s.cache.entries.foldl(true, (ok, e) =>
    if (e.st == 1 or e.st == 2)
      ok and e.gen >= 1 and e.gen <= s.cache.clock and e.ord >= 1 and e.ord < s.cache.nextord
    else ok and e.st == 0)
    val factiveOrds: List[int] = s.cache.entries
    .select(e => e.st != 0).foldl([], (a, e) => a.append(e.ord))
    val fentriesDistinctOrd: bool = factiveOrds.foldl(true, (ok, o) =>
    ok and factiveOrds.foldl(0, (n, x) => n + (if (x == o) 1 else 0)) <= 1)
    and {

    s.view.gen >= 1 and s.view.gen <= 2,
    s.view.hasfocus == (s.view.rstart < s.view.rend),
    if (s.view.hasfocus) s.view.focus >= s.view.rstart and s.view.focus < s.view.rend else true,
    s.view.scroll >= 0 and s.view.scroll <= s.view.maxscroll,
    length(s.view.cells) <= 12,
    if (s.view.capactive) and {
      s.view.capsym >= 1 and s.view.capsym <= s.view.lastserial,
      length(s.view.samples) <= 3,
      if (s.view.mode == 0) length(s.view.samples) == 0 else length(s.view.samples) >= 1,
    } else length(s.view.samples) == 0,
    if (not(s.view.visible)) and {
      length(s.view.published) == 0, length(s.view.wanted) == 0,
      not(s.view.capactive), not(s.view.hashover),
    } else true,
    if (s.view.closed) length(s.view.published) == 0 and length(s.view.wanted) == 0 else true,
    // Ghost evidence at this step: a terminal event is current-generation,
    // current-source, ends any capture (one terminal r per press), and
    // carries a serial issued in this generation. A stale activation or a
    // stale-serial event cannot satisfy this at the step that emits it.
    if (r.evkind != 0) and {
      r.evgen == s.view.gen,
      r.evsrc == s.view.src,
      not(s.view.capactive),
      r.evserial == 0 or (r.evserial >= 1 and r.evserial <= s.view.lastserial),
      length(r.points) <= 3,
    } else r.evgen == 0 or r.evkind == 0,
    if (r.evkind == 0) and {
      r.evgen == 0, r.evsrc == 0, r.evpage == 0, r.evserial == 0,
      length(r.points) == 0,
    } else true,
    // No stale installation: a Ready/Pending entry's generation is a
    // dispatched generation in this history (<= clock) with a unique ordinal.
    fentriesBounded,
    fentriesDistinctOrd,
    fslotsDistinct,
    fslotsFresh,
    s.counters.tprep == s.counters.tabt + s.counters.tsub + slotCount(s.frames, 1),
    s.counters.tsub == s.counters.tret + slotCount(s.frames, 2),
    s.counters.liveleases == slotLeases(s.frames),
    s.counters.acquired == s.counters.released + s.counters.liveleases,
    s.cache.attempts <= s.counters.processed,
    readyCount(s.cache) <= 25,
    s.worker.phase == 0 or s.worker.entered.ord >= 1,
    length(s.frames.slots) == 2,
    }
  val safe: bool = safeOf(cur, result)

  // Directed-run wrappers: assert safeOf on the post-state after every step
  // without inlining the safe AST into every run chain (267 inline expects
  // exceed the Rust evaluator recursion limit; one helper definition here
  // keeps the serialized depth shallow).
  pure def postSafe(opname: str, a: Args, s: St): bool =
    safeOf(trans(opname, a, s).st, trans(opname, a, s).res)
  action actCardS(a: Args): bool = all { actCard(a), postSafe("card", a, cur) }
  action actRangeS(a: Args): bool = all { actRange(a), postSafe("range", a, cur) }
  action actViewportS(a: Args): bool = all { actViewport(a), postSafe("viewport", a, cur) }
  action actModeS(a: Args): bool = all { actMode(a), postSafe("mode", a, cur) }
  action actVisibleS(a: Args): bool = all { actVisible(a), postSafe("visible", a, cur) }
  action actKeyS(a: Args): bool = all { actKey(a), postSafe("key", a, cur) }
  action actWheelS(a: Args): bool = all { actWheel(a), postSafe("wheel", a, cur) }
  action actDownS(a: Args): bool = all { actDown(a), postSafe("down", a, cur) }
  action actMoveS(a: Args): bool = all { actMove(a), postSafe("move", a, cur) }
  action actUpS(a: Args): bool = all { actUp(a), postSafe("up", a, cur) }
  action actLeaveS(a: Args): bool = all { actLeave(a), postSafe("leave", a, cur) }
  action actCancelS(a: Args): bool = all { actCancel(a), postSafe("cancel", a, cur) }
  action actTakdirtyS(a: Args): bool = all { actTakdirty(a), postSafe("takdirty", a, cur) }
  action actHitS(a: Args): bool = all { actHit(a), postSafe("hit", a, cur) }
  action actPrepareS(a: Args): bool = all { actPrepare(a), postSafe("prepare", a, cur) }
  action actRprepareS(a: Args): bool = all { actRprepare(a), postSafe("rprepare", a, cur) }
  action actAbortfS(a: Args): bool = all { actAbortf(a), postSafe("abortf", a, cur) }
  action actSubmitfS(a: Args): bool = all { actSubmitf(a), postSafe("submitf", a, cur) }
  action actSignalfS(a: Args): bool = all { actSignalf(a), postSafe("signalf", a, cur) }
  action actRetirefS(a: Args): bool = all { actRetiref(a), postSafe("retiref", a, cur) }
  action actCloseS(a: Args): bool = all { actClose(a), postSafe("close", a, cur) }
  action actReplaceS(a: Args): bool = all { actReplace(a), postSafe("replace", a, cur) }
  action actDeliverS(a: Args): bool = all { actDeliver(a), postSafe("deliver", a, cur) }
  action actWpollS(a: Args): bool = all { actWpoll(a), postSafe("wpoll", a, cur) }
  action actWreleaseS(a: Args): bool = all { actWrelease(a), postSafe("wrelease", a, cur) }
  action actWdrainS(a: Args): bool = all { actWdrain(a), postSafe("wdrain", a, cur) }
  action actCoopS(a: Args): bool = all { actCoop(a), postSafe("coop", a, cur) }

  // ----- random exploration (guarded; wpoll is always enabled) -----
  action stepCard = { actCard({ ...A0, hsel: 0 }) }
  action stepRange = all { not(view.closed) and view.card == 120, actRange({ ...A0, rangesel: 0 }) }
  action stepRangeN = {
    nondet r = oneOf(Set(0, 1, 2, 3, 4))
    all { not(view.closed) and view.card == 120 and length(worker.queue) == 0, actRange({ ...A0, rangesel: r }) }
  }
  action stepViewport = {
    nondet p = oneOf(Set(0, 1, 2, 3, 4, 5))
    all { not(view.closed) and view.card == 120 and length(worker.queue) == 0, actViewport({ ...A0, panesel: p }) }
  }
  action stepMode = {
    nondet m = oneOf(Set(0, 1, 2))
    all { not(view.closed), actMode({ ...A0, modesel: m }) }
  }
  action stepVisible = {
    nondet x = oneOf(Set(0, 1))
    all { not(view.closed) and length(worker.queue) == 0, actVisible({ ...A0, vis: x == 1 }) }
  }
  action stepKey = {
    nondet k = oneOf(Set(0, 1, 2, 3, 4, 5, 6, 7))
    nondet f = oneOf(Set(0, 1))
    nondet h = oneOf(Set(0, 1))
    all { not(view.closed) and view.card == 120 and view.haspane, actKey({ ...A0, key: k, focused: f == 1, hsel: h }) }
  }
  action stepWheel = {
    nondet pt = oneOf(Set(0, 10, 19, 28, 37, 46, 55, 64, 73, 81))
    nondet d = oneOf(Set(0, 1, 2, 3, 4, 5, 6, 7))
    nondet u = oneOf(Set(0, 1, 2))
    nondet hv = oneOf(Set(0, 1))
    all { not(view.closed) and view.card == 120 and view.haspane, actWheel({ ...A0, point: pt, dy: d, unit: u, hovered: hv == 1 }) }
  }
  action stepDown = {
    nondet pt = oneOf(Set(0, 11, 22, 30, 38, 47, 55, 63, 71, 80, 81))
    all { not(view.closed) and view.card == 120, actDown({ ...A0, point: pt }) }
  }
  action stepMove = {
    nondet pt = oneOf(Set(0, 11, 22, 30, 38, 47, 55, 63, 71, 80, 81))
    nondet c = oneOf(Set(0, 1, 2, 3))
    all { not(view.closed) and view.card == 120, actMove({ ...A0, point: pt, capsel: c }) }
  }
  action stepUp = {
    nondet pt = oneOf(Set(0, 11, 22, 30, 38, 47, 55, 63, 71, 80, 81))
    nondet c = oneOf(Set(0, 1, 2, 3))
    all { not(view.closed) and view.card == 120, actUp({ ...A0, point: pt, capsel: c }) }
  }
  action stepLeave = all { not(view.closed), actLeave(A0) }
  action stepCancel = all { not(view.closed), actCancel(A0) }
  action stepTakdirty = {
    nondet h = oneOf(Set(0, 1))
    all { not(view.closed), actTakdirty({ ...A0, hsel: h }) }
  }
  action stepHit = {
    nondet pt = oneOf(Set(0, 11, 22, 30, 38, 47, 55, 80))
    all { not(view.closed), actHit({ ...A0, point: pt }) }
  }
  action stepPrepare = all {
    not(view.closed) and worker.phase == 0 and length(worker.queue) == 0 and length(worker.returned) == 0,
    actPrepare({ ...A0, hsel: 0 }),
  }
  action stepRprepare = actRprepare(A0)
  action stepAbortf = {
    nondet f = oneOf(Set(0, 1, 2, 3, 4))
    actAbortf({ ...A0, fsel: f })
  }
  action stepSubmitf = {
    nondet f = oneOf(Set(0, 1, 2, 3, 4))
    actSubmitf({ ...A0, fsel: f })
  }
  action stepSignalf = {
    nondet f = oneOf(Set(0, 1, 2, 3, 4))
    nondet x = oneOf(Set(0, 1))
    actSignalf({ ...A0, fsel: f, succ: x == 1 })
  }
  action stepRetiref = actRetiref(A0)
  action stepClose = all {
    not(view.closed) and length(worker.queue) == 0 and not(worker.phase == 1 and worker.entered.key.src == 2 and view.src == 2),
    actClose({ ...A0, hsel: 0 }),
  }
  action stepReplace = {
    nondet x = oneOf(Set(1, 2))
    all { not(view.closed) and view.gen == 1 and view.card == 120, actReplace({ ...A0, srcsel: x }) }
  }
  action stepDeliver = {
    nondet t = oneOf(Set(0, 1, 2, 3))
    actDeliver({ ...A0, toksel: t })
  }
  action stepWpoll = all { length(worker.returned) <= 1, actWpoll(A0) }
  action stepWrelease = all { worker.phase == 1, actWrelease(A0) }
  action stepWdrain = all { length(worker.returned) <= 1 and (worker.phase == 1 or length(worker.returned) > 0), actWdrain(A0) }
  action stepCoop = all { not(worker.coopnext), actCoop(A0) }

  action step = any {
    stepCard, stepRangeN, stepViewport, stepMode, stepVisible, stepKey,
    stepWheel, stepDown, stepMove, stepUp, stepLeave, stepCancel,
    stepTakdirty, stepHit, stepPrepare, stepRprepare, stepAbortf,
    stepSubmitf, stepSignalf, stepRetiref, stepClose, stepReplace,
    stepDeliver, stepWpoll, stepWrelease, stepWdrain, stepCoop,
  }

  // ----- directed named traces (all run from raw init) -----
  run arrowsTest = init.expect(safe)
    .then(actCardS(A0))
    .then(actRangeS({ ...A0, rangesel: 1 }))
    .then(actViewportS({ ...A0, panesel: 0 }))
    .then(actKeyS({ ...A0, key: 1, focused: true })).expect(view.focus == 8 and view.scroll == 0)
    .then(actKeyS({ ...A0, key: 3, focused: true })).expect(view.focus == 10 and view.scroll == 136)
    .then(actKeyS({ ...A0, key: 3, focused: true })).expect(view.focus == 11 and view.scroll == 304)
    .then(actKeyS({ ...A0, key: 1, focused: true })).expect(view.focus == 11 and view.scroll == 304)
    .then(actKeyS({ ...A0, key: 2, focused: true })).expect(view.focus == 9 and view.scroll == 168)
    .then(actKeyS({ ...A0, key: 0, focused: true })).expect(view.focus == 8 and view.scroll == 0)
    .then(actViewportS({ ...A0, panesel: 2 }))
    .then(actKeyS({ ...A0, key: 3, focused: true })).expect(view.focus == 10 and view.scroll == 168)
    .then(actKeyS({ ...A0, key: 2, focused: true })).expect(view.focus == 8 and view.scroll == 56)
    .then(actKeyS({ ...A0, key: 2, focused: true })).expect(view.focus == 7 and view.scroll == 56)
    .then(actKeyS({ ...A0, key: 2, focused: true })).expect(view.focus == 7 and view.scroll == 56)
    .then(actKeyS({ ...A0, key: 3, focused: true })).expect(view.focus == 9 and view.scroll == 168)
    .then(actKeyS({ ...A0, key: 3, focused: true })).expect(view.focus == 11 and view.scroll == 336)
    .then(actKeyS({ ...A0, key: 1, focused: true })).expect(view.focus == 11 and view.scroll == 336)

  run wheelTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 1, hovered: true })).expect(not(result.consumed) and view.scroll == 0)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 2, hovered: true })).expect(result.consumed and view.scroll == 1)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 1, hovered: true })).expect(result.consumed and view.scroll == 0)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 0, hovered: true })).expect(not(result.consumed))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 6, hovered: true })).expect(result.consumed and view.scroll == 304)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 2, hovered: true })).expect(not(result.consumed) and view.scroll == 304)
    .then(actViewportS({ ...A0, panesel: 3 }))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 2, hovered: true })).expect(not(result.consumed))
    .then(actViewportS({ ...A0, panesel: 0 }))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 1, hovered: true })).expect(result.consumed and view.scroll == 303)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 1, unit: 1, hovered: true })).expect(result.consumed and view.scroll == 263)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 1, hovered: false })).expect(not(result.consumed) and view.scroll == 263)
    .then(actWheelS({ ...A0, point: ptSel(248, 80), dy: 2, hovered: true })).expect(not(result.consumed))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 7, hovered: true })).expect(not(result.consumed) and result.err == 0)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 2, unit: 2, hovered: true })).expect(result.err == 1)

  run enterTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) })).expect(result.capsym == 1 and view.cappage == 7)
    .then(actKeyS({ ...A0, key: 4, focused: true })).expect(result.evkind == 1 and result.evpage == 7 and result.evserial == 0 and result.releasecap)
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.evkind == 0 and not(result.consumed))
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(not(result.consumed))
    .then(actKeyS({ ...A0, key: 4, focused: true })).expect(result.evkind == 1 and result.evpage == 7)
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actUpS({ ...A0, point: ptSel(188, 240), capsel: 1 })).expect(result.evkind == 0 and not(result.consumed) and result.releasecap)
    .then(actHitS({ ...A0, point: ptSel(60, 80) })).expect(result.hitok and result.hitpage == 7 and result.err == 0)
    .then(actHitS({ ...A0, point: ptSel(120, 80) })).expect(result.hitok and result.hitpage == 7)
    .then(actHitS({ ...A0, point: ptSel(124, 80) })).expect(not(result.hitok) and result.hitpage == 0)
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actMoveS({ ...A0, point: ptSel(188, 240), capsel: 1 })).expect(view.capactive and result.evkind == 0)
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(view.capactive)
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.evkind == 1 and result.evpage == 7)
    .then(actViewportS({ ...A0, panesel: 2 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) })).expect(view.cappage == 7)
    .then(actUpS({ ...A0, point: ptSel(60, 160), capsel: 1 })).expect(result.evkind == 0 and result.consumed and result.releasecap)
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actUpS({ ...A0, point: ptSel(60, 168), capsel: 1 })).expect(result.evkind == 0 and not(result.consumed) and result.releasecap)

  run escapeTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actKeyS({ ...A0, key: 5, focused: true })).expect(result.consumed and result.releasecap and result.reason == 1 and not(view.capactive))
    .then(actKeyS({ ...A0, key: 5, focused: true })).expect(not(result.consumed))
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 2 })).expect(not(result.consumed))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actLeaveS(A0)).expect(result.invalidate and not(view.hashover) and view.capactive)
    .then(actTakdirtyS(A0))
    .then(actDownS({ ...A0, point: ptSel(124, 80) })).expect(result.releasecap and result.invalidate and not(result.consumed) and view.dirty and not(view.capactive))
    .then(actDownS({ ...A0, point: ptSel(124, 80) })).expect(not(result.consumed) and result.reqfocus)
    .then(actDownS({ ...A0, point: ptSel(120, 80) })).expect(view.cappage == 7 and result.capsym >= 1)
    .then(actUpS({ ...A0, point: ptSel(120, 80), capsel: 1 })).expect(result.evkind == 1)
    .then(actViewportS({ ...A0, panesel: 2 }))
    .then(actKeyS({ ...A0, key: 3, focused: true })).then(actKeyS({ ...A0, key: 3, focused: true }))
    .expect(view.focus == 11 and view.scroll == 336)
    .then(actDownS({ ...A0, point: ptSel(188, 80) })).expect(not(view.capactive) and result.reqfocus)
    .then(actHitS({ ...A0, point: ptSel(188, 80) })).expect(not(result.hitok))
    .then(actHitS({ ...A0, point: ptSel(60, 80) })).expect(result.hitok and result.hitpage == 11)

  run reflowTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actModeS({ ...A0, modesel: 0 })).expect(not(view.capactive))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actRangeS({ ...A0, rangesel: 1 })).expect(not(view.capactive))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actViewportS({ ...A0, panesel: 2 }))
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.reason == 4 and result.consumed and result.evkind == 0)
    .then(actRangeS({ ...A0, rangesel: 3 })).expect(not(view.hasfocus))
    .then(actRangeS({ ...A0, rangesel: 1 })).expect(view.hasfocus and view.focus == 7)
    .then(actViewportS({ ...A0, panesel: 1 })).expect(view.pw == 120 and length(view.cells) == 3 and view.cells[0].page == 7)

  run selectTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actModeS({ ...A0, modesel: 1 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) })).expect(view.samples == [{ x: 5000, y: 5000 }])
    .then(actKeyS({ ...A0, key: 4, focused: true })).expect(not(result.consumed) and view.capactive)
    .then(actMoveS({ ...A0, point: ptSel(188, 180), capsel: 1 })).expect(view.samples[1] == { x: 10000, y: 10000 })
    .then(actViewportS({ ...A0, panesel: 2 }))
    .then(actUpS({ ...A0, point: ptSel(-1, 240), capsel: 1 })).expect(result.evkind == 2 and result.evpage == 7 and result.points == [{ x: 5000, y: 5000 }, { x: 10000, y: 10000 }, { x: 0, y: 10000 }])
    .then(actWheelS({ ...A0, point: ptSel(60, 40), dy: 2, hovered: true })).expect(result.consumed and view.scroll == 1)
    .then(actDownS({ ...A0, point: ptSel(60, 40) }))
    .then(actUpS({ ...A0, point: ptSel(60, 40), capsel: 1 })).expect(result.evkind == 2 and result.points == [{ x: 5000, y: 2562 }, { x: 5000, y: 2562 }])

  run fullTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actModeS({ ...A0, modesel: 1 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 }))
    .then(actMoveS({ ...A0, point: ptSel(30, 40), capsel: 1 })).expect(length(view.samples) == 3)
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.reason == 6 and result.evkind == 0 and result.consumed)
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 }))
    .then(actMoveS({ ...A0, point: ptSel(30, 40), capsel: 1 }))
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.reason == 6 and result.evkind == 0 and not(view.capactive))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 }))
    .then(actMoveS({ ...A0, point: ptSel(30, 40), capsel: 1 }))
    .then(actMoveS({ ...A0, point: 81, capsel: 1 })).expect(result.reason == 13 and result.evkind == 0)

  run replaceTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actDownS({ ...A0, point: ptSel(188, 80) })).expect(view.cappage == 8)
    .then(actUpS({ ...A0, point: ptSel(188, 80), capsel: 2 })).expect(not(result.consumed) and view.capactive)
    .then(actUpS({ ...A0, point: ptSel(188, 80), capsel: 1 })).expect(result.evkind == 1 and result.evpage == 8)
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actReplaceS({ ...A0, srcsel: 1 })).expect(view.gen == 2 and view.focus == 0 and view.rstart == 0 and not(view.capactive))
    .then(actDownS({ ...A0, point: ptSel(60, 80) })).expect(view.cappage == 0 and result.capsym == 1)
    .then(actHitS({ ...A0, point: ptSel(60, 80), hsel: 1 })).expect(result.err == 2)
    .then(actUpS({ ...A0, point: 81, capsel: 2 })).expect(result.err == 0 and not(result.consumed) and view.capactive)
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(result.evkind == 1 and result.evpage == 0 and result.evgen == 2)

  run hiddenTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actDownS({ ...A0, point: ptSel(60, 80) }))
    .then(actVisibleS({ ...A0, vis: false })).expect(not(view.capactive) and not(view.hashover))
    .then(actKeyS({ ...A0, key: 4, focused: true })).expect(not(result.consumed) and result.err == 0)
    .then(actKeyS({ ...A0, key: 7, focused: true })).expect(result.err == 0)
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 2, hovered: true })).expect(not(result.consumed))
    .then(actDownS({ ...A0, point: ptSel(60, 80) })).expect(not(view.capactive))
    .then(actMoveS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(not(result.invalidate))
    .then(actUpS({ ...A0, point: ptSel(60, 80), capsel: 1 })).expect(not(result.consumed))
    .then(actPrepareS(A0)).expect(result.err == 0 and result.out == 0 and length(view.wanted) == 0)
    .then(actVisibleS({ ...A0, vis: true })).expect(length(view.wanted) == 0 and view.dirty)
    .then(actTakdirtyS(A0)).expect(result.out == 1)
    .then(actTakdirtyS(A0)).expect(result.out == 0)
    .then(actDeliverS({ ...A0, toksel: 0 })).expect(result.out == 1 and view.notif == 1)
    .then(actReplaceS({ ...A0, srcsel: 1 })).expect(view.gen == 2 and view.notif == 0)
    .then(actDeliverS({ ...A0, toksel: 1 })).expect(result.out == 0 and counters.stale == 1)
    .then(actDeliverS({ ...A0, toksel: 0 })).expect(result.out == 1 and view.notif == 1)

  run emptyTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 }))
    .then(actPrepareS(A0)).expect(result.err == 1 and result.frameslot == -1 and view.dirty)
    .then(actViewportS({ ...A0, panesel: 3 }))
    .then(actPrepareS(A0)).expect(result.err == 0 and result.out == 0 and not(view.dirty))
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .then(actRangeS({ ...A0, rangesel: 3 })).expect(not(view.hasfocus))
    .then(actPrepareS(A0)).expect(result.err == 0 and result.out == 0)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .then(actViewportS({ ...A0, panesel: 4 }))
    .then(actPrepareS(A0)).expect(result.err == 0 and result.out == 0)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .expect(not(inputLive(view)))

  run abortTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actViewportS({ ...A0, panesel: 4 }))
    .then(actPrepareS(A0)).expect(result.frameslot == 0)
    .then(actPrepareS(A0)).expect(result.frameslot == 1)
    .then(actReplaceS({ ...A0, srcsel: 1 })).expect(view.gen == 2 and not(view.clipfull))
    .then(actPrepareS(A0)).expect(result.err == 3)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 0)
    .then(actPrepareS(A0)).expect(result.err == 0 and result.frameslot == 0)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .then(actAbortfS({ ...A0, fsel: 1 })).expect(result.out == 1)
    .then(actCloseS(A0)).expect(result.out == 1)
    .then(actCloseS(A0)).expect(result.out == 0)

  run reuseTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 1 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actVisibleS({ ...A0, vis: false }))
    .then(actPrepareS(A0)).expect(result.frameslot == 0)
    .then(actSubmitfS({ ...A0, fsel: 0 })).expect(result.err == 0)
    .then(actSignalfS({ ...A0, fsel: 0, succ: true })).expect(result.out == 1)
    .then(actSignalfS({ ...A0, fsel: 0, succ: true })).expect(result.out == 0)
    .then(actRetirefS(A0)).expect(result.out == 1)
    .then(actPrepareS(A0)).expect(result.frameslot == 0)
    .then(actSubmitfS({ ...A0, fsel: 0 })).expect(result.err == 0)
    .then(actSignalfS({ ...A0, fsel: 2, succ: true })).expect(result.out == 0)
    .then(actRetirefS(A0)).expect(result.out == 0)
    .then(actSignalfS({ ...A0, fsel: 0, succ: false })).expect(result.out == 1)
    .then(actRetirefS(A0)).expect(result.out == 1)
    .then(actRetirefS(A0)).expect(result.out == 0)
    .then(actPrepareS(A0))
    .then(actSubmitfS({ ...A0, fsel: 0 })).then(actSubmitfS({ ...A0, fsel: 0 })).expect(result.err == 1)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 0)
    .then(actSignalfS({ ...A0, fsel: 0, succ: true })).expect(result.out == 1)
    .then(actRetirefS(A0)).expect(result.out == 1)

  run leasedTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actPrepareS(A0)).expect(result.out == 0)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(result.out == 1)
    .then(actWdrainS(A0)).expect(result.out == 1 and cache.attempts == 1)
    .then(actPrepareS(A0)).expect(result.out == 1 and result.frameslot == 0)
    .then(actPrepareS(A0)).expect(result.out == 1 and result.frameslot == 1 and counters.liveleases == 2)
    .then(actAbortfS({ ...A0, fsel: 0 })).expect(counters.liveleases == 1)
    .then(actSubmitfS({ ...A0, fsel: 1 })).expect(result.err == 0)
    .then(actCloseS(A0)).expect(result.out == 1 and counters.liveleases == 1)
    .then(actSignalfS({ ...A0, fsel: 1, succ: false })).expect(result.out == 1)
    .then(actSignalfS({ ...A0, fsel: 1, succ: false })).expect(result.out == 0)
    .then(actRetirefS(A0)).expect(result.out == 1 and counters.liveleases == 0)

  run oldResultTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actPrepareS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 1 and worker.phase == 1)
    .then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actVisibleS({ ...A0, vis: false })).expect(entryOf(cache, thumbKey(1, 7)).st == 0)
    .then(actWreleaseS(A0)).expect(length(worker.returned) == 1)
    .then(actWdrainS(A0)).expect(cache.attempts == 0 and entryOf(cache, thumbKey(1, 7)).st == 0 and peer.rnotif >= 1)
    .then(actVisibleS({ ...A0, vis: true })).expect(length(view.published) == 0)
    .then(actPrepareS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 1 and entryOf(cache, thumbKey(1, 7)).gen == 2)
    .then(actWreleaseS(A0))
    .then(actWdrainS(A0)).expect(cache.attempts == 1 and entryOf(cache, thumbKey(1, 7)).st == 2 and entryOf(cache, thumbKey(1, 7)).gen == 2)

  run reissueTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actPrepareS(A0)).then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actVisibleS({ ...A0, vis: false }))
    .then(actWreleaseS(A0)).expect(length(worker.returned) == 1 and entryOf(cache, thumbKey(1, 7)).st == 0)
    .then(actRprepareS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 1 and entryOf(cache, thumbKey(1, 7)).gen == 2 and entryOf(cache, fullKey(1, 7)).st == 1 and worker.entered.key == thumbKey(1, 7))
    .then(actWpollS(A0)).expect(result.out == 1 and cache.attempts == 0 and entryOf(cache, thumbKey(1, 7)).st == 1)
    .then(actWreleaseS(A0)).expect(worker.entered.key == fullKey(1, 7))
    .then(actWpollS(A0)).expect(result.out == 1 and cache.attempts == 1 and entryOf(cache, thumbKey(1, 7)).st == 2 and worker.phase == 1 and worker.entered.key == fullKey(1, 7))
    .then(actWreleaseS(A0)).expect(result.out == 1 and worker.phase == 0)
    .then(actWdrainS(A0)).expect(result.out == 1 and cache.attempts == 2 and entryOf(cache, fullKey(1, 7)).st == 2 and readyCount(cache) == 2)

  run sharedTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actPrepareS(A0)).then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actRprepareS(A0)).expect(entryOf(cache, thumbKey(1, 7)).gen == 1 and entryOf(cache, fullKey(1, 7)).st == 1)
    .then(actVisibleS({ ...A0, vis: false })).expect(entryOf(cache, thumbKey(1, 7)).st == 1)
    .then(actCloseS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 1)
    .then(actWreleaseS(A0))
    .then(actWpollS(A0)).expect(result.out == 1 and entryOf(cache, thumbKey(1, 7)).st == 2 and cache.attempts == 1 and worker.phase == 1 and worker.entered.key == fullKey(1, 7))
    .then(actWreleaseS(A0)).expect(result.out == 1 and worker.phase == 0)
    .then(actWdrainS(A0)).expect(result.out == 1 and entryOf(cache, fullKey(1, 7)).st == 2 and cache.attempts == 2)

  run hiddenReplaceTest = init.expect(safe)
    .then(actCardS(A0)).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actVisibleS({ ...A0, vis: false }))
    .then(actReplaceS({ ...A0, srcsel: 2 })).expect(not(view.visible) and view.gen == 2 and view.src == 2)
    .then(actVisibleS({ ...A0, vis: true })).expect(worker.phase == 0)
    .then(actRangeS({ ...A0, rangesel: 2 }))
    .then(actPrepareS(A0)).expect(view.wanted == [thumbKey(2, 7)] and entryOf(cache, thumbKey(2, 7)).st == 1)

  run distinctTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actPrepareS(A0)).then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actWdrainS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 2)
    .then(actReplaceS({ ...A0, srcsel: 2 })).expect(view.gen == 2 and view.src == 2)
    .then(actRangeS({ ...A0, rangesel: 2 }))
    .then(actPrepareS(A0)).expect(entryOf(cache, thumbKey(2, 7)).st == 1 and entryOf(cache, thumbKey(1, 7)).st == 2)
    .then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actWdrainS(A0)).expect(entryOf(cache, thumbKey(2, 7)).st == 2)
    .then(actPrepareS(A0)).expect(result.out == 1)
    .then(actSubmitfS({ ...A0, fsel: 0 })).expect(result.err == 0)
    .then(actCloseS(A0)).expect(entryOf(cache, thumbKey(2, 7)).st == 0 and entryOf(cache, thumbKey(1, 7)).st == 2)
    .then(actSignalfS({ ...A0, fsel: 0, succ: true })).expect(result.out == 1)
    .then(actRetirefS(A0)).expect(result.out == 1)

  run lastReleaseTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 2 })).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actReplaceS({ ...A0, srcsel: 2 }))
    .then(actRangeS({ ...A0, rangesel: 2 }))
    .then(actCoopS(A0))
    .then(actPrepareS(A0)).expect(entryOf(cache, thumbKey(2, 7)).st == 1 and worker.phase == 1)
    .then(actCloseS(A0)).expect(view.closed and worker.phase == 0 and entryOf(cache, thumbKey(2, 7)).st == 0 and cache.attempts == 0)
    .then(actWpollS(A0)).expect(result.out == 0)

  run windowTest = init.expect(safe)
    .then(actCardS(A0)).then(actRangeS({ ...A0, rangesel: 4 })).then(actViewportS({ ...A0, panesel: 2 }))
    .then(actWheelS({ ...A0, point: ptSel(60, 80), dy: 6, hovered: true })).expect(result.consumed and view.scroll == 224)
    .then(actPrepareS(A0)).expect(view.wanted == [thumbKey(1, 9), thumbKey(1, 7), thumbKey(1, 8)]
      and view.published == [thumbKey(1, 9)] and length(worker.queue) == 0
      and worker.entered.key == thumbKey(1, 9) and entryOf(cache, thumbKey(1, 9)).gen == 1)
    .then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actWdrainS(A0)).expect(entryOf(cache, thumbKey(1, 9)).st == 2 and cache.attempts == 1)
    .then(actPrepareS(A0)).expect(view.wanted == [thumbKey(1, 9), thumbKey(1, 7), thumbKey(1, 8)]
      and view.published == [thumbKey(1, 7)] and length(worker.queue) == 0
      and worker.entered.key == thumbKey(1, 7) and entryOf(cache, thumbKey(1, 7)).gen == 2)
    .then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actWdrainS(A0)).expect(entryOf(cache, thumbKey(1, 7)).st == 2 and cache.attempts == 2)
    .then(actPrepareS(A0)).expect(view.wanted == [thumbKey(1, 9), thumbKey(1, 7), thumbKey(1, 8)]
      and view.published == [thumbKey(1, 8)] and length(worker.queue) == 0
      and worker.entered.key == thumbKey(1, 8) and entryOf(cache, thumbKey(1, 8)).gen == 3)
    .then(actAbortfS({ ...A0, fsel: 0 }))
    .then(actWdrainS(A0)).expect(entryOf(cache, thumbKey(1, 8)).st == 2 and cache.attempts == 3)
    .then(actPrepareS(A0)).expect(result.out == 1 and worker.phase == 0 and view.wanted == [thumbKey(1, 9), thumbKey(1, 7), thumbKey(1, 8)])






}
