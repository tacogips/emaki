// Model of the view handover. owner 0 is the document, 1/2 are areas.
// A failed release can retain an owner across frames and through unsafe close.
module viewer_focus {
  type State = {
    owner: int, wish: int, binding: int, lent: bool,
    closed: bool, unsafeClose: bool, op: str, target: int, releaseOk: bool, takesView: bool, previousOwner: int
  }
  var s: State
  val document = 0

  action init = s' = {
    owner: document, wish: document, binding: document, lent: false,
    closed: false, unsafeClose: false, op: "init", target: document, releaseOk: true, takesView: false, previousOwner: document
  }

  action wish(target: int): bool = all {
    not(s.closed),
    s' = { ...s, wish: target, op: "wish", target: target }
  }

  action apply(releaseOk: bool, takesView: bool): bool = all {
    not(s.closed),
    s.wish != s.owner,
    val accepted = releaseOk or s.owner == document
    val owner = if (accepted) s.wish else s.owner
    val lent = if (accepted) owner != document and takesView else s.lent
    s' = { ...s, owner: owner, lent: lent,
           binding: if (lent) owner else document, op: "apply", releaseOk: releaseOk, takesView: takesView, previousOwner: s.owner }
  }

  action quiesce(releaseOk: bool): bool = all {
    not(s.closed),
    val accepted = releaseOk or s.owner == document
    s' = { ...s, closed: true, unsafeClose: not(accepted), wish: document,
           owner: if (accepted) document else s.owner,
           binding: if (accepted) document else s.binding,
           lent: not(accepted) and s.lent, op: "quiesce", releaseOk: releaseOk, previousOwner: s.owner }
  }

  action step = {
    nondet target = Set(0, 1, 2).oneOf()
    nondet releaseOk = Set(true, false).oneOf()
    nondet takesView = Set(true, false).oneOf()
    any {
      wish(target),
      apply(releaseOk, takesView),
      quiesce(releaseOk),
      all { s.closed, s' = s }
    }
  }

  val safe = and {
    s.lent implies (s.owner != document and s.binding == s.owner),
    not(s.lent) implies s.binding == document,
    (s.closed and not(s.unsafeClose)) implies (not(s.lent) and s.owner == document),
    (s.op == "apply" and not(s.releaseOk) and s.previousOwner != document) implies
      (s.owner == s.previousOwner and s.wish != s.owner)
  }
}
