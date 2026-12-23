"""Ordered differential inputs, case classes and hand authored divergence records.

Neither parser writes anything here. A `strict` case must match the frozen Rust
record. A divergence case names an ID from djot-differential.md and carries the
record Odin must produce (`odin`) and the record the pinned Rust must produce
(`rust`). The declared difference is the difference of those two hand written
records. The Rust records come from source inspection and stay unconfirmed until
the first paired run.
"""

FAMILIES = ("opacity", "nesting", "unicode", "lists", "tables", "links", "images", "escapes")
DIVERGENCES = tuple(f"D{n}" for n in range(1, 13))


def _hex(text):
    return text.encode().hex() or "-"


def run(text, style="-", href=None):
    return (text, style, "-" if href is None else "+" + (href.encode().hex()))


def block(kind, line, *runs, level=None, marker=None, depth=0, src=None):
    fields = {"kind": kind, "line": str(line)}
    if level is not None:
        fields["level"] = str(level)
    if marker is not None:
        fields["marker"] = _hex(marker)
        fields["depth"] = str(depth)
    if src is not None:
        fields["src"] = _hex(src)
    if kind == "typeset":
        return fields
    fields["text"] = _hex("".join(r[0] for r in runs))
    fields["runs"] = str(len(runs))
    at = 0
    for k, (text, style, href) in enumerate(runs):
        end = at + len(text.encode())
        fields[f"run.{k}.span"] = f"{at}..{end}"
        fields[f"run.{k}.style"] = style
        fields[f"run.{k}.href"] = href
        at = end
    return fields


def record(*blocks, targets=(), math=(), calls=()):
    out = {"blocks": str(len(blocks))}
    for i, fields in enumerate(blocks):
        out.update({f"block.{i}.{name}": value for name, value in fields.items()})
    out["targets"] = str(len(targets))
    out.update({f"target.{i}": _hex(t) for i, t in enumerate(targets)})
    out["math"] = str(len(math))
    out.update({f"math.{i}": _hex(body) for i, body in enumerate(math)})
    out["calls"] = str(len(calls))
    for i, (syntax, line, body) in enumerate(calls):
        out.update({f"call.{i}.syntax": syntax, f"call.{i}.line": str(line), f"call.{i}.body": _hex(body)})
    return out


def strict(case_id, family, source, control=None, mode="cb"):
    return {"id": case_id, "class": "strict", "family": family, "source": source, "control": control, "mode": mode}


def divergence(case_id, ident, family, source, rust, odin, mode="cb"):
    return {"id": case_id, "class": ident, "family": family, "source": source, "rust": rust, "odin": odin,
            "control": None, "mode": mode}


TOKEN = "\ue0000\ue001"
_FENCES = 65
_MANY = "```latex\nx\n```\n\n" * _FENCES
_MANY_CALLS = [("latex", 4 * i, "x\n") for i in range(_FENCES)]

CASES = [
    # Opacity
    strict("opacity_div_then_image", "opacity", "::: typst\n![h](h.png)\n:::\n\n![v](v.png)\n"),
    strict("opacity_nested_div", "opacity", "::: tex\n::: latex\n![h](h.png)\n:::\n:::\n\n![v](v.png)\n"),
    strict("opacity_quoted_closed", "opacity", "> ```\n> ![h](h.png)\n> ```\n\n![v](v.png)\n"),
    strict("opacity_code", "opacity", "```\n![h](h.png)\n```\n"),
    strict("opacity_typ", "opacity", "``` typ\nx\n```\n"),
    strict("opacity_typst_math", "opacity", "::: typst-math\nx\n:::\n"),
    strict("opacity_latex_math", "opacity", "```latex-math\nx\n```\n"),
    strict("opacity_near_miss", "opacity", "```Typst\nx\n```\n"),
    # Nesting
    strict("nesting_closed", "nesting", "*a _b {-[`c`](u)-} d_ e* f\n"),
    strict("nesting_crossed_strong", "nesting", "*a _b* c_ d\n"),
    strict("nesting_crossed_emphasis", "nesting", "_a *b_ c* d\n"),
    strict("nesting_omitted", "nesting", "*a _b\n\nc\n"),
    strict("nesting_verbatim_padding", "nesting", "`` `a` `` b\n"),
    # Unicode and lines
    strict("unicode_split_image", "unicode", "日e\u0301😀 ![i](i.png) 後\n"),
    strict("unicode_lf", "unicode", "日\nb\n\nc", control="D11"),
    divergence(
        "unicode_crlf", "D11", "unicode", "日\r\nb\r\n\r\nc\r\n",
        rust=record(block("paragraph", 0, run("日\r b")), block("paragraph", 3, run("c"))),
        odin=record(block("paragraph", 0, run("日 b")), block("paragraph", 3, run("c"))),
    ),
    strict("unicode_hard_break", "unicode", "é\\\nb\n", control="D11"),
    strict("unicode_image_then_next_line", "unicode", "a ![](i.png)\nb\n"),
    strict("unicode_split_math", "unicode", "日e\u0301😀 $$`x` 後\n"),
    divergence(
        "unicode_crlf_hard_break", "D11", "unicode", "é\\\r\nb\r\n",
        rust=record(block("paragraph", 0, run("é\r b"))),
        odin=record(block("paragraph", 0, run("é\nb"))),
    ),
    # Lists
    strict("lists_ordered", "lists", "3. a\n4. b\n\nc\n"),
    strict("lists_resume", "lists", "3. a\n\n   - x\n\n4. b\n\nc\n"),
    strict("lists_nested_quote", "lists", "> - a\n>\n>   - [x] b\n>\n> c\n"),
    strict("lists_bad_task", "lists", "- [y] a\n"),
    strict("lists_alpha", "lists", "a. b\n"),
    # Tables
    strict("tables_header", "tables", "| a | b |\n|---|---|\n| c | d |\n\ne\n"),
    strict("tables_short_separator", "tables", "| a | b |\n|--|--|\n"),
    strict("tables_verbatim_pipe", "tables", "| a\\|b | `|` |\n"),
    strict("tables_empty_cell", "tables", "| a |  |\n"),
    # Links
    strict("links_empty", "links", "[a]() [b](u) [c](u) d\n", control="D12"),
    divergence(
        "links_balanced", "D12", "links", "[a](u(v)w)\n",
        rust=record(block("paragraph", 0, run("a", href="u(v"), run("w)"))),
        odin=record(block("paragraph", 0, run("a", href="u(v)w"))),
    ),
    strict("links_broken", "links", "[a](u(v\n"),
    strict("links_unresolved", "links", "[a][missing]\n"),
    # Images
    strict("images_repeated", "images", "![](i.png) ![*s*](i.png)\n"),
    strict("images_linked", "images", "[![a](i.png)](u)\n"),
    strict("images_attribute", "images", "![a](i.png){title=\"} x\"}\n"),
    strict("images_broken_attribute", "images", "![a](i.png){title=\n"),
    strict("images_escaped", "images", "\\![a](u) \\\\![b](i.png)\n"),
    # Escapes and code
    strict("escapes_backslashes", "escapes", "\\* \\\\* a\\ b...--c---d\n"),
    strict("escapes_quotes", "escapes", "\"b\" 'c' d\n"),
    strict("escapes_display_math", "escapes", "$$`x`\n"),
    strict("escapes_raw_block", "escapes", "``` =html\n<b>\n```\n"),
    strict("escapes_closed_fence", "escapes", "```\nabc\n```\n"),
    strict("escapes_blank_display_math", "escapes", "$$` `\n"),
    strict("escapes_blank_fence", "escapes", "```typst\n\n```\n"),

    # D1 unknown class div
    strict("d1_control", "opacity", "::: typst\n![a](hidden.png)\n:::\n", control="D1"),
    divergence(
        "d1_unknown_div", "D1", "opacity", "::: note\n![a](hidden.png)\n:::\n",
        rust=record(block("image", 1, run("a"), src="hidden.png"), targets=["hidden.png"]),
        odin=record(block("code", 0, run("::: note\n![a](hidden.png)\n:::"))),
    ),
    # D2 unclosed fence
    strict("d2_control", "escapes", "```\nab\n```\n", control="D2"),
    divergence(
        "d2_unclosed_fence", "D2", "escapes", "```\nabc\n",
        rust=record(block("code", 0, run("abc\n"))),
        odin=record(block("code", 0, run("```\nabc\n"))),
    ),
    # D3 quoted opaque region
    strict("d3_control", "opacity", "```typst\n#x\n```\n", control="D3"),
    divergence(
        "d3_quoted_typst", "D3", "opacity", "> ```typst\n> #x\n> ```\n",
        rust=record(block("typeset", 0), calls=[("typst_fragment", 0, "> #x\n> ")]),
        odin=record(block("typeset", 0), calls=[("typst_fragment", 0, "#x\n")]),
    ),
    # D4 requests beyond 64
    strict("d4_control", "escapes", "```latex\nx\n```\n\n" * 64, control="D4"),
    divergence(
        "d4_sixty_five", "D4", "escapes", _MANY,
        rust=record(*[block("typeset", 4 * i) for i in range(64)], block("code", 256, run("x\n")),
                    calls=_MANY_CALLS[:64]),
        odin=record(*[block("typeset", 4 * i) for i in range(_FENCES)], calls=_MANY_CALLS),
    ),
    # D5 inline math
    strict("d5_control", "escapes", "a `x` b\n", control="D5"),
    divergence(
        "d5_inline_math", "D5", "escapes", "a $`x` b\n",
        rust=record(block("paragraph", 0, run(f"a {TOKEN} b")), math=["x"]),
        odin=record(block("paragraph", 0, run("a "), run(TOKEN, "c"), run(" b")), math=["x"]),
    ),
    divergence(
        "d5_without_callback", "D5", "escapes", "a $`x` b\n", mode="nocb",
        rust=record(block("paragraph", 0, run("a ")), block("typeset", 0), block("paragraph", 0, run(" b")),
                    calls=[("latex_math", 0, "x")]),
        odin=record(block("paragraph", 0, run("a "), run(TOKEN, "c"), run(" b")), math=["x"]),
    ),
    # D6 resumption after display math
    strict("d6_control", "lists", "- b $$`x`\n", control="D6"),
    divergence(
        "d6_math_first_in_item", "D6", "lists", "- $$`x` b\n",
        rust=record(block("typeset", 0), block("list", 0, run(" b"), marker="•"), calls=[("latex_math", 0, "x")]),
        odin=record(block("typeset", 0), block("paragraph", 0, run(" b")), calls=[("latex_math", 0, "x")]),
    ),
    # D7 restricted block starts
    strict("d7_control", "lists", "a\n\n- b\n", control="D7"),
    divergence(
        "d7_list_interrupts", "D7", "lists", "a\n- b\n",
        rust=record(block("paragraph", 0, run("a - b"))),
        odin=record(block("paragraph", 0, run("a")), block("list", 1, run("b"), marker="•")),
    ),
    # D8 math inside a label
    strict("d8_control", "links", "[a `x`](u)\n", control="D8"),
    divergence(
        "d8_math_in_label", "D8", "links", "[a $`x`](u)\n",
        rust=record(block("paragraph", 0, run(f"a {TOKEN}", href="u")), math=["x"]),
        odin=record(block("paragraph", 0, run("a ", href="u"), run("$`x`", "c", href="u"))),
    ),
    # D9 unmatched quote
    strict("d9_control", "escapes", "\"b\" c\n", control="D9"),
    divergence(
        "d9_unmatched_quote", "D9", "escapes", "a \"b\n",
        rust=record(block("paragraph", 0, run("a “b"))),
        odin=record(block("paragraph", 0, run("a \"b"))),
    ),
    # D10 reference links
    strict("d10_control", "links", "[a](u)\n", control="D10"),
    divergence(
        "d10_reference_link", "D10", "links", "[a][r]\n\n[r]: u\n",
        rust=record(block("paragraph", 0, run("a", href="u"))),
        odin=record(block("paragraph", 0, run("[a][r]"))),
    ),
]
