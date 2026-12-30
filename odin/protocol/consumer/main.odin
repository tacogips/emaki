package main

// External consumer of the protocol package. It only uses exported
// operations: create an engine, encode, decode, dispatch (direct and coded),
// inspect rows and issued IDs, handle errors and release every owner. Private
// helpers such as parse_frame or the seek table are not reachable from here.
//
// Run: odin build odin/protocol/consumer -vet -out:"$(raven home --create)/protocol-consumer"
//      "$(raven home --create)/protocol-consumer"

import "core:fmt"
import "core:os"
import protocol ".."
import rich "../../rich"

fail :: proc(msg: string) -> ! {
	fmt.eprintln("protocol consumer failed:", msg)
	os.exit(1)
}

main :: proc() {
	e: protocol.Engine
	if protocol.engine_init(&e, "hello") != .None {
		fail("init")
	}
	defer protocol.engine_destroy(&e)

	// Direct dispatch: an inline video, then a seek that must hit.
	res, err := protocol.dispatch(&e, protocol.Insert_Element{0, rich.Video{src = "v", duration_ms = 100}})
	if err != .None || !res.issued.present || res.issued.domain != .Rich || res.issued.id != 1 {
		fail("insert element")
	}
	if res.patch.groups != {.Document, .Selection, .Rich} {
		fail("insert element patch")
	}

	// Coded dispatch of the very same command shape through bytes.
	enc: protocol.Encoded
	defer protocol.encoded_destroy(&enc)
	if protocol.encode(protocol.Seek_Video{1, 5}, &enc) != .None {
		fail("encode")
	}
	dec: protocol.Decoded
	defer protocol.decoded_destroy(&dec)
	if protocol.decode(enc.bytes, &dec) != .None {
		fail("decode")
	}
	if _, ok := dec.command.(protocol.Seek_Video); !ok {
		fail("decoded variant")
	}
	res, err = protocol.dispatch_encoded(&e, enc.bytes)
	if err != .None || res.patch.groups != {.Rich} {
		fail("coded seek")
	}

	// Errors carry nothing and change nothing.
	before := protocol.snapshot(&e).revision
	_, err = protocol.dispatch(&e, protocol.Insert_Text{"\xff"})
	if err != .Invalid_Utf8 || protocol.snapshot(&e).revision != before {
		fail("invalid utf-8 must be refused atomically")
	}
	_, err = protocol.dispatch_encoded(&e, []u8{'E', 'M', 'P', 1, 99})
	if err != .Invalid_Command {
		fail("unknown tag")
	}

	// Rows: stream entries and the rich element through the snapshot.
	if r, derr := protocol.dispatch(&e, protocol.Start_Stream{}); derr != .None || r.issued.domain != .Stream || r.issued.id != 0 {
		fail("start stream")
	}
	if _, derr := protocol.dispatch(&e, protocol.Append_Stream{0, "hi"}); derr != .None {
		fail("append")
	}
	s := protocol.snapshot(&e)
	row, ok := protocol.snapshot_entry(&e, 0)
	if !ok || row.content != "hi" || !row.streaming || s.entry_count != 1 {
		fail("entry row")
	}
	video, is_video := s.elements[0].media.(rich.Video)
	if len(s.elements) != 1 || !is_video || video.position_ms != 5 {
		fail("element row")
	}
	fmt.println("protocol consumer ok: text", len(s.text), "bytes, revision", s.revision)
}
