#+build darwin
package stream_composer

import "base:runtime"
import stream "../stream"

history_view :: proc(c: ^Composer) -> (History_View,Error) {
	s,e := access(c)
	if e != .None {return {},e}
	return s.transcript.view,.None
}

history_count :: proc(c: ^Composer) -> (uint,Error) {
	s,e := access(c)
	if e != .None {return 0,e}
	return stream.stream_count(&s.transcript.history.store),.None
}

history_at :: proc(c: ^Composer,i: uint) -> (stream.Entry_View,bool,Error) {
	s,e := access(c)
	if e != .None {return {},false,e}
	v,ok := stream.stream_entry_at(&s.transcript.history.store,i)
	return v,ok,.None
}

history_by_id :: proc(c: ^Composer,id: u64) -> (stream.Entry_View,bool,Error) {
	s,e := access(c)
	if e != .None {return {},false,e}
	v,ok := stream.stream_entry_by_id(&s.transcript.history.store,id)
	return v,ok,.None
}

next_id :: proc(c: ^Composer) -> (u64,Error) {
	s,e := access(c)
	if e != .None {return 0,e}
	return stream.stream_next_id(&s.transcript.history.store),.None
}

snapshot :: proc(c: ^Composer,dst: ^stream.Stream,allocator: runtime.Allocator) -> Error {
	s,e := access(c)
	if e != .None {return e}
	if dst == nil || dst.ready || allocator.procedure == nil {return .Invalid}
	// A caller allocator must not reenter the owner during a clone.
	prior := s.phase
	s.phase = .Mutating
	defer s.phase = prior
	switch stream.stream_snapshot(dst,&s.transcript.history.store,allocator) {
	case .None: return .None
	case .Invalid_Utf8: return .Invalid
	case .Overflow: return .Overflow
	case .Out_Of_Memory: return .Allocation
	}
	return .Invalid
}

start_stream :: proc(c: ^Composer) -> (u64,Error) {
	s,e := access(c,true)
	if e != .None {return 0,e}
	defer s.phase = .Idle
	return transcript_start(&s.transcript)
}

append_stream :: proc(c: ^Composer,id: u64,chunk: string) -> (bool,Error) {
	s,e := access(c,true)
	if e != .None {return false,e}
	defer s.phase = .Idle
	return transcript_chunk(&s.transcript,id,chunk,false)
}

finish_stream :: proc(c: ^Composer,id: u64) -> (bool,Error) {
	s,e := access(c,true)
	if e != .None {return false,e}
	defer s.phase = .Idle
	return transcript_chunk(&s.transcript,id,"",true)
}
