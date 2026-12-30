"""Ordered differential inputs, case classes and hand authored divergence records.

Neither parser writes anything here. A `strict` case must match the frozen Rust
record. A divergence case names an ID from djot-differential.md and carries the
record Odin must produce (`odin`) and the record the pinned Rust must produce
(`rust`). The declared difference is the difference of those two hand written
records. The Rust records come from source inspection and stay unconfirmed until
the first paired run.
"""

FAMILIES = ("opacity", "nesting", "unicode", "lists", "tables", "links", "images", "escapes",
            "delimiters", "autolinks", "headings", "footnotes", "raw", "braced", "attributes", "divs",
            "identifiers")
DIVERGENCES = tuple(f"D{n}" for n in range(1, 18) if n not in (10, 13, 16))

import last_cases
import line_cases
import rest_cases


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
    # A direct link beside the references
    strict("d10_control", "links", "[a](u)\n"),
]

_S = {
    "lists": {
        "lists_roman": "i. a\n\nii. b\n",
        "lists_roman_tight": "iv. a\nv. b\n",
        "lists_roman_upper_paren": "MCMXCIV) z\n",
        "lists_roman_becomes_alpha": "i. a\nj. b\n",
        "lists_roman_repeat_then_alpha": "i. a\ni. b\nj. c\n",
        "lists_roman_then_other_alpha": "i. a\nii. b\nj. c\n",
        "lists_roman_word": "mix. foo\n",
        "lists_roman_thirteen": "iiiiiiiiiiiii. a\n",
        "lists_roman_fourteen": "iiiiiiiiiiiiii. a\n",
        "lists_roman_mixed_case": "Iv. a\n",
        "lists_roman_delimiters_differ": "i) a\ni. b\n",
        "lists_roman_case_differs": "I. a\ni. b\n",
        "lists_c_d": "c. a\nd. b\n",
        "lists_v_w": "v. a\nw. b\n",
        "lists_x_y_z": "x. a\ny. b\nz. c\n",
        "lists_m_n": "m. a\nn. b\nc. d\n",
        "lists_alpha_through_roman": "b. x\nc. y\nd. z",
        "lists_alpha_gap": "b. x\nd. y\n",
        "lists_roman_then_b": "i. a\nb. c\n",
        "lists_paren_alpha": "(a) x\n(b) y\n",
        "lists_paren_decimal": "(1) x\n(2) y\n",
        "lists_paren_roman": "(iv) x\n",
        "lists_paren_unclosed": "(i. x\n",
        "lists_paren_nested": "(a) x\n\n    (i) y\n    (ii) z\n\n(b) w\n",
        "lists_renumber_over_paragraph": "i. a\n\n   para\n\nj. b\n",
        "lists_renumber_image_first": "i. ![](p.png)\nj. b\n",
        "lists_quoted_roman": "> i. a\n> j. b\n",
        "lists_open_text": "text\nc. x\n",
        "lists_open_text_paren": "text\n(1) x\n",
        "lists_alpha_after_bullet": "- x\nb. y\n",
        "lists_alpha_indented": "a. x\n b. y\n",
        "lists_after_heading": "# h\nc. x\n",
    },
    "tables": {
        "tables_align": "| a | b |\n|:--|--:|\n| c | d |\n",
        "tables_align_center": "| a |\n|:-:|\n",
        "tables_align_left_short": "| a |\n|:-|\n",
        "tables_align_right_short": "| a |\n|-:|\n",
        "tables_lone_colon": "| a |\n|:|\n",
        "tables_two_colons": "| a |\n|::|\n",
        "tables_inner_colon": "| a |\n|-:-|\n",
        "tables_style_stays_in_cell": "| ^a | b^ |\n",
        "tables_strong_stays_in_cell": "| *a | b* |\n",
    },
    "links": {
        "links_ref": "[a][r]\n\n[r]: u\n",
        "links_ref_before": "[r]: u\n\n[a][r]\n",
        "links_ref_twice": "[a][r] [b][r]\n\n[r]: u\n",
        "links_ref_last_wins": "[r]: u\n[r]: v\n\n[a][r]\n",
        "links_ref_empty_url": "[r]:\n\n[a][r]\n",
        "links_ref_tight_url": "[r]:u\n\n[a][r]\n",
        "links_ref_raw_url": "[r]: a\\_b c\n\n[a][r]\n",
        "links_ref_multiline_url": "[r]: u\n  v\n\n[a][r]\n",
        "links_ref_attribute": "[a][r]{.c}\n\n[r]: u\n",
        "links_ref_then_paren": "[a][r](u)\n\n[r]: v\n",
        "links_ref_split_label": "[a][my\nlab]\n\n[my lab]: u\n",
        "links_ref_case": "[x][A]\n\n[a]: u\n",
        "links_ref_contexts": "# [a][r]\n\n- [b][r] x\n\n> [c][r]\n\n| [d][r] | e |\n\n[r]: u\n",
        "links_ref_around_image": "[![a][m]][r]\n\n[r]: u\n[m]: i.png\n",
        "links_collapsed": "[a][]\n\n[a]: u\n",
        "links_collapsed_undefined": "[a][]\n",
        "links_collapsed_styled": "[*a* `b` \\* c][]\n\n[a b * c]: u\n",
        "links_collapsed_smart": "[\"q\" a...b -- c][]\n",
        "links_collapsed_lines": "[a\nb][]\n\n[a b]: u\n",
        "links_collapsed_subscript": "[H~2~O][]\n\n[H2O]: u\n",
        "links_def_in_text": "a\n[r]: u\n\n[a][r]\n",
        "links_def_in_item_text": "- a\n  [r]: u\n\n[a][r]\n",
        "links_def_after_item": "- a\n[r]: u\n\n[a][r]\n",
        "links_def_only_item": "1. [r]: u\n2. b\n\n[a][r]\n",
        "links_def_in_quote": "> [r]: u\n>  more\n\n[a][r]\n",
        "links_def_in_code": "```\n[r]: u\n```\n\n[a][r]\n",
        "links_def_then_text": "[r]: u\ntext\n\n[a][r]\n",
        "links_def_escaped_opener": "\\[r]: u\n\n[a][r]\n",
    },
    "images": {
        "images_ref": "x ![a][r] y\n\n[r]: i.png\n",
        "images_ref_undefined": "![a][m]\n",
        "images_collapsed": "![*a*][] x\n",
        "images_collapsed_defined": "![a][]\n\n[a]: i.png\n",
    },
    "autolinks": {
        "autolinks_url": "x <http://a_b_c*d> y\n",
        "autolinks_mail": "<a@b.c>\n",
        "autolinks_plain_tag": "<a>\n",
        "autolinks_space": "<http://a b>\n",
        "autolinks_restart": "<a<http://x>\n",
        "autolinks_open": "<http://a",
        "autolinks_styled": "*<http://a>*\n",
        "autolinks_hides_closer": "*<a:b*>\n",
        "autolinks_in_link": "[<http://a> b](u)\n",
        "autolinks_in_image": "![<http://a>](i.png)\n",
        "autolinks_escaped": "\\<http://a>\n",
        "autolinks_backslash": "<http://a\\>b>\n",
        "autolinks_code": "`<http://a>`\n",
        "autolinks_cell": "| <http://a|b> | c |\n",
        "autolinks_unicode": "a<日:本>d\n",
    },
    "delimiters": {
        "delimiters_plain": "x^2^ H~2~O {+i+} {=m=}\n",
        "delimiters_braced": "{^x^} {~y~}\n",
        "delimiters_spaces": "{+ x +} {= a b =}\n",
        "delimiters_open": "{+x {=y {^z^ ^w^}\n",
        "delimiters_unopened": "x+} a+b=c\n",
        "delimiters_empty": "{++} {==}\n",
        "delimiters_padded": "a^ b^ c^d ^\n",
        "delimiters_escaped": "x\\^2\\^\n",
        "delimiters_code": "`^x^` {=`a=}`=}\n",
        "delimiters_crossed": "*a^b*c^\n",
        "delimiters_crossed_back": "^a*b^c*\n",
        "delimiters_nested": "{+a {=b=} c+} ^a{^b^}c^\n",
        "delimiters_inner_sign": "{+a+b+} {=a=b=} {^a^b^}\n",
        "delimiters_styled": "{=*a* `b` [c](u)=} *{=d=}*\n",
        "delimiters_in_labels": "[a^2^](u) ![b~2~](i.png)\n",
        "delimiters_lines": "{=a\nb=}\n",
        "delimiters_tildes": "~5 and ~6\n",
        "delimiters_brackets": "^[a]^\n",
    },
    "headings": {
        "headings_lazy": "# a\nb\n\nc\n",
        "headings_same_level": "# a\n# b\nc\n# d\n",
        "headings_deeper": "# a\n## b\n",
        "headings_shallower": "## a\n# b\nc\n",
        "headings_bare_hash": "# a\n#\nb\n",
        "headings_seven": "####### a\n####### b\n",
        "headings_six_after_seven": "####### a\n###### b\n",
        "headings_styled": "# a *b\nc* d\n",
        "headings_hard_break": "# a\\\nb\n",
        "headings_image_line": "# a\n![i](i.png)\n",
        "headings_near_hash": "# a\n#b\n",
        "headings_caret": "# a\n^ c\n",
        "headings_quote_ends": "# a\n> q\n",
        "headings_quoted": "> # a\n> b\n",
        "headings_quoted_break": "> # a\n>\n> b\n",
        "headings_list_ends": "# a\n- x\n",
        "headings_table_ends": "# a\n| t |\n",
        "headings_code_ends": "# a\n```\nc\n```\n",
        "headings_rule_ends": "# a\n---\n",
        "headings_definition_ends": "# a\n[r]: u\n\n[z][r]\n",
        "headings_in_item": "- x\n\n  # a\n  b\n",
        "headings_attribute_like": "# a\n{=b=}\n",
    },
    "footnotes": {
        "footnotes_note": "x[^a]\n\n[^a]: note\n",
        "footnotes_lazy": "[^a]: note\nlazy\n",
        "footnotes_tight": "[^a]:x\n",
        "footnotes_spaced_label": "x[^a b]\n\n[^a b]: y\n",
        "footnotes_adjacent": "  [^a]: x\n[^b]: y\n[^a]: z\n",
        "footnotes_blocks": "[^a]: one\n\n  two\n\n  - x\n  - y\n\nafter\n",
        "footnotes_open_text": "text\n[^a]: x\n",
        "footnotes_after_item": "1. a\n[^b]: x\n2. c\n",
        "footnotes_in_item": "1. a\n\n   [^n]: x\n\n2. b\n",
        "footnotes_opens_item": "- [^b]: x\n",
        "footnotes_quote": "> [^a]: q\n> r\n",
        "footnotes_heading": "# h\n[^a]: x\n",
        "footnotes_list_ends": "[^a]: x\n- y\n",
        "footnotes_definition_ends": "[^a]: x\n[r]: u\n\n[z][r]\n",
        "footnotes_image": "[^a]: ![i](i.png) t\n",
        "footnotes_styled": "[^a]: *b* ^c^\n",
    },
}
CASES += [strict(i, f, s) for f, group in _S.items() for i, s in group.items()]
CASES += [
    strict("d10_reference_link", "links", "[b][r]\n\n[r]: u\n"),
    strict("d13_control", "links", "# A b\n\n[A c][]\n"),
    divergence("d7_empty_footnote", "D7", "footnotes", "[^a]:\n  text\n",
               rust=record(block("paragraph", 1, run("text"))),
               odin=record(block("paragraph", 0, run("[^a]:")), block("paragraph", 1, run("text")))),
    divergence("d7_footnote_list", "D7", "footnotes", "[^a]: - x\n",
               rust=record(block("list", 0, run("x"), marker="•")),
               odin=record(block("paragraph", 0, run("- x")))),
    strict("d9_double_tilde", "delimiters", "~~a~~\n"),
    strict("d10_attribute", "delimiters", "{+x+}{.c}\n"),
    strict("d10_unequal_delimiter", "tables", "| a | b |\n|:--|\n"),
    strict("d10_empty_reference", "links", "[][r]\n\n[r]: u\n"),
    strict("d13_heading_reference", "links", "# A b\n\n[A b][]\n"),
    divergence("d1_note_in_bare_div", "D1", "divs", "::::\n::: note\nx\n:::\ny\n::::\nz\n",
               rust=record(block("paragraph", 2, run("x")), block("paragraph", 4, run("y")),
                           block("paragraph", 6, run("z"))),
               odin=record(block("code", 1, run("::: note\nx\n:::")), block("paragraph", 4, run("y")),
                           block("paragraph", 6, run("z")))),
    divergence("d1_typst_in_bare_div", "D1", "divs", ":::\n::: typst\nx\n:::\ny\n:::\nz\n",
               rust=record(block("code", 1, run("::: typst\nx\n")), block("paragraph", 4, run("y ::: z"))),
               odin=record(block("typeset", 1), block("paragraph", 4, run("y")), block("paragraph", 6, run("z")),
                           calls=[("typst_fragment", 1, "x\n")])),
    strict("d7_div_on_item_line", "divs", "- :::\n  a\n  :::\n"),
    strict("d7_row_on_item_line", "tables", "- | a |\n"),
    divergence("d8_invalid_link_attributes", "D8", "attributes", "[a](u){bad} c\n",
               rust=record(block("paragraph", 0, run("a", href="u"), run("{bad} c"))),
               odin=record(block("paragraph", 0, run("a", href="u"), run(" c")))),
    divergence("d8_open_code_in_row", "D8", "tables", "| a | `b |\n",
               rust=record(block("paragraph", 0, run("a"))),
               odin=record(block("paragraph", 0, run("| a | "), run("`b |", "c")))),
    strict("d9_braced_runs", "braced", "{**a**}\n"),
    divergence("d9_braced_over_bracket", "D9", "braced", "{_[_}\n",
               rust=record(block("paragraph", 0, run("[", "i"))),
               odin=record(block("paragraph", 0, run("{_[_}")))),
]
CASES += [strict(i, f, s) for f, group in rest_cases.STRICT.items() for i, s in group.items()]

_LINE_FAMILIES = {
    "sign": "delimiters", "quote": "nesting", "item": "lists",
    "div": "divs", "reference": "links", "code": "delimiters",
}
for name, source in line_cases.SOURCES.items():
    family = _LINE_FAMILIES[name.split("_", 1)[0]]
    if name == "sign_long":
        # Odin pairs only as many signs as its depth limit allows.
        stars = "*" * 38
        CASES.append(divergence(name, "D9", family, source,
                                rust=record(block("paragraph", 0, run("a", "b"))),
                                odin=record(block("paragraph", 0, run(stars), run("a", "b"), run(stars)))))
    else:
        CASES.append(strict(name, family, source))

_LAST_CONTROLS = {
    "caption_alone": "D14", "headings_two_lines": "D15", "label_nested_note": "D17",
}
CASES += [strict(i, f, s, control=_LAST_CONTROLS.get(i))
          for f, group in last_cases.STRICT.items() for i, s in group.items()]


def _last_record(blocks):
    out = []
    for kind, line, *texts in blocks:
        out.append(block(kind, line, *(run(t) if isinstance(t, str) else run(*t) for t in texts),
                         level=1 if kind == "heading" else None))
    return record(*out)


CASES += [divergence(i, ident, family, source, _last_record(rust), _last_record(odin))
          for i, (ident, family, source, rust, odin) in last_cases.DIVERGENT.items()]
