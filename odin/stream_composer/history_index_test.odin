#+test
package stream_composer

import "base:runtime"
import "core:testing"
import "core:unicode/utf8"
import stream "../stream"
import cold "./rows"

// Independently walk the stream through the cold splitter and check both
// random access and sequential traversal of the committed projection.
check_history :: proc(t: ^testing.T,h: ^History) {
	testing.expect_value(t,h.count,int(stream.stream_count(&h.store)))
	rank: u64
	bytes := max(h.count-1,0)
	it: History_Cursor
	row: History_Segment
	for i in 0..<h.count {
		v,ok := stream.stream_entry_at(&h.store,uint(i))
		testing.expect(t,ok)
		bytes += len(v.content)
		testing.expect_value(t,history_prefix(h,i),rank)
		rows,valid := cold.init(v.content)
		testing.expect(t,valid)
		for j := 0;; j += 1 {
			r,found := cold.next(&rows)
			if !found {break}
			at,exists := history_cursor(h,rank)
			testing.expect(t,exists && at == it && at.entry == i && at.ordinal == j)
			if !testing.expect(t,history_read(h,&it,&row)) {return}
			testing.expect(t,row.base == r.start && row.ordinal == j && row.id == v.id)
			testing.expect(t,row.lf == r.lf && row.role == v.role && row.streaming == v.streaming)
			testing.expect_value(t,string(row.bytes[:row.length]),v.content[r.start:r.end])
			rank += 1
		}
	}
	_,extra := history_cursor(h,rank)
	testing.expect(t,!extra && !history_read(h,&it,&row))
	testing.expect_value(t,bytes,h.bytes)
	testing.expect_value(t,rank,h.total)
}

// Projection before commit must equal the rows after publication, even
// for a hypothetical node spanning several earlier entries.
check_change :: proc(t: ^testing.T,h: ^History, change: History_Update) {
	u := change
	if !testing.expect_value(t,history_stage(h,&u),Error.None) {return}
	check_history(t,h)
	predicted := make([]History_Segment,int(h.total+u.rows))
	defer delete(predicted)
	it,ok := history_cursor(h,0,&u)
	testing.expect(t,ok)
	for &v,i in predicted {
		c,valid := history_cursor(h,u64(i),&u)
		testing.expect(t,valid && c == it && history_read(h,&it,&v,&u))
	}
	if !testing.expect_value(t,history_commit(h,&u),Error.None) {return}
	check_history(t,h)
	it = {}
	for expected in predicted {
		actual: History_Segment
		testing.expect(t,history_read(h,&it,&actual) && actual == expected)
	}
}

@(test)
history_incremental_every_scalar_split :: proc(t: ^testing.T) {
	pad: [256]u8
	for &b in pad {b = 'a'}
	for k in 252..=256 {
		for tail in ([4]string{"\n","\r\n","猫🙂\n\n","\x00\r字"}) {
			buf: [280]u8
			copy(buf[:],pad[:k])
			copy(buf[k:],tail)
			text := string(buf[:k+len(tail)])
			for split in 0..=len(text) {
				if !utf8.valid_string(text[:split]) {continue}
				h: History
				history_init(&h,context.allocator)
				defer history_destroy(&h)
				check_change(t,&h,{kind=.Start})
				check_change(t,&h,{kind=.Append,chunk=text[:split]})
				check_change(t,&h,{kind=.Append,chunk=text[split:]})
			}
		}
	}
}

@(test)
history_growth_and_interleaved_streams :: proc(t: ^testing.T) {
	h: History
	history_init(&h,context.allocator)
	defer history_destroy(&h)
	for i in 0..<33 {
		if i%2 == 0 {check_change(t,&h,{kind=.Start})}
		else {check_change(t,&h,{kind=.Submit,chunk="聞く\n質問\n"})}
	}
	for i := 32; i >= 0; i -= 2 {
		check_change(t,&h,{kind=.Append,index=i,chunk="途中\r"})
		check_change(t,&h,{kind=.Append,index=i,chunk="\n完了"})
		v,_ := stream.stream_entry_by_id(&h.store,u64(i))
		check_change(t,&h,{kind=.Append,index=i,chunk=v.content})
		check_change(t,&h,{kind=.Finish,index=i})
		u := History_Update{kind=.Append,index=i,chunk="stale"}
		testing.expect_value(t,history_stage(&h,&u),Error.Invalid)
	}
}

@(test)
history_rollback_at_each_allocation :: proc(t: ^testing.T) {
	for limit in 0..<16 {
		f := Fail_Allocator{backing=context.allocator,fail_at=limit}
		h: History
		history_init(&h,runtime.Allocator{procedure=fail_alloc,data=&f})
		defer history_destroy(&h)
		u := History_Update{kind=.Submit,chunk="a\nb\nc\nd\ne\nf\ng\nh\ni"}
		err := history_stage(&h,&u)
		if err == .None {err = history_commit(&h,&u)}
		check_history(t,&h)
		if err == .None {
			testing.expect(t,h.count == 1 && h.total == 9)
			return
		}
		testing.expect(t,err == .Allocation && h.total == 0 && h.count == 0)
		testing.expect(t,len(stream.stream_composer(&h.store)) == 0)
		f.fail_at = max(int)
		check_change(t,&h,{kind=.Submit,chunk="retry"})
	}
	testing.fail_now(t,"did not reach a successful publication")
}
