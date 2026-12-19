// One physical slot, two distinct live Metal commands. Delivery and
// owner-thread retirement are separate events. Zero denotes no command.
module completion {
  var op: str
  var incoming: int
  var issued: int
  var released: int
  var pending: int
  var ready: bool

  action init = all {
    op' = "init", incoming' = 0, issued' = 0, released' = 0,
    pending' = 0, ready' = false
  }
  action encode = all {
    issued == released, issued < 2,
    op' = "encode", incoming' = 0, issued' = issued + 1,
    released' = released, pending' = issued + 1, ready' = false
  }
  action deliver(id: int): bool = all {
    op' = "deliver", incoming' = id, issued' = issued, released' = released,
    pending' = if (id == pending) 0 else pending,
    ready' = (ready or (id == pending and id != 0))
  }
  action drain = all {
    op' = "drain", incoming' = 0, issued' = issued, pending' = pending,
    released' = if (ready) released + 1 else released, ready' = false
  }
  action step = any { encode, deliver(0), deliver(1), deliver(2), drain }
  val safe = all {
    released <= issued, issued <= 2,
    issued - released == (if (pending != 0 or ready) 1 else 0),
    pending == 0 or (pending == issued and not(ready))
  }

  run reuse_run = init.then(encode).then(deliver(2)).then(drain)
    .then(deliver(1)).then(deliver(1)).then(drain)
    .then(encode).then(deliver(1)).then(deliver(0)).then(drain)
    .then(all { assert(pending == 2 and released == 1), deliver(2) })
    .then(deliver(1)).then(drain).then(deliver(2))
    .then(all { assert(released == 2 and pending == 0 and not(ready)), drain })
}
