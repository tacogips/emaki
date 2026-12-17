// A two-entry cache. A draw can address only a slot from this document.
module cache {
  var stored: Set[int]
  var slots: List[int]
  pure val imageKeys = Set(1,2,3)
  action init = all { stored' = Set(), slots' = [] }
  action begin = all { stored' = stored, slots' = [] }
  action attach(k: int): bool = all {
    slots.length() < 3, stored.contains(k) or stored.size() < 2,
    stored' = stored.union(Set(k)), slots' = slots.append(k)
  }
  action evict(k: int): bool = all {
    stored.contains(k), not(slots.indices().exists(i => slots[i] == k)),
    stored' = stored.exclude(Set(k)), slots' = slots
  }
  action step = {
    nondet k = imageKeys.oneOf()
    any { begin, attach(k), evict(k), init }
  }
  val safe = stored.size() <= 2 and slots.length() <= 3 and
             slots.indices().forall(i => stored.contains(slots[i]))
  run repeatTest = init.then(attach(1)).then(attach(1)).then(begin).then(attach(1))
    .expect(slots == [1] and stored == Set(1))
  run retireTest = init.then(attach(1)).then(attach(2)).then(begin).then(attach(1))
    .then(evict(2)).then(attach(3)).expect(stored == Set(1,3) and slots == [1,3])
}
