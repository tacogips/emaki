// One stable catalog address. A saved ticket never owns the bytes.
// 0 dead, 1 Menlo, 2 Georgia, 3 Menlo + Georgia.
// Choices: -1 no output, 0 system, 1 Menlo, 2 Georgia.
module resolve {
  var op: str
  var source: int
  var query: int
  var active: int
  var epoch: int
  var drops: int
  var ticket: int
  var saved: int
  var savedQuery: int
  var result: int
  var status: str
  var beforeActive: int
  var beforeEpoch: int
  var beforeDrops: int
  var beforeTicket: int
  var beforeSaved: int
  var beforeQuery: int

  // system-ui,Menlo | Missing,Menlo | monospace,Georgia | serif,Menlo
  pure def pick(c: int, q: int): int =
    if (q == 0) 0
    else if (q == 1) (if (c == 2) 0 else 1)
    else if (q == 2) (if (c == 2) 2 else 1)
    else (if (c == 1) 1 else 2)

  action init = all {
    op' = "init", source' = 0, query' = 0,
    active' = 0, epoch' = 0, drops' = 0,
    ticket' = 0, saved' = -1, savedQuery' = 0,
    result' = -1, status' = "ok",
    beforeActive' = 0, beforeEpoch' = 0, beforeDrops' = 0,
    beforeTicket' = 0, beforeSaved' = -1, beforeQuery' = 0,
  }

  action act(o: str, c: int, q: int): bool = {
    val publish = o == "replace"
    val close = o == "destroy"
    val choose = o == "select" and active != 0
    val valid = active != 0 and ticket == epoch and ticket != 0
    all {
      op' = o, source' = c, query' = q,
      beforeActive' = active, beforeEpoch' = epoch, beforeDrops' = drops,
      beforeTicket' = ticket, beforeSaved' = saved, beforeQuery' = savedQuery,
      active' = if (publish) c else if (close) 0 else active,
      epoch' = if (publish) epoch + 1 else epoch,
      drops' = if ((publish or close) and active != 0) drops + 1 else drops,
      ticket' = if (choose) epoch else ticket,
      saved' = if (choose) pick(active, q) else saved,
      savedQuery' = if (choose) q else savedQuery,
      result' = if (choose) pick(active, q)
                else if (o == "read" and valid) saved else -1,
      status' = if (o == "fail") "oom"
                else if (o == "select" and active == 0) "invalid"
                else if (o == "read" and not(valid)) "stale" else "ok",
    }
  }

  action step = {
    nondet o = Set("replace", "destroy", "select", "read", "fail").oneOf()
    nondet c = Set(1, 2, 3).oneOf()
    nondet q = Set(0, 1, 2, 3).oneOf()
    act(o, c, q)
  }

  val safe: bool = and {
    active >= 0 and active <= 3,
    drops >= 0 and epoch == drops + (if (active == 0) 0 else 1),
    ticket >= 0 and ticket <= epoch,
    (ticket == 0) == (saved == -1),
    (active != 0 and ticket == epoch) implies (saved == pick(active, savedQuery)),
    (op != "select" or active == 0) implies
      (ticket == beforeTicket and saved == beforeSaved and savedQuery == beforeQuery),
    (op != "replace" and op != "destroy") implies
      (active == beforeActive and epoch == beforeEpoch and drops == beforeDrops),
    (op == "replace") implies (active == source and epoch == beforeEpoch + 1),
    (op == "destroy") implies (active == 0 and epoch == beforeEpoch),
    (op == "fail") implies (status == "oom" and result == -1),
    (op == "select" and active == 0) implies (status == "invalid" and result == -1),
    (op == "select" and active != 0) implies
      (ticket == epoch and savedQuery == query and result == saved and status == "ok"),
    (op == "read" and (active == 0 or ticket != epoch)) implies
      (status == "stale" and result == -1),
    (op == "read" and active != 0 and ticket == epoch) implies
      (status == "ok" and result == saved),
    (op == "init" or op == "replace" or op == "destroy") implies
      (status == "ok" and result == -1),
  }
}
