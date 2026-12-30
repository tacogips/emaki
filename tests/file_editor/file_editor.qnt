// Independent state-machine model of the file_editor session (odin/file_editor).
//
// Text is a version number: 0 is "", 1 "one\n", 2 "two\n", 3 "three\n". The model covers one
// file A, the open document, the clean baseline, the disk, a pending save with its ticket,
// external changes (which always change the identity of A, even when the bytes are equal),
// the discard guard and the close approval. Save As, pickers, confinement, Vim and
// allocation are covered by native tests, not by this model.
//
// Every action stores its operation and every input in the post-state, so a replay driver
// decodes the inputs from the trace and never copies an expected observable.
//
// kind: 0 done, 1 cancelled, 2 vetoed, 3 failed, 5 pending.
// err:  0 none, 1 busy, 2 changed, 3 callback failure, 4 closed, 5 stale ticket,
//       6 published but unverified.
module file_editor {
  type SState = {
    live: int,       // live text version
    base: int,       // clean baseline version
    disk: int,       // bytes of A on disk
    dident: int,     // identity of A on disk, changes on every write
    bident: int,     // identity the binding last saw
    bound: bool,
    pend: bool,      // a save is pending
    psnap: int,      // version captured by the pending save
    gen: int,        // document generation
    closed: bool,
    dirty: bool,
    kind: int,
    err: int,
    close: bool,     // the last outcome approved a close
    blocked: bool,   // an unverified save blocks the binding until another document replaces it
  }

  var op: str
  var iv: int
  var ich: int
  var ifc: bool
  var itk: int
  var s: SState

  pure def fin(r: SState): SState = { ...r, dirty: r.live != r.base }
  pure def permitted(r: SState, force: bool, ch: int): bool = (r.live == r.base) or force or ch == 1
  pure def vetoErr(ch: int): int = if (ch == 2) 3 else 0

  action init = all {
    op' = "init", iv' = 0, ich' = 0, ifc' = false, itk' = 0,
    s' = { live: 0, base: 0, disk: 1, dident: 1, bident: 0, bound: false, pend: false, psnap: 0,
           gen: 1, closed: false, dirty: false, kind: 0, err: 0, close: false, blocked: false },
  }

  action edit(v: int): bool = all {
    not(s.closed),
    op' = "edit", iv' = v, ich' = 0, ifc' = false, itk' = 0,
    s' = fin({ ...s, live: v, kind: 0, err: 0, close: false }),
  }

  action ext(v: int): bool = all {
    not(s.closed),
    op' = "ext", iv' = v, ich' = 0, ifc' = false, itk' = 0,
    s' = fin({ ...s, disk: v, dident: s.dident + 1, kind: 0, err: 0, close: false }),
  }

  action open(ch: int): bool = all {
    not(s.closed),
    op' = "open", iv' = 0, ich' = ch, ifc' = false, itk' = 0,
    s' = if (s.pend) fin({ ...s, kind: 3, err: 1, close: false })
         else if (not(permitted(s, false, ch))) fin({ ...s, kind: 2, err: vetoErr(ch), close: false })
         else fin({ ...s, live: s.disk, base: s.disk, bound: true, bident: s.dident, gen: s.gen + 1,
                    kind: 0, err: 0, close: false, blocked: false }),
  }

  action newDoc(ch: int): bool = all {
    not(s.closed),
    op' = "new", iv' = 0, ich' = ch, ifc' = false, itk' = 0,
    s' = if (s.pend) fin({ ...s, kind: 3, err: 1, close: false })
         else if (not(permitted(s, false, ch))) fin({ ...s, kind: 2, err: vetoErr(ch), close: false })
         else fin({ ...s, live: 0, base: 0, bound: false, bident: 0, gen: s.gen + 1,
                    kind: 0, err: 0, close: false, blocked: false }),
  }

  action save: bool = all {
    not(s.closed), s.bound,
    op' = "save", iv' = 0, ich' = 0, ifc' = false, itk' = 0,
    s' = if (s.pend) fin({ ...s, kind: 3, err: 1, close: false })
         else if (s.blocked) fin({ ...s, kind: 3, err: 6, close: false })
         else if (s.bident != s.dident) fin({ ...s, kind: 3, err: 2, close: false })
         else fin({ ...s, disk: s.live, base: s.live, dident: s.dident + 1, bident: s.dident + 1,
                    kind: 0, err: 0, close: false }),
  }

  action begin: bool = all {
    not(s.closed), s.bound,
    op' = "begin", iv' = 0, ich' = 0, ifc' = false, itk' = 0,
    s' = if (s.pend) fin({ ...s, kind: 3, err: 1, close: false })
         else if (s.blocked) fin({ ...s, kind: 3, err: 6, close: false })
         else fin({ ...s, pend: true, psnap: s.live, kind: 5, err: 0, close: false }),
  }

  // tk 0 presents the issued ticket, tk 1 a forged one.
  action finish(tk: int): bool = all {
    not(s.closed),
    op' = "finish", iv' = 0, ich' = 0, ifc' = false, itk' = tk,
    s' = if (tk != 0 or not(s.pend)) fin({ ...s, kind: 3, err: 5, close: false })
         else if (s.bident != s.dident) fin({ ...s, pend: false, kind: 3, err: 2, close: false })
         else fin({ ...s, pend: false, disk: s.psnap, base: s.psnap, dident: s.dident + 1,
                    bident: s.dident + 1, kind: 0, err: 0, close: false }),
  }

  // The issued ticket, finished with a verification fault after publication. The baseline, the
  // binding's identity and the live text stay; the disk value is this fault's, not a rule.
  action uncertain: bool = all {
    not(s.closed), s.pend, s.bident == s.dident,
    op' = "uncertain", iv' = 0, ich' = 0, ifc' = false, itk' = 0,
    s' = fin({ ...s, pend: false, disk: s.psnap, dident: s.dident + 1, blocked: true,
               kind: 3, err: 6, close: false }),
  }

  action close(force: bool, ch: int): bool = all {
    not(s.closed),
    op' = "close", iv' = 0, ich' = ch, ifc' = force, itk' = 0,
    s' = if (permitted(s, force, ch)) fin({ ...s, closed: true, pend: false, kind: 0, err: 0, close: true })
         else fin({ ...s, kind: 2, err: vetoErr(ch), close: false }),
  }

  // A fresh session on the same disk.
  action restart: bool = all {
    op' = "restart", iv' = 0, ich' = 0, ifc' = false, itk' = 0,
    s' = { live: 0, base: 0, disk: s.disk, dident: s.dident, bident: 0, bound: false, pend: false,
           psnap: 0, gen: 1, closed: false, dirty: false, kind: 0, err: 0, close: false, blocked: false },
  }

  action step = {
    nondet v = oneOf(Set(0, 1, 2, 3))
    nondet ch = oneOf(Set(0, 1, 2))
    nondet fc = oneOf(Set(false, true))
    nondet tk = oneOf(Set(0, 1))
    any {
      edit(v), ext(v), open(ch), newDoc(ch), save, begin, finish(tk), uncertain, close(fc, ch), restart,
    }
  }

  val safe = and {
    s.dirty == (s.live != s.base),
    s.pend implies s.bound,
    s.closed implies not(s.pend),
    s.gen >= 1,
    (s.bound and s.bident == s.dident) implies s.disk == s.base,
    s.close implies s.closed,
    s.blocked implies s.bound,
  }

  // Directed traces. Each ends in an expectation about the final state.
  run cleanOpenTest = init.then(open(0))
    .expect(s.bound and s.live == 1 and s.base == 1 and not(s.dirty) and s.gen == 2 and s.kind == 0)

  run dirtyVetoTest = init.then(open(1)).then(edit(2)).then(open(0))
    .expect(s.kind == 2 and s.err == 0 and s.live == 2 and s.gen == 2 and s.dirty)
    .then(open(2)).expect(s.kind == 2 and s.err == 3 and s.live == 2)
    .then(open(1)).expect(s.kind == 0 and s.live == 1 and not(s.dirty) and s.gen == 3)

  run saveRevertTest = init.then(open(0)).then(edit(2)).then(save)
    .expect(not(s.dirty) and s.disk == 2 and s.base == 2)
    .then(edit(3)).expect(s.dirty).then(edit(2)).expect(not(s.dirty))

  run deferredSaveTest = init.then(open(0)).then(edit(2)).then(begin).then(edit(3))
    .then(close(false, 0)).expect(s.kind == 2 and s.pend and not(s.closed))
    .then(finish(0))
    .expect(s.kind == 0 and s.disk == 2 and s.base == 2 and s.live == 3 and s.dirty and not(s.pend))
    .then(save).expect(not(s.dirty) and s.disk == 3)

  run forgedTicketTest = init.then(open(0)).then(edit(2)).then(begin).then(finish(1))
    .expect(s.kind == 3 and s.err == 5 and s.pend and s.disk == 1)
    .then(open(1)).expect(s.err == 1 and s.live == 2)
    .then(finish(0)).expect(s.kind == 0 and s.disk == 2 and not(s.pend))
    .then(finish(0)).expect(s.err == 5 and s.disk == 2)

  run externalChangeTest = init.then(open(0)).then(edit(2)).then(ext(3)).then(save)
    .expect(s.kind == 3 and s.err == 2 and s.live == 2 and s.base == 1 and s.disk == 3 and s.dirty)
    .then(open(1)).expect(s.kind == 0 and s.live == 3 and s.base == 3 and not(s.dirty))
    .then(edit(1)).then(save).expect(s.kind == 0 and s.disk == 1 and not(s.dirty))

  run equalBytesReplacementTest = init.then(open(0)).then(edit(2)).then(ext(1)).then(save)
    .expect(s.kind == 3 and s.err == 2 and s.disk == 1 and s.base == 1 and s.live == 2)

  run changedAtFinishTest = init.then(open(0)).then(edit(2)).then(begin).then(ext(3)).then(finish(0))
    .expect(s.kind == 3 and s.err == 2 and not(s.pend) and s.disk == 3 and s.base == 1 and s.dirty)

  run closeTest = init.then(open(0)).then(edit(2)).then(close(false, 2))
    .expect(s.kind == 2 and s.err == 3 and not(s.closed) and not(s.close))
    .then(close(true, 0)).expect(s.kind == 0 and s.closed and s.close)
    .then(restart).expect(not(s.closed) and s.gen == 1 and not(s.bound) and s.disk == 1)

  run newDocTest = init.then(open(0)).then(edit(2)).then(newDoc(0))
    .expect(s.kind == 2 and s.bound and s.live == 2)
    .then(newDoc(1)).expect(s.kind == 0 and not(s.bound) and s.live == 0 and s.gen == 3 and not(s.dirty))

  run uncertainNewerEditTest = init.then(open(0)).then(edit(2)).then(begin).then(edit(3))
    .then(uncertain)
    .expect(s.kind == 3 and s.err == 6 and s.blocked and not(s.pend))
    .expect(s.live == 3 and s.base == 1 and s.disk == 2 and s.dirty)
    .then(finish(0)).expect(s.err == 5 and s.blocked)
    .then(save).expect(s.err == 6 and s.disk == 2 and s.blocked)
    .then(begin).expect(s.err == 6 and not(s.pend))
    .then(open(1)).expect(s.kind == 0 and s.live == 2 and s.base == 2 and not(s.blocked))
    .then(edit(1)).then(save).expect(s.kind == 0 and s.disk == 1 and not(s.dirty))

  run busyTest = init.then(open(0)).then(begin).then(save)
    .expect(s.err == 1 and s.pend)
    .then(begin).expect(s.err == 1)
    .then(newDoc(1)).expect(s.err == 1 and s.bound)
    .then(close(false, 0)).expect(s.kind == 0 and s.closed and not(s.pend) and s.close)
}
