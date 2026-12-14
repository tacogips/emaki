package main

import "core:fmt"
import "core:os"
import c "../../odin/pdf_cache"
import page "../../odin/page"
import val "../port_values"

take :: val.take
check :: val.check

key :: proc(i: int) -> c.Cache_Key {
	return {1 if i < 8 else 2, u32(i%8/2), .Page if i%2 == 0 else .Thumbnail, 96 if i%3 == 0 else 1024}
}

index :: proc(k: c.Cache_Key) -> int {
	for i in 0..<12 {
		if key(i) == k {return i}
	}
	panic("unexpected key")
}

Stats :: struct {
	inserted, refused, stale, painted_drops, cancelled: int,
}

scenario :: proc(s: ^val.Stream, round: int, stats: ^Stats) {
	cache: c.Cache_Core
	count := int(take(s))
	budget := take(s)
	assert(c.core_init(&cache, {count,budget}) == .None)
	defer c.core_destroy(&cache)
	users: [3]c.Consumer_Id
	for &u, i in users {
		id, err := c.register_consumer(&cache, 1 if i < 2 else 2)
		assert(err == .None)
		u = id
	}
	batches: [128][]c.Job
	defer {
		for &batch in batches {
			if batch != nil {c.jobs_destroy(&cache, &batch)}
		}
	}
	for step in 0..<128 {
		s.index = round*128+step
		op := take(s)
		u := int(take(s))
		k := key(int(take(s)))
		switch op {
		case 0,10,11:
			mask := take(s)
			list: [13]c.Cache_Key
			n := 0
			for i in 0..<12 {
				if mask & (1 << uint(i)) != 0 {
					list[n] = key(i)
					n += 1
				}
			}
			if n > 0 {
				list[n] = list[0]
				n += 1
			}
			assert(c.set_demand(&cache,users[u],list[:n]) == .None)
		case 1,12:
			jobs, err := c.jobs_to_start(&cache)
			assert(err == .None)
			batches[step] = jobs
			check(s,len(jobs))
			for job in jobs {
				check(s,index(job.key))
				check(s,job.generation)
			}
		case 2,3,5:
			gen := take(s)
			size := take(s)
			result, err := c.complete(&cache,k,gen,size)
			assert(err == .None)
			check(s,result)
			switch result {
			case .Inserted: stats.inserted += 1
			case .Refused: stats.refused += 1
			case .Stale: stats.stale += 1
			}
		case 4: c.fail(&cache,k,take(s))
		case 6:
			result, err := c.get(&cache,k)
			assert(err == .None)
			check(s,result)
		case 7: c.mark_painted(&cache,k)
		case 8: c.set_visible(&cache,users[u],take(s) != 0)
		case 9:
			c.release_consumer(&cache,users[u])
			id, err := c.register_consumer(&cache, 1 if u < 2 else 2)
			assert(err == .None)
			users[u] = id
		case: panic("unknown op")
		}
		check(s,c.live_entries(&cache))
		check(s,c.live_bytes(&cache))
		check(s,c.deferred_count(&cache))
		n := c.pending_drop_count(&cache)
		check(s,n)
		for i in 0..<12 {
			check(s,c.demanded(&cache,key(i)))
			o := c.inspect(&cache,key(i))
			check(s,o.lookup)
			if o.lookup == .Pending || o.lookup == .Ready {
				check(s,o.generation)
				check(s,o.age)
			}
			if o.lookup == .Ready {
				check(s,o.bytes)
				check(s,o.painted)
			}
		}
		for batch in batches[:step+1] {
			for job in batch {
				cancelled := page.cancel_token_is_cancelled(job.cancel)
				check(s,cancelled)
				if step == 127 && cancelled {stats.cancelled += 1}
			}
		}
		drops: [12]c.Drop
		for i in 0..<n {
			d, ok := c.pop_drop(&cache)
			assert(ok)
			// Last consumer releases follow HashMap order in Rust.
			j := i
			for op == 9 && j > 0 && index(d.key) < index(drops[j-1].key) {
				drops[j] = drops[j-1]
				j -= 1
			}
			drops[j] = d
		}
		for d in drops[:n] {
			check(s,index(d.key))
			check(s,d.generation)
			check(s,d.reason)
			stats.painted_drops += 1
		}
	}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1],context.allocator)
	assert(err == nil)
	defer delete(data)
	s := val.Stream{data=data}
	stats: Stats
	for i in 0..<64 { scenario(&s,i,&stats) }
	assert(len(s.data)==0)
	assert(stats.inserted>0 && stats.refused>0 && stats.stale>0 && stats.painted_drops>0 && stats.cancelled>0)
	fmt.println("Matched Rust for 8192 cache transitions",stats)
}
