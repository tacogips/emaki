// Package hop is the Hop jump-label navigation for the Odin editor: target
// enumeration over scalar text, bounded prefix-free labels, a typed session
// reducer, and (darwin) an editor/metalview controller with a real Metal label
// overlay. See design.md and implementation.md.
//
// Ownership: the caller owns a stable, never-copied Session (and Controller) and
// supplies its allocator at init. All persistent storage is owned by the session
// (copied keys, ranked targets, one contiguous rune buffer of n*d label digits).
// Borrowed views (session_suffix, session_target) expire on the next start, feed,
// cancel or destroy. Documents are only borrowed during a call.
//
// Integer widths: byte offsets, rows and scalar ordinals are `uint` (64-bit, as in
// odin/document). Target counts are <= MAX_TARGETS (4096) and label depth <= 12,
// so every product used here (n*d, k^d <= 4096*4096) is far below max(int); the
// checks in label_layout make that explicit and return .Overflow otherwise.
package hop

// The value types and the session reducer live in ./session, which a consumer without a
// view imports directly. These aliases keep the names of this package: each is the same
// type, constant or procedure, not a copy.

import core "./session"

MAX_TARGETS  :: core.MAX_TARGETS
MAX_KEYS     :: core.MAX_KEYS
DEFAULT_KEYS :: core.DEFAULT_KEYS
MAX_DEPTH    :: core.MAX_DEPTH

Error         :: core.Error
Label_Policy  :: core.Label_Policy
Kind          :: core.Kind
Target        :: core.Target
Filter        :: core.Filter
Scan          :: core.Scan
Phase         :: core.Phase
Result_Kind   :: core.Result_Kind
Cancel_Reason :: core.Cancel_Reason
Result        :: core.Result
Session       :: core.Session

valid_scalar    :: core.valid_scalar
keys_validate   :: core.keys_validate
label_depth     :: core.label_depth
label_pow       :: core.label_pow
label_encode    :: core.label_encode
rust_layout     :: core.rust_layout
rust_code_len   :: core.rust_code_len
rust_encode     :: core.rust_encode
label_layout    :: core.label_layout
scan_targets    :: core.scan_targets
char_matches    :: core.char_matches
session_init    :: core.session_init
session_destroy :: core.session_destroy
session_cancel  :: core.session_cancel
session_phase   :: core.session_phase
session_active  :: core.session_active
session_kind    :: core.session_kind
session_radix   :: core.session_radix
session_depth   :: core.session_depth
session_count   :: core.session_count
session_target  :: core.session_target
session_suffix  :: core.session_suffix
session_code    :: core.session_code
session_start   :: core.session_start
session_feed    :: core.session_feed
