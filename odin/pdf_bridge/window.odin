#+build darwin
package pdf_bridge

import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import re "../rich_editor"
import rp "../rich_paint"
import eh "../element_host"
import dec "decision"

// Owner thread only. Keep the current resolver and staged backing alive until
// activation or supersession. The initial resolver is already active at entry.
Window_Sources :: struct {
	user: rawptr,
	activate: proc(user: rawptr, epoch: u64),
	requested, failed_epoch: u64,
	last_error: Error,
	last_encode: Stats, // Snapshot of the most recent encode attempt, including failures.
	bound, busy, frozen, quarantined: bool,
}

request_source_replacement :: proc(s: ^Window_Sources) -> Error {
	if s == nil {return .Invalid}
	if !s.bound || s.frozen || s.quarantined {return .Closed}
	if s.busy {return .Busy}
	if s.requested == max(u64) {return .Overflow}
	s.requested += 1
	return .None
}

@(private)
Adapter :: struct {
	b: Bridge,
	provider: eh.Provider,
	limits: Limits,
	sources: ^Window_Sources,
	epoch: u64,
	debt: bool,
}

// The third result is independent of the optional replacement controller.
// If quarantined, completion may still reference the panel and provider.
// Keep the panel, client, sources, allocator and provider backing alive
// until process exit. An ordinary failure with false permits teardown.
run_window :: proc(p: ^re.Panel, config: window.Config, client: re.Client, provider: eh.Provider,
                   limits := DEFAULT_LIMITS, sources: ^Window_Sources = nil) -> (result: window.Result, err: re.Error, quarantined: bool) {
	bad := window.Result{failure=.Bad_Config}
	if p == nil || !p.ready || client.viewport == nil || client.media.draw == rp.routing_provider().draw ||
	   !provider_config_valid(provider,p.allocator,limits) {return bad,.Invalid,false}
	if sources != nil {
		if sources.activate == nil {return bad,.Invalid,false}
		if sources.bound || sources.quarantined || sources.busy {return bad,.Busy,false}
	}
	a,alloc_err := new(Adapter,p.allocator)
	if alloc_err != nil {return bad,.Allocation,false}
	a.provider,a.limits,a.sources,a.epoch = provider,limits,sources,1
	layer := re.Window_Layer{user=a,open=adapter_open,encode=adapter_encode,current=adapter_current,
	                         freeze=adapter_freeze,close=adapter_close}
	if sources != nil {
		sources^ = {user=sources.user,activate=sources.activate,bound=true,requested=1}
		layer.pending = adapter_pending
	}
	result,err,quarantined = re.run_layer_window(p,config,client,layer)
	if sources != nil {
		sources.bound,sources.frozen,sources.quarantined = false,true,quarantined
	}
	if !quarantined {free(a,p.allocator)}
	return
}

@(private)
editor_error :: proc(e: Error) -> re.Error {
	#partial switch e {
	case .None: return .None
	case .Invalid: return .Invalid
	case .GPU: return .GPU
	case .Busy: return .Busy
	case .Overflow: return .Overflow
	case .Out_Of_Memory: return .Allocation
	case .Stale: return .Stale
	}
	return .Paint
}

@(private)
adapter_open :: proc(user: rawptr,p: ^re.Panel,r: ^gpu.Renderer) -> re.Error {
	a := (^Adapter)(user)
	if e := init(&a.b,p,r,a.provider,p.allocator,a.limits); e != .None {return editor_error(e)}
	p.busy += 1
	defer p.busy -= 1
	return editor_error(sync(&a.b,p,1))
}

@(private)
adapter_pending :: proc(user: rawptr) -> bool {
	a := (^Adapter)(user)
	s := a.sources
	return s != nil && !s.frozen && s.requested != a.epoch && s.requested != s.failed_epoch
}

@(private)
same_document :: proc(a: ^Adapter,p: ^re.Panel) -> bool {
	keys: [dec.MAX_KEYS]eh.Key
	n,limited := panel_keys(p,keys[:])
	return !limited && dec.keys_unchanged(&a.b.dec,keys[:n])
}

@(private)
adapter_current :: proc(user: rawptr,p: ^re.Panel,t: re.Layer_Ticket) -> bool {
	a := (^Adapter)(user)
	rev,ok := dec.committed(&a.b.dec)
	return ok && ticket_current(a.sources,a.epoch,rev,t,same_document(a,p))
}

ticket_current :: proc(s: ^Window_Sources, active, committed: u64, t: re.Layer_Ticket, same_keys: bool) -> bool {
	return t.revision == committed && source_current(s,active,t.epoch) && same_keys
}

@(private)
adapter_encode :: proc(user: rawptr,p: ^re.Panel,painter: ^rp.Painter,cmd: ^gpu.Command,pass: ^gpu.Pass,
                       logical: [2]f64,fallback: rp.Media_Provider) -> re.Layer_Result {
	a := (^Adapter)(user)
	s := a.sources
	if s != nil {
		if s.failed_epoch == s.requested {return {park=true}}
		if s.busy || s.frozen {return {err=.Busy}}
	}
	rev,ok := dec.committed(&a.b.dec)
	if !ok {return {err=.Invalid}}
	if adapter_pending(a) || !same_document(a,p) {
		if rev == max(u64) {return {err=.Overflow}}
		rev += 1
	}
	f,g,diag,e := encode_impl(&a.b,p,rev,painter,cmd,pass,logical,fallback,nil,a)
	if s != nil {s.last_encode = diag}
	return {frame=f,generation=g,ticket={rev,a.epoch},err=editor_error(e),debt=a.debt,
	        park=s != nil && s.failed_epoch == s.requested}
}

@(private)
adapter_freeze :: proc(user: rawptr) {
	a := (^Adapter)(user)
	if a.sources != nil {a.sources.frozen = true}
}

@(private)
adapter_close :: proc(user: rawptr) -> re.Error {
	a := (^Adapter)(user)
	p := a.b.panel
	if p == nil {return .None}
	p.busy += 1
	defer p.busy -= 1
	return editor_error(destroy(&a.b))
}

// A newer mapping request immediately invalidates acknowledgment, including
// a request arriving between command submission and its completion.
source_current :: proc(s: ^Window_Sources, active, captured: u64) -> bool {
	return active == captured && (s == nil || s.requested == captured)
}
