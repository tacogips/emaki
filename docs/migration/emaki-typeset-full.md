# Typst and LaTeX with the coverage of the Rust version

Slice `emaki-typeset-full`, rows 198 and 202 of `ODIN-PARITY.md`. Base `7e24b1f0`. Status: design, revised after the first review, not implemented.
Rust paths are at `e5101573~1`. `EV` is `notes/emaki-typeset-full/evidence` in the run directory: programs, corpus,
reference pages and digests of every measurement below. Sizes and times are from one Apple Silicon Mac, macOS build 25.5.

## 1. Decisions

1. **Typst: the original source goes to the pinned compiler**, inside a sandbox profile, a private root and limits. The closed
   Typst grammar is no longer used by `render`.
2. **LaTeX: the closed translator stays and gets wider.** Everything it is known to draw wrongly is corrected or refused.
   A second slice, `emaki-typeset-latex`, adds structures (section 12).
3. A failure carries a reason, and a line and column where one exists. Pages that contain a missing glyph carry a notice.
4. The length estimate is removed. Real pages and pixels decide.
5. Japanese comes from the system font that Rust used, by explicit path. No font file is added.

## 2. What Rust really did

The frozen crate builds offline from the local cargo registry (`EV/oracle-src`, rustc 1.100.1) and was run over 88 Typst and
70 LaTeX documents (`EV/corpus`, `EV/ref.tsv`).

| Point | Finding |
|---|---|
| Accepted Typst | **Not "any source".** `crates/emaki-markup/src/typeset.rs` `allowed` walks the syntax tree. It refuses `#let`, `#show`, loops, closures, imports, includes, `context`, binary operators, spreads, code blocks, every call or `#set` outside 47 names, and numbers above 4096. `#set`, tables, grids, figures, links, references, raw text and `#if` were accepted. So of the gaps in the brief, `#let` was never in Rust. |
| Result | 57 of 88 Typst and 43 of 70 LaTeX documents gave pages. |
| Files, packages | Its `World` answers only the document. `today` is `None`. |
| Fonts | The fonts embedded in Typst (`typst-assets` 0.15.1: Libertinus Serif, New Computer Modern, DejaVu Sans Mono; SIL OFL 1.1 and similar, see its `NOTICE`) **plus one system file**, `/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc`. None is in this repository, none of the embedded ones has Japanese. The pinned `typst` program embeds the same files. |
| Missing glyphs | Drawn as crossed boxes without a word: Korean, emoji, `简`. Typst gives no warning either. |
| Limits | 64 KiB trimmed source, bracket depth 64, 32 pages, 4096 pt per side, `4*w*h` over all pages at most 16,000,000 in points, which is 16,000,000 pixels at 2 px/pt. **That is 11 full 480×720 pt pages, so pixels end a long document before 32 pages do.** No limit on time or memory. |
| Page | Width 480 pt, or `auto` for one display formula (`$ … $`) and for a fragment that starts with an absolute shape and has no `%`. Height `auto`, or 720 pt above 3000 bytes or 60 lines of markup. Margin 14 pt, text 14 pt. |
| MiTeX | `convert_text` 0.2.4 without its Typst scope. A command whose Typst name exists only in that scope fails. |

MiTeX coverage, one probe per command of its table (`EV/spec.tsv`, 995 rows; one environment, `tabular`, makes MiTeX panic without a column list):

- 747 of 968 commands draw in math: 698 without arguments, 49 with. 9 of 27 environments work: `equation`, `equation*`, `cases`,
  `itemize`, `enumerate`, `quote`, `abstract`, `figure`, `table`.
- **Rust refused** `\sqrt`, `\mathbf`, `\text`, `\binom`, `\dfrac`, `\operatorname`, `\displaystyle`, `\langle`, all matrices, `align`,
  `aligned`, `tabular`, `\ref`, `\footnote`, `\texttt`, `\url`, `\href`, `\partial`. Odin already draws `\sqrt` and `\partial`.
- **Rust drew wrongly**: `\&` as `amp`, `\$` as `dollar`, `\#` as `hash`, `~` as a tilde, `\section*{A}` as a heading `*`, `\underline{u}` as
  literal text, an unclosed `\frac{1}{`, and lines starting with `=` or `-` as headings and lists. These are not reproduced.

## 3. The gap in Odin now

- `odin/typeset/run.odin:143` `parse_body` sends Typst through `typst.odin:864` `parse_typst` and re-emits it. Calls are shapes, `text` and `pagebreak`.
- `layout.odin:42` `plan_layout` refuses by an estimate of 20 pt per character. Ordinary text ends at about 3 pages.
- `run.odin` compiles with `--ignore-system-fonts` and no font path, so CJK characters are boxes.
- `sys_darwin.odin` `proc_spawn_with` opens stderr on `/dev/null`. `typeset.odin:175` returns only a status.
- **The present arguments do not stop a download.** `--package-path` and `--package-cache-path` only move the store. In a design probe the
  document `#import "@preview/example:0.1.0"`, run by hand with these arguments and without a sandbox, fetched 1.3 KiB from
  packages.typst.org. That broke this slice's no-network rule. The files were inspected and deleted from the scratch directory, and
  every later import ran under the profile. Today only the grammar prevents this, so the profile is mandatory, never optional.
- Wrong drawings measured by `bukko-typeset.md` section 5 for LaTeX are still there: quotes, dashes, `~` as an ordinary space, `/` as a
  fraction, `\phi` and `\epsilon` letter forms, `!=`, `<=` written as two signs, trailing comments, blanks at the edge of a group.

## 4. User journey

1. A Typst document or fragment with tables, `#let`, code, links, references or Japanese shows its pages.
2. A mistake shows the source as before. The host can also show `Line 3, column 14: expected relative length or auto, found string`.
3. An image, file or package names that reason. Nothing is read or fetched.
4. A document over the limits says which one: pages, pixels, time or memory.
5. LaTeX with sections, lists, quotes, emphasis, Japanese and formulas shows pages. An unknown command is named with its place.
6. A character that no listed font has gives pages plus a notice with the character and its line.

## 5. Typst: confinement

### 5.1 Why

Handing the source over gives exact pages: **all 57 documents that Rust drew are pixel-equal** through the confined program
(`EV/cmp.py`, repeated with the final profile in `EV/t3.py`). PNG bytes differ, pixels do not. A port of `allowed` would need Typst's parser in Odin,
would refuse harmless input and would still not be a security boundary. So the accepted language becomes a superset of Rust's. Listed
differences: `#let`, `#show`, loops, `context`, `#outline`, `#footnote`, `#lorem`, `#pad`, numbers above 4096 and similar now give pages.

### 5.2 Layout of one job

```
<scratch_root>/ts-…/doc/main.typ     the only file under --root, and the working directory
                    out/page-N-of-T.png   the only place the program may write
                    fonts/N.ttc      symlinks to the chosen system fonts, usually 0.ttc only
                    pkg/ pkgcache/   empty
                    err.txt          stderr, opened by the parent
```

`dir` is passed through `realpath` after creation, and so are the compiler and each font: the profile compares real paths.

A fixed launcher sets CPU and per-file size limits and starts a parent lifeline before replacing itself with `/usr/bin/sandbox-exec`. Its sandbox arguments are:
`-D EXE=… -D JOB=… -D OUT=… -D FONT0=… -D FONT1=… -D FONT2=… -p PROFILE EXE compile --root doc --package-path pkg --package-cache-path pkgcache
--ignore-system-fonts --font-path fonts --creation-timestamp 0 --diagnostic-format short --format png --ppi 144 --pages 1-32 -j 1 main.typ out/page-{p}-of-{t}.png`
(absolute paths except `main.typ`). An unused `FONTn` is `/dev/null`. Without a font, `--font-path` is left out.
Paths travel only as `-D` values, never inside the profile text. `sandbox-exec` replaces itself, so PID and process group stay those of `Child`.

Environment: `HOME`, `TMPDIR`, `XDG_CACHE_HOME`, `TYPST_PACKAGE_PATH`, `TYPST_PACKAGE_CACHE_PATH`, `LC_ALL=C`, `NO_COLOR=1` as now, plus
`HTTPS_PROXY`, `https_proxy` and `ALL_PROXY` = `http://127.0.0.1:9`. The compiler honours them (a loopback listener received its `CONNECT`),
so a download would fail even if the profile were lost. This is a second layer, not the proof.

### 5.3 Profile

The complete text, measured as sufficient. `EV/confine.sb`:

```
(version 1)
(deny default)
(allow process-exec (literal (param "EXE")))
(allow file-read* (literal "/") (literal (param "EXE")) (subpath (param "JOB")) (literal (param "FONT0")) (literal (param "FONT1")) (literal (param "FONT2")))
(allow file-read-metadata (path-ancestors (param "EXE")) (path-ancestors (param "JOB")) (path-ancestors (param "FONT0")) (path-ancestors (param "FONT1")) (path-ancestors (param "FONT2")))
(allow file-write-create file-write-data (subpath (param "OUT")))
(allow sysctl-read (sysctl-name "kern.osproductversion") (sysctl-name "hw.pagesize") (sysctl-name "hw.pagesize_compat") (sysctl-name "hw.ncpu") (sysctl-name "hw.logicalcpu") (sysctl-name "kern.proc.pid"))
```

If `/usr/bin/sandbox-exec` is missing, or it ends with 65 (bad profile) or 71 (cannot apply it or start the program), nothing is drawn: reason
`No_Confinement`. **There is no run without the profile.** `sandbox-exec` is marked deprecated by Apple but present; if it goes, Typst and LaTeX pages stop with that reason.

### 5.4 Limits

| Limit | Value | How |
|---|---|---|
| Time | `deadline_ms`, at most 10 s | parent signals PID and group and waits up to 2 s for a reap |
| CPU | deadline rounded up to seconds plus 2 s | launcher sets CPU limit before confinement |
| Document time | up to 20 s when supplied by the host | sequential renders charge the same `Document_Time` |
| Memory | 512 MiB footprint | parent reads `proc_pid_rusage` at each poll (1 ms, then 5 ms) and kills |
| Processes | one | the profile has no `process-fork` |
| Threads | `-j 1` | argument |
| Output files | 32 pages | require the full set and a single declared total in `page-{p}-of-{t}.png` |
| Output bytes | 64 MiB pages, 64 KiB stderr | parent sums sizes every 20 ms and kills; the total is checked again on read and the child enforces a 64 MiB per-file limit |
| Pages, pixels | 32, 8192 px per side, 16,000,000 px | existing `admit_page` on validated PNGs |
| Input | 64 KiB, 64 requests per document | existing, in `markup.render`, before the provider. It counts the body **before** trimming; Rust counted after. A body that is over the limit only through blanks at its edges stays refused, with `Too_Long` |

Measured (`EV/hostile.py`, limit 768 MiB there): plain page 27 MiB, a 33-page document 53 MiB; a doubling array was killed after 0.38 s at 771 MiB; a
100000×100000 pt page after 0.14 s at 795 MiB; `"a"*9999999999` by the deadline; endless recursion and `#while true {}` are refused by Typst itself.

**What the system cannot limit, stated plainly:**
- There is no hard memory limit: macOS does not enforce `RLIMIT_AS`, and `posix_spawn` has no attribute for resource limits. The poll can overshoot; 27 MiB was seen, and a loaded machine can see more.
- There is no disk quota: bytes written between two polls, and until the kill, can exceed the limit.
- One CPU core can be busy until the deadline. A document may run its own bytes as a WebAssembly plugin: inside the same process, profile and limits.
- The document can read `doc/main.typ`, its own generated source. The compiler can also read the job directory and the chosen font files, but Typst's root check keeps a document out of them.
- The profile does not protect against a fault in the kernel or in the sandbox.

### 5.5 Proof of each denial (measured, to become tests)

| Attack | Result | Allowed control |
|---|---|---|
| `#read` absolute | Typst maps it below the root: not found | |
| `#read("../x")` | "would escape the project root" | |
| symlink in `doc` to a file outside | "access denied" by the profile | profile with that path readable: page drawn |
| `#image`, `#include`, `#plugin("a.wasm")` | not found | |
| `#import "@preview/…"` | no connection reaches a loopback proxy | profile plus `localhost`: the proxy receives `CONNECT packages.typst.org:443` |
| `/bin/bash` as `EXE`: read `/etc/hosts` or a file outside, write to `doc` or `/tmp`, fork, exec `/bin/ls`, `/dev/tcp` to loopback | every one "Operation not permitted" | writing to `out` works; TCP works when loopback is allowed |

No test may allow anything but `localhost` in a control. **Never run an import without the profile.**

### 5.6 Page rule and source

`main.typ` is `#set page(width: W, height: H, margin: 14pt)\n#set text(size: 14pt)\n` plus the markup, as in Rust: `.Typst` and `.Typst_Fragment`
unchanged after trimming, `.Typst_Math` as `$ body $`. `W` and `H` follow section 2, over the markup bytes and `lines()` count.
The bracket depth check (64) stays. Text must be valid UTF-8. The document may set its own page, so only the limits check Typst page sizes.

## 6. Fonts

| Order | File | Used when |
|---|---|---|
| 0 | `/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc` | always, if present (this is what Rust did) |
| 1 | `/System/Library/Fonts/Hiragino Sans GB.ttc` | the source has a character that the earlier fonts lack and this one has |
| 2 | `/System/Library/Fonts/AppleSDGothicNeo.ttc` | the same |

1 and 2 are linked only when needed, so a document that Rust drew correctly keeps its pixels. They turn Rust's boxes for simplified Chinese and Korean into text (looked at: both draw).
Coverage is known exactly: the embedded fonts are a generated table (294 ranges, `EV/cmap.py`), the system files are asked at run time through their `cmap`
(formats 4 and 12, offsets checked, at most 1 MiB read).

After the choice, for the first characters of the source that no chosen font has:
- a letter of a CJK script while a listed file is **missing**: refused with `Missing_Font`, its line and the character. Boxes are never shown for text that would normally be drawn;
- anything else, such as an emoji: pages plus the notice `No_Glyph` with character and line. Rust drew the same box silently.

The scan reads raw source plus `\u{…}`. A character in a comment can cause a needless notice. One made by code (`#emoji.face`, `str.from-unicode`) is not seen: left open.
Letters without coverage in combining sequences (U+200D, U+FE0F and other default-ignorable characters) are not reported.

## 7. LaTeX

| Way | Verdict |
|---|---|
| MiTeX as WebAssembly | No `.wasm` is on this machine and no `wasm32` target is installed; both need a download. It would also need its Typst scope to do better than Rust. Not possible here. |
| Port of MiTeX | About 4,500 lines (lexer, macro engine, parser, converter) plus a table, to reproduce a subset with the errors of section 2. No. |
| Wider grammar | **Chosen.** A generated table brings most of Rust's coverage, because 698 of its 747 working commands are plain names. |

This slice:

1. **Symbols.** `latex_symbols.odin` is generated from `spec.tsv`: rows with `math=true`, no arguments, a name of ASCII letters, and a Typst name that is
   letters and dots, one non-ASCII character, or an operator in `OPS`. By this rule the table has 551 entries. Rows with an empty Typst name (`\centering`, `\footnotesize`, …) and composed ones (`::approx`) are left out and so refused. Entries of
   `LATEX_WORDS` and `LATEX_OPS` stay, except `phi`→`phi.alt`, `varphi`→`phi`, `epsilon`→`epsilon.alt`, `varepsilon`→`epsilon`. Header: source MiTeX 0.2.4, Apache-2.0.
2. **One argument**: `hat bar vec dot ddot tilde widetilde widehat overline underline mathbb mathcal mathfrak mathrm mathsf mathtt mathit`, with the Typst names in `spec.tsv`, `vec`→`arrow`. New frame kind in the math sink. `\mathbf`→`bold` and `\text{…}`→ a string are added although Rust failed.
3. **Blocks**: `itemize`, `enumerate` (nested, at most 8), `quote`, `abstract`. `\documentclass[…]{…}`, `\usepackage`, `\title`, `\author`, `\date` before `\begin{document}` are skipped, as in Rust, which dropped the whole preamble. A definition there (`\newcommand`, `\def`, …) is refused, because its use would be drawn wrongly.
4. **Text corrections**: ` `` ` → `“`, `''` → `”`, `` ` `` → `‘`, `'` → `’`, `---` → `—`, `--` → `–`, `~` → U+00A0; runs of blanks are one blank; `%` takes its line end and the leading blanks of the next line; blanks at the edge of a group are kept once. `"` is refused.
5. **Math corrections**: `/` → `\/`; `!=`, `<=`, `>=`, `=>`, `->`, `:=` written as separate signs stay separate (a space between them); primes `'`; `|` as `|`.
6. Everything else is refused with `Unsupported`, the command or character as message, and its line and column.

`\left` and `\right` with other delimiters, matrices, `cases`, `aligned`, `align`, `figure`, tables, `\over`, `\limits`, bare groups and accents beyond the list are refused by name and belong to the second slice.
The generated Typst runs through the same confinement. If the compiler refuses it, the reason is `Compile_Error` without a place.

## 8. Public API

All in `odin/typeset`. `Config`, `Image`, `decode_image`, `image_destroy`, `Stats` are unchanged. Both entry points get one last optional parameter, so callers compile unchanged.

```odin
Reason :: enum u8 {
	None, Bad_Index, Too_Many_Requests, Empty, Too_Long, Bad_Text, Too_Deep, Unsupported, Compile_Error, File_Access, Missing_Font,
	Too_Many_Pages, Too_Large, Timed_Out, Memory, Output, No_Compiler, No_Confinement, Compiler_Failed,
	Bad_Output, Scratch, Out_Of_Memory, Cancelled, Cache_Refused, Not_Recorded,
}
Notice_Kind :: enum u8 {None, No_Glyph}
Notice :: struct {kind: Notice_Kind, line, column: int, scalar: rune}
MESSAGE_CAP :: 240
Detail :: struct {
	reason:       Reason,
	line, column: int, // 1-based in the request body, columns count characters, 0 unknown
	message:      [MESSAGE_CAP]u8, // UTF-8, cut at a character
	message_len:  int,
	notices:      [4]Notice,
	notice_count: int, // stored ones
	notice_total: int,
}
detail_message :: proc(d: ^Detail) -> string // borrowed from d

render        :: proc(cfg: ^Config, d: ^m.Document, index: int, scratch, result: runtime.Allocator, detail: ^Detail = nil) -> (m.Result, m.Error)
render_cached :: proc(cfg: ^Config, c: ^mc.Cache, d: ^m.Document, index: int, scratch: runtime.Allocator, detail: ^Detail = nil) -> (m.Result, mc.Failure)
```

- `detail` is reset on entry and written only during the call. It holds no pointer.
- On a cache hit or a joined render the work was done elsewhere: a result without pages has `Not_Recorded`, and notices are absent. Refusals before the cache lookup (empty, too long, too many requests, bad index) keep their exact reason. `markup_cache` is not changed. A host that needs the reason calls `render`.
- `markup.Status` is unchanged: `Rejected` for grammar and compiler errors, `Unsupported` for temporary trouble (time, memory, output bytes, no confinement, scratch), `Invalid_Result` for too many pages or pixels, `Limited` for a body or request number over the limit. The reason separates them.

### Callers

| Caller | Effect |
|---|---|
| `odin/typeset/consumer` | compiles unchanged, **but one check changes meaning**. `main.odin:94-103` renders the Typst fragment `#rect(` with `/nonexistent/compiler` and expects `Rejected`. Typst no longer has a grammar check before the launch, so this becomes `Unsupported` with `No_Compiler`. Step 10 changes the check |
| `odin/typeset/replay` | unchanged, it uses only the flight machine |
| `tests/markup_djot/dump` | not a caller: it does not import `odin/typeset` |
| Bukko `library_app/cmd/book_figures.odin` | compiles; more figures draw. Its version check stays. Raise its cache generation when it takes the new pin |
| Bukko `typeset_run/run.odin` | compiles. **Changed meaning:** `Config.compiler = ""` was a grammar check; it now always gives `Unsupported` for Typst with `No_Compiler`. LaTeX still checks its grammar first. Its guard and line search become unnecessary: use `Detail`. Until then its guard only refuses more |

Bukko is not edited here.

## 9. Invariants

- **C1** No compiler process starts except as `/usr/bin/sandbox-exec` with the fixed profile.
- **C2** The document reaches no file outside its job except the listed fonts, no network and no second process.
- **C3** Reap each confirmed child once and bound the wait after kill. Report unresolved waits and retry owned PIDs on subsequent renders. The lifeline kills the compiler group when the parent exits. Crash scratch cleanup remains open.
- **C4** Publication requires every page from 1 through the declared total. Every page must satisfy the PNG and size limits.
- **P1** A Typst document that Rust drew correctly has the same pixels.
- **P2** A result without pages, also the zero `Result` of a transport error, has a reason other than `None`, whoever refused it: `markup.render`, `markup_cache` or this package. Pages with a known missing glyph have a notice.
- **P3** A reported line and column is in the request body as the host gave it, before trimming.
- **P4** Accepted LaTeX has the pixels of its authored Typst equivalent.

**Formal methods.** The flight machine does not change: exceeding memory or output uses the existing abort kind `ABORT_TIMEOUT` (temporary, not cached), and the frame keeps the reason. So `typeset.qnt`,
the Lean limits and their replays stay as they are and must pass. The new arithmetic is three comparisons with constants and gets boundary tests. No new model or proof.

## 10. Ownership and failure

- `Frame` owns the detail during a call and copies it out at the end; the caller owns `^Detail`. No thread is added.
- **Final reason.** `run_inner` and `run_flight` do not see every refusal: `markup.render` returns before the provider for a bad index, a request number or body over the limit and a blank body, and afterwards for a
  refused page set or a failed copy; the cache also returns hits, joins and its own failures. (Observed with `EV/revision/preflight`: these cases return with no launch attempt.) So `render_with` and `render_cached_with`
  call one procedure, `settle_detail`, after `m.render` or `mc.render` and before the copy to the caller. `run_request` sets `Frame.called`. The first matching row decides:

  | Final outcome | Detail |
  |---|---|
  | error `Bad_Index` | `Bad_Index` |
  | error `Out_Of_Memory` | `Out_Of_Memory`, even if the provider made pages |
  | cache failure `Cancelled` | `Cancelled` |
  | cache failure `Recursive`, `Busy`, `Closed`, `Exhausted` | `Cache_Refused`; the returned `Failure` says which |
  | status `Pages` | `None`; notices only if this call ran the provider |
  | provider ran and gave a reason | that reason, place and message |
  | provider ran without a reason, but `markup` refused its pages | `Bad_Output` |
  | request index + 1 above `MAX_RENDER_REQUESTS` | `Too_Many_Requests` |
  | `len(body)` above `MAX_RENDER_BODY_BYTES` | `Too_Long` |
  | trimmed body empty | `Empty` |
  | anything else, which is a cache hit or a join | `Not_Recorded` |

  A row that replaces the provider's reason clears place, message and notices. The error is tested before the status, because the view of a zero `Result` has status `Text`. The last rows repeat the order and constants of
  `odin/markup/render.odin:168-173` on the request borrowed from the document; `markup` is not changed.
- The font links and `err.txt` belong to the job directory, removed by the existing cleanup, which never follows links.
- `err.txt` is opened by a spawn file action (`O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW`, 0600) and read after the reap with a limit. A missing or oversized file gives `Compile_Error` without text.
- Diagnostics: the first line that starts with `main.typ:` and holds `: error: `. The prefix is exact because the argument is relative. Typst counts lines from 1 and columns from 0, in characters (measured). Subtract the 2 header lines, add the trimmed lines; on the first body line add the trimmed columns and, for `.Typst_Math`, subtract the 2 of `$ `. Result below line 1: place 0. Text from ` (searched at` on is cut, so no local path leaks; control characters become blanks.
- `File_Access`: messages that start with `file not found`, `failed to load file`, `failed to download package`, `package not found` or ``path ` ``. For a package the message is replaced by `packages are not available`.
- Exit 1: compiler refusal, `Rejected`, cacheable. 65 or 71: `No_Confinement`, temporary. Any other code or a signal: `Compiler_Failed`; a signal stays temporary.
- A failed footprint read while the child runs is retried at the next poll; 20 in a row abort with `Memory`. Running without the memory limit is not allowed.
- `sys_other.odin` keeps failing every operation, with `No_Confinement`.

## 11. Files

| File in `odin/typeset` | Change |
|---|---|
| `confine.odin` new | profile, argument and environment lists, limits, exit code mapping |
| `source.odin` new | trimming offsets, page rule, header, depth and UTF-8 checks, place mapping |
| `diagnostic.odin` new | `Reason`, `Detail`, `Notice`, parser of the short format, `settle_detail` |
| `coverage.odin`, `coverage_table.odin` new | `cmap` reader, font choice, notices; generated embedded ranges |
| `latex_symbols.odin` new | generated pairs |
| `run.odin` | Typst through `source.odin`; job layout; limits in `wait_for_child`; reasons |
| `typeset.odin`, `sys_darwin.odin`, `sys_other.odin` | parameter `detail`; `realpath`, symlink, stderr file, footprint |
| `latex.odin`, `math.odin`, `emit.odin` | section 7; the emitter keeps the source offset and word of the first refusal |
| `design.md`, `document-grammar.md`, `document-integration.md` | the closed Typst grammar is no longer the control |
| `check.py`, `*_test.odin` | new files, counts and changed expectations; builds the stall program |
| `tests/stall/main.odin` new | program that ignores its arguments and sleeps 30 s, for the tests that need a running child |
| `consumer/main.odin` | the rejection check of step 10 |

Outside: `tests/typeset_full/` (`check.py`, `gen_tables.py`, `mitex_symbols.tsv`, `corpus/`, `expected.tsv`), `mise.toml`, `ODIN-PARITY.md`.

**The closed Typst grammar stays in the tree without use**: `parse_typst` and its helpers in `typst.odin`, `document.odin`, `grammar.qnt`, `tests/grammar`. The gate refuses deleted files, and
`Para` and `inl_*` in `typst.odin` serve LaTeX. `document.odin` and `typst.odin` get a header saying so. Deleting them is a follow-up for the owner. `plan_layout` likewise serves only their tests.

### Gekko gaps

| Need | API wanted | Meanwhile |
|---|---|---|
| Confined start | `spawn_attrs` (or a package beside it) with a profile and parameters, or `sandbox-exec` arguments | `confine.odin` |
| Memory of a child | `child_footprint(pid) -> (bytes: u64, ok: bool)` | one `proc_pid_rusage` binding (libSystem, `RUSAGE_INFO_V2`, `ri_phys_footprint`) in `sys_darwin.odin`; owned, unreaped PIDs only |
| Stderr to a private file | a file action helper | existing `c_fa_addopen` |
| Coverage of a font file | `font_has(path, rune)` | `coverage.odin`, no framework |

Seen twice: starting, timing and killing a compiler exists in Emaki `sys_darwin.odin` and in Bukko `book_figures.odin` (`figure_compiler_verify`). Bukko's `typeset_run/guard.odin` repeats rules that this slice moves into Emaki.

## 12. Tests

Expectations come from the frozen Rust crate, not from Odin. `EV/rust-digests.tsv` has, per page, the size and SHA-256 of `"W H\n"` plus RGBA8. `expected.tsv` has one row per document:
`rust` (digest), `authored FILE` (pixels equal to a hand-written Typst file compiled in the test through the same confinement), or `refused REASON LINE COLUMN [TEXT]`.

- **Typst: all 88 documents.** The 57 Rust pages must match the digests; `ko.typ` and `zh.typ` are `authored` instead, because Rust drew boxes, and `emoji.typ` matches Rust and has a `No_Glyph` notice.
  The 31 others: refused with the reason and place Typst gives, or pages where the superset accepts them. Ten documents contain Japanese.
- **LaTeX: all 70 documents.** `rust` where Rust was right and this slice accepts, `authored` where Rust was wrong or failed, else `refused`. At least 25 give pages, five of them Japanese (`ja`, `ja_doc`, `ja_item`, `bareja` and one new list in a quote).
  Equality with Rust for LaTeX has **not** been measured in this design. If a `rust` row differs, look at the pages: fix the translator, or change the row to `authored` and write the cause here.
- Digests of documents with Japanese hold for the W3 file with SHA-256 `833776a6…3475`. With another file, those rows compare with the same source compiled directly under the test's own arguments, and the check says so. It never passes silently.
- **Hostile**: every row of 5.5, plus a doubling array, a 100000 pt page, `"a"*9999999999` with `deadline_ms = 1000`, 33 page breaks (`Too_Many_Pages`), 12 full pages (`Too_Large`), 11 full pages (drawn; ends the 3-page limit). After each: `stats_balanced` and an empty scratch root.
- **Unit**: places with leading blank lines, CRLF, Japanese before the error, `.Typst_Math`; cut messages; damaged `cmap` tables; each limit at and one above its value; allocation failure at each request.
- **Reasons**: `every_result_without_pages_has_a_reason` renders, directly and through a cache, a nil document, a bad index, a blank region, a body of 65,536 and 65,537 bytes, request 64 and 65, and a failing result allocator,
  and expects the exact row of section 10. Through the cache also: a hit on a refused document, a joined follower, `Closed` and `Cancelled`. A table test covers the rows that need a fault.
- **Missing font**: the font list is a private hook. With an absent path, `日本` gives `Missing_Font` at 1:1 and Latin text still draws.

Mutation controls, each on a copy, each must fail its named test:

| Mutant | Must fail |
|---|---|
| profile allows `file-read*` everywhere | symlink read |
| profile allows `localhost` | loopback proxy receives nothing |
| profile allows `process-fork` | bash fork |
| write rule widened from `OUT` to `JOB` | bash write to `doc` |
| `--root` is the job directory | `#read("/err.txt")` or the font through the root |
| memory check removed | doubling array ends with `Memory` |
| `--pages 1-33` becomes `1-32` | 33 pages become 32 |
| output byte check removed | output limit, with the limit lowered by a hook |
| font 0 not linked | `ja_text.typ` |
| header lines not subtracted | `type_err.typ`, whose error is at line 3, column 14 |
| `phi`→`phi` | `greek.tex` |
| `/` emitted as a fraction | `slashfrac.tex` |
| `settle_detail` returns without change | `every_result_without_pages_has_a_reason` |

### Task

```toml
[tasks."verify:typeset-full"]
description = "Compare confined Typst and LaTeX pages with the frozen Rust version, prove each denial and limit, and run the mutation controls"
depends = ["builds:prepare", "build:port-raven"]
run = '''
set -eu
root=$(python3 -B scripts/odin_paths.py)
ODIN_BUILD_ROOT=$(dirname "$root")
export ODIN_BUILD_ROOT
mise exec typst@0.15.1 -- .raven/raven builds run -- python -B tests/typeset_full/check.py
'''
```

`"verify:typeset-full"` is added to `[tasks.test] depends`. `check.py` takes modes from `scripts/check_modes.py`, uses a private directory under the build root, runs at most 4 compilers at once, prints one line per document,
regenerates both tables and compares them, and fails when fewer than 40 Typst or 20 LaTeX documents ran. It opens no window.

## 13. Left open

1. `emaki-typeset-latex`: `cases`, matrices, `aligned`, `align`, `figure`, tables, `\over`, `\limits`, all delimiters, bare groups, remaining accents, `\ref`, `\footnote`, `\texttt`, `\url`, `\href`. Implemented in [emaki-typeset-latex](emaki-typeset-latex.md); what it leaves open is in its section 11.
2. Glyphs made by code; emoji. Apple's emoji font was not tried.
3. Reasons on a cache hit.
4. Deleting the unused grammar, and Bukko's guard.
5. A hard memory limit.

## 14. Implementation steps

1. Read `odin-coding` and the safety guide. Copy `EV/corpus` and `EV/spec.tsv` (rows and columns used) into `tests/typeset_full`. Write `gen_tables.py` from `EV/cmap.py`; it takes the font directory as an argument and needs it only to regenerate the embedded table. If the directory is absent, the check compares the stored table's hash and says so.
2. `diagnostic.odin` and `source.odin` with unit tests. Pure, no process.
3. `coverage.odin` with its table and damaged-input tests.
4. `sys_darwin.odin`: `fs_real`, `fs_link`, stderr path in `proc_spawn_with`, `child_footprint`; matching stubs in `sys_other.odin`. Keep `Spawn_Seam` and `spawn_test.odin` working. `RUSAGE_INFO_V2` is flavor 2; the footprint is the tenth `u64` when the UUID counts as two. Assert the size and test it on the test process itself.
5. `confine.odin`; change `run_flight` to the job layout of 5.2. Check the two parent directories with `realpath` before use. Keep `Hooks`; add private fields for the font list, limits and profile text.
6. `wait_for_child`: footprint each poll, output size every 20 ms, both through `abort_child(…, ABORT_TIMEOUT)`, after setting the reason. Map exit codes: 65 and 71 use `Action.kind = 1` so that they stay temporary.
7. Route `.Typst`, `.Typst_Fragment` and `.Typst_Math` through `source.odin`. Keep `parse_body` for the old grammar tests. In `collect_pages` keep the exact width check for LaTeX, whose source is generated; for Typst use only `admit_page`. Drop `min_pages`. Page 33 gives `Too_Many_Pages`, a refused area `Too_Large`.
8. Add `detail` to both entry points and to `Frame`. Every return path in `run_inner` and `run_flight` that gives no pages sets a reason, and `settle_detail` (section 10) covers the returns of `markup.render` and `mc.render` that never reach them. The test helpers `direct` and `cached` and the two `Pair` procedures take the detail and assert P2 on every render, transport errors included.
9. LaTeX: positions in the emitter, table, one-argument commands, blocks, text and math corrections, in that order, one test group each.
10. Update tests of `verify:typeset` whose expectation changed: forbidden Typst now launches and is `Rejected` with a reason (`rejected_inputs_remain_visible_without_launching` keeps "no launch" for LaTeX only); `migration_test` quotes and dashes in fragments are now smart, as in Rust; `height_policy_and_real_pagination`, `document_preflight_…`, the cache tests that count launches for refused Typst, and the wrong-size test, which uses LaTeX. List each changed expectation in `design.md`. Do not weaken any other assertion. Update `TESTS_PER_FILE` and `REQUIRED_FILES`.
    - **`stall_compiler`** (`support_test.odin:185`) writes a `#!/bin/sh` script that executes `/bin/sleep`. The profile allows only `EXE`, so the script ends at once with 71 and the tests in `process_test.odin` (3),
      `cache_test.odin`, `cache_flight_test.odin` and `document_raster_test.odin` would never have a running child. The profile is not widened. `check.py` builds `odin/typeset/tests/stall` once in the preflight stage with `-o:none` to
      `RUN_DIR/stall` and writes its path as the third line of `typeset.cfg`. `real_config` requires that line, `stall_compiler` returns the path after checking that the file exists, and `remove_stall` goes away: the tests share one read-only file.
      Measured under `EV/confine.sb` (`EV/revision/stall`): the script gives 71, the native program still runs after 1.5 s under its own name and dies by the group kill. Any other check that runs these tests writes the same three lines.
      These tests now also assert the reason, so that a start refused by the profile cannot pass as the fault under test: `Timed_Out`, `Compiler_Failed` for a signal or a failed wait, `Cancelled`.
    - **`consumer/main.odin:94-103`**: the check without a compiler parses the Odin literal `"::: latex\n\\nosuchcommand{x}\n:::\n"` and expects `Rejected`, the text `\nosuchcommand{x}` and the reason `Unsupported`. (Today's code already gives that
      status and text without a launch attempt.) A second check renders `#rect(` with the real compiler and expects `Rejected`, the text `#rect(`, `Compile_Error` and line 1, column 6; the confined compiler reports `main.typ:3:5: error: unclosed delimiter`.
      Both results are destroyed. The line marked `CONTROL: first result` stays unique for the leak control in `stage_controls`.
11. `tests/typeset_full/check.py` with corpus, hostile documents and controls; the task and its dependency.
12. After every edit the type check of the brief; then `verify:typeset`, `verify:packages`, `verify:typeset-full`, `verify:suite-tasks`, `verify:check-modes`, `verify:safety` and the safety `check.py --base 7e24b1f0`.
13. `ODIN-PARITY.md` rows 198 and 202 and their detail lines: Typst parity by pixels with the number compared; LaTeX partial, with the list in 13.1. Row 202 stays unchecked until that slice is done. Correct the claim that no CJK font is supplied.
