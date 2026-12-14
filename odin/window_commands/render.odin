#+build darwin
package emaki_window_commands

// Wire rendering of one Reply for the JSONL driver, and the driver's argument grammar.
// Both live here so tests exercise exactly what the executable runs.

import "core:mem"
import "core:strings"
import cmd "../diagram_command"

// Used when even the diagnostic cannot be allocated.
STATIC_ERROR_LINE :: `{"ok":false,"disposition":"failed","reason":"out_of_memory"}`

REASON_NAMES := [Reason]string {
	.None             = "none",
	.Nil_Reply        = "nil_reply",
	.Off_Main_Thread  = "off_main_thread",
	.Nil_Host         = "nil_host",
	.Bad_Allocator    = "bad_allocator",
	.Host_Failed      = "host_failed",
	.Not_Live         = "not_live",
	.Busy             = "busy",
	.Saving           = "saving",
	.Partial_Host     = "partial_host",
	.Authority        = "authority",
	.Unbound          = "unbound",
	.Binding          = "binding",
	.Stale_Generation = "stale_generation",
	.Overlay_Exhausted = "overlay_exhausted",
	.Out_Of_Memory    = "out_of_memory",
	.Unclassified     = "unclassified",
	.Denied_Read_Only = "denied_read_only",
	.Decode_Error     = "decode_error",
	.Command_Error    = "command_error",
	.Native_Failure   = "native_failure",
}

FAULT_NAMES := [Fault]string {
	.None             = "none",
	.Sync_Failed      = "sync_failed",
	.Cancel_Failed    = "cancel_failed",
	.Lifecycle_Failed = "lifecycle_failed",
}

DISPOSITION_NAMES := [Disposition]string {
	.Rejected  = "rejected",
	.Failed    = "failed",
	.Succeeded = "succeeded",
}

status_name :: proc(s: cmd.Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Command_Error:
		return "command_error"
	case .Out_Of_Memory:
		return "out_of_memory"
	case .Capacity:
		return "capacity"
	case .Generation_Exhausted:
		return "generation_exhausted"
	case .Geometry:
		return "geometry"
	case .Invalid_Input:
		return "invalid_input"
	}
	return "unknown"
}

@(private = "file")
put :: proc(b: ^strings.Builder, s: string, ok: ^bool) {
	if strings.write_string(b, s) != len(s) {
		ok^ = false
	}
}

// One compact JSON object, no trailing newline, owned by `allocator`. Successful bridge JSON
// is embedded directly under `result`; an error payload is cmd.encode_error. When the
// diagnostic cannot be built the static fallback is returned (not owned: owned == false).
reply_line :: proc(r: ^Reply, allocator: mem.Allocator, scratch := context.allocator) -> (line: string, owned: bool) {
	if r == nil {
		return STATIC_ERROR_LINE, false
	}
	ok := true
	b := strings.builder_make_none(allocator)
	failed_line :: proc(sb: ^strings.Builder) -> (string, bool) {
		strings.builder_destroy(sb)
		return STATIC_ERROR_LINE, false
	}
	switch r.disposition {
	case .Succeeded:
		put(&b, `{"ok":true,"result":`, &ok)
		put(&b, string(r.result.bytes), &ok)
		if r.fault != .None {
			put(&b, `,"fault":"`, &ok)
			put(&b, FAULT_NAMES[r.fault], &ok)
			put(&b, `"`, &ok)
		}
		put(&b, `}`, &ok)
	case .Rejected, .Failed:
		put(&b, `{"ok":false,"disposition":"`, &ok)
		put(&b, DISPOSITION_NAMES[r.disposition], &ok)
		put(&b, `","reason":"`, &ok)
		put(&b, REASON_NAMES[r.reason], &ok)
		put(&b, `"`, &ok)
		#partial switch r.reason {
		case .Decode_Error, .Command_Error:
			e := r.decoded.error if r.reason == .Decode_Error else r.result.error
			w: cmd.Wire
			cmd.encode_error(e, &w, allocator, scratch)
			defer cmd.wire_destroy(&w)
			if w.status != .Ok {
				return failed_line(&b)
			}
			put(&b, `,"error":`, &ok)
			put(&b, string(w.bytes), &ok)
		case .Native_Failure:
			put(&b, `,"status":"`, &ok)
			put(&b, status_name(r.native), &ok)
			put(&b, `"`, &ok)
		}
		put(&b, `}`, &ok)
	}
	if !ok {
		return failed_line(&b)
	}
	return strings.to_string(b), true
}

// ---- driver arguments -------------------------------------------------------------------

Options :: struct {
	read_only: bool,
	path:      string, // borrowed from the argument list
}

Args_Error :: enum u8 {
	None,
	Duplicate_Option,
	Unknown_Option,
	Empty_Path,
	Missing_Path,
	Extra_Operand,
}

// `window-commands [--read-only] [--] PATH`. `args` excludes the program name. Reports every
// problem before any IO.
parse_args :: proc(args: []string) -> (o: Options, err: Args_Error) {
	have_path := false
	options_done := false
	for a in args {
		if !options_done && a == "--" {
			options_done = true
			continue
		}
		if !options_done && a == "--read-only" {
			if o.read_only {return {}, .Duplicate_Option}
			o.read_only = true
			continue
		}
		if !options_done && strings.has_prefix(a, "-") && len(a) > 1 {
			return {}, .Unknown_Option
		}
		if have_path {return {}, .Extra_Operand}
		if len(a) == 0 {return {}, .Empty_Path}
		o.path = a
		have_path = true
		options_done = true // strict `[--read-only] [--] PATH`: nothing may follow the path
	}
	if !have_path {return {}, .Missing_Path}
	return o, .None
}

// Splits one input line from its terminator: LF and an optional preceding CR are removed.
trim_line :: proc(line: []u8) -> []u8 {
	n := len(line)
	if n > 0 && line[n - 1] == '\n' {
		n -= 1
		if n > 0 && line[n - 1] == '\r' {n -= 1}
	}
	return line[:n]
}
