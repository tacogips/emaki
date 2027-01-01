# Unsaved text survives a failure of the program

Slice `emaki-recovery` (work order W1), base `69a548ae`, designed and revised after review 2026-12-31. Line numbers are those of the base.

A program that ends for any reason leaves a copy of its unsaved work in a private directory. The next start offers it. The owner decided on a store of snapshots. There is no journal of single edits.

## 1. Evidence

What was read, measured and run for this design:

| Subject | Result |
|---|---|
| Code of all owners, Gekko's timer, close and dialog API, Bukko's `odin/draft_recovery` at `42762d2f` | read |
| Costs, section 1.2 | measured with a scratch program |
| Quint model, section 9 | 8 scenarios pass. 10,000 random runs of 30 steps keep `safe` |
| Model without the lock | `lostTest` reaches the lost record, `lockTest` fails |
| Exhaustive check of `safe` | **open**: `raven quint verify` was stopped after 170 s without a verdict |
| Native store, keeper and editor integrations | implementation and focused evidence in section 17 |

The 10,000 random runs did not find the race in the model without the lock. Only the written scenarios do. Therefore the scenarios are required checks and the random runs are not evidence about the lock.

### 1.1 Current gap

| Owner | What happens today | Place |
|---|---|---|
| All | No copy of unsaved text exists. `odin/diagram_watch/recovery.odin` is about watched libraries | |
| Code editor program | Its hooks have no `close_request`. Closing with changes asks nothing and loses them. Cmd-Q ends in AppKit's `exit(0)` | `odin/mac/main.odin:224`, `vendor/gekko/window/close_request.odin:153`, `:169` |
| | A host failure closes the window. The changed engine is destroyed afterwards | `odin/mac/host.odin:194`, `main.odin`, end of `run_window` |
| `file_window` | Close, New and Open ask. A crash loses everything. Marked text exists only in the AppKit control | `odin/file_window/host_darwin.odin:591`, `:633` |
| Drawing | The user's close asks. `fail` closes without the question | `odin/drawing_window/host.odin:200` |
| Diagram | No `close_request`. Close, Quit and `fail` lose the changes. A refused save is shown and nothing is kept | `odin/diagram_window/run.odin:241`, `host.odin:227`, `:1062` |
| Workspace | Has no save. Every end loses Code, Rich and the Stream draft | `odin/workspace_host/native.odin:440` |
| | `close_fatal` ends with `os.exit(70)` from many places in `workspace_close` | `native.odin:291` |

Bukko's store compares the stamp of a record in `keep_editor` and renames later in `write_file`, with nothing held between the two (`editor_darwin.odin`, `store_darwin.odin`). Two processes can both pass the comparison. The second rename then removes the record of the first, and both report success. This is Astra's race, and `lostTest` in the model.

### 1.2 Costs

Best and worst of 8 to 15 runs in milliseconds, on the build volume (an external SSD), on a machine that was not reserved for the measurement. "Worst" includes first-touch page faults.

| Work | `-o:none` best / worst | `-o:speed` best / worst |
|---|---|---|
| Copy 1 MiB of text | 0.04 / 0.20 | 0.02 / 0.12 |
| Copy 16 MiB of text | 0.77 / 2.7 | 0.44 / 1.6 |
| Copy a Rich text of 1 MiB with 2,000 spans | 0.03 / 20 | 0.03 / 0.08 |
| Encode the same Rich text | 24 / 112 | 3.7 / 7.7 |
| Encode a drawing of 1.4 MiB | 1262 / 4521 | 79 / 303 |
| Serialize a diagram of 0.9 MiB | 129 / 164 | 17 / 50 |
| Clone that diagram | 6.9 / 23 | 1.4 / 3.1 |
| SHA-256 of 1 MiB | 3.1 / 22 | 0.7 / 0.7 |
| Write and `fsync` 1 MiB | 0.6 / 1.1 | 0.6 / 1.4 |
| Convert the whole text of an `NSString` to UTF-8, 1 MiB of ASCII | 0.13 / 0.36 | not measured |
| The same, 1 MiB of Japanese | 2.0 / 17 | not measured |

Consequences:

- The main thread only copies. Encoding, hashing and writing run on one worker thread.
- Rich copies its store and text on the main thread and encodes on the worker.
- Drawing and diagram already produce their complete bytes on the main thread after every change, for the dirty check (`doc_dirty`, `odin/drawing_window/host.odin:476`; `canon_equal`, `odin/diagram_window/host.odin:649`). The drawing window copies those bytes. The diagram hosts clone the working document, including the open label, for encoding on the worker.
- `file_window` must not convert the whole control during a composition. Section 7.4 converts only the changed range.
- That existing dirty check stalls a frame for a large document. It is older than this slice and stays open (section 12).

## 2. User journey

1. The user types. Nothing is visible. At most 2 seconds later a copy exists.
2. The program is killed, fails, or is closed with changes.
3. The next start opens the file as it is on disk. After the window appears, one question is asked:

   > **Unsaved changes were found**
   > They were kept on 31 December at 14:03. *The file has changed since then.*
   > `Restore`  `Discard`  `Later`

   - **Restore** shows the kept content as a changed document. The file is not written. Undo leads back to the content of the file in the text and diagram editors.
   - **Discard** removes this copy.
   - **Later**, also Escape, keeps the copy. The next opening asks again.
4. Work without a file is offered in one notice per program start: "Unsaved work without a file was found", with the number of copies. Restore opens the newest copy for each place that can show one. The others stay for the next start. Discard removes all copies counted in the notice.
5. If a copy cannot be written, the title or status line says "Recovery copy not kept: *reason*". Editing goes on and the write is tried again.
6. If the user closes while the copy cannot be written, a question appears: `Try Again`, `Close Anyway`, `Keep Editing`. Return selects the first, Escape the last.

Closing the code editor, the diagram or the workspace with changes still asks nothing when the copy was kept. The next start offers it. The drawing window and `file_window` keep their existing question, and Discard there removes the copy.

Dialogs come from `vendor/gekko/dialogs`. `choose` returns `Unavailable` while activation is prohibited, which holds for an unbundled program before `window.run`. So the question is asked from the first recovery tick of a live window, never before the window and never inside a hook. `Unavailable` and every error count as Later.

## 3. Invariants

| Name | Statement |
|---|---|
| K1 | While the program runs and the disk accepts writes, a changed owner has a record that is at most 2 seconds old, also during continuous typing. Claimed for bodies up to 16 MiB in the optimized build |
| K2 | No end that the program controls loses a changed body silently: the body is in a record, or the failure was shown, or the user chose Discard |
| K3 | A record disappears only after a committed save of the same document state or a later one, on Discard, or because its body equals the stored content |
| P1 | A body that `keep` reported as kept is in a record until its own owner supersedes or drops it |
| P2 | No program replaces or removes a record that another program changed since it read it |
| P3 | A record whose program still runs is never offered |
| R1 | Restore writes neither the user's file nor the record |
| C1 | Taking a snapshot never ends, commits or changes a composition |
| S1 | A failure of recovery never ends the program and never blocks an edit or a save |
| M1 | Messages, file names and logs contain no text, title, file name or path of the user |

K1 follows from numbers: a snapshot at most every 750 ms per owner, a tick every 200 ms, at most five owners and at least one snapshot per tick. The worst wait is 750 + 5 x 200 = 1,750 ms. 250 ms remain for encoding, hashing and writing.

## 4. Packages

```
odin/recovery        store, keeper, model      core and base only
odin/recovery_host   timer, questions, place   recovery + vendor/gekko/{window,dialogs}
   ^ odin/mac, odin/drawing_window, odin/diagram_window, odin/workspace_host
   ^ examples/file_window -> odin/file_window -> odin/recovery
```

- `odin/recovery` knows no Emaki document type, no default directory and no window. Its body is bytes. Bukko can use it with its own kinds and its own directory.
- `odin/recovery_host` shares timer, wording and failure handling. The file window example owns its guard and passes an open keeper and plain callbacks to `odin/file_window`. The file window services recovery from its existing event pump and unbinds the owner before the session is destroyed.
- Both files that bind system calls are Darwin only. `flock` and `renameatx_np` are file system calls, not framework bindings, and Bukko's store already declares the second in the same way. No new AppKit or Metal binding is added anywhere.

## 5. `odin/recovery`

### 5.1 The directory

`<base>/<below>`; the hosts use the resolved `$HOME` and `Library/Application Support/Emaki/recovery`. Missing directories below home are created with mode 0700.

| Name | Content |
|---|---|
| `lock` | Empty. `flock` on it serialises publication, removal and lease work of the directory |
| `live-<16 hex>` | Empty lease of one open store. Its owner holds `flock` on it until it closes or dies |
| `rec-<16 hex of document>-<16 hex random>` | One record |
| `tmp-<16 hex of lease>-<16 hex random>` | A record that is being written |

Rules:

- `base` must exist and is trusted. Each component of `below` is created with `mkdirat` 0700 and opened with `openat(DIRECTORY, NOFOLLOW, CLOEXEC)`. Every one must belong to this user and must not be writable by others. The last must be exactly 0700. Otherwise `.Unsafe`.
- Files are created with `CREAT|EXCL|NOFOLLOW|CLOEXEC` and `fchmod` 0600. A file is read only if it is regular, has one link, belongs to this user, has mode 0600 and a size within the limits.
- `flock` conflicts between two open file descriptions, also inside one process. So two `Store` values in one test process behave like two programs, and the own lease counts as running without a special case.
- The kernel releases `flock` when a process dies, also by `kill -9`. No PID and no age is used.

### 5.2 A record

```
RECOVERY 1 <64 hex>\n          SHA-256 of all bytes after this line; this is the stamp
{header JSON}\n                 at most 4096 bytes
committed bytes, then marked bytes
```

Header fields: `kind`, `document` (64 hex), `untitled`, `base` (64 hex, SHA-256 of the file's bytes, zeros when untitled), `lease` (16 hex), `nonce` (16 hex, random per publication), `generation`, `saved_at` (Unix seconds), `committed` and `marked` (byte counts), `mark_from`, `mark_to`.

- `document` is the SHA-256 of the resolved absolute path, or of 32 random bytes for untitled work. The path itself is stored nowhere.
- The nonce makes every stamp unique, so comparing the first line is enough to see a change.
- An empty body is valid. `committed + marked` must equal the rest of the file exactly.
- Bytes are kept as given and are not checked for UTF-8.

Limits: `BODY_MAX` 256 MiB (the largest document of any host), `RECORDS_MAX` 64, `TOTAL_MAX` 1 GiB, `SCAN_MAX` 512 directory entries. Reaching one gives `.Full` or `.Large`. No record is ever evicted to make room.

### 5.3 Publication

`publish_begin`:

1. Encode the record and write it to a new `tmp-` file. `fsync` and close it. No lock is held.
2. Take the lock with `LOCK_EX|LOCK_NB`, every 5 ms for at most 500 ms. Then `.Busy`.
3. With a ref: read the first line of the record it names. If the stamp equals `ref.stamp`, that name is the target. If the record is missing, unreadable or has another stamp, it is left alone and there is no target.
4. Without a target: check the limits and choose a new random name.

`publish_end`:

5. Rename onto the target with `renameat`, or onto the new name with `renameatx_np(RENAME_EXCL)`. An existing new name gets another random name, at most 8 times.
6. `fsync` the directory, release the lock and only then set the ref.
7. Every failure removes the temporary file, releases the lock and leaves the ref unchanged. If only the directory `fsync` fails, the record exists: the ref is set and the result is `.Io`.

Removal takes the same lock and compares the same stamp. A record with another stamp stays, and the result is `.Changed`.

### 5.4 Leases

- `open` takes the lock, creates its lease, takes `flock` on it, sweeps, and releases the lock.
- A lease is running if its file exists and `flock(LOCK_SH|LOCK_NB)` on a fresh descriptor is refused. A missing lease file means that the program ended.
- The sweep removes `live-` files that are not running and `tmp-` files whose lease is not running. It never removes a record.
- `list`, `read` for an offer, `drop` and the sweep test leases only under the lock, so a program that is just starting cannot be mistaken for a dead one.

### 5.5 Public API of the store

```odin
package recovery // store.odin, codec.odin (portable), files_darwin.odin

Digest :: [32]u8
Error :: enum u8 {None, Invalid, Root, Unsafe, Absent, Busy, Changed, Full, Large, Corrupt, Io, Memory}

BODY_MAX, HEADER_MAX, RECORDS_MAX, TOTAL_MAX, SCAN_MAX :: ... // section 5.2

// kind: 1 to 16 bytes of [a-z-]. The package gives it no meaning.
Key :: struct {kind: string, document: Digest, untitled: bool}

// Borrowed for the call. marked replaces committed[mark_from:mark_to]. The range is in the
// COMMITTED text, never in a preview that already contains the mark, and
// 0 <= mark_from <= mark_to <= len(committed) for plain text.
// The store cannot tell a plain body from a structured one, so it refuses only a negative or
// reversed range; effective_text refuses one beyond the text. Without a mark: "", 0, 0.
// For a structured body the offsets are in the owner's text, not in the bytes of `committed`.
Content :: struct {
	committed, marked:  string,
	mark_from, mark_to: int,
	generation:         u64,
	base:               Digest,
}

// A record this store wrote or adopted. Zero: none.
Ref :: struct {name: [40]u8, len: int, stamp: Digest}

Record :: struct { // record_destroy
	ref:                Ref,
	kind:               string,
	document, base:     Digest,
	untitled:           bool,
	generation:         u64,
	saved_at:           i64,
	committed, marked:  string,
	mark_from, mark_to: int,
	allocator:          runtime.Allocator,
}

Found :: struct { // found_destroy
	records:   []Record, // newest first by saved_at, then by name; at most `limit`
	total:     int, // matching records of ended programs
	damaged:   int, // matching names that fail a check; left alone
	allocator: runtime.Allocator,
}

Store :: struct {...} // address stable; not safe for two threads

open    :: proc(s: ^Store, base, below: string, allocator := context.allocator) -> Error
close   :: proc(s: ^Store) // removes its lease
abandon :: proc(s: ^Store) // closes descriptors only, as a killed process would

document_of_path :: proc(path: string) -> (Digest, bool) // realpath, then SHA-256
document_random  :: proc() -> Digest
digest           :: proc(bytes: string) -> Digest

Publication :: struct {...} // held lock and temporary file
publish_begin :: proc(s: ^Store, key: Key, c: Content, ref: Ref) -> (Publication, Error)
publish_end   :: proc(s: ^Store, p: ^Publication, ref: ^Ref, commit := true) -> Error
keep          :: proc(s: ^Store, key: Key, c: Content, ref: ^Ref) -> Error // both steps

drop :: proc(s: ^Store, ref: ^Ref) -> Error // clears ref unless .Busy or .Io
// document nil: every untitled record of the kind. Never returns records of a running program.
find :: proc(s: ^Store, kind: string, document: Maybe(Digest), limit: int, allocator := context.allocator) -> (Found, Error)

record_destroy :: proc(r: ^Record)
found_destroy  :: proc(f: ^Found)
// committed with the marked bytes in place. For bodies that are plain text.
effective_text :: proc(r: ^Record, allocator := context.allocator) -> (string, Error)
error_text     :: proc(e: Error) -> string // static, says nothing about the document
```

`publish_begin` and `publish_end` are public because the replay and the two-process tests need the point between them. Hosts call neither.

Test seams, only `when ODIN_TEST`: `test_fault: enum {None, Open, Write, No_Space, Sync, Rename, Dir_Sync, Remove}`, thread local, and `Keeper.fault` that the worker copies into it before each job.

### 5.6 The keeper

One keeper per program. The main thread takes snapshots, one worker thread does everything else.

```odin
// keeper.odin
INTERVAL_NS :: 750 * 1_000_000
TICK_NS     :: 200 * 1_000_000
OWNERS_MAX  :: 8

// Owned by whoever holds it. Allocations use the keeper's allocator.
Snapshot :: struct {
	generation:         u64,
	committed:          string, // owned; unused when encode is set
	marked:             string, // owned
	mark_from, mark_to: int,
	// Set for a body that must be encoded. The worker calls encode once, then release once.
	// A discarded snapshot gets release only. Neither may touch the owner.
	data:    rawptr,
	encode:  proc(data: rawptr, allocator: runtime.Allocator) -> (body: string, ok: bool),
	release: proc(data: rawptr, allocator: runtime.Allocator),
}
Capture :: enum u8 {Ready, Later, Failed} // Later: the owner is in the middle of a change

Owner :: struct {
	user:       rawptr, // lifetime: until owner_unbind or keeper_close returns
	generation: proc(user: rawptr) -> u64, // changes with committed AND with marked text
	capture:    proc(user: rawptr, out: ^Snapshot, allocator: runtime.Allocator) -> Capture,
}
Owner_Id :: distinct int // 0: none
Status   :: enum u8 {Off, Clean, Pending, Kept, Failed}

Keeper :: struct {...} // address stable while open

// Never fails the caller. Without a usable directory every owner reports Failed and the
// worker tries to open the store again with each job.
keeper_open  :: proc(k: ^Keeper, base, below: string, allocator := context.allocator) -> Error
keeper_close :: proc(k: ^Keeper) // finishes queued work, joins the worker, closes the store

// file: the bytes on disk, "" when untitled. stored: the body that means "no changes".
owner_bind   :: proc(k: ^Keeper, o: Owner, key: Key, file: string, stored: Snapshot) -> Owner_Id
owner_unbind :: proc(k: ^Keeper, id: Owner_Id) // keeps the record
owner_saved  :: proc(k: ^Keeper, id: Owner_Id, key: Key, file: string, stored: Snapshot)
owner_discard:: proc(k: ^Keeper, id: Owner_Id) // drops the record; later changes are kept again
owner_adopt  :: proc(k: ^Keeper, id: Owner_Id, r: ^Record) // after Restore; keeps r.base
owner_status :: proc(k: ^Keeper, id: Owner_Id) -> (Status, Error)

tick  :: proc(k: ^Keeper, now_ns: i64) // main thread
flush :: proc(k: ^Keeper, wait_ns: i64) -> Error // snapshots everything that is not kept, then waits
seal  :: proc(k: ^Keeper) // no snapshot after this; queued work still runs
offer :: proc(k: ^Keeper, kind: string, document: Maybe(Digest), limit: int, allocator := context.allocator) -> (Found, Error)
drop_record :: proc(k: ^Keeper, r: ^Record) -> Error // Discard in an offer
```

Behaviour:

- `tick` compares generations. For each owner, in rotating order: changed since its last snapshot, no job of it queued, and 750 ms since that snapshot began. Then it takes one. It stops after the first snapshot that ends later than 1 ms after the start of the tick.
- The worker encodes, then hashes the effective content. With no marked text and a body equal to `stored`, it drops the record. Otherwise it calls `keep`.
- Jobs run in order. `owner_saved` and `owner_discard` first cancel the queued keeps of that owner. A keep that already runs finishes before the drop runs.
- After a failure the owner is `Failed` and the same generation is tried again at the normal interval. Success clears it.
- A failed drop is repeated by the worker at the normal interval until it succeeds or the record has changed.
- `flush` takes a snapshot of every owner whose current generation is not `Kept` or `Clean`. If all are kept it does nothing. `.Later` from an owner counts as `.Busy`. It returns the first error, or `.Busy` when the wait ends.
- `stored` and `file` are copied by the keeper. Their digests are computed on the worker. `stored` transfers ownership of the snapshot.
- The worker is started with `thread.create_and_start_with_poly_data`; its argument is the keeper pointer. `// lifetime:` the keeper outlives the thread because `keeper_close` joins it. If the thread cannot start, `keeper_open` returns `.Memory` and all owners report `Failed`.
- The queue is a mutex and a condition variable around a fixed array of `2 * OWNERS_MAX` jobs. The store is used under a second mutex, because `offer` and `drop_record` run on the main thread.
- The allocator must be safe for several threads. The worker frees its temporary allocator after each job.

## 6. `odin/recovery_host`

```odin
package recovery_host // host_darwin.odin, words.odin

KIND_TEXT :: "text"; KIND_RICH :: "rich"; KIND_STREAM :: "stream"
KIND_DIAGRAM :: "diagram"; KIND_DRAWING :: "drawing"

Question :: enum u8 {Changed_File, Untitled, Not_Kept}
Answer   :: enum u8 {Later, Restore, Discard, Try_Again, Close_Anyway, Keep_Editing}
Facts    :: struct {saved_at: i64, count, damaged: int, file_changed: bool, reason: recovery.Error}
Ask      :: proc(user: rawptr, q: Question, f: Facts) -> Answer

// Zero value: recovery is off, no directory is touched and no timer starts.
Config :: struct {base, below: string, ask: Ask, user: rawptr} // nil ask: Gekko's dialog
user_config :: proc(buf: []u8) -> (Config, bool) // from $HOME; below = "Emaki/recovery"

Guard :: struct {
	keeper: recovery.Keeper,
	timer:  window.Service_Timer,
	...
}
Step :: proc(user: rawptr, now_ns: i64) // one turn on the main thread

guard_open  :: proc(g: ^Guard, cfg: Config, allocator := context.allocator) // off with a zero cfg
guard_on    :: proc(g: ^Guard) -> bool
guard_start :: proc(g: ^Guard, step: Step, user: rawptr) -> bool // the 200 ms timer
guard_stop  :: proc(g: ^Guard) // from a close hook: timer_invalidate, then timer_release
guard_held  :: proc(g: ^Guard) -> bool // the timer is still owned
guard_close :: proc(g: ^Guard) -> bool // outside every tick: timer_release again, then keeper_close

// Before an end that can still be refused. Asks when the copy cannot be kept.
may_close :: proc(g: ^Guard) -> bool
// Before an end that cannot be refused. Flushes once, seals, reports a failure on stderr.
end       :: proc(g: ^Guard)
note      :: proc(g: ^Guard) -> (text: string, changed: bool) // status line; "" when all is well
ask       :: proc(g: ^Guard, q: Question, f: Facts) -> Answer

text_snapshot :: proc(text, marked: string, from, to: int, generation: u64, allocator: runtime.Allocator) -> (recovery.Snapshot, bool)
```

- `may_close` flushes with a wait of 2 s. `Try Again` repeats, `Close Anyway` gives true, everything else false. If the dialog is unavailable it gives true after a line on stderr, so a program can always be closed.
- `end` waits at most 5 s. A second call does nothing if the first kept everything, and tries once more otherwise. Because it seals, a composition that teardown cancels afterwards cannot replace the record that still holds its marked text.
- `guard_stop` invalidates and releases, like `service_retire` (`odin/workspace_host/schedule.odin:51`). The release succeeds in every close hook: Gekko runs the hook from `window_cleanup` (`vendor/gekko/window/session.odin:791`) after the loop has returned and only when no callback is active. If it is refused with `.Busy` because the guard's tick is on the stack, the timer stays owned at the same address. `guard_close` releases it later. If that also fails, it returns false, does not close the keeper, and the host pins its memory as it does for its own timer.
- `guard_stop` does not touch the keeper. Its worker may still be writing what `end` queued.
- If `guard_start` fails, the note says that no copies are kept. The program runs on.
- During a question the guard's own tick does nothing.

## 7. The owners

`generation` below is the value given to the keeper. It must change when only the marked text changes. Hosts that lack one combined counter keep a `recovery_generation: u64` and increase it when the pair of source values differs from the last pair seen.

| Owner | Kind and key | Generation from | Committed text | Marked text | Stored content |
|---|---|---|---|---|---|
| Code editor program | text; path or untitled | `engine_revision`, composing flag, mark range | engine text with `[rb.base, rb.end)` replaced by `rb.orig` while composing | engine mark within the rollback span | `engine_clean_baseline` |
| `file_window` | text; root + `/` + `session_path`, or untitled | `session_generation`, `engine_revision`, a new counter of `storage_edited_imp` | engine text, with its BOM | the control's characters that are not yet in the engine, section 7.4 | `engine_clean_baseline` |
| Drawing | drawing; path or untitled for the demo | new `h.recovery_gen`, raised by every dirty check | the bytes made by the dirty check | none | `h.doc.canon` |
| Diagram | diagram; path | document generation and open label stamp | owned document with the typed label, encoded on the worker | none | `h.canon` |
| Workspace Code | text; path when opened from FILE, else untitled | `engine_revision(&b.eng)`, `b.ime.projection` | text of `b.eng` | the session's marked bytes, with the replaced range of `b.eng`, section 7.4 | the seed |
| Workspace Rich | rich; untitled | `content_stamp` | `p.cmds` and the changed canvases of `p.blocks`, copied, encoded on the worker | `p.preview` text of `p.comp.ins`; replaces `p.comp.orig` in the text of `p.cmds` | encoding of the panel after init |
| Workspace Stream | stream; untitled | new `controller_recovery` counters, section 7.4 | `controller_draft` | `c.preedit`; replaces `[c.mark_from, c.mark_to)` | empty |
| Workspace Draw | drawing; untitled | drawing revision and camera | owned canvas, encoded on the worker | none | opening canvas |
| Workspace Diagram | diagram; untitled | document generation and open label stamp | owned document with the typed label, encoded on the worker | none | opening diagram |

Notes:

- The code editor program is the only owner whose engine contains the marked text. Its capture must rebuild the committed text.
- Drawing: `host_after` runs the dirty check on a camera change without raising `h.lc.gen` (`odin/drawing_window/host.odin:475`), and the camera is part of the saved bytes. Hence the own counter. Put the check and the counter in one new `host_dirty(h)` and use it at every place in `host.odin` that calls `doc_dirty`.
- Rich keeps edited drawings outside `p.cmds`. The workspace attaches editable blocks (`odin/workspace_host/rich_tools.odin:46`). A stroke then changes `p.blocks.canvases` only, and `save_document` calls `blocks_to_json` for it (`odin/rich_editor/panel.odin:322`). A copy of `p.cmds` alone would lose the stroke.
- For the Rich copy: `rich.store_clone`, `strings.clone` of the text, and `drawing.canvas_restore` for each canvas that belongs in the result. The worker builds a `rich_codec.Doc_View` from it.
  - `odin/rich_commands/persist.odin` gets `snapshot_make(c, canvases, ...)`, `snapshot_encode` and `snapshot_destroy`. `to_json` uses the same view builder, so there is one encoder path.
  - `odin/rich_editor` gets `recovery_snapshot(p, ...)`. It takes the merged canvas rows from a procedure extracted from `blocks_to_json`, with the camera `c.saved` of each changed canvas. It works while a composition is active, which `save_document` refuses, and gives `.Later` while `p.busy != 0`. A stroke whose button is still down is not in the document and not in the copy.
  - `p.generation` also changes with scrolling. That costs a copy, and the worker then finds an equal body.
- An unchanged generation costs one comparison. An equal body after a generation change is not written again: the keeper compares its digest with the one last kept.
- Text in open inline editors of a diagram (a label that is being typed) is not in the document. It is left open in section 12.
- `Submit` empties the Stream draft. The body then equals the stored content and the record goes.

### 7.1 Ends

`end` is called first in each `close` hook, before a timer, input method, session or renderer is touched.

| End | Handling |
|---|---|
| User closes the window | `close_request` with `.Window`: `may_close` gives Allow or Refuse. New for code editor, diagram and workspace. Drawing and `file_window` ask their own question first |
| Quit | The same hook with `.Quit`. Allow only after `may_close`, because AppKit then exits without `host_close`. Drawing keeps its rule to refuse and close in order |
| Host failure | Every `fail` reaches the `close` hook. `end` runs there |
| Refused or failed save | The record stays. The next tick takes a snapshot without waiting for the interval |
| `os.exit(70)` in the workspace | `end` is the first statement of `close` (`workspace.odin:514`) and of `workspace_close` (`native.odin:296`), before the first `close_fatal` |
| `file_window` ends by a stopped loop | `window_run` calls `end` after its loop |
| `kill -9`, power loss of the process, an assertion | The last record, at most 2 s old |
| SIGTERM | As `kill -9`. Section 11 |

`workspace_close` checks Gekko's identity before it trusts any pointer. `end` reads only the panes in `ws.boxes` that are initialized and not destroyed. It uses neither `w` nor `native`.

### 7.2 Save, Discard and other documents

- **Save**: after the committed save and the new clean baseline, call `owner_saved` with the key of the saved path and the new bytes. Places: `do_save` (`odin/mac/commands.odin:411`), `.None` in both `host_save` (`odin/drawing_window/host.odin:1048`, `odin/diagram_window/host.odin:1101`), a successful Save or Save As in `file_window`. An uncertain save (`.Post_Rename`) is not a committed save and keeps the record.
- **Discard**: `host_run_decision` with `.Discard`; in `file_window` an accepted `confirm_discard` that ends in an approved close, a New or an Open.
- **`file_window` New and Open** replace the document: discard if the user accepted, then `owner_unbind`, then `owner_bind` for the new one. The offer for a newly opened file follows on the next tick.

### 7.3 Offer and Restore

On the first tick with a live window, and in `file_window` after each Open:

1. `offer` for the document. A record whose effective content equals the current content is removed without a question.
2. If the document has been changed since it was opened, nothing is asked. The status line says that a copy exists and will be offered at the next opening.
3. Ask with `file_changed = record.base != digest(file bytes)`. Only the newest record is offered. The number of others is in the text.
4. Restore, then `owner_adopt`. Adoption takes over ref and base. It writes nothing. The next change replaces the record under this program's lease. Until then another program may restore it too. The first to publish takes the record, and the other writes a new one (`raceTest`).
5. If restoring fails, the document stays as it was, the record stays, and the status line says so.

Marked text becomes ordinary text at its recorded place. It is never shown as an unfinished composition.

How each owner applies a restored body:

| Owner | Step |
|---|---|
| Code editor, workspace Code | `engine_apply_edit` over the whole text as one recorded edit. The clean baseline stays the file's content, so the save still notices outside changes |
| `file_window` | The same on `session_engine`, then `session_sync` and `project(w, true)` |
| Drawing | New `doc_adopt(doc, body)`: open the body with `doc_open_bytes` as a second `Doc`. On success exchange `env`, `has_env`, `live`, `live_count`, `ctrl`, `ctrl_ready`. `raw`, `canon` and `writable` stay. Destroy the second. The controller points into the heap array `live`, not into `Doc`. Undo starts empty |
| Diagram | Parse, run `edit.catalog_validate_doc`, then new `edit.replace_document(s, full) -> Status`. It uses the commit steps of `apply_batch` (`rev_new`, push to undo, clear redo, generation + 1), so it is one undo step and changes nothing on failure. Then the usual `host_after` |
| Workspace Rich | `load_document` with the merged document, section 7.5 |
| Workspace Stream | New `controller_restore`, section 7.5. `controller_replace` does nothing without focus |

### 7.4 Where marked text lies

A mark is stored with the range that it replaces in the committed text. Most sources give the range in the preview, where it ends after the mark. That range must not be stored: it exceeds the committed text when the user composes at the end, and it deletes text after the caret elsewhere.

| Owner | Range in the committed text |
|---|---|
| Code editor program | Translate the engine mark into the rebuilt text by matching its prefix and suffix against the original rollback span. If AppKit retargeted across an earlier mark, keep the exact whole rollback replacement. |
| Workspace Rich | `p.comp.orig`. It is already in committed coordinates |
| Workspace Stream | `[c.mark_from, c.mark_to)`. `controller_mark_range` returns preview coordinates (`odin/composer/controller.odin:220`) and stays as it is for its callers |
| Workspace Code | New `code_ime.unsettled(b) -> (mark: string, from, to: int, ok: bool)`, below |
| `file_window` | The pending edit of the control, below |

**Stream.** `controller_code_engine` returns nil without focus or with a mark (`controller.odin:92`), so it cannot serve the capture. Add to `odin/composer/controller.odin`:

```odin
// A borrowed read of the draft and its unfinished mark, independent of focus. The strings
// expire at the next mutation. from and to are in committed.
Recovery_View :: struct {committed, marked: string, from, to: uint, revision, mark_serial: u64}
controller_recovery :: proc(c: ^Controller) -> Recovery_View
```

`revision` is that of `c.engines[c.engine_index]`. `engine_clone` copies the revision and the clearing edit of a submit raises it, so it also grows across a submit. `mark_serial` is a new counter. `controller_set_marked` raises it on success and `controller_cancel_preedit` when it removes a mark. It is needed because a new mark can have the length of the old one.

**Workspace Code.** The session's `mark_lo` and `mark_hi` are positions in the preview. The committed engine is unchanged while the mark exists. `unsettled` computes `from = mark_lo` and `to = len(base) - (len(live) - mark_hi)`. It accepts them only if `from <= to`, `base[:from] == live[:from]` and `base[to:] == live[mark_hi:]`. An input method may move the mark with an explicit replacement range, and then the old mark is ordinary text in the preview but not in the engine. In that case it returns the result of the existing `replacement(base, live)`. Both forms reproduce the visible text exactly.

**`file_window`.** `markedRange` is in UTF-16 units of the control after the replacement, and the control does not contain the BOM. It is not used for the range. `sync_text` does not run while a mark exists, and `w.edit` keeps collecting the edits since the last sync (`host_darwin.odin:518`). It therefore names both sides: `start` and `old_units` in the engine's shown text, `start` and `new_units` in the control. So:

1. No pending edit: there is no marked text. An input method that only marks existing characters changes nothing.
2. A known pending edit: `marked` is the UTF-8 form of the control's `[start, start + new_units)`. `mark_from` and `mark_to` are 3 with a BOM, else 0, plus the bytes that the existing index gives for `start` and `start + old_units`. Move both ends to scalar boundaries as `sync_range` does. Extract those steps from `sync_range` into one helper that changes neither the engine nor `w.edit`, and use it in both.
3. An unknown edit, or an index that is not valid: convert the whole control and use `change_between` against the shown text. This is the rare path and can take longer than 2 ms (section 1.2). Count it in `w.work`.

The part is the text that the engine does not have yet. With one composition this is the marked text. If AppKit widened the edit, unchanged neighbours are in both the part and the replaced range, and the result is still exact. If the characters have no UTF-8 form, the capture gives `.Later`.

This differs from the review's proposal to derive the range from the text before and after `markedRange`. That is correct for the range but converts the whole control at every snapshot, 2 to 17 ms for 1 MiB of Japanese text. Step 3 keeps that method as the fallback.

### 7.5 Restore in the workspace

The workspace keeps each selected recovery record until the pane can be replaced safely. Restore waits for any active input and for the keeper to confirm that the pane's current content is stored or in a recovery record. The host detaches the text client only when a Restore can run. After detaching, it checks readiness again before replacing the document. Restore can cover all five panes without taking focus. See [the workspace recovery follow-up](emaki-recovery-gaps.md).

- **Code**: `engine_apply_edit` on `b.eng`, which has no focus gate. The next `code_attach` or `code_resync` brings the input session up to date.
- **Stream**: add to `odin/composer/controller.odin`:

  ```odin
  // Replaces the whole Code draft as one recorded edit, with or without focus. Refuses
  // (false, .Invalid_Data) for a Rich controller or while a mark exists. Focus is unchanged.
  controller_restore :: proc(c: ^Controller, text: string) -> (bool, Edit_Error)
  ```

  Afterwards call `cn.embedded_reveal(&b.stream.adapter)`. While `adapter.busy` is set, the body stays pending. The focus gate of `controller_replace` stays, because late input must not reach an unfocused pane.
- **Rich**: `dispatch` ignores `.Insert` without focus (`odin/rich_editor/dispatch.odin:45`), and `rc.edit` on `p.cmds` would leave the panel's layout and blocks stale. So the panel is never edited here. With marked text, first merge outside the panel: `rc.init` a temporary `Rich_Commands`, `rc.load_json` the committed body, `rc.replace_ime(..., .Commit)` the marked text over the range converted with `rc.bytes_range_to_utf16`, as `commit_payload` does, then `rc.to_json`. Then `load_document` the result once. Without marked text, load the committed body directly. `load_document` has no focus gate, reloads the blocks and raises the generation. Every failure happens before it changes the panel. It refuses with `.Busy` only while the panel is busy or composing: the workspace never raises `p.adapters`. `.Busy` leaves the body pending. Undo starts empty.

After each success damage the host with `sw.host_damage`, set `ws.access_dirty` and call `owner_adopt`. An error other than busy drops the pending body, leaves pane and record as they are, and sets the status line.

## 8. Failure paths

| Failure | Result |
|---|---|
| `$HOME` missing, directory cannot be created, unsafe mode or owner, symbolic link | Status "not kept", tried again with every job |
| Disk full, write or sync error | Temporary file removed, old record untouched, status, tried again |
| Lock held for more than 500 ms | `.Busy`, status, tried again |
| 64 records or 1 GiB | `.Full`, status. A replacement of the own record is still allowed when the total stays within the limit |
| Body above 256 MiB | `.Large`, status |
| Allocation fails in a snapshot | Partial copies freed, `Failed`, tried again |
| Record changed, truncated, wrong checksum, unknown version | Not offered, not removed, counted in `damaged`. The status line says that a copy could not be read |
| Other program replaced or removed our record | It is left alone. A new record is written |
| Worker blocked at the end | `end` gives up after 5 s and writes one line to stderr. `keeper_close` joins, so a stuck disk call can hold the process, as a save would |

## 9. Model and proofs

**Lean: none.** There is no arithmetic beyond three additions of constants. K1 is a sum in section 3 and a test with a fake clock.

**Quint: `odin/recovery/recovery.qnt`.** The workspace follow-up adds five waiting Restore scenarios and replays the production replacement rule. It brings the total to 13 scenarios. It covers two programs, one shared document, generations, compare and publish under the lock, refused publication, save, Discard, crash, controlled end, start, Restore and Discard of an offer. The start state contains the record of a killed program, so both programs can restore it. `owed` is the set of bodies that were reported as kept and not yet superseded.

What it must establish: P1, P2, P3, K2 and R1 of section 3, with the scenarios below. What it leaves out: time, bytes, several documents, disk limits and the worker's queue. Those have ordinary tests.

The implementation uses the checked draft with the shared store-lock guard on start and restore. The refusal scenarios assert the same admission predicates and produce complete replay states.

```quint
module recovery {
  // Two programs edit the same document and share one directory.
  // A body is a number: 0 is the stored content, every edit makes a new one.
  type Row = { body: int, lease: int, stamp: int }
  type Proc = {
    live: bool, lease: int, buf: int, stored: int, done: int,
    ref: int, stamp: int, phase: str, job: int, target: int, failed: bool,
  }
  type State = {
    recs: int -> Row, procs: int -> Proc, lock: int,
    nextBody: int, nextLease: int, nextName: int, nextStamp: int,
    owed: Set[int], foreign: bool, badOffer: bool, silentEnd: bool,
  }
  pure val LOCKED = true
  pure val P = Set(1, 2)
  pure val fresh: Proc = {
    live: true, lease: 0, buf: 0, stored: 0, done: 0,
    ref: 0, stamp: 0, phase: "idle", job: 0, target: 0, failed: false,
  }
  pure val empty: State = {
    // A program that was killed left record 1. Lease 0 is held by nobody.
    recs: Map(1 -> { body: 1, lease: 0, stamp: 1 }),
    procs: Map(1 -> { ...fresh, lease: 1 }, 2 -> { ...fresh, lease: 2 }), lock: 0,
    nextBody: 2, nextLease: 3, nextName: 2, nextStamp: 2,
    owed: Set(1), foreign: false, badOffer: false, silentEnd: false,
  }
  var st: State
  var op: str
  var who: int
  var arg: int

  pure def withProc(s: State, p: int, q: Proc): State = { ...s, procs: s.procs.set(p, q) }
  pure def held(s: State, lease: int): bool =
    P.exists(p => s.procs.get(p).live and s.procs.get(p).lease == lease)
  pure def mine(s: State, q: Proc): bool =
    q.ref != 0 and s.recs.keys().contains(q.ref) and s.recs.get(q.ref).stamp == q.stamp
  pure def without(s: State, name: int): State = { ...s,
    recs: s.recs.keys().exclude(Set(name)).mapBy(n => s.recs.get(n)),
    owed: s.owed.exclude(Set(s.recs.get(name).body)) }
  pure def drop(s: State, q: Proc): State = if (mine(s, q)) without(s, q.ref) else s
  pure def dirty(q: Proc): bool = q.buf != q.stored
  pure def bodies(s: State): Set[int] = s.recs.keys().map(n => s.recs.get(n).body)

  // The lock covers compare and publish; compare chooses the name.
  pure def compared(s: State, p: int): State = {
    val q = s.procs.get(p)
    { ...withProc(s, p, { ...q, phase: "compared", job: q.buf, target: if (mine(s, q)) q.ref else 0 }),
      lock: if (LOCKED) p else 0 }
  }
  pure def published(s: State, p: int): State = {
    val q = s.procs.get(p)
    val name = if (q.target != 0) q.target else s.nextName
    val taken = s.recs.keys().contains(name) and s.recs.get(name).stamp != q.stamp
    // Only the body of the record this program replaces stops being owed.
    val old = if (q.target != 0 and not(taken) and s.recs.keys().contains(name))
      Set(s.recs.get(name).body) else Set()
    val row = { body: q.job, lease: q.lease, stamp: s.nextStamp }
    { ...withProc(s, p, { ...q, phase: "idle", ref: name, stamp: s.nextStamp, done: q.job, failed: false }),
      recs: s.recs.put(name, row), lock: 0, nextStamp: s.nextStamp + 1,
      nextName: if (q.target != 0) s.nextName else s.nextName + 1,
      owed: s.owed.exclude(old).union(Set(q.job)), foreign: s.foreign or taken }
  }

  action update(name: str, p: int, n: int, s: State): bool = all { op' = name, who' = p, arg' = n, st' = s }
  action init = update("init", 0, 0, empty)
  def me(p: int): Proc = st.procs.get(p)
  action edit(p: int): bool = all {
    me(p).live, st.nextBody <= 6,
    update("edit", p, 0, { ...withProc(st, p, { ...me(p), buf: st.nextBody }), nextBody: st.nextBody + 1 }) }
  def canCompare(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), me(p).done != me(p).buf, st.lock == 0 }
  action compare(p: int): bool = all {
    canCompare(p), update("compare", p, 0, compared(st, p)) }
  action publish(p: int): bool = all {
    me(p).live, me(p).phase == "compared", update("publish", p, 0, published(st, p)) }
  action refuse(p: int): bool = all {
    me(p).live, me(p).phase == "compared",
    update("refuse", p, 0, { ...withProc(st, p, { ...me(p), phase: "idle", failed: true }), lock: 0 }) }
  // A committed save, or Discard, of the current body takes the record of this program.
  action save(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), st.lock == 0,
    { val s = drop(st, me(p))
      update("save", p, 0, withProc(s, p, { ...me(p), stored: me(p).buf, done: 0, ref: 0, stamp: 0, failed: false })) } }
  action discard(p: int): bool = all {
    me(p).live, me(p).phase == "idle", dirty(me(p)), st.lock == 0,
    { val s = drop(st, me(p))
      update("discard", p, 0, withProc(s, p, { ...me(p), live: false, buf: me(p).stored, done: 0, ref: 0, stamp: 0 })) } }
  action crash(p: int): bool = all {
    me(p).live,
    update("crash", p, 0, { ...withProc(st, p, { ...me(p), live: false, phase: "idle" }),
      lock: if (st.lock == p) 0 else st.lock }) }
  // An end the program controls: the current body is kept, or the failure was shown.
  def canFinish(p: int): bool = all {
    me(p).live, me(p).phase == "idle", not(dirty(me(p))) or me(p).done == me(p).buf or me(p).failed }
  action finish(p: int): bool = all {
    canFinish(p),
    update("finish", p, 0, { ...withProc(st, p, { ...me(p), live: false }),
      silentEnd: st.silentEnd or (dirty(me(p)) and not(me(p).failed) and not(bodies(st).contains(me(p).buf))) }) }
  action start(p: int): bool = all {
    not(me(p).live), st.lock == 0, st.nextLease <= 6,
    update("start", p, 0, { ...withProc(st, p, { ...fresh, lease: st.nextLease }), nextLease: st.nextLease + 1 }) }
  def canRestore(p: int, name: int): bool = all {
    me(p).live, st.lock == 0, me(p).phase == "idle", not(dirty(me(p))), me(p).ref == 0,
    st.recs.keys().contains(name), not(held(st, st.recs.get(name).lease)) }
  action restore(p: int, name: int): bool = all {
    canRestore(p, name),
    { val r = st.recs.get(name)
      update("restore", p, name, { ...withProc(st, p, { ...me(p), buf: r.body, ref: name, stamp: r.stamp }),
        badOffer: st.badOffer or held(st, r.lease) }) } }
  action dismiss(p: int, name: int): bool = all {
    me(p).live, st.lock == 0, st.recs.keys().contains(name), not(held(st, st.recs.get(name).lease)),
    update("dismiss", p, name, without(st, name)) }
  action step = {
    nondet p = P.oneOf()
    nondet name = Set(1, 2, 3, 4).oneOf()
    any { edit(p), edit(p), compare(p), publish(p), refuse(p), save(p), discard(p),
          crash(p), finish(p), start(p), restore(p, name), dismiss(p, name) }
  }

  val safe = all {
    st.owed.subseteq(bodies(st)),   // a reported body is in a record until its owner drops it
    not(st.foreign),                // nobody replaces a record that another program changed
    not(st.badOffer),
    not(st.silentEnd),
    P.forall(p => me(p).phase == "compared" implies st.lock == p),
  }
  val noRestore = P.forall(p => me(p).ref == 0 or me(p).done != 0)
  val noSecondName = st.recs.keys().size() < 2

  // Both programs restored record 1, then both type.
  run shared = init.then(restore(1, 1)).then(restore(2, 1)).then(edit(1)).then(edit(2))
  run raceTest = shared.then(compare(1)).then(publish(1)).then(compare(2)).then(publish(2))
    .expect(bodies(st) == Set(2, 3) and st.recs.get(1).body == 2 and safe)
  run lockTest = shared.then(compare(1)).expect(not(canCompare(2)))
  run killedTest = init.then(edit(1)).then(compare(1)).then(publish(1)).then(edit(1)).then(compare(1))
    .then(crash(1)).then(start(1)).then(restore(1, 2)).expect(me(1).buf == 2 and st.lock == 0 and safe)
  run liveHiddenTest = init.then(edit(1)).then(compare(1)).then(publish(1)).expect(not(canRestore(2, 2)))
  run silentEndTest = init.then(edit(1)).expect(not(canFinish(1)))
  run shownFailureTest = init.then(edit(1)).then(compare(1)).then(refuse(1)).then(finish(1)).expect(safe)
  run saveDropsTest = init.then(edit(1)).then(compare(1)).then(publish(1)).then(save(1))
    .expect(bodies(st) == Set(1) and safe)
  run restoreWritesNothingTest = init.then(restore(2, 1))
    .expect(st.recs.get(1) == { body: 1, lease: 0, stamp: 1 } and me(2).stored == 0 and safe)
}
```

Witnesses, each of which must be reported as violated by a simulation: `noRestore` and `noSecondName`. Both were.

`raven.json` gets `"odin/recovery/recovery.qnt": {"runs": "Test$"}` and the replay `"odin/recovery/replay": {"inputs": []}`. Do not add a `verify` entry: the exhaustive check has no verdict. Try it once more after the code is finished, for at most three minutes, and record the outcome.

**Replay: `odin/recovery/replay`.** It drives the real `Store` in a private directory below `RAVEN_RUN_DIR`, with one `Store` per model program. `compare` is `publish_begin`, `publish` is `publish_end`, `refuse` is `publish_end` with `commit = false`, `crash` is `abandon`, `finish` is `close`, `start` is `open`. A body is its number in decimal, and body 0 is empty. After each step it compares record contents, which program each ref points to, and which records `find` returns. Model names and stamps are compared through a table, because the real ones are random.

## 10. Files

New:

| File | Content |
|---|---|
| `odin/recovery/store.odin` | Types, limits, `keep`, `error_text` |
| `odin/recovery/codec.odin` | Record encoding and strict decoding, portable |
| `odin/recovery/files_darwin.odin` | Directory, lock, leases, publication, `find`, `drop` |
| `odin/recovery/keeper.odin` | Section 5.6 |
| `odin/recovery/{codec,store,process,keeper}_test.odin` | Section 13 |
| `odin/recovery/recovery.qnt`, `odin/recovery/replay/{main,replay_test}.odin` | Section 9 |
| `odin/recovery_host/{host_darwin,words}.odin`, `host_test.odin` | Section 6 |
| `odin/mac/recovery.odin`, `odin/file_window/recovery_darwin.odin`, `odin/drawing_window/recovery.odin`, `odin/diagram_window/recovery.odin`, `odin/workspace_host/recovery.odin` | Section 7, each with a new `draft_recovery_test.odin` or `draft_recovery_darwin_test.odin`. `odin/diagram_window/recovery_test.odin` is a tracked test of the shape library's start and must stay as it is |
| `examples/file_window/recovery.odin` | Hidden check for `file_window`, `--recovery-check` |
| `tests/recovery/check.py` | Suites and controls |

Changed: `odin/mac/{main,host,commands}.odin`, `odin/file_window/{host_darwin,drive_darwin}.odin`, `odin/drawing_window/{host,draw,run,close,document}.odin`, `odin/diagram_window/{host,draw,run}.odin`, `odin/diagram_edit/session.odin`, `odin/rich_commands/persist.odin`, `odin/rich_editor/blocks.odin`, `odin/composer/controller.odin`, `odin/workspace_host/{workspace,native,text_client}.odin`, `odin/workspace_host/code_ime/code_ime.odin`, `odin/workspace_host/consumer/{main,config}.odin`, `examples/file_window/main.odin`, `mise.toml`, `raven.json`, `scripts/formal_parts.json`, `tests/check_modes/controls_rule.py`.

`odin/drawing_window/host.odin` and `odin/diagram_window/host.odin` already have more than 1,000 lines. Put new code in `recovery.odin` and add only calls to them.

## 11. Gekko gaps

| Missing | Needed API | Until then |
|---|---|---|
| Orderly end on SIGTERM | A window option that turns SIGTERM into `close_request` with a new source `Terminate`, delivered on the main thread | K1 applies: at most 2 s are lost |
| A last call before AppKit exits | `Hooks.will_terminate(user)`, called once after all windows allowed a quit | `close_request` with `.Quit` flushes before it allows |
| Marked text of an `NSTextView` | None as an API. `file_window` owns its control and already sends it messages directly. It adds `markedRange` in the existing private style | Move the control to Gekko in its own slice |

Duplicated code:

| Code | Emaki | Bukko |
|---|---|---|
| Recovery store | `odin/recovery` | `odin/draft_recovery`. Replace its editor part later. `page` can go into the document digest |
| Private `NSAlert` code instead of `dialogs` | `odin/drawing_window/close.odin`, `odin/file_window/dialogs_darwin.odin` | not examined in this slice |
| Guarded file open and save | `odin/document_file` owns publication. `odin/file_editor` owns the root-confined path walk and save authorization. | |

## 12. Left open

The [workspace recovery follow-up](emaki-recovery-gaps.md) covers Draw, Diagram, and labels still being typed.

- `examples/rich_editor` and `odin/source_editor`.
- Bukko's change to this package.
- K1 above 16 MiB, and for large drawings in an unoptimized build (1.3 s to encode 1.4 MiB).
- The existing encoding on the main thread in the dirty checks of drawing and diagram.
- The last moments before a kill. That would need the journal which the owner declined.
- Removal of old copies. The user removes them with Discard.
- The exhaustive verdict of the model.
- A hand check of the dialogs in a shown window: that the first question appears in front and Escape means Later.

## 13. Acceptance

All directories are private and temporary. No test uses `$HOME`, shows a window or plays a sound. Expected values come from the typed text written out in the test or from the file format in section 5.2, never from the code under test.

| # | Test | Expected |
|---|---|---|
| A1 | For each owner a child process types `"aé日\n"` and is killed with `SIGKILL` 2 s later | One record. Committed bytes `61 C3 A9 E6 97 A5 0A`, for structured owners the text found by an independent JSON reader in `check.py`. The next open offers exactly this |
| A2 | Fake clock, one edit every 50 ms for 10 s, one, three and five owners | At every point the newest published generation is at most 2,000 ms old. More than one record is never present per owner |
| A3 | Injected host failure in each host; `close_fatal` in the workspace by a child process | Exit code as today (70 for the workspace), record with the last typed character |
| A4 | Text removed completely in a file with content | Record with `committed = 0`. Restore gives an empty, changed document |
| A5 | Two processes hold the same ref; both pass a barrier before `publish_begin` | Both report kept, two records, both bodies present. Repeated 200 times |
| A6 | `ENOSPC` injected in the worker; and a real full disk image if the machine allows creating one without a prompt | Editing works, status text, old record byte-identical, no `tmp-` file. After the fault is gone the next tick keeps |
| A7 | File changed after the kill | `file_changed` is true, Restore leaves the file's bytes and modification time |
| A8 | Each byte of the first line, header and body changed in turn; truncation at each length of a short record; one extra byte | Never offered, never removed, `damaged = 1`, no crash |
| A9 | Marked text in code editor, `file_window`, Rich, Stream and workspace Code | Committed and marked parts separate; composition still active and unchanged after the snapshot; Restore contains both |
| A10 | Save, uncertain save, refused save, Discard, undo to the stored content | Record gone, kept, kept, gone, gone |
| A11 | Record of a running child, then after its end | Not offered, then offered |
| A12 | Symbolic link as directory, record or lock; hard link; mode 0644; foreign prefix | Refused, target untouched |
| A13 | Hostile umask 0 and 0777 | Files 0600, directories 0700 |
| A14 | Close with a failing store for each answer | Try Again repeats, Close Anyway closes, Keep Editing refuses |
| A15 | Three untitled records | One question with count 3. Restore opens the newest, two stay |
| A16 | Smoke, unattended and offscreen runs | Zero configuration, no directory created, `io_calls` 0 |
| A17 | Main thread time of `tick` with 1 MiB in each owner, 50 snapshots, `-o:speed`, warm | Median at most 2 ms. The value is printed. In checks at `-o:none` the test counts instead: no encode, hash or file call on the main thread |
| A18 | Allocation failure at each allocation of `keep`, `find` and every capture | No leak, no bad free, the old record stays |
| A19 | Names, header without body, stderr and status of A1 to A8 | Contain neither the typed text nor the file name |
| A20 | Workspace closed by its close hook with a started guard timer, in a child process | Exit code 0, no `WORKSPACE_CLOSE_FATAL`, `guard_held` false before `session_clear` |
| A21 | One notice restores Code, Rich and Stream while the focus is on Code, on Rich, on Stream and on another pane. The Rich record contains marked text | All three documents equal the written-out text, the focus is unchanged, all records remain |
| A22 | Marked `"かな"` at the end, at the start, inside and over a selection, in all five owners of A9. `file_window` also with a BOM, with an emoji before the caret, and with a second mark in the place of the first | `committed` is the text before the composition, `effective_text` is the visible text, the range is the one replaced in `committed` |
| A23 | Pan and zoom only in a drawing; one stroke in a canvas of the Rich pane without a text change | A record with the new camera; a record with the stroke |

`file_window` needs AppKit on the main thread, so its cases of A1, A3, A7, A9 and A10 run through `examples/file_window --recovery-check` with a hidden window, as its existing acceptance does. The other hosts run their capture and close procedures without a window, with the pattern of `odin/workspace_host/inert_close_test.odin` for child processes.

Fault controls. Each must build and fail in the named assertion:

| Control | Change | Must fail |
|---|---|---|
| `publish-without-lock` | the lock is not taken in `publish_begin` | A5 |
| `stamp-ignored` | a record with another stamp is taken as target | A5 |
| `drop-before-save` | `owner_saved` also runs for `.Post_Rename` | A10 |
| `live-record-offered` | the lease test always says ended | A11 |
| `no-flush-before-fatal` | `end` removed from `workspace_close` and `close` | A3 |
| `checksum-skipped` | decoding accepts any checksum | A8 |
| `mark-lost` | the capture of the code editor passes no marked text | A9 |
| `timer-kept-at-close` | `guard_stop` only invalidates | A20 |
| `preview-range` | the Stream capture takes its range from `controller_mark_range` | A22 |
| `restore-needs-focus` | `controller_restore` returns early without focus | A21 |
| `interval-doubled` | `INTERVAL_NS` is 1,500 ms | A2 with three owners |

## 14. The task `verify:recovery`

```toml
[tasks."verify:recovery"]
description = "Verify the recovery copies of unsaved work: store, two programs, keeper, every owner, model replay and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/recovery --forbid vendor/gekko --forbid vendor/raven --forbid odin/recovery_host --forbid-tests-under odin
python3 -B "$deps" odin/recovery_host --require odin/recovery --require vendor/gekko --forbid odin/mac --forbid odin/workspace_host --forbid-tests-under odin
python3 -B scripts/formal_part.py odin/recovery/recovery.qnt
python3 -B tests/recovery/check.py "$RAVEN_RUN_DIR/recovery"
'''
```

Add `"verify:recovery"` to `depends` of `[tasks.test]`, after `"verify:reader-guard"`.

`tests/recovery/check.py` follows `tests/hand_run/check.py`: modes from `check_modes.modes()`, jobs from `check_jobs`, controls through `fault_controls.wanted("verify:recovery", ...)`. It builds each package once per mode and selects tests with `-tests:`. It checks the number of finished tests. Every child gets `HOME` set to an empty private directory, and the script fails if anything was created there. Target: under 5 minutes without controls.

## 15. Implementation instructions

Work in this order. After every edit run the slice's type check. Read the safety guide first.

1. **Model.** Create `odin/recovery/recovery.qnt` from section 9. Add the entries to `raven.json` and `scripts/formal_parts.json` with `runs` set to the 8 names ending in `Test`, `min_runs` 8 and the replay path. Run the scenarios and the simulation.
2. **Codec.** `store.odin` and `codec.odin` with tests A8 (bytes) and A4 (empty body). Write one expected record by hand in the test and compute its checksum with Python in `check.py`.
3. **Files.** `files_darwin.odin`: start from Bukko's `store_darwin.odin` for opening, scanning, reading and the temporary file. Declare `flock`, `renameatx_np` and `arc4random_buf` in one private `foreign` block. Add lock, leases, `publish_begin`, `publish_end`, `drop`, `find`. Tests A5, A11, A12, A13, A18.
4. **Replay.** `odin/recovery/replay` as described in section 9. Include one test that a wrong expected state is reported.
5. **Keeper.** `keeper.odin` with a fake clock through the `now_ns` argument. Tests A2, A6, A10, A18 with a simple test owner. Run them also with the address sanitizer if the safety task does this for threaded packages.
6. **`recovery_host`.** Timer, questions, `guard_stop` with release, `may_close`, `end`, `note`. `words.odin` holds every sentence. Tests A14 and A19 with an injected `ask`.
7. **Code editor program.** `Host` gets `recovery: recovery_host.Guard`, the owner id and the loaded generation. `run_app` calls `guard_open` with `user_config` only for `.Edit`. `host_init` starts the guard at its end. Add `close_request`. `end` is the first call of `host_close`, and `guard_stop` stands beside `timer_invalidate(&h.timer)`, also in the drawing and diagram hosts. After `window.run`, `guard_close` joins the pinning rule that `h.timer` has in `run_app`. Bind in `host_load` before the file bytes are released. Hook `do_save`. Show `note` through `set_status` only when it changed.
8. **Drawing.** Let the new `host_dirty` store the encoding in `h.recovery_bytes` instead of destroying it and raise `h.recovery_gen`. Capture copies it. Add `doc_adopt`. Hook `host_save`, Discard and `host_close`. Leave the existing question and quit rule unchanged.
9. **Diagram.** The same with `canon_equal`. Add `edit.replace_document` with tests for undo, redo, allocation failure and an exhausted generation. Add `close_request` to the hooks. Check that the journey mode still closes itself.
10. **`file_window`.** `Options` receives `Recovery_Hooks` from the example, which owns the guard and provides the Gekko dialogs. `window_pump` calls the recovery step when 200 ms have passed. Bind, discard and offer as in 7.2 and 7.3. Read marked text as in 7.4, without calling `sync_text`. Add the hidden check to the example.
11. **Rich and composer.** Extract the view builder of `to_json` and the canvas rows of `blocks_to_json`, add the snapshot procedures of section 7, `controller_recovery` and `controller_restore`. Test that `snapshot_encode` gives the same bytes as `to_json` for texts with canvases, and the same bytes as `save_document` for a panel with a changed canvas, also after the source was changed following the snapshot.
12. **Workspace.** `Config` gets `recovery: recovery_host.Config` and `code_path: string`. Bind owners at the end of `init`. Start the guard in `workspace_init` only if the run is neither smoke nor unattended, or if a test gave a private directory. Put `end` first in `close` and `workspace_close`. Add `close_request`. In `workspace_close` call `guard_stop` directly after `schedule_stop` (`native.odin:332`), so the timer is released before `session_clear` (`:373`). Extend `session_clear` with `guard_held` as a failure. `session_clear` must not look at the keeper, which is still open there. After `win.run` call `guard_close` beside `collect_timer` (`:465`), before the last `session_clear`; false counts as `cleanup_failed`. Add `recovery_apply` to `service_text_client` and `unsettled` to `code_ime`, as in 7.4 and 7.5. `interactive_config` passes `user_config` and the absolute path of FILE.
13. **Other entry points.** `run_app` of the drawing and diagram windows takes `user_config` only in its interactive, writable modes; the two `app` programs stay thin. `launch` in `examples/file_window/main.odin` passes it in `Options`. Every smoke, journey, read-only and acceptance mode keeps the zero value. `odin/window_commands` starts the diagram window too: check that its driver and tests stay at the zero value unless they run the interactive command.
14. **Task.** `tests/recovery/check.py`, `mise.toml`, and `"tests/recovery/check.py": "verify:recovery"` in `CONTROL_FILES`. Run it once with `ODIN_CHECK_CONTROLS=1`.
15. **Checks of this part.** `verify:recovery`, `verify:packages`, `verify:safety`, `verify:check-modes`, `verify:suite-tasks`, and because shared code changed: `test:mac`, `test:drawing-window`, `test:diagram-window`, `test:diagram-edit`, `test:rich-commands`, the tests of `odin/rich_editor`, `odin/composer` and `odin/workspace_host/code_ime`, `verify:file-window`, `test:workspace-host`. `mise run test` is left for the merge.

If the slice must be cut, finish steps 1 to 7 and 12 first: they contain the race, the store and the ends that lose text without any question. Report each owner that is missing.

## 16. Review of 2026-12-31

Each finding was checked in the code of the base.

| Finding | Result | Change |
|---|---|---|
| 1. A held guard timer ends every workspace close with `os.exit(70)` | Correct. `session_clear` runs in the close hook at `native.odin:373` (the review says 380) | Sections 6 and 15.12, A20 |
| 2. `controller_replace` needs focus | Correct | `controller_restore`, section 7.5, A21 |
| 3. Rich marked text is lost or leaves the panel stale | Correct for both ways | Merge outside the panel, then one `load_document`. No new `rich_editor` procedure is needed for restore |
| 4. Stream range is in preview coordinates | Correct | Section 7.4, A22 |
| 5. `file_window` range and BOM | Correct | Section 7.4. The pending edit replaces the proposed prefix and suffix, for the time of a frame |
| Existing `recovery_test.odin` | Correct | Section 10 |
| Drawing camera | Correct | `h.recovery_gen`, A23 |

Two faults of the same kind were found while checking and are corrected as well:

- Workspace Code had the fault of finding 4: the range of its session is also one of the preview.
- Workspace Rich copied only `p.cmds` and would have lost drawings changed in the pane.

At design review, Odin implementation had yet to start. The conversion times in section 1.2 came from a scratch program. Section 17 records the native checks.


## 17. Implementation evidence

The shared Darwin store and worker are in `odin/recovery`. The original seven owners and the two workspace canvas panes listed in section 7 feed the store. `verify:recovery` builds the native test programs and drives them without showing a window. `verify:formal` discovers the model and its native replay through `raven.json`.

- The focused store tests passed, including the hostile umask, link checks, allocation failures and corruption checks. Two processes published distinct bodies from the same stale reference in all 200 rounds.
- SIGKILL after two seconds and the forced close paths preserved the expected content from all seven owners. The workspace fatal close returned 70. The hidden file-window cases also covered BOM and emoji positions, an empty record, a committed save and Restore after a change on disk.
- The Rich test encoded a captured stroke after the source gained a second stroke and compared its snapshot with the earlier save. The workspace restored Code, Rich and Stream with each focus arrangement. Closing with its guard timer released passed. The native choice tests exercised Keep Editing, Close Anyway and Try Again.
- Raven passed the eight scenarios, 1,000 simulations of up to 60 steps, and replay of 100 sampled traces plus the eight scenarios. The exhaustive Veil run stopped at 170 seconds without a verdict.
- The unoptimized keeper test measured a 0.051 ms median for 50 snapshots of 1 MiB of plain text. This measures the shared scheduler and copy. Release-mode timing for each owner, a real full disk image and the shown-window dialogs remain open.

The recovery layer uses pinned Gekko dialogs and timers. Termination outside Gekko's close flow and the duplicate native control code remain under section 11.
