#+private
package typeset

// The confinement of the compiler. Every run is /usr/bin/sandbox-exec with the
// fixed profile below: there is no run without it. Paths travel only as -D
// values, never inside the profile text. The profile, the arguments and the
// limits are in docs/migration/emaki-typeset-full.md, section 5.

SANDBOX_EXEC :: "/usr/bin/sandbox-exec"
LAUNCHER :: "/bin/dash"
LAUNCH_TEXT :: `ulimit -t "$1" && ulimit -f "$2" || exit 71
shift 2
( exec 0<&3 3<&-; read -r line; kill -9 -$$ ) >/dev/null 2>&1 &
exec 3<&-
exec "$@"`
SIGXCPU :: 24
SIGXFSZ :: 25

confinement_exit :: proc "contextless" (code: int) -> bool {
	return code == EXIT_BAD_PROFILE || code == EXIT_CANNOT_START || code == 2 || code == 126 || code == 127
}

PROFILE :: `(version 1)
(deny default)
(allow process-exec (literal (param "EXE")))
(allow file-read* (literal "/") (literal (param "EXE")) (subpath (param "JOB")) (literal (param "FONT0")) (literal (param "FONT1")) (literal (param "FONT2")))
(allow file-read-metadata (path-ancestors (param "EXE")) (path-ancestors (param "JOB")) (path-ancestors (param "FONT0")) (path-ancestors (param "FONT1")) (path-ancestors (param "FONT2")))
(allow file-write-create file-write-data (subpath (param "OUT")))
(allow sysctl-read (sysctl-name "kern.osproductversion") (sysctl-name "hw.pagesize") (sysctl-name "hw.pagesize_compat") (sysctl-name "hw.ncpu") (sysctl-name "hw.logicalcpu") (sysctl-name "kern.proc.pid"))
`

// Exit statuses of sandbox-exec itself: a bad profile, and a profile that could
// not be applied or a program that could not be started under it.
EXIT_BAD_PROFILE :: 65
EXIT_CANNOT_START :: 71
EXIT_COMPILE_ERROR :: 1

// Resource limits that the parent enforces by polling. macOS has no hard memory
// limit or disk quota for a child, so both can be overshot between two polls.
MEMORY_LIMIT :: 512 << 20
STDERR_LIMIT :: 64 << 10
OUTPUT_POLL_MS :: 20
FOOTPRINT_FAILURES :: 20

// The declared total exposes a document longer than the selected range.
PAGE_RANGE :: "1-32"

// A proxy that answers nothing, so that a download would fail even without the
// profile. It is a second layer, not the proof.
PROXY :: "http://127.0.0.1:9"
