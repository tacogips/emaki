module gate {
  type State = {
    now: int, refused: bool, asked: bool, strikes: int, at: int,
    asks: int, refusals: int, postpones: int, lastAsk: int, spaced: bool,
  }
  var st: State
  var op: str
  var ms: int
  pure val empty: State = {
    now: 0, refused: false, asked: false, strikes: 0, at: 0,
    asks: 0, refusals: 0, postpones: 0, lastAsk: -100, spaced: true,
  }
  pure val delays = List(100, 200, 400, 800, 1600, 3200)
  pure def due(s: State): bool = s.refused and not(s.asked) and s.now >= s.at
  pure def ticked(s: State): State =
    if (due(s)) {
      ...s, asked: true, asks: s.asks + 1, lastAsk: s.now,
      spaced: s.spaced and s.now - s.lastAsk >= 100,
    } else s

  action update(name: str, sample: State): bool = all { op' = name, ms' = 0, st' = sample }
  action init = update("init", empty)
  action advance(delta: int): bool = all {
    op' = "advance", ms' = delta, st' = { ...st, now: st.now + delta },
  }
  action tick = update("tick", ticked(st))
  action attemptRefused = update("refuse",
    if (st.refused and st.now < st.at) st
    else {
      ...st, refused: true, asked: false, at: st.now + delays[st.strikes],
      strikes: if (st.strikes < 5) st.strikes + 1 else 5, refusals: st.refusals + 1,
    })
  action attemptGood = update("clear", { ...empty, now: st.now })
  action attemptWaits = update("postpone",
    if (st.refused and st.asked)
      { ...st, at: st.now + 100, asked: false, postpones: st.postpones + 1 }
    else st)
  action step = any { advance(20), advance(100), tick, attemptRefused, attemptGood, attemptWaits }
  val safe = all {
    st.asks <= st.refusals + st.postpones,
    st.spaced,
    st.strikes >= 0 and st.strikes <= 5,
    st.refused implies st.at - st.now <= 3200,
    due(st) implies ticked(st).asked,
  }

  run backoffTest = init.then(attemptRefused).then(advance(100)).then(tick)
    .then(attemptRefused).then(advance(200)).then(tick).then(attemptRefused)
    .then(advance(400)).then(tick).then(attemptRefused)
    .then(advance(800)).then(tick).then(attemptRefused)
    .then(advance(1600)).then(tick).then(attemptRefused)
    .then(advance(3200)).then(tick).then(attemptRefused)
    .then(advance(3200)).then(tick).then(attemptRefused)
    .expect(st.asks == 7 and st.now == 9500 and st.at == 12700 and safe)
  run extraDemandTest = init.then(attemptRefused).then(advance(20)).then(attemptRefused)
    .expect(st.at == 100 and st.strikes == 1)
  run goodClearsTest = init.then(attemptRefused).then(attemptGood).expect(not(st.refused))
  run asksOnceTest = init.then(attemptRefused).then(advance(100)).then(tick).then(tick)
    .expect(st.asks == 1)
  run waitAsksAgainTest = init.then(attemptRefused).then(advance(100)).then(tick)
    .then(attemptWaits).then(tick).then(advance(100)).then(tick)
    .expect(st.asks == 2 and st.strikes == 1 and safe)
}
