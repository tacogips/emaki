// Bounded, implementation-independent model of the headless formatter
// (odin/format, design.md "Verification scope").
//
// A client holds one retained result (`held`, an owner) and makes calls:
//   format   a text in a language, checked or unchecked, optionally with the
//            first allocation failing; success replaces the owner, any error
//            keeps it byte for byte and exposes no output
//   reformat the retained bytes themselves (borrowed as input)
//   release  the owner (idempotent)
// Texts are byte lists (ints 0..255). Expected bytes come from independent row
// operations over bytes (split on LF, Rust `lines` rules, trims, bracket scan,
// blank-run compression) and from a JSON tree renderer; expected offsets are
// computed from the length of the valid prefix at construction. The
// implementation under test is never consulted. Unicode White_Space beyond
// ASCII and the allocation arithmetic are covered by the Odin unit tests; the
// model's alphabet is ASCII plus targeted corruption bytes.
//
// Every post-state records `op` and all action inputs (canonical values when
// unused), the per-call expectation `ref`, and witnesses of the prior state
// (`pre_*`). `held_lang` and `held_stable` are model-internal bookkeeping that
// gates reformat to calls whose second pass is the identity; the replay decodes
// them but does not observe them.
module format {
  type Val = { c: List[int], s: List[int], p: List[List[int]] }
  type Item = { pc: List[int], ps: List[int], pp: List[int], v: Val }
  type Sc = { q: int, sk: bool, stop: bool, o: int, c: int }
  type Cnt = { n: int, go: bool }
  type MdSt = { out: List[int], pb: bool }
  type CodeSt = { out: List[int], lvl: int }
  type Tail = { bytes: List[int], delta: int }

  var op: str
  var in_lang: str
  var in_checked: bool
  var in_text: List[int]
  var in_fail: bool
  var held: List[int]
  var owned: bool
  var ref: List[int]
  var status: str
  var offset: int
  var held_lang: str
  var held_stable: bool
  var pre_held: List[int]
  var pre_status: str
  var pre_offset: int

  pure val BOOLS: Set[bool] = Set(false, true)
  pure val LINE_LANGS: Set[str] = Set("plain", "markdown", "rust", "typescript")
  pure val ALL_LANGS: Set[str] = Set("plain", "json", "rust", "typescript", "markdown")
  pure val STATUSES: Set[str] = Set("none", "invalid_json", "invalid_utf8", "out_of_memory")

  // ----- byte helpers -----

  pure def imax(a: int, b: int): int = if (a > b) a else b

  pure def last_byte(l: List[int]): int =
    if (length(l) == 0) -1 else l.nth(length(l) - 1)

  pure def ends_lf(l: List[int]): bool = last_byte(l) == 10

  pure def cat_lf(rows: List[List[int]]): List[int] =
    range(0, length(rows)).foldl(List(), (acc, i) =>
      if (i == 0) acc.concat(rows.nth(i)) else acc.append(10).concat(rows.nth(i)))

  pure def spaces(n: int): List[int] =
    range(0, n).foldl(List(), (acc, i) => acc.append(32))

  // Index after the last byte that is not a space or tab.
  pure def keep_len(r: List[int]): int =
    range(0, length(r)).foldl(0, (a, i) => if (r.nth(i) == 32 or r.nth(i) == 9) a else i + 1)

  pure def rtrim_h(r: List[int]): List[int] = r.slice(0, keep_len(r))

  // ASCII members of Unicode White_Space.
  pure def is_ws(b: int): bool = b == 32 or (b >= 9 and b <= 13)
  pure def is_close(b: int): bool = b == 125 or b == 93 or b == 41
  pure def is_open(b: int): bool = b == 123 or b == 91 or b == 40

  pure def split_lf(t: List[int]): List[List[int]] =
    t.foldl(List(List()), (acc, b) =>
      if (b == 10) acc.append(List())
      else acc.replaceAt(length(acc) - 1, acc.nth(length(acc) - 1).append(b)))

  pure def strip_cr(p: List[int]): List[int] =
    if (length(p) == 0) p
    else if (p.nth(length(p) - 1) == 13) p.slice(0, length(p) - 1)
    else p

  // Rust `str::lines`.
  pure def lines_of(t: List[int]): List[List[int]] = {
    val ps = split_lf(t)
    val n = length(ps)
    range(0, n).foldl(List(), (acc, i) =>
      if (i < n - 1) acc.append(strip_cr(ps.nth(i)))
      else if (length(ps.nth(i)) == 0) acc
      else acc.append(ps.nth(i)))
  }

  // ----- PlainText -----

  pure def plain_expect(t: List[int]): List[int] =
    cat_lf(split_lf(t).foldl(List(), (acc, p) => acc.append(rtrim_h(p))))

  // ----- Markdown -----

  pure def md_mk(o: List[int], p: bool): MdSt = { out: o, pb: p }
  pure def cnt(n: int, g: bool): Cnt = { n: n, go: g }
  pure def cs_mk(o: List[int], l: int): CodeSt = { out: o, lvl: l }

  pure def md_step(rows: List[List[int]], a: MdSt, i: int): MdSt = {
    val tr = rtrim_h(rows.nth(i))
    val blank = length(tr) == 0
    if (blank and a.pb) md_mk(a.out, true)
    else md_mk((if (i > 0) a.out.append(10) else a.out).concat(tr), blank)
  }

  pure def md_expect(t: List[int]): List[int] = {
    val rows = lines_of(t)
    val st = range(0, length(rows)).foldl(md_mk(List(), false), (a, i) => md_step(rows, a, i))
    if (ends_lf(t) and last_byte(st.out) != 10) st.out.append(10) else st.out
  }

  // ----- Rust and TypeScript -----

  pure def lead_step(r: List[int], a: Cnt, i: int): Cnt =
    if (a.go and is_ws(r.nth(i))) cnt(a.n + 1, true) else cnt(a.n, false)

  pure def trim_u(r: List[int]): List[int] = {
    val e = range(0, length(r)).foldl(0, (a, i) => if (is_ws(r.nth(i))) a else i + 1)
    val s = range(0, length(r)).foldl(cnt(0, true), (a, i) => lead_step(r, a, i)).n
    if (e == 0) List() else r.slice(s, e)
  }

  pure def close_step(r: List[int], a: Cnt, i: int): Cnt =
    if (a.go and is_close(r.nth(i))) cnt(a.n + 1, true) else cnt(a.n, false)

  pure def lead_closes(r: List[int]): int =
    range(0, length(r)).foldl(cnt(0, true), (a, i) => close_step(r, a, i)).n

  pure def sc_step(r: List[int], a: Sc, k: int): Sc = {
    val b = r.nth(k)
    val nx = if (k + 1 < length(r)) r.nth(k + 1) else -1
    if (a.stop) a
    else if (a.sk) { ...a, sk: false }
    else if (a.q != 0) (if (b == 92) { ...a, sk: true } else if (b == a.q) { ...a, q: 0 } else a)
    else if (b == 47 and nx == 47) { ...a, stop: true }
    else if (b == 34 or b == 39) { ...a, q: b }
    else if (is_open(b)) { ...a, o: a.o + 1 }
    else if (is_close(b)) { ...a, c: a.c + 1 }
    else a
  }

  pure def scan_row(r: List[int]): Sc =
    range(0, length(r)).foldl({ q: 0, sk: false, stop: false, o: 0, c: 0 }, (a, k) => sc_step(r, a, k))

  pure def code_row(a: CodeSt, tr: List[int], sep: List[int]): CodeSt = {
    val lv = imax(0, a.lvl - lead_closes(tr))
    val sc = scan_row(tr)
    cs_mk(sep.concat(spaces(4 * lv)).concat(tr), imax(0, a.lvl + sc.o - sc.c))
  }

  pure def code_step(rows: List[List[int]], a: CodeSt, i: int): CodeSt = {
    val tr = trim_u(rows.nth(i))
    val sep = if (i > 0) a.out.append(10) else a.out
    if (length(tr) == 0) cs_mk(sep, a.lvl) else code_row(a, tr, sep)
  }

  pure def code_expect(t: List[int]): List[int] = {
    val rows = lines_of(t)
    val st = range(0, length(rows)).foldl(cs_mk(List(), 0), (a, i) => code_step(rows, a, i))
    if (ends_lf(t) and last_byte(st.out) != 10) st.out.append(10) else st.out
  }

  pure def expect_lines(lang: str, t: List[int]): List[int] =
    if (lang == "plain") plain_expect(t)
    else if (lang == "markdown") md_expect(t)
    else code_expect(t)

  // ----- JSON tree rendering -----

  pure def leaf(b: List[int]): Val = { c: b, s: b, p: List(b) }
  pure def item_arr(v: Val): Item = { pc: List(), ps: List(), pp: List(), v: v }
  pure def item_obj(k: List[int], v: Val): Item =
    { pc: k.append(58), ps: k.concat(List(32, 58, 32)), pp: k.concat(List(58, 32)), v: v }

  pure def join_c(its: List[Item]): List[int] =
    range(0, length(its)).foldl(List(), (acc, i) =>
      (if (i == 0) acc else acc.append(44)).concat(its.nth(i).pc).concat(its.nth(i).v.c))

  pure def join_s(its: List[Item]): List[int] =
    range(0, length(its)).foldl(List(), (acc, i) =>
      (if (i == 0) acc else acc.concat(List(44, 32))).concat(its.nth(i).ps).concat(its.nth(i).v.s))

  pure def item_lines(its: List[Item], i: int): List[List[int]] = {
    val it = its.nth(i)
    val vl = it.v.p
    val n = length(vl)
    val ls = range(0, n).foldl(List(), (acc, k) =>
      acc.append(List(32, 32).concat(if (k == 0) it.pp.concat(vl.nth(k)) else vl.nth(k))))
    if (i < length(its) - 1) ls.replaceAt(n - 1, ls.nth(n - 1).append(44)) else ls
  }

  pure def all_lines(its: List[Item]): List[List[int]] =
    range(0, length(its)).foldl(List(), (acc, i) => acc.concat(item_lines(its, i)))

  pure def mkv(c: List[int], s: List[int], p: List[List[int]]): Val = { c: c, s: s, p: p }

  pure def container(o: int, cl: int, its: List[Item]): Val =
    if (length(its) == 0) leaf(List(o, cl))
    else mkv(
      List(o).concat(join_c(its)).append(cl),
      List(o).concat(join_s(its)).append(cl),
      List(List(o)).concat(all_lines(its)).append(List(cl))
    )

  pure def arr(vs: List[Val]): Val =
    container(91, 93, range(0, length(vs)).foldl(List(), (acc, i) => acc.append(item_arr(vs.nth(i)))))

  pure def obj(its: List[Item]): Val = container(123, 125, its)

  pure val KEY_A: List[int] = List(34, 97, 34)

  pure val LEAVES: Set[Val] = Set(
    leaf(List(110, 117, 108, 108)),
    leaf(List(116, 114, 117, 101)),
    leaf(List(49)),
    leaf(List(45, 48)),
    leaf(List(48, 46, 53, 101, 43, 49)),
    leaf(List(34, 97, 34)),
    leaf(List(34, 97, 44, 98, 123, 99, 125, 34)),
    leaf(List(34, 92, 34, 120, 34)),
    leaf(List(34, 92, 92, 34)),
    leaf(List(34, 195, 169, 34)),
    leaf(List(34, 92, 117, 68, 56, 48, 48, 34))
  )

  pure val NULLV: Val = leaf(List(110, 117, 108, 108))
  pure val ONEV: Val = leaf(List(49))

  pure val LEVEL1: Set[Val] =
    Set(arr(List()), obj(List()), arr(List(NULLV, ONEV)), obj(List(item_obj(KEY_A, ONEV), item_obj(KEY_A, NULLV))))
      .union(LEAVES.map(a => arr(List(a))))
      .union(LEAVES.map(a => obj(List(item_obj(KEY_A, a)))))

  pure val LEVEL2: Set[Val] =
    LEVEL1.map(a => arr(List(a)))
      .union(LEVEL1.map(a => obj(List(item_obj(KEY_A, a)))))
      .union(LEVEL1.map(a => arr(List(a, NULLV))))

  pure val JSONS: Set[Val] = LEAVES.union(LEVEL1).union(LEVEL2)

  pure def pretty(v: Val): List[int] = cat_lf(v.p).append(10)

  // 0 compact, 1 spaces around separators, 2 compact with outer JSON whitespace.
  pure def variant_text(v: Val, k: int): List[int] =
    if (k == 0) v.c
    else if (k == 1) v.s
    else List(32, 10).concat(v.s).concat(List(9, 13, 10))

  // Tails appended after `[` and one valid element, with the offset of the first
  // error relative to the end of that valid prefix.
  pure val TAILS: Set[Tail] = Set(
    { bytes: List(44, 93), delta: 1 },
    { bytes: List(32, 50, 93), delta: 1 },
    { bytes: List(125), delta: 0 },
    { bytes: List(32), delta: 1 },
    { bytes: List(44, 34, 92, 113, 34, 93), delta: 3 },
    { bytes: List(44, 34, 92, 117, 49, 50, 90, 52, 34, 93), delta: 6 },
    { bytes: List(44, 48, 49, 93), delta: 2 },
    { bytes: List(44, 49, 46, 93), delta: 3 },
    { bytes: List(44, 49, 101, 43, 93), delta: 4 },
    { bytes: List(44, 116, 114, 117, 88, 93), delta: 4 },
    { bytes: List(44, 34, 97, 10, 98, 34, 93), delta: 3 }
  )

  // Unbalanced unchecked JSON: layout falls back to plain trimming.
  pure val FALLBACKS: Set[List[int]] = Set(
    List(34, 97, 98, 99),
    List(34, 97, 92),
    List(34, 97, 32, 9, 10, 32),
    List(91, 49, 44, 32, 10),
    List(123, 34, 97, 34, 58, 10),
    List(91, 91, 49, 93),
    List(123, 34, 97, 34, 58, 91, 49, 44, 50, 125, 32, 32)
  )

  // Byte sequences that make the text malformed UTF-8 at the end of the prefix.
  pure val BAD_UTF8: Set[List[int]] = Set(
    List(128), List(192, 128), List(195), List(224, 128, 128), List(237, 160, 128),
    List(244, 144, 128, 128), List(255), List(226, 130)
  )

  pure val ROWS_PLAIN: Set[List[int]] = Set(
    List(), List(120), List(120, 32), List(32, 120, 9), List(9), List(120, 13)
  )
  pure val ROWS_MD: Set[List[int]] = ROWS_PLAIN.union(Set(List(96, 96, 96, 32), List(35, 32, 120), List(239, 191, 189, 32)))
  pure val ROWS_CODE: Set[List[int]] = Set(
    List(), List(120), List(123), List(125), List(32, 125, 32), List(125, 123),
    List(34, 123, 34), List(120, 32, 47, 47, 32, 123), List(91, 40), List(41, 93)
  )

  pure def rows_for(lang: str): Set[List[int]] =
    if (lang == "plain") ROWS_PLAIN else if (lang == "markdown") ROWS_MD else ROWS_CODE

  // ----- state transitions -----

  action init: bool = all {
    op' = "init",
    in_lang' = "",
    in_checked' = false,
    in_text' = List(),
    in_fail' = false,
    held' = List(),
    owned' = false,
    ref' = List(),
    status' = "none",
    offset' = 0,
    held_lang' = "",
    held_stable' = false,
    pre_held' = List(),
    pre_status' = "none",
    pre_offset' = 0
  }

  // Post-state of one call. Success replaces the owner; any error keeps it.
  action commit(o: str, l: str, ck: bool, t: List[int], fl: bool, st: str, off: int,
                rf: List[int], stable: bool): bool = {
    val ok = st == "none"
    val nh = if (ok) rf else held
    all {
      op' = o,
      in_lang' = l,
      in_checked' = ck,
      in_text' = t,
      in_fail' = fl,
      held' = nh,
      owned' = length(nh) > 0,
      ref' = if (ok) rf else List(),
      status' = st,
      offset' = off,
      held_lang' = if (ok) l else held_lang,
      held_stable' = if (ok) stable else held_stable,
      pre_held' = held,
      pre_status' = status,
      pre_offset' = offset
    }
  }

  // A format call with an expected result. Allocation failure is injected only
  // where the output is nonempty, so a first allocation must happen.
  action call(l: str, ck: bool, t: List[int], fl: bool, st: str, off: int,
              rf: List[int], stable: bool): bool = all {
    fl implies (st == "none" and length(rf) > 0),
    commit("format", l, ck, t, fl, if (fl) "out_of_memory" else st, if (fl) 0 else off, rf, stable)
  }

  // Row-oriented languages: text is the rows joined with LF (and a final LF).
  action do_lines(l: str, ck: bool, rows: List[List[int]], trailing: bool, fl: bool): bool = {
    val t = if (trailing) cat_lf(rows).append(10) else cat_lf(rows)
    // `stable` records that reformatting the output reproduces it. That holds
    // for plain text in general (proofs/Format.lean `plainFields_idempotent`),
    // but for Markdown it is a property of the ROWS_MD alphabet, not of the
    // formatter: Markdown splits like Rust `str::lines` (a CR directly before LF
    // is part of the separator) and then trims only ASCII space and tab, so a
    // row ending in CR followed by a space or tab, or in two CRs, exposes a CR
    // that the second pass consumes ("x\r \n" -> "x\r\n" -> "x\n"). No ROWS_MD
    // row has that shape (a row ending in one CR is consumed as the separator on
    // the first pass), so the claim holds here. Adding such a row requires
    // setting `stable` to false for "markdown", or `safe` and replay break.
    val stable = l == "plain" or l == "markdown"
    call(l, ck, t, fl, "none", 0, expect_lines(l, t), stable)
  }

  // Valid JSON in one of three whitespace variants.
  action do_json_ok(v: Val, k: int, ck: bool, fl: bool): bool =
    call("json", ck, variant_text(v, k), fl, "none", 0, pretty(v), true)

  // Valid prefix `[` and one leaf, then a corrupting tail.
  action do_json_tail(e: Val, tl: Tail): bool = {
    val prefix = List(91).concat(e.c)
    call("json", true, prefix.concat(tl.bytes), false, "invalid_json", length(prefix) + tl.delta, List(), false)
  }

  // Trailing garbage after a complete value.
  action do_json_trailing(v: Val): bool =
    call("json", true, v.c.concat(List(32, 50)), false, "invalid_json", length(v.c) + 1, List(), false)

  // The valid text with its last byte removed: the first error is at EOF.
  action do_json_truncated(v: Val): bool = {
    val n = length(v.c) - 1
    call("json", true, v.c.slice(0, n), false, "invalid_json", n, List(), false)
  }

  // Unchecked unbalanced JSON: the expected bytes are the plain trim.
  action do_json_fallback(t: List[int]): bool =
    call("json", false, t, false, "none", 0, plain_expect(t), false)

  // Malformed UTF-8 after a valid prefix, in any language and either entry point.
  action do_utf8(l: str, ck: bool, prefix: List[int], bad: List[int]): bool =
    call(l, ck, prefix.concat(bad), false, "invalid_utf8", length(prefix), List(), false)

  // The retained result is borrowed as input. Its second pass is the identity.
  action do_reformat(l: str, ck: bool, fl: bool): bool = all {
    owned,
    held_stable,
    l == held_lang,
    commit("reformat", l, ck, held, fl, if (fl) "out_of_memory" else "none", 0, held, true)
  }

  action do_release: bool = all {
    op' = "release",
    in_lang' = "",
    in_checked' = false,
    in_text' = List(),
    in_fail' = false,
    held' = List(),
    owned' = false,
    ref' = List(),
    status' = status,
    offset' = offset,
    held_lang' = "",
    held_stable' = false,
    pre_held' = held,
    pre_status' = status,
    pre_offset' = offset
  }

  // ----- nondeterministic steps -----

  action step_lines: bool = {
    nondet l = LINE_LANGS.oneOf()
    nondet ck = BOOLS.oneOf()
    nondet n = Set(1, 2, 3).oneOf()
    nondet a = rows_for(l).oneOf()
    nondet b = rows_for(l).oneOf()
    nondet c = rows_for(l).oneOf()
    nondet trailing = BOOLS.oneOf()
    nondet fl = BOOLS.oneOf()
    do_lines(l, ck, List(a, b, c).slice(0, n), trailing, fl)
  }

  action step_json_ok: bool = {
    nondet v = JSONS.oneOf()
    nondet k = Set(0, 1, 2).oneOf()
    nondet ck = BOOLS.oneOf()
    nondet fl = BOOLS.oneOf()
    do_json_ok(v, k, ck, fl)
  }

  action step_json_tail: bool = {
    nondet e = LEAVES.oneOf()
    nondet tl = TAILS.oneOf()
    do_json_tail(e, tl)
  }

  action step_json_trailing: bool = {
    nondet v = JSONS.oneOf()
    do_json_trailing(v)
  }

  action step_json_truncated: bool = {
    nondet v = JSONS.oneOf()
    do_json_truncated(v)
  }

  action step_json_fallback: bool = {
    nondet t = FALLBACKS.oneOf()
    do_json_fallback(t)
  }

  action step_utf8: bool = {
    nondet l = ALL_LANGS.oneOf()
    nondet ck = BOOLS.oneOf()
    nondet pre = ROWS_PLAIN.oneOf()
    nondet bad = BAD_UTF8.oneOf()
    do_utf8(l, ck, pre, bad)
  }

  action step_reformat: bool = {
    nondet l = ALL_LANGS.oneOf()
    nondet ck = BOOLS.oneOf()
    nondet fl = BOOLS.oneOf()
    do_reformat(l, ck, fl)
  }

  action step: bool = any {
    step_lines,
    step_json_ok,
    step_json_tail,
    step_json_trailing,
    step_json_truncated,
    step_json_fallback,
    step_utf8,
    step_reformat,
    do_release
  }

  // ----- invariant -----

  val safe: bool = and {
    STATUSES.contains(status),
    offset >= 0,
    // Only calls supply input. A release keeps the last diagnostic and
    // its offset, including repeated releases, as checked below.
    ((op == "format" or op == "reformat") and
      (status == "invalid_json" or status == "invalid_utf8")) implies offset <= length(in_text),
    (status == "none" or status == "out_of_memory") implies offset == 0,
    owned == (length(held) > 0),
    // a failed call exposes no output and keeps the previous owner byte for byte
    (op == "format" or op == "reformat") implies and {
      status != "none" implies (held == pre_held and ref == List()),
      status == "none" implies (held == ref),
      in_fail implies status == "out_of_memory",
      status == "out_of_memory" implies in_fail,
      status == "invalid_json" implies (in_lang == "json" and in_checked)
    },
    // reformat borrows the retained bytes, and valid output is stable
    op == "reformat" implies and {
      in_text == pre_held,
      status == "none" implies (held == pre_held),
      (in_lang == "json" and status != "out_of_memory") implies status == "none"
    },
    op == "release" implies and {
      held == List(),
      ref == List(),
      status == pre_status,
      offset == pre_offset,
      not(owned)
    },
    op == "init" implies and {
      held == List(),
      ref == List(),
      status == "none",
      offset == 0,
      in_text == List(),
      not(in_fail)
    }
  }

  // ----- named runs (each path of design.md "Verification scope") -----

  // "a \r\nb\t\n" -> "a \r\nb\n"; CR is kept and the pass is stable.
  run plainTest = init
    .then(do_lines("plain", true, List(List(97, 32, 13), List(98, 9)), true, false))
    .expect(held == List(97, 32, 13, 10, 98, 10) and status == "none" and owned)
    .then(do_reformat("plain", true, false))
    .expect(held == List(97, 32, 13, 10, 98, 10) and op == "reformat")

  // "a  \n\n\n b\n" -> "a\n\n b\n"
  run markdownTest = init
    .then(do_lines("markdown", false, List(List(97, 32, 32), List(), List(), List(32, 98)), true, false))
    .expect(held == List(97, 10, 10, 32, 98, 10))
    .then(do_reformat("markdown", true, false))
    .expect(held == List(97, 10, 10, 32, 98, 10))

  // "{\nx\n}\n" -> "{\n    x\n}\n"
  run rustTest = init
    .then(do_lines("rust", true, List(List(123), List(120), List(125)), true, false))
    .expect(held == List(123, 10, 32, 32, 32, 32, 120, 10, 125, 10))
    .then(do_lines("rust", false, List(List(34, 123, 34), List(120)), false, false))
    .expect(held == List(34, 123, 34, 10, 120))

  // Leading mixed closers consume the level once; unquoted `//` ends the count.
  run typescriptTest = init
    .then(do_lines("typescript", true, List(List(123), List(91), List(41, 93, 125), List(120)), false, false))
    .expect(held == List(123, 10, 32, 32, 32, 32, 91, 10, 41, 93, 125, 10, 120))
    .then(do_lines("typescript", true, List(List(120, 32, 47, 47, 32, 123), List(120)), true, false))
    .expect(held == List(120, 32, 47, 47, 32, 123, 10, 120, 10))

  // `[{},[]]` -> "[\n  {},\n  []\n]\n", then a stable checked second pass.
  run nestedJsonTest = init
    .then(do_json_ok(arr(List(obj(List()), arr(List()))), 0, true, false))
    .expect(held == List(91, 10, 32, 32, 123, 125, 44, 10, 32, 32, 91, 93, 10, 93, 10))
    .then(do_reformat("json", true, false))
    .expect(held == List(91, 10, 32, 32, 123, 125, 44, 10, 32, 32, 91, 93, 10, 93, 10))
    .then(do_json_ok(obj(List(item_obj(KEY_A, arr(List(ONEV))))), 1, true, false))
    .expect(held == List(123, 10, 32, 32, 34, 97, 34, 58, 32, 91, 10, 32, 32, 32, 32, 49, 10, 32, 32, 93, 10, 125, 10))

  // `["\"x","\q"]`: the invalid escape is at byte 9, after an escaped quote.
  run escapeOffsetTest = init
    .then(do_json_ok(arr(List(NULLV)), 0, true, false))
    .then(do_json_tail(leaf(List(34, 92, 34, 120, 34)), { bytes: List(44, 34, 92, 113, 34, 93), delta: 3 }))
    .expect(status == "invalid_json" and offset == 9 and held == pre_held and ref == List())
    .then(do_json_tail(leaf(List(34, 97, 34)), { bytes: List(44, 34, 92, 117, 49, 50, 90, 52, 34, 93), delta: 6 }))
    .expect(status == "invalid_json" and offset == 1 + 3 + 6)
    .then(do_utf8("json", true, List(120, 32), List(195)))
    .expect(status == "invalid_utf8" and offset == 2 and held == pre_held)

  // Seed 12345: release has no input but preserves a nonzero error offset.
  run releaseDiagnosticTest = init
    .then(do_json_tail(leaf(List(34, 97, 34)), { bytes: List(44, 34, 92, 117, 49, 50, 90, 52, 34, 93), delta: 6 }))
    .expect(safe and status == "invalid_json" and offset == 10)
    .then(do_release)
    .expect(safe and status == "invalid_json" and offset == 10 and in_text == List())

  // Unbalanced unchecked JSON falls back to the plain trim of the original.
  run fallbackTest = init
    .then(do_json_fallback(List(34, 97, 32, 9, 10, 32)))
    .expect(held == List(34, 97, 10) and status == "none")
    .then(do_json_fallback(List(91, 49, 44, 32, 10)))
    .expect(held == List(91, 49, 44, 10))
    .then(do_json_ok(arr(List(NULLV)), 2, false, false))
    .expect(held == List(91, 10, 32, 32, 110, 117, 108, 108, 10, 93, 10))

  // An injected allocation failure keeps the owner; release is idempotent.
  run rollbackReleaseTest = init
    .then(do_lines("plain", true, List(List(120, 32)), true, false))
    .expect(held == List(120, 10))
    .then(do_lines("plain", true, List(List(121, 9)), true, true))
    .expect(status == "out_of_memory" and offset == 0 and held == List(120, 10) and ref == List())
    .then(do_reformat("plain", true, true))
    .expect(status == "out_of_memory" and held == List(120, 10) and in_text == List(120, 10))
    .then(do_utf8("markdown", false, List(120), List(128)))
    .expect(status == "invalid_utf8" and offset == 1 and held == List(120, 10))
    .then(do_release)
    .expect(held == List() and not(owned) and status == "invalid_utf8" and offset == 1)
    .then(do_release)
    .expect(held == List() and not(owned) and op == "release")
    .then(do_lines("plain", false, List(List()), false, false))
    .expect(held == List() and status == "none" and not(owned))
}
