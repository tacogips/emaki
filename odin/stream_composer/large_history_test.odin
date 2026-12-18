#+build darwin
#+test
package stream_composer

import "base:runtime"
import "core:fmt"
import "core:testing"
import "core:time"
import stream "../stream"

// Prefix steps for the Fenwick index: an independent low-bit walk.
prefix_steps :: proc(end: int) -> int {
	n := 0
	for i := end; i > 0; i -= history_low_bit(i) {n += 1}
	return n
}

@(test)
large_history_100k_entries_log_prefix :: proc(t: ^testing.T) {
	f := Fail_Allocator{backing=context.allocator,fail_at=max(int)}
	h: History
	history_init(&h,runtime.Allocator{procedure=fail_alloc,data=&f})
	defer history_destroy(&h)
	t0 := time.now()
	for i in 0..<100000 {
		u := History_Update{kind=.Start}
		if !testing.expect_value(t,history_stage(&h,&u),Error.None) {return}
		if !testing.expect_value(t,history_commit(&h,&u),Error.None) {return}
		v := History_Update{kind=.Append,index=i,chunk="ab\ncd"}
		if !testing.expect_value(t,history_stage(&h,&v),Error.None) {return}
		if !testing.expect_value(t,history_commit(&h,&v),Error.None) {return}
	}
	elapsed := time.diff(t0,time.now())
	testing.expect_value(t,h.count,100000)
	testing.expect_value(t,h.total,u64(200000))
	testing.expect_value(t,history_prefix(&h,100000),u64(200000))
	testing.expect_value(t,history_prefix(&h,50000),u64(100000))
	testing.expect(t,prefix_steps(100000) <= 17,"prefix walk must be logarithmic")
	testing.expect(t,prefix_steps(99999) <= 17)
	mid,ok := history_cursor(&h,100001)
	testing.expect(t,ok && mid.entry == 50000 && mid.ordinal == 1)
	end,ok2 := history_cursor(&h,199999)
	testing.expect(t,ok2 && end.entry == 99999 && end.ordinal == 1)
	_,past := history_cursor(&h,200000)
	testing.expect(t,!past)
	fmt.printf("LARGE_HISTORY entries=100000 rows=%d prefix_steps=%d elapsed_us=%d alloc_calls=%d\n",
		h.total,prefix_steps(100000),int(time.duration_microseconds(elapsed)),f.calls)
}

@(test)
large_history_multimib_single_entry_chunked_growth :: proc(t: ^testing.T) {
	f := Fail_Allocator{backing=context.allocator,fail_at=max(int)}
	h: History
	history_init(&h,runtime.Allocator{procedure=fail_alloc,data=&f})
	defer history_destroy(&h)
	u := History_Update{kind=.Start}
	testing.expect_value(t,history_stage(&h,&u),Error.None)
	testing.expect_value(t,history_commit(&h,&u),Error.None)
	chunk := [64]u8{}
	for &b in chunk {b = 'x'}
	// 2 MiB+ grown in 64-byte appends, with an LF every 16 chunks.
	total_bytes := 0
	t0 := time.now()
	for i in 0..<34000 {
		if i % 16 == 15 {chunk[63] = '\n'} else {chunk[63] = 'x'}
		v := History_Update{kind=.Append,index=0,chunk=string(chunk[:])}
		if !testing.expect_value(t,history_stage(&h,&v),Error.None) {return}
		if !testing.expect_value(t,history_commit(&h,&v),Error.None) {return}
		total_bytes += 64
	}
	elapsed := time.diff(t0,time.now())
	testing.expect(t,total_bytes > 2*1024*1024)
	entry,found := stream.stream_entry_at(&h.store,0)
	testing.expect(t,found)
	testing.expect_value(t,len(entry.content),total_bytes)
	testing.expect(t,h.total > 8000,"continuation rows expected for a long line")
	// A small append that adds no row must stay bounded in allocation calls:
	// staging scans only the chunk, never the accumulated entry.
	calls_before := f.calls
	v := History_Update{kind=.Append,index=0,chunk="y"}
	testing.expect_value(t,history_stage(&h,&v),Error.None)
	testing.expect_value(t,history_commit(&h,&v),Error.None)
	testing.expectf(t,f.calls-calls_before <= 4,"small append to a multi-MiB entry allocated unboundedly: %d",f.calls-calls_before)
	last,ok := history_cursor(&h,h.total-1)
	testing.expect(t,ok && last.entry == 0)
	fmt.printf("LARGE_HISTORY multmib bytes=%d rows=%d elapsed_us=%d alloc_calls=%d small_append_calls=%d\n",
		total_bytes,h.total,int(time.duration_microseconds(elapsed)),f.calls,f.calls-calls_before)
}

@(test)
large_history_1000_entries_through_composer_bounded_projection :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		t0 := time.now()
		for i in 0..<1000 {
			id,e := start_stream(&c)
			testing.expect(t,e == .None && id == u64(i))
			ok,ae := append_stream(&c,id,"row")
			testing.expect(t,ok && ae == .None)
			ok,ae = append_stream(&c,id,"\nnext")
			testing.expect(t,ok && ae == .None)
			ok,ae = finish_stream(&c,id)
			testing.expect(t,ok && ae == .None)
		}
		elapsed := time.diff(t0,time.now())
		n,ne := history_count(&c)
		testing.expect(t,ne == .None && n == 1000)
		v,ve := history_view(&c)
		testing.expect(t,ve == .None)
		testing.expectf(t,len(v.rows) <= 16,"visible projection must stay bounded, got %d",len(v.rows))
		testing.expect(t,v.following)
		first,found,_ := history_at(&c,0)
		testing.expect(t,found && first.content == "row\nnext")
		last,found2,_ := history_at(&c,999)
		testing.expect(t,found2 && last.content == "row\nnext")
		// Locked reading position survives later growth at scale.
		testing.expect(t,scroll(&c,{x=20,y=10,dy=20,precise=true}).handled)
		locked,_ := history_view(&c)
		testing.expect(t,!locked.following)
		for _ in 0..<50 {
			id,_ := start_stream(&c)
			append_stream(&c,id,"later")
			finish_stream(&c,id)
		}
		after,_ := history_view(&c)
		testing.expect(t,!after.following && after.anchor == locked.anchor && after.residual == locked.residual,
			"locked anchor moved after growth")
		testing.expect(t,len(after.rows) <= 16)
		fmt.printf("LARGE_HISTORY composer mode=%v entries=1050 rows_visible=%d elapsed_us=%d\n",
			mode,len(after.rows),int(time.duration_microseconds(elapsed)))
	}
}
