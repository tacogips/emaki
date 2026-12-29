"""Cases of docs/migration/emaki-last-markup.md: family, case ID, source.

STRICT must equal the frozen Rust record. DIVERGENT names the ID, the family, the source and
both records as argument lists of cases.record, written by hand."""

STRICT = {
    "delimiters": {
        "delete_blanks": "{- x -}\n",
        "delete_blank_left": "{- x-}\n",
        "delete_blank_right": "{-x -}\n",
        "delete_lines": "{-\nx\n-}\n",
        "delete_only_blank": "{- -}\n",
        "delete_empty": "{--}\n",
        "delete_dash_inside": "{---}\n",
        "delete_dashes_around": "{--x--}\n",
        "delete_dashes_before_closer": "{-x---} y\n",
        "delete_nested": "{-a{- b -}c-}\n",
        "delete_over_star": "{- *a -} b*\n",
        "delete_code_hides_closer": "{- `-}` -}\n",
        "delete_in_link": "[{- x -}](u)\n",
        "delete_cells": "| {- a | b -} |\n",
        "delete_unclosed": "a {- b\n",
        "delete_unopened": "a--} b -}\n",
        "dashes_three": "a---b...c\n",
    },
    "escapes": {
        "d16_long_runs": "a----b....c\n",
        "quotes_empty_set": "'{}'\n",
        "quotes_empty_set_word": "a'{}' b\n",
        "quotes_two_sets": "'{}{}'\n",
        "quotes_nothing": "'' b\n",
        "quotes_double_set": "\"{}\" b\n",
        "quotes_class_only": "'{.a}'\n",
        "quotes_set_then_text": "'{}a'\n",
        "quotes_braced": "{'a'} {\"b\"}\n",
        "quotes_braced_blanks": "{' a '}\n",
        "quotes_braced_closer": "a'} b \"}\n",
        "quotes_braced_mixed": "'a'} {'b'\n",
        "quotes_braced_nested": "{\"a 'b' c\"}\n",
        "quotes_braced_empty": "{''} {\"\"}\n",
    },
    "headings": {
        "headings_delete": "# {- x -} y\n\n[ x  y][] [x][]\n",
        "headings_dashes_before_brace": "# a--}\n\n[a--}][]\n",
        "headings_braced_quotes": "# {'a'} b\n\n[a b][]\n",
        "headings_two_lines": "# a\n# b\n",
    },
    "attributes": {
        "set_lines_then_text": "{#a\n.b}\ntext\n",
        "set_lines_then_blank": "{#a\n.b}\n\n# A\n\n[A][]\n",
        "set_lines_in_text": "x\n{#a\n.b}\ny\n",
        "set_lines_after_heading": "# A{#i\n}\n\n[A][]\n",
        "set_lines_value": "{k=\"a\nb\"}\nt\n",
        "set_lines_open": "{#a\nx\n",
        "set_lines_alone": "{#a\n.b}",
    },
    "links": {
        "label_bracket": "[x][a[b]c] y\n",
        "label_only_bracket": "[x][[a]]\n",
        "label_empty_bracket": "[x][[]] y\n",
        "label_nested_link": "[x][a[b](v)c] y\n",
        "label_nested_reference": "[x][a [b][c]] y\n",
        "label_nested_image": "[x][a ![b](v)] y\n",
        "label_nested_note": "[x][a[^1]b] y\n",
        "label_nested_set": "[x][a [b]{.c}] y\n",
        "label_bracket_heading": "[x][A [b]]\n\n# A [b]\n",
        "label_bracket_lines": "[x][a [b\nc]]\n",
        "label_bracket_escaped": "[x][a\\[b] y\n",
        "label_bracket_code": "[x][[a`]`]] y\n",
        "label_unbalanced": "[x][a[b] y\n\n[a[b]: u\n",
        "label_unbalanced_link": "[x][a [b](v) c\n",
        "label_unbalanced_twice": "[x][[y][a [b]] z\n",
        "label_definition_bracket": "[a[b]: u\n\n[x][a[b]]\n",
        "label_collapsed_bracket": "[a[b]][]\n\n# a[b]\n",
    },
    "images": {
        "images_label_bracket": "![x][a[b]c] y\n",
    },
    "tables": {
        "caption_alone": "^ c\n",
        "caption_after_text": "a\n^ c\n",
        "caption_after_block": "| a |\n\nb\n\n^ c\n",
        "caption_after_rule": "***\n^ c\n",
        "caption_after_set": "| a |\n\n{.x}\n^ c\n",
        "caption_after_div": ":::\n| a |\n:::\n^ c\n",
        "caption_after_quote": "> | a |\n\n^ c\n",
        "caption_before_quote": "| a |\n> ^ c\n",
        "caption_after_item": "- | a |\n\n^ c\n",
        "caption_in_quote_alone": "> ^ c\n",
        "caption_tab": "| a |\n^\tc\n",
        "caption_empty": "| a |\n\n^ \n",
        "delimiter_twice": "| a |\n|-|\n|:-:|\n| b |\n",
        "delimiter_twice_first": "|-|\n|-|\n| b |\n",
        "row_then_quote_blank": "> | a |\n>\n> b\n",
    },
    "nesting": {
        "term_in_quote": "> : t\n",
        "term_in_two_quotes": "> > : t\n",
        "term_lines_in_quote": "> : t\n> d\n",
        "term_details_in_quote": "> : t\n>\n>   d\n",
        "term_in_quoted_item": "> - : t\n",
        "caret_in_quote_goes_on": "> a\n^ c\n",
    },
}

DIVERGENT = {
    "d2_empty_fence": ("D2", "escapes", "```\n```\nb\n",
                       [("paragraph", 2, "b")], [("code", 0), ("paragraph", 2, "b")]),
    "d7_set_lines_heading": ("D7", "attributes", "{#i\n.b}\n# A\n\n[A][]\n",
                             [("paragraph", 0, " # A"), ("paragraph", 4, ("A", "-", "A"))],
                             [("heading", 2, "A"), ("paragraph", 4, ("A", "-", "#A"))]),
    "d9_heading_quote": ("D9", "headings", "# \"a\n", [("heading", 0, "“a")], [("heading", 0, "\"a")]),
    "d9_open_left_quote": ("D9", "escapes", "{'a\n", [("paragraph", 0, "’a")], [("paragraph", 0, "‘a")]),
    "d9_quote_into_label": ("D9", "links", "'b [x][c' [d]]\n",
                            [("paragraph", 0, "‘b [x][c’ [d]]")],
                            [("paragraph", 0, "'b ", ("x", "-", "c' [d]"))]),
    "d14_caption_below": ("D14", "tables", "| a |\n\n^ *c*\nd\n",
                          [("paragraph", 0, ("c", "b"), " d"), ("paragraph", 0, "a")],
                          [("paragraph", 0, "a"), ("paragraph", 2, ("c", "b"), " d")]),
    "d14_caption_in_quote": ("D14", "tables", "> | a |\n>\n> ^ c\n",
                             [("quote", 0, "c"), ("paragraph", 0, "a")],
                             [("paragraph", 0, "a"), ("quote", 2, "c")]),
    "d15_heading_blank": ("D15", "headings", "# a \n# b\n\n[a b][]\n",
                          [("heading", 0, "a  b"), ("paragraph", 3, ("a b", "-", "a b"))],
                          [("heading", 0, "a b"), ("paragraph", 3, ("a b", "-", "#a-b"))]),
    "d15_text_blank": ("D15", "delimiters", "a  \nb\n", [("paragraph", 0, "a   b")], [("paragraph", 0, "a b")]),
    "d17_note_after_brackets": ("D17", "footnotes", "[x][^a]\n",
                                [("paragraph", 0, ("x", "-", "^a"))], [("paragraph", 0, "[x][a]")]),
}

# Vary the position as well as the width. In the isolated dash cases,
# block syntax takes precedence. Use a multi-letter prefix at EOF so a single
# period cannot form an empty alphabetic list marker.
PUNCTUATION = {
    f"punct_{name}_{position}_{width:02}": pattern.format(mark * width)
    for name, mark in (("dash", "-"), ("dot", "."))
    for position, pattern in (
        ("alone", "{}\n"), ("word", "a{}b\n"), ("blanks", "a {} b\n"),
        ("before_brace", "a{}}}b\n"), ("after_brace", "a{{{}b\n"), ("eof", "word{}"),
    )
    for width in range(1, 15)
}
PUNCTUATION.update({
    f"punct_dash_escaped_{width:02}": "a" + "-" * width + r"\-" + "-" * (15 - width) + "b"
    for width in range(1, 15)
})
STRICT["escapes"].update(PUNCTUATION)
