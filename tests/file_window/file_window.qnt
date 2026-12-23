// Independent model of the odin/file_window side effects.
//
// Text is a version: 0 "", 1 "one\n", 2 "two\n", 3 "日本語 ✓ 🎉\n". A version of -1 means the
// file does not exist. Files are 1 A.txt, 2 B.txt, 3 C.txt; binding 0 is Untitled. Each write
// gives a file a new stamp, so an external rewrite is a conflict even with equal bytes.
//
// prompts records the dialogs of the last action in order as decimal digits: 1 discard,
// 2 open picker, 3 save picker, 4 save path confirmation, 5 overwrite confirmation.
// kind: 0 done, 1 cancelled, 2 vetoed, 3 failed. err: 0 none, 2 changed, 6 not found.
// phase: 0 live, 1 closing, 2 released.
//
// Every action stores its operation and inputs in the post-state, so the replay driver never
// copies an expected observable.
module file_window {
  type WState = {
    live: int,
    base: int,
    bound: int,
    da: int,
    db: int,
    dc: int,
    sa: int,
    sb: int,
    sc: int,
    seen: int,
    prompts: int,
    writes: int,
    kind: int,
    err: int,
    phase: int,
    releases: int,
    dirty: bool,
  }

  var op: str
  var iv: int
  var ifi: int
  var ich: int
  var s: WState

  pure def fin(r: WState): WState = { ...r, dirty: r.live != r.base }
  pure def quiet(r: WState): WState = { ...r, prompts: 0, kind: 0, err: 0 }
  pure def diskOf(r: WState, f: int): int = if (f == 1) r.da else if (f == 2) r.db else r.dc
  pure def stampOf(r: WState, f: int): int = if (f == 1) r.sa else if (f == 2) r.sb else r.sc
  pure def store(r: WState, f: int, v: int): WState =
    if (f == 1) { ...r, da: v, sa: r.sa + 1 }
    else if (f == 2) { ...r, db: v, sb: r.sb + 1 }
    else { ...r, dc: v, sc: r.sc + 1 }

  pure def commit(r: WState, f: int, asked: int): WState = {
    ...store(r, f, r.live),
    bound: f, base: r.live, seen: stampOf(store(r, f, r.live), f),
    writes: r.writes + 1, prompts: asked, kind: 0, err: 0
  }

  pure def saveAsResult(r: WState, f: int, ow: int): WState =
    if (f == 0) { ...r, prompts: 3, kind: 1, err: 0 }
    else if (diskOf(r, f) >= 0 and ow == 0) { ...r, prompts: 345, kind: 1, err: 0 }
    else commit(r, f, if (diskOf(r, f) >= 0) 345 else 34)

  pure def saveResult(r: WState, f: int, ow: int): WState =
    if (r.bound == 0) saveAsResult(r, f, ow)
    else if (stampOf(r, r.bound) != r.seen) { ...r, prompts: 0, kind: 3, err: 2 }
    else commit(r, r.bound, 0)

  pure def openResult(r: WState, f: int, ch: int): WState =
    if (r.dirty and ch != 1) { ...r, prompts: 1, kind: 2, err: 0 }
    else if (f == 0) { ...r, prompts: if (r.dirty) 12 else 2, kind: 1, err: 0 }
    else if (diskOf(r, f) < 0) { ...r, prompts: if (r.dirty) 12 else 2, kind: 3, err: 6 }
    else { ...r, live: diskOf(r, f), base: diskOf(r, f), bound: f, seen: stampOf(r, f),
           prompts: if (r.dirty) 12 else 2, kind: 0, err: 0 }

  pure def newResult(r: WState, ch: int): WState =
    if (r.dirty and ch != 1) { ...r, prompts: 1, kind: 2, err: 0 }
    else { ...r, live: 0, base: 0, bound: 0, prompts: if (r.dirty) 1 else 0, kind: 0, err: 0 }

  pure def closeResult(r: WState, ch: int): WState =
    if (r.dirty and ch != 1) { ...r, prompts: 1, kind: 2, err: 0 }
    else { ...r, phase: 1, prompts: if (r.dirty) 1 else 0, kind: 0, err: 0 }

  action init = all {
    op' = "init", iv' = 0, ifi' = 0, ich' = 0,
    s' = { live: 1, base: 1, bound: 1, da: 1, db: 2, dc: -1, sa: 1, sb: 1, sc: 0, seen: 1,
           prompts: 0, writes: 0, kind: 0, err: 0, phase: 0, releases: 0, dirty: false },
  }

  action editText(v: int): bool = all {
    s.phase == 0,
    op' = "edit", iv' = v, ifi' = 0, ich' = 0,
    s' = fin({ ...quiet(s), live: v }),
  }

  action externalWrite(f: int, v: int): bool = all {
    s.phase == 0,
    op' = "ext", iv' = v, ifi' = f, ich' = 0,
    s' = fin(store(quiet(s), f, v)),
  }

  action newDocument(ch: int): bool = all {
    s.phase == 0,
    op' = "new", iv' = 0, ifi' = 0, ich' = ch,
    s' = fin(newResult(s, ch)),
  }

  action openFile(f: int, ch: int): bool = all {
    s.phase == 0,
    op' = "open", iv' = 0, ifi' = f, ich' = ch,
    s' = fin(openResult(s, f, ch)),
  }

  // f and ow are only consulted when the document is untitled.
  action saveFile(f: int, ow: int): bool = all {
    s.phase == 0,
    op' = "save", iv' = 0, ifi' = f, ich' = ow,
    s' = fin(saveResult(s, f, ow)),
  }

  action saveAsFile(f: int, ow: int): bool = all {
    s.phase == 0,
    op' = "saveas", iv' = 0, ifi' = f, ich' = ow,
    s' = fin(saveAsResult(s, f, ow)),
  }

  action closeWindow(ch: int): bool = all {
    s.phase == 0,
    op' = "close", iv' = 0, ifi' = 0, ich' = ch,
    s' = fin(closeResult(s, ch)),
  }

  // Destroy after an approved close. Repeating it has no further effect.
  action completeClose: bool = all {
    s.phase != 0,
    op' = "complete", iv' = 0, ifi' = 0, ich' = 0,
    s' = if (s.phase == 1) { ...quiet(s), phase: 2, releases: s.releases + 1 } else quiet(s),
  }

  action reopenWindow: bool = all {
    s.phase == 2,
    op' = "restart", iv' = 0, ifi' = 0, ich' = 0,
    s' = fin({ ...quiet(s), live: s.da, base: s.da, bound: 1, seen: s.sa, phase: 0, releases: 0 }),
  }

  action step = {
    nondet v = oneOf(Set(0, 1, 2, 3))
    nondet f = oneOf(Set(1, 2, 3))
    nondet pick = oneOf(Set(0, 1, 2, 3))
    nondet ch = oneOf(Set(0, 1))
    any {
      editText(v), externalWrite(f, v), newDocument(ch), openFile(pick, ch), saveFile(pick, ch),
      saveAsFile(pick, ch), closeWindow(ch), completeClose, reopenWindow,
    }
  }

  val safe = and {
    s.dirty == (s.live != s.base),
    s.releases <= 1,
    (s.phase == 2) == (s.releases == 1),
    s.kind == 2 implies (s.prompts == 1 and s.dirty and s.phase == 0),
    (s.bound != 0 and stampOf(s, s.bound) == s.seen) implies diskOf(s, s.bound) == s.base,
  }

  run editSaveTest = init.then(editText(3)).then(saveFile(0, 0))
    .expect(s.da == 3 and not(s.dirty) and s.writes == 1 and s.prompts == 0)

  run vetoTest = init.then(editText(2)).then(newDocument(0))
    .expect(s.kind == 2 and s.prompts == 1 and s.live == 2)
    .then(openFile(2, 0)).expect(s.kind == 2 and s.bound == 1)
    .then(openFile(0, 1)).expect(s.kind == 1 and s.prompts == 12)
    .then(saveAsFile(0, 0)).expect(s.kind == 1 and s.prompts == 3)
    .then(closeWindow(0)).expect(s.kind == 2 and s.phase == 0 and s.da == 1)

  run conflictTest = init.then(editText(2)).then(externalWrite(1, 3)).then(saveFile(0, 0))
    .expect(s.kind == 3 and s.err == 2 and s.da == 3 and s.dirty and s.writes == 0)

  run overwriteTest = init.then(editText(3)).then(saveAsFile(2, 0))
    .expect(s.db == 2 and s.kind == 1 and s.prompts == 345 and s.bound == 1)
    .then(saveAsFile(2, 1)).expect(s.db == 3 and s.bound == 2 and s.da == 1 and not(s.dirty))

  run createTest = init.then(newDocument(0)).then(editText(2)).then(saveFile(3, 0))
    .expect(s.dc == 2 and s.bound == 3 and s.prompts == 34 and s.writes == 1)

  run openTest = init.then(openFile(2, 0)).expect(s.live == 2 and s.bound == 2 and s.prompts == 2)
    .then(openFile(3, 0)).expect(s.kind == 3 and s.err == 6 and s.bound == 2)

  run releaseTest = init.then(editText(2)).then(closeWindow(1)).expect(s.phase == 1 and s.da == 1)
    .then(completeClose).expect(s.phase == 2 and s.releases == 1)
    .then(completeClose).expect(s.releases == 1)
    .then(reopenWindow).expect(s.phase == 0 and s.live == 1 and s.releases == 0 and not(s.dirty))
}
