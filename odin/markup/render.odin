package markup

// The typed renderer boundary. No engine is included: a host supplies a
// Provider. render() validates the provider's reply, deep-copies a successful
// payload into an independent Result and otherwise reports a status with an
// owned copy of the visible fallback text.

import "base:runtime"

MAX_RENDER_REQUESTS :: 64
MAX_RENDER_BODY_BYTES :: 65536
MAX_RENDER_TEXT_BYTES :: 65536
MAX_RENDER_PAGES :: 32
MAX_RENDER_PAGE_DIM :: 8192
MAX_RENDER_PIXELS :: 16_000_000
MAX_RENDER_PNG_BYTES :: 64 * 1024 * 1024

Page :: struct {
	png:           []u8,
	width, height: u32,
}

Status :: enum {Text, Pages, Unsupported, Rejected, Invalid_Result, Limited}

Reply :: struct {
	status: Status,
	text:   string,
	pages:  []Page,
}

// A trusted synchronous adapter. Each procedure is called at most once per
// render with a borrowed request and raw body; returned buffers belong to the
// provider and need only live until render returns.
Provider :: struct {
	data:        rawptr,
	inline_math: proc(data: rawptr, req: Request, body: string) -> Reply,
	typeset:     proc(data: rawptr, req: Request, body: string) -> Reply,
}

@(private)
Result_Storage :: struct {
	allocator: runtime.Allocator,
	status:    Status,
	text:      []u8,
	pages:     []Page,
}

Result :: struct {
	storage: ^Result_Storage,
}

view :: proc(result: ^Result) -> Reply {
	if result == nil || result.storage == nil {
		return {}
	}
	s := result.storage
	return Reply{status = s.status, text = string(s.text), pages = s.pages}
}

@(private)
free_storage :: proc(s: ^Result_Storage) {
	a := s.allocator
	for pg in s.pages {
		delete(pg.png, a)
	}
	delete(s.pages, a)
	delete(s.text, a)
	free(s, a)
}

result_destroy :: proc(result: ^Result) {
	if result == nil || result.storage == nil {
		return
	}
	free_storage(result.storage)
	result^ = {}
}

@(private)
PNG_SIGNATURE := [8]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}

@(private)
validate_text :: proc(s: string) -> bool {
	return len(s) <= MAX_RENDER_TEXT_BYTES && !blank(s) && valid_utf8(s)
}

@(private)
validate_pages :: proc(pages: []Page) -> bool {
	if len(pages) < 1 || len(pages) > MAX_RENDER_PAGES {
		return false
	}
	pixels: u64 = 0
	bytes := 0
	for pg in pages {
		if pg.width == 0 || pg.height == 0 || pg.width > MAX_RENDER_PAGE_DIM || pg.height > MAX_RENDER_PAGE_DIM {
			return false
		}
		area := u64(pg.width) * u64(pg.height)
		if area > MAX_RENDER_PIXELS - pixels {
			return false
		}
		pixels += area
		if len(pg.png) < len(PNG_SIGNATURE) + 1 || len(pg.png) > MAX_RENDER_PNG_BYTES - bytes {
			return false
		}
		for k in 0 ..< len(PNG_SIGNATURE) {
			if pg.png[k] != PNG_SIGNATURE[k] {
				return false
			}
		}
		bytes += len(pg.png)
	}
	return true
}

@(private)
make_result :: proc(allocator: runtime.Allocator, status: Status, text: string, pages: []Page) -> (Result, Error) {
	s, err := new(Result_Storage, allocator)
	if err != nil {
		return {}, .Out_Of_Memory
	}
	s.allocator = allocator
	s.status = status
	if len(text) > 0 {
		buf, terr := make([]u8, len(text), allocator)
		if terr != nil {
			free_storage(s)
			return {}, .Out_Of_Memory
		}
		copy(buf, text)
		s.text = buf
	}
	if len(pages) > 0 {
		out, perr := make([]Page, len(pages), allocator)
		if perr != nil {
			free_storage(s)
			return {}, .Out_Of_Memory
		}
		s.pages = out
		for pg, i in pages {
			png, merr := make([]u8, len(pg.png), allocator)
			if merr != nil {
				free_storage(s)
				return {}, .Out_Of_Memory
			}
			copy(png, pg.png)
			s.pages[i] = Page{png = png, width = pg.width, height = pg.height}
		}
	}
	return Result{storage = s}, .None
}

// Renders one indexed request. Out-of-range indices fail with Bad_Index before
// any allocation or callback. Semantic failures return a Result carrying the
// status and an owned copy of the fallback; Out_Of_Memory returns a zero Result.
render :: proc(d: ^Document, index: int, provider: Provider, allocator: runtime.Allocator) -> (Result, Error) {
	if d == nil || d.storage == nil {
		return {}, .Bad_Index
	}
	st := d.storage
	if index < 0 || index >= len(st.requests) {
		return {}, .Bad_Index
	}
	req := st.requests[index]
	body := req.text
	fallback := st.fallbacks[index]

	if index + 1 > MAX_RENDER_REQUESTS || len(body) > MAX_RENDER_BODY_BYTES {
		return make_result(allocator, .Limited, fallback, nil)
	}
	if blank(body) {
		return make_result(allocator, .Rejected, fallback, nil)
	}
	inline_route := false
	proc_: proc(data: rawptr, req: Request, body: string) -> Reply
	if req.syntax == .Latex_Math && req.placement == .Inline && provider.inline_math != nil {
		proc_ = provider.inline_math
		inline_route = true
	} else {
		proc_ = provider.typeset
	}
	if proc_ == nil {
		return make_result(allocator, .Unsupported, fallback, nil)
	}
	reply := proc_(provider.data, req, body)
	switch reply.status {
	case .Unsupported, .Rejected:
		return make_result(allocator, reply.status, fallback, nil)
	case .Text:
		if inline_route && len(reply.pages) == 0 && validate_text(reply.text) {
			return make_result(allocator, .Text, reply.text, nil)
		}
	case .Pages:
		if !inline_route && len(reply.text) == 0 && validate_pages(reply.pages) {
			return make_result(allocator, .Pages, "", reply.pages)
		}
	case .Invalid_Result, .Limited:
	}
	return make_result(allocator, .Invalid_Result, fallback, nil)
}
