#+build darwin
// Read-only document outlines through the public odin-pdf outline operation.
//
// Boundary. This file only adapts statuses and ownership. The walk, its row, title byte, depth
// and work bounds, the one-based destination rule and UTF-8 title conversion all belong to the
// vendored package and are never repeated or relaxed here. The caller decides what a rejected
// document means, how to fall back and how to map rows to headings.
//
// Ownership. Outline_Result and Outline_Item are the vendor types under Emaki names, so a caller
// that imports only this package can read rows and release them without a vendor import. The
// caller owns an Ok result and releases it once with release_outline using the same allocator,
// which must stay alive until then. The result is independent of the Source, of caller bytes and
// of every later call: it survives overwriting the bytes, close and further outlines. Copies
// only borrow. Read items only when the status is Ok; the embedded vendor status describes a
// successful walk and has no meaning on any other result. Every failure returns a zero owner.
//
// Rows. Stable depth-first order. Title is nonempty UTF-8; depth is zero at the top level; a
// resolved destination has has_page true and a one-based page inside the document; an
// unresolved one has has_page false and page zero. A document without an outline is Ok with no
// rows.
//
// Concurrency. A live Source is walked under its cg_mu, the same lock as drawing and scanning,
// so concurrent calls and renders exclude each other. No other lock is taken. The allocator is
// used for all scratch and output memory and is independent of the Source's own storage; a
// shared allocator must be thread safe and must not call back into the locked Source.
package pdf_source

import pdf "../../vendor/odin-pdf"

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"

// One row, one result owner: the vendor types.
Outline_Item :: pdf.Outline_Item
Outline_Result :: pdf.Outline_Result

// Distinct classes of outcome. Only Ok publishes rows.
//   Invalid_Document  zero or cleared Source, bytes that are not a PDF, or a walk refusing
//                     the document
//   Locked            encrypted bytes that are not unlocked
//   Backend           the platform could not set up the document
//   Out_Of_Memory     the supplied allocator refused a request
//   Overflow          a page count or allocation size is not representable
//   Entry_Limit       more rows than the upstream row bound
//   Byte_Limit        more title bytes than the upstream aggregate bound
//   Work_Limit        the per-call work budget was exhausted
Outline_Status :: enum u8 {
	Ok,
	Invalid_Document,
	Locked,
	Backend,
	Out_Of_Memory,
	Overflow,
	Entry_Limit,
	Byte_Limit,
	Work_Limit,
}

// Budget meaning "no request": the upstream default and ceiling alone apply. A request can
// lower but never raise the bound, zero allows no positive debit.
OUTLINE_UNLIMITED :: max(u64)

// Walk status mapping, exhaustive over the vendor statuses. Ok is Ok.
@(private)
outline_walk_status :: proc "contextless" (s: pdf.Outline_Status) -> Outline_Status {
	switch s {
	case .Ok:
		return .Ok
	case .Invalid:
		return .Invalid_Document
	case .No_Memory:
		return .Out_Of_Memory
	case .Entry_Limit:
		return .Entry_Limit
	case .Byte_Limit:
		return .Byte_Limit
	case .Work_Limit:
		return .Work_Limit
	case .Overflow:
		return .Overflow
	}
	return .Invalid_Document
}

// Load status mapping for the bytes path. Ok is not a failure; the caller continues.
@(private)
outline_load_status :: proc "contextless" (s: pdf.Load_Status) -> (status: Outline_Status, proceed: bool) {
	switch s {
	case .Ok:
		return .Ok, true
	case .Invalid:
		return .Invalid_Document, false
	case .Encrypted:
		return .Locked, false
	case .No_Memory:
		return .Backend, false
	}
	return .Invalid_Document, false
}

// Shared read of an admitted document. Any non-Ok walk is released through the public
// operation, so a failure never yields a partial owner.
@(private)
outline_read :: proc(doc: pdf.Document, work_budget: u64, allocator: runtime.Allocator) -> (result: Outline_Result, status: Outline_Status) {
	walked := pdf.outline(doc, allocator, work_budget)
	status = outline_walk_status(walked.status)
	if status != .Ok {
		pdf.release_outline(&walked)
		return {}, status
	}
	return walked, .Ok
}

// Read the outline of a live Source. Safe to call from any number of threads together with the
// other Source operations; the owner stops new calls and joins users before close. A zero or
// cleared Source is Invalid_Document at any budget. work_budget lowers the upstream per-call
// work bound; OUTLINE_UNLIMITED leaves the upstream default.
outline :: proc(source: Source, work_budget := OUTLINE_UNLIMITED, allocator := context.allocator) -> (result: Outline_Result, status: Outline_Status) {
	if source.state == nil {
		return {}, .Invalid_Document
	}
	NS.scoped_autoreleasepool()
	st := state_of(source.state)
	when ODIN_TEST {
		if !sync.mutex_try_lock(&st.cg_mu) {
			intrinsics.atomic_add(&st.outline_contended, 1)
			sync.mutex_lock(&st.cg_mu)
		}
		intrinsics.atomic_add(&st.outline_entered, 1)
	} else {
		sync.mutex_lock(&st.cg_mu)
	}
	defer sync.mutex_unlock(&st.cg_mu)
	return outline_read(st.outline_doc, work_budget, allocator)
}

// Read the outline of caller bytes without creating a Source: no page geometry scan and no text
// framework. The bytes need stay stable only until return. Unlocked encrypted documents are
// admitted; locked ones are Locked. Open failures take precedence over the budget.
outline_bytes :: proc(bytes: []u8, work_budget := OUTLINE_UNLIMITED, allocator := context.allocator) -> (result: Outline_Result, status: Outline_Status) {
	if len(bytes) == 0 {
		return {}, .Invalid_Document
	}
	NS.scoped_autoreleasepool()
	doc, facts := pdf.open_bytes(bytes, {allow_unlocked_encrypted = true})
	failure, proceed := outline_load_status(facts.status)
	if !proceed {
		return {}, failure
	}
	defer pdf.close(&doc)
	return outline_read(doc, work_budget, allocator)
}

// Release rows and titles with the allocator that produced them, then clear the owner.
// Tolerates nil, a zero owner and repeated calls on the same variable.
release_outline :: proc(result: ^Outline_Result) {
	pdf.release_outline(result)
}
