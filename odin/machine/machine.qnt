// Inputs and outputs of a single-owner request stream. The effect limit
// only bounds exploration. Failure is injected on the first spill.
module machine {
  pure val modulus = 18446744073709551616
  pure val maximum = modulus - 1
  pure val bound = 12

  var op: str
  var arg: int
  var values: List[int]
  var generation: int
  var observed: bool
  var pending: List[int]
  var accepted: bool

  action record(name: str, token: int, xs: List[int], g: int, result: bool,
                effects: List[int], ok: bool): bool = all {
    op' = name, arg' = token, values' = xs, generation' = g,
    observed' = result, pending' = effects, accepted' = ok
  }

  action start(n: int): bool = record("init", n, [], n, false, [], true)
  action init = any {start(0), start(maximum - 1)}
  action issue = record("issue", 0, [], (generation + 1) % modulus, false, pending, true)
  action probe(n: int): bool = record("probe", n, [], generation, n == generation, pending, true)
  action push(n: int): bool = all {
    pending.length() < bound,
    record("push", n, [], generation, false, pending.append(n), true)
  }
  action extend(xs: List[int]): bool = all {
    pending.length() + xs.length() <= bound,
    record("extend", 0, xs, generation, false, pending.concat(xs), true)
  }
  action doubleBatch = all {
    pending.length() * 2 <= bound,
    record("double", 0, [], generation, false, pending.concat(pending), true)
  }
  action refuse(n: int): bool = all {
    pending.length() == 2,
    record("refuse", n, [], generation, false, pending, false)
  }
  action reset = record("reset", 0, [], generation, false, [], true)

  action step = {
    nondet n = Set(0, 1, 2, maximum, generation).oneOf()
    any { issue, probe(n), push(n), extend([n, 7]), extend([]), doubleBatch, refuse(n), reset }
  }

  val safe = and {
    generation >= 0, generation < modulus,
    pending.length() <= bound,
    observed == (op == "probe" and generation == arg),
    accepted == (op != "refuse"),
    op != "refuse" or pending.length() == 2,
    op != "reset" or pending == [],
    op != "init" or (generation == arg and pending == [])
  }

  run rolloverTest = start(maximum - 1)
    .then(issue).then(probe(maximum)).expect(observed and safe)
    .then(issue).then(probe(maximum)).expect(not(observed) and safe)
    .then(probe(0)).expect(observed and safe)
  run effectsTest = start(0).then(probe(0)).expect(observed and safe)
    .then(push(4)).then(push(8)).then(refuse(6)).expect(pending == [4, 8] and not(accepted) and safe)
    .then(doubleBatch).then(extend([6, 3])).then(doubleBatch)
    .expect(pending == [4, 8, 4, 8, 6, 3, 4, 8, 4, 8, 6, 3] and safe)
    .then(reset).then(reset).expect(pending == [] and safe)
}
