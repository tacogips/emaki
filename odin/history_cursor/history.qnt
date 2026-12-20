// Two independent stacks, oldest first. Capacity three forces frequent wraps.
module history {
  var op: str
  var delta: int
  var doc: int
  var past: List[int]
  var future: List[int]
  var changed: bool

  action init = all {
    op' = "init", delta' = 0, doc' = 0, past' = List(), future' = List(), changed' = false
  }
  action edit(d: int): bool = all {
    op' = "edit", delta' = d, doc' = doc + d, changed' = d != 0,
    past' = if (d == 0) past else if (length(past) == 3) past.slice(1,3).append(doc) else past.append(doc),
    future' = if (d == 0) future else List()
  }
  action travel(back: bool): bool = {
    val src = if (back) past else future
    val n = length(src)
    all {
      op' = if (back) "undo" else "redo", delta' = 0, changed' = n > 0,
      doc' = if (n == 0) doc else src.nth(n-1),
      past' = if (n == 0) past else if (back) past.slice(0,n-1) else past.append(doc),
      future' = if (n == 0) future else if (back) future.append(doc) else future.slice(0,n-1)
    }
  }
  action step = any {edit(1),edit(-2),edit(0),travel(true),travel(false)}
  val safe = length(past) + length(future) <= 3
  run wrapTest = init.then(edit(1)).then(edit(1)).then(edit(1)).then(edit(1))
    .then(travel(true)).then(edit(0)).then(travel(false))
    .then(travel(true)).then(travel(true)).then(travel(true)).then(travel(true))
    .expect(doc == 1 and not(changed)).then(travel(false)).then(edit(-2))
    .then(travel(false)).expect(doc == 0 and not(changed))
}
