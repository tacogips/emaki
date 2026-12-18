// Three disjoint four-page ranges. Prepare never polls. Only a drain
// makes a submitted thumbnail resident. Reset hides and shows a non-owner.
module turns {
  var op: int
  var owner: int
  var queue: List[int]
  var ready: List[int]

  pure def containsId(q: List[int], id: int): bool =
    q.foldl(false, (found, x) => found or x == id)

  val safe = all {
    owner >= 0, owner <= 3,
    length(queue) <= 3,
    queue.indices().forall(i => all {
      queue[i] >= 1, queue[i] <= 3, queue[i] != owner,
      ready[queue[i] - 1] < 4,
      queue.indices().forall(j => i == j or queue[i] != queue[j])
    }),
    ready.indices().forall(i => ready[i] >= 0 and ready[i] <= 4),
    if (owner == 0) true else ready[owner - 1] < 4
  }

  action init = all { op' = 0, owner' = 0, queue' = [], ready' = [0,0,0] }
  action prepare(id: int): bool = {
    val enqueue = id != owner and ready[id-1] < 4 and not(containsId(queue, id))
    val q = if (enqueue) queue.append(id) else queue
    val grant = if (length(q) == 0) false else owner == 0 and q[0] == id
    all {
      op' = id, ready' = ready,
      owner' = if (grant) id else owner,
      queue' = if (grant) q.slice(1, length(q)) else q
    }
  }
  action reset(id: int): bool = all {
    owner != id, op' = id+3, owner' = owner, ready' = ready,
    queue' = queue.foldl([], (q,x) => if (x == id) q else q.append(x))
  }
  action drain = all {
    op' = 7, owner' = 0, queue' = queue,
    ready' = range(0,3).foldl([], (q,i) => q.append(if (i+1 == owner) ready[i]+1 else ready[i]))
  }
  action step = any {
    prepare(1), prepare(2), prepare(3), reset(1), reset(2), reset(3), drain
  }
  run rotationTest = init.then(prepare(1)).then(prepare(1)).then(prepare(2))
    .then(prepare(3)).then(drain).then(prepare(1)).expect(queue == [2,3,1])
    .then(prepare(2)).then(prepare(3)).then(drain).then(prepare(1))
    .then(prepare(2)).then(prepare(3)).expect(owner == 3 and queue == [1,2])
  run withdrawalTest = init.then(prepare(1)).then(prepare(2)).then(prepare(3))
    .then(drain).then(prepare(1)).then(reset(2)).then(reset(3))
    .then(prepare(1)).expect(owner == 1 and queue == [])
}
