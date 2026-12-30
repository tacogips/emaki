#+test
package typeset

// The LaTeX structures: exact templates, refusals with their place, the nesting
// and column bounds, the work bound on hostile input and allocation failures.
// No compiler and no process is involved.

import "core:strings"
import "core:testing"
import m "../markup"

@(private = "file")
formula_is :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
	full := strings.concatenate({"$ ", want, " $\n"}, context.temp_allocator)
	expect_body(t, .Latex_Math, src, full, loc)
}

@(private = "file")
document_is :: proc(t: ^testing.T, src, want: string, loc := #caller_location) {
	expect_body(t, .Latex, src, want, loc)
}

@(private = "file")
formula_rows := [?][2]string {
	{"()[];,", "\\( \\) \\[ \\] \\; \\,"},
	{"a~b", "a space.nobreak b"},
	{"\\{\\}\\$\\%\\#\\&\\_", "\\{ \\} \\$ % \\# \\& \\_"},
	{"|x\\lvert\\rvert\\vert", "class(\"normal\", |) x class(\"normal\", |) class(\"normal\", |) class(\"normal\", |)"},
	{"\\|\\lVert\\rVert\\Vert", "class(\"normal\", ||) class(\"normal\", ||) class(\"normal\", ||) class(\"normal\", ||)"},
	{"a % c\n+ b", "a + b"},
	{"{x}", "class(\"normal\", x)"},
	{"{}", "zws"},
	{"{ % c\n }^2", "zws^2"},
	{"a \\over b", "frac(a, b)"},
	{"{a \\choose b}", "class(\"normal\", binom(a, b))"},
	{"\\sum\\limits_i", "limits(sum)_i"},
	{"\\int\\nolimits_a", "scripts(integral)_a"},
	{"{\\lim}\\limits", "limits(class(\"normal\", lim))"},
	{"x'\\limits", "limits(x ')"},
	{"\\displaystyle x", "display(x)"},
	{"{\\textstyle x}", "class(\"normal\", inline(x))"},
	{"a \\over \\displaystyle b", "frac(a, display(b))"},
	{"\\frac{a}{b}", "frac(a, b)"},
	{"\\dfrac{a}{b}", "display(frac(a, b))"},
	{"\\tfrac{a}{b}", "inline(frac(a, b))"},
	{"\\binom{a}{b}", "binom(a, b)"},
	{"\\frac{}{b}", "frac(zws, b)"},
	{"\\sqrt{}", "sqrt(zws)"},
	{"x^{}", "x^(zws)"},
	{"\\operatorname{sgn} x", "op(\"sgn\") x"},
	{"\\operatorname*{arg\\,max}_x", "op(\"arg\" thin \"max\", limits: #true)_x"},
	{"\\langle u\\rangle", "chevron.l u chevron.r"},
	{"a \\label{x} \\nonumber \\notag b", "a b"},
	{"\\check{a}\\v{a}\\widecheck{a}", "caron(a) caron(a) caron(a)"},
	{"\\breve{a}\\u{a}\\acute{a}\\grave{a}", "breve(a) breve(a) acute(a) grave(a)"},
	{"\\dddot{a}\\ddddot{a}\\H{a}\\r{a}", "dot.triple(a) dot.quad(a) acute.double(a) circle(a)"},
	{"\\overrightarrow{a}\\overleftarrow{a}", "arrow(a) arrow.l(a)"},
	{"\\boldsymbol{a}\\bm{a}\\bold{a}\\pmb{a}", "bold(a) bold(a) bold(a) bold(a)"},
	{"\\Bbb{a}\\mathnormal{a}\\cancel{a}\\not{a}", "bb(a) italic(a) cancel(a) cancel(a)"},
	{"\\not=", "cancel(=)"},
	{"\\not\\in C", "cancel(in) C"},
	{"\\implies\\Longrightarrow\\impliedby\\Longleftarrow", "==> ==> <== <=="},
	{"\\gets\\leftarrow\\leftrightarrow\\Leftrightarrow", "<- <- <-> <=>"},
	{"\\longrightarrow\\longleftarrow\\longleftrightarrow\\Longleftrightarrow", "--> <-- <--> <==>"},
	{"\\mapsto\\coloneqq\\lbrace\\rbrace", "|-> := \\{ \\}"},
	{"\\hat x_1 + \\frac12 + \\frac ab + \\frac 1{23} + \\sqrt2", "hat(x)_1 + frac(1, 2) + frac(a, b) + frac(1, 23) + sqrt(2)"},
	{"\\binom12 + x^\\frac12", "binom(1, 2) + x^frac(1, 2)"},
	{"\\left( a \\middle| b \\right)", "lr(\\( a mid(|) b \\))"},
	{"\\left\\langle a \\over b \\right\\rangle", "lr(chevron.l frac(a, b) chevron.r)"},
	{"\\left< n \\choose k \\right>", "lr(chevron.l binom(n, k) chevron.r)"},
	{"\\left( a \\over b \\right)", "lr(\\( frac(a, b) \\))"},
	{"\\left\\lfloor x \\right.", "lr(\\⌊ x)"},
	{"\\lfloor a \\rfloor", "⌊ a ⌋"},
	{"\\left. a \\right|_0", "lr(a |)_0"},
	{"\\left. \\right.", "lr(zws)"},
	{"\\left\\uparrow x \\right/", "lr(class(\"opening\", arrow.t) x class(\"closing\", \\/))"},
	{"\\begin{cases}1 & a \\\\ 0 & b \\\\ \\end{cases}", "cases(1 & a, 0 & b)"},
	{"\\begin{cases}\\\\ a \\\\\\\\ \\end{cases}", "cases(zws, a, zws)"},
	{"\\begin{cases}\\end{cases}", "cases(zws)"},
	{"\\begin{matrix}1&2\\\\3&4\\end{matrix}", "mat(delim: #none, 1, 2; 3, 4)"},
	{"\\begin{pmatrix}a\\end{pmatrix}", "mat(delim: \"(\", a)"},
	{"\\begin{pmatrix}a & b \\over c\\end{pmatrix}", "mat(delim: \"(\", a, frac(b, c))"},
	{"\\begin{bmatrix}a\\end{bmatrix}", "mat(delim: \"[\", a)"},
	{"\\begin{Bmatrix}a\\end{Bmatrix}", "mat(delim: \"{\", a)"},
	{"\\begin{vmatrix}a\\end{vmatrix}", "mat(delim: \"|\", a)"},
	{"\\begin{Vmatrix}a\\end{Vmatrix}", "mat(delim: \"‖\", a)"},
	{"\\begin{pmatrix}&\\\\&1\\end{pmatrix}", "mat(delim: \"(\", zws, zws; zws, 1)"},
	{"\\begin{aligned}a &= b & c &= d \\\\ \\\\ e\\end{aligned}", "mat(delim: #none, row-gap: #0.65em, display(a & = b & wide c & = d); display( zws); display( e))"},
	{"\\begin{split}a &= b\\end{split}", "mat(delim: #none, row-gap: #0.65em, display(a & = b))"},
	{"\\begin{aligned}a & b & c \\over d\\end{aligned}", "mat(delim: #none, row-gap: #0.65em, display(a & b & wide frac(c, d)))"},
}

@(private = "file")
document_rows := [?][2]string {
	{"{x} y", "#\"x\"#\" y\"\n\n"},
	{"a \\\\ b", "#\"a \"#linebreak()#\"b\"\n\n"},
	{"\\underline{u}", "#underline[#\"u\"]\n\n"},
	{"\\texttt{a\\_b  ``q'' ~}", "#raw(\"a_b “q” \u00A0\")\n\n"},
	{"\\url{a\\%b~c_d}", "#raw(\"a%b~c_d\")\n\n"},
	{"\\href{http://x}{y}", "#\"y\"\n\n"},
	{"a\\footnote{b}", "#\"a\"#footnote[#\"b\"]\n\n"},
	{"\\section*{A}\ny", "#heading(level: 1, numbering: none)[#\"A\"]\n#\"y\"\n\n"},
	{"\\subsection*{A}\ny", "#heading(level: 2, numbering: none)[#\"A\"]\n#\"y\"\n\n"},
	// no leading blank after a label at the start of a paragraph
	{"\\section{A}\\label{s}\ny", "= #\"A\"\n#\"y\"\n\n"},
	// one blank between the words
	{"x \\label{a} \\label{b} y", "#\"x \"#\"y\"\n\n"},
	// a reference counts as characters of a heading
	{"\\section{\\ref{a}}\\label{a}\ny", "#set heading(numbering: \"1.1\")\n= #\"1\"\n#\"y\"\n\n"},
	{"\\section{A}\\label{a}\n\\subsection{B}\\label{b}\n\\ref{a} \\ref{b}", "#set heading(numbering: \"1.1\")\n= #\"A\"\n== #\"B\"\n#\"1\"#\" \"#\"1.1\"\n\n"},
	{"\\begin{figure}[h]\n\\centering\nx\n\\caption{c}\\label{f}\n\\end{figure}\n\\ref{f}", "#figure(kind: image, supplement: [Figure], [\n#\"x\"\n\n], caption: [#\"c\"])\n\n#\"1\"\n\n"},
	{"\\begin{table}\n\\caption{c}\ny\n\\end{table}", "#figure(kind: table, supplement: [Table], [\n#\"y\"\n\n], caption: figure.caption(position: top, [#\"c\"]))\n\n"},
	// one figure for each caption, in source order; what follows the last one takes no number
	{"\\begin{figure}\na\n\\caption{c}\nb\n\\end{figure}", "#figure(kind: image, supplement: [Figure], [\n#\"a\"\n\n], caption: [#\"c\"])\n\n#figure(kind: image, supplement: [Figure], [\n#\"b\"\n\n], numbering: none)\n\n"},
	{"\\begin{figure}\na\n\\caption{c}\n\\caption{d}\\label{d}\n\\end{figure}\n\\ref{d}", "#figure(kind: image, supplement: [Figure], [\n#\"a\"\n\n], caption: [#\"c\"])\n\n#figure(kind: image, supplement: [Figure], [\n], caption: [#\"d\"])\n\n#\"2\"\n\n"},
	{"\\begin{figure}\n\\caption{c}\na\n\\caption{d}\nb\n\\end{figure}", "#figure(kind: image, supplement: [Figure], [\n#\"a\"\n\n], caption: figure.caption(position: top, [#\"c\"]))\n\n#figure(kind: image, supplement: [Figure], [\n#\"b\"\n\n], caption: figure.caption(position: top, [#\"d\"]))\n\n"},
	{"\\begin{figure}\nx\n\\end{figure}", "#figure(kind: image, supplement: [Figure], [\n#\"x\"\n\n], numbering: none)\n\n"},
	{
		"\\begin{tabular}{|l|cr|}\n\\toprule\na & b \\\\\n\\midrule\nc\n\\end{tabular}",
		"#table(columns: 3, align: (left, center, right, ), stroke: none, table.vline(x: 0, stroke: 0.5pt), table.vline(x: 1, stroke: 0.5pt), table.vline(x: 3, stroke: 0.5pt), table.hline(stroke: 1pt), [#\"a\"], [#\"b\"], [], table.hline(stroke: 0.5pt), [#\"c\"], [], [], )\n\n",
	},
	{"\\begin{align*}a &= b \\\\ &= c \\nonumber \\\\\\end{align*}", "$ a & = b \\ & = c $\n\n"},
	{"\\begin{cases}1\\end{cases}", "$ cases(1) $\n\n"},
	{"\\begin{align} a \\\\ b \\over c \\end{align}", "$ a \\ frac(b, c) $\n\n"},
	{"\\begin{align} a & b & c \\over d \\end{align}", "$ a & b & wide frac(c, d) $\n\n"},
}

@(test)
templates_are_exact :: proc(t: ^testing.T) {
	for row in formula_rows {
		formula_is(t, row[0], row[1])
	}
	for row in document_rows {
		document_is(t, row[0], row[1])
	}
	free_all(context.temp_allocator)
}

@(test)
all_delimiters_are_accepted :: proc(t: ^testing.T) {
	plain := []string {
		"(", ")", "[", "]", "\\{", "\\}", "\\lbrace", "\\rbrace", "\\lbrack", "\\rbrack", "|", "\\vert", "\\lvert",
		"\\rvert", "\\|", "\\Vert", "\\lVert", "\\rVert", "<", ">", "\\langle", "\\rangle", "\\lfloor", "\\rfloor",
		"\\lceil", "\\rceil", "\\lgroup", "\\rgroup",
	}
	classed := []string{"/", "\\backslash", "\\uparrow", "\\downarrow", "\\updownarrow", "\\Uparrow", "\\Downarrow", "\\Updownarrow"}
	for list, li in ([][]string{plain, classed}) {
		for d in list {
			both := strings.concatenate({"\\left", d, " x \\right", d}, context.temp_allocator)
			testing.expectf(t, fail_of(.Latex_Math, both) == .None, "%q refused", both)
			middle := strings.concatenate({"\\left( x \\middle", d, " y \\right)"}, context.temp_allocator)
			want := Fail.None if li == 0 else Fail.Reject
			testing.expectf(t, fail_of(.Latex_Math, middle) == want, "%q", middle)
		}
	}
	for src in ([]string{"\\left. x \\right.", "\\left( x \\right.", "\\left. x \\right)"}) {
		testing.expectf(t, fail_of(.Latex_Math, src) == .None, "%q refused", src)
	}
	for src in ([]string{"\\left( x \\middle. y \\right)", "\\left a x \\right)", "\\left( x \\right a", "\\middle|", "\\right)"}) {
		testing.expectf(t, fail_of(.Latex_Math, src) == .Reject, "%q accepted", src)
	}
	free_all(context.temp_allocator)
}

@(private = "file")
Place :: struct {
	src:          string,
	line, column: int,
	word:         string,
}

@(test)
refusals_name_the_place :: proc(t: ^testing.T) {
	rows := []Place {
		{"日本\n語 $\\hat$", 2, 4, "\\hat"},
		{"日本\n\n  $a \\over b \\over c$", 3, 14, "\\over"},
		{"$\\over b$", 1, 2, "\\over"},
		{"$a \\over$", 1, 4, "\\over"},
		{"$\\limits_a$", 1, 2, "\\limits"},
		{"$x^2\\limits_a$", 1, 5, "\\limits"},
		{"あ${a$", 1, 3, "{"},
		{"$a}$", 1, 3, "}"},
		{"$a & b$", 1, 4, "&"},
		{"$a \\\\ b$", 1, 4, "\\\\"},
		{"$\\left( a$", 1, 2, "\\left"},
		{"$a \\right)$", 1, 4, "\\right"},
		{"$\\binom{n}$", 1, 2, "\\binom"},
		{"$\\sqrt[3]{x}$", 1, 2, "\\sqrt"},
		{"$\\frac{a}+$", 1, 2, "\\frac"},
		{"$\\operatorname{\\alpha}$", 1, 2, "\\operatorname"},
		{"$\\displaystyle a \\over b$", 1, 18, "\\over"},
		{"$\\begin{pmatrix}\\lfloor a & b \\rfloor\\end{pmatrix}$", 1, 17, "\\lfloor"},
		{"$\\lfloor a \\over b \\rfloor$", 1, 2, "\\lfloor"},
		{"${\\lfloor x}$", 1, 3, "\\lfloor"},
		{"$\\displaystyle \\lfloor a$", 1, 16, "\\lfloor"},
		{"$\\rfloor\\limits_a$", 1, 9, "\\limits"},
		{"$\\begin{pmatrix}{1&2}\\end{pmatrix}$", 1, 19, "&"},
		{"$\\begin{pmatrix}1\\\\[2pt]2\\end{pmatrix}$", 1, 18, "\\\\"},
		{"\\[\\begin{cases}a\\end{matrix}\\]", 1, 17, "\\end{matrix}"},
		{"\\[\\begin{cases}a & b\\]", 1, 3, "\\begin{cases}"},
		{"text\n$\\begin{align}a\\end{align}$", 2, 2, "\\begin{align}"},
		{"text\n\\footnote{a\\footnote{b}}", 2, 12, "\\footnote"},
		{"\\section{a\\footnote{b}}", 1, 11, "\\footnote"},
		{"a\n\\url{a b}", 2, 1, "\\url"},
		{"\\href{a\\b}{x}", 1, 1, "\\href"},
		{"\\texttt{a \\alpha}", 1, 11, "\\alpha"},
		{"\\texttt{a_b}", 1, 10, "_"},
		{"\\section{\\label{a}}", 1, 10, "\\label{a}"},
		{"x \\ref{no}", 1, 3, "\\ref"},
		{"x \\label{}", 1, 3, "\\label"},
		{"x \\label{a#}", 1, 3, "\\label"},
		{"\\subsection{A}\\label{s}\nSee \\ref{s}.", 2, 5, "\\ref"},
		{"\\begin{figure}\na\n{\\caption{c}}\n\\end{figure}", 3, 2, "\\caption"},
		{"\\begin{figure}\na\n\\caption{c}\n\\caption d\n\\end{figure}", 4, 10, "d"},
		{"\\begin{figure}\n\\begin{figure}\nx\n\\end{figure}\n\\end{figure}", 2, 1, "\\begin{figure}"},
		{"a\n\\caption{c}", 2, 1, "\\caption"},
		{"\\begin{tabular}{l||l}\na\n\\end{tabular}", 1, 19, "|"},
		{"\\begin{tabular}{lx}\na\n\\end{tabular}", 1, 18, "x"},
		{"\\begin{tabular}\na & b\n\\end{tabular}", 1, 1, "\\begin{tabular}"},
		{"\\begin{tabular}{l}\n\\end{tabular}", 1, 1, "\\begin{tabular}"},
		{"\\begin{tabular}{l}\n\\hline\n\\hline\na\n\\end{tabular}", 3, 1, "\\hline"},
		{"\\begin{tabular}{l}\n\\cline{1-1}\n\\end{tabular}", 2, 1, "\\cline"},
		{"\\begin{tabular}{l}\na \\\\[2pt] b\n\\end{tabular}", 2, 3, "\\\\"},
		{"\\begin{tabular}{l}\n\\begin{tabular}{l}a\\end{tabular}\n\\end{tabular}", 2, 1, "\\begin{tabular}"},
	}
	for r in rows {
		e: Emitter
		emitter_init(&e, context.allocator)
		ok := parse_latex(&e, r.src)
		testing.expectf(t, !ok, "%q accepted", r.src)
		offset := int(uintptr(raw_data(e.refused))) - int(uintptr(raw_data(r.src)))
		if testing.expectf(t, e.refused != "" && offset >= 0 && offset < len(r.src), "%q has no place", r.src) {
			line, column := body_place(r.src, offset)
			testing.expectf(
				t,
				int(line) == r.line && int(column) == r.column && e.refused == r.word,
				"%q: %v:%v %q, want %v:%v %q",
				r.src, line, column, e.refused, r.line, r.column, r.word,
			)
		}
		emitter_destroy(&e)
	}
}

@(private = "file")
repeated :: proc(open, inner, close: string, n: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< n {
		strings.write_string(&sb, open)
	}
	strings.write_string(&sb, inner)
	for _ in 0 ..< n {
		strings.write_string(&sb, close)
	}
	return strings.to_string(sb)
}

@(test)
nesting_is_bounded_at_64 :: proc(t: ^testing.T) {
	formulas := [][3]string {
		{"\\frac{", "x", "}{1}"},
		{"\\frac{1}{", "x", "}"},
		{"\\sqrt{", "x", "}"},
		{"x^{", "x", "}"},
		{"\\hat{", "x", "}"},
		{"{", "x", "}"},
		{"\\left(", "x", "\\right)"},
		{"\\begin{cases}", "x", "\\end{cases}"},
		{"\\begin{pmatrix}", "x", "\\end{pmatrix}"},
		{"\\begin{aligned}", "x", "\\end{aligned}"},
	}
	for f in formulas {
		testing.expectf(t, fail_of(.Latex_Math, repeated(f[0], f[1], f[2], 64)) == .None, "%q at 64", f[0])
		testing.expectf(t, fail_of(.Latex_Math, repeated(f[0], f[1], f[2], 65)) == .Reject, "%q at 65", f[0])
	}
	// mixed frames
	for n in ([]int{21, 22}) {
		src := repeated("\\frac{\\sqrt{{", "x", "}}}{1}", n)
		testing.expect_value(t, fail_of(.Latex_Math, src), Fail.None if n == 21 else Fail.Reject)
	}
	texts := [][3]string {
		{"{", "x", "}"},
		{"\\textbf{", "x", "}"},
		{"\\underline{", "x", "}"},
		{"\\href{u}{", "x", "}"},
		{"\\begin{quote}", "x", "\\end{quote}"},
	}
	for f in texts {
		testing.expectf(t, fail_of(.Latex, repeated(f[0], f[1], f[2], 64)) == .None, "%q at 64", f[0])
		testing.expectf(t, fail_of(.Latex, repeated(f[0], f[1], f[2], 65)) == .Reject, "%q at 65", f[0])
	}
	// lists stay at 8
	testing.expect_value(t, fail_of(.Latex, repeated("\\begin{itemize}\\item ", "x", "\\end{itemize}", 8)), Fail.None)
	testing.expect_value(t, fail_of(.Latex, repeated("\\begin{itemize}\\item ", "x", "\\end{itemize}", 9)), Fail.Reject)
	free_all(context.temp_allocator)
}

@(test)
columns_and_names_are_bounded :: proc(t: ^testing.T) {
	for n in ([]int{64, 65}) {
		spec := repeated("l", "", "", n)
		src := strings.concatenate({"\\begin{tabular}{", spec, "}a\\end{tabular}"}, context.temp_allocator)
		testing.expect_value(t, fail_of(.Latex, src), Fail.None if n == 64 else Fail.Reject)
	}
	for n in ([]int{256, 257}) {
		name := repeated("a", "", "", n)
		src := strings.concatenate({"x \\label{", name, "} y"}, context.temp_allocator)
		testing.expect_value(t, fail_of(.Latex, src), Fail.None if n == 256 else Fail.Reject)
	}
	free_all(context.temp_allocator)
}

@(private = "file")
Outcome :: struct {
	ok:     bool,
	work:   int,
	output: int,
}

// formula runs the front end alone, so that a shape is not read as text.
@(private = "file")
translate_hostile :: proc(t: ^testing.T, name, src: string, formula: bool) -> Outcome {
	e: Emitter
	emitter_init(&e, context.allocator)
	defer emitter_destroy(&e)
	ok := emit_display(&e, latex_math, src) if formula else parse_latex(&e, src)
	testing.expectf(t, ok == (e.fail == .None), "%s: ok %v and failure %v", name, ok, e.fail)
	testing.expectf(t, len(e.buf) <= MAX_EMIT, "%s: %v bytes", name, len(e.buf))
	testing.expectf(t, e.work <= 3120 * (len(src) + 64), "%s: work %v at %v bytes", name, e.work, len(src))
	return {ok, e.work, len(e.buf)}
}

// head, then as many copies of unit as fit in size, then tail.
@(private = "file")
filled :: proc(head, unit, tail: string, size: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, head)
	for len(sb.buf) + len(unit) + len(tail) <= size {
		strings.write_string(&sb, unit)
	}
	strings.write_string(&sb, tail)
	return strings.to_string(sb)
}

@(private = "file")
dense :: proc(bars: int, limits: bool) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 63 {
		strings.write_string(&sb, "{")
	}
	for _ in 0 ..< bars {
		strings.write_string(&sb, "|")
	}
	for _ in 0 ..< 63 {
		strings.write_string(&sb, "\\over 1}")
		if limits {
			strings.write_string(&sb, "\\limits")
		}
	}
	return strings.to_string(sb)
}

@(test)
work_is_linear_on_hostile_input :: proc(t: ^testing.T) {
	columns := repeated("l", "", "", 64)
	table_head := strings.concatenate({"\\begin{tabular}{", columns, "}"}, context.temp_allocator)
	label := strings.concatenate({"\\label{", repeated("a", "", "", 200), "}x\n"}, context.temp_allocator)
	for kib in ([]int{16, 32, 64}) {
		size := kib * 1024
		for shape in ([]struct{name, head, unit, tail: string, formula: bool} {
			{"open braces", "", "{", "", true},
			{"nested over", "", "{a\\over b", "", true},
			{"repeated over", "", "{a\\over b}", "", true},
			{"limits", "", "x\\limits", "", true},
			{"unclosed formula begin", "", "\\begin{cases}", "", true},
			{"unclosed text begin", "", "\\begin{quote}", "", false},
			{"row breaks", "\\begin{matrix}", "\\\\", "\\end{matrix}", true},
			{"ampersands", "\\begin{matrix}", "&", "\\end{matrix}", true},
			{"items", "\\begin{itemize}", "\\item x\n", "\\end{itemize}", false},
			{"dollars", "", "$", "", false},
			{"formulas", "", "$a$ ", "", false},
			{"comments", "", "%\n", "x", false},
			{"labels", "", label, "x", false},
			{"table", table_head, "\\\\", "a\\end{tabular}", false},
			{"captions", "\\begin{figure}", "{}", "x\\end{figure}", false},
			{"many captions", "\\begin{figure}", "\\caption{c}", "x\\end{figure}", false},
			{"captions between", "\\begin{figure}", "a\\caption{c}", "x\\end{figure}", false},
			{"open captions", "\\begin{figure}", "\\caption{", "x\\end{figure}", false},
			{"urls", "", "\\url{a%b}", "", false},
			{"open parentheses", "", "\\(", "", false},
			{"open addresses", "", "\\url{", "", false},
			{"open links", "\\begin{quote}", "\\href{", "\\end{quote}", false},
			{"open parentheses in a cell", "\\begin{tabular}{l}", "\\(", "\\end{tabular}", false},
			{"open addresses in a cell", "\\begin{tabular}{l}", "\\url{", "\\end{tabular}", false},
		}) {
			src := filled(shape.head, shape.unit, shape.tail, size)
			translate_hostile(t, shape.name, src, shape.formula)
			free_all(context.temp_allocator)
			columns = repeated("l", "", "", 64)
			table_head = strings.concatenate({"\\begin{tabular}{", columns, "}"}, context.temp_allocator)
			label = strings.concatenate({"\\label{", repeated("a", "", "", 200), "}x\n"}, context.temp_allocator)
		}
	}
	// The worst case of the insertions: 63 groups around a run of bars.
	for limits in ([]bool{false, true}) {
		for bars in ([]int{1000, -16, -32, -64}) {
			count := bars
			if bars < 0 {
				count = -bars * 1024 - len(dense(0, limits))
			}
			src := dense(count, limits)
			got := translate_hostile(t, "dense", src, true)
			if bars == -64 {
				testing.expect(t, !got.ok, "64 KiB of bars passes MAX_EMIT")
			} else {
				testing.expectf(t, got.ok, "dense %v %v refused", bars, limits)
				testing.expectf(t, got.work > 520 * (len(src) + 64), "moves are not counted: %v at %v", got.work, len(src))
				testing.expectf(t, got.output <= 20 * len(src) + 64, "%v bytes of %v", got.output, len(src))
			}
			free_all(context.temp_allocator)
		}
	}
}

@(test)
every_allocation_failure_is_clean :: proc(t: ^testing.T) {
	source :=
		"\\section{A}\\label{s}\n\\begin{table}\n\\caption{c}\\label{t}\n\\begin{tabular}{lr}\na & $x \\over y$\n\\end{tabular}\n\\caption{d}\n\\end{table}\n" +
		"See \\ref{s} and \\ref{t}.\n\n$\\sum\\limits_i \\left( a \\right)$ \\footnote{\\url{u}}"
	cfg := Config{}
	probe: Frame
	frame_init(&probe, &cfg, context.allocator, Hooks{})
	pt, pfail := translate_latex(&probe, m.Syntax.Latex, source, source)
	testing.expect_value(t, pfail, Fail.None)
	total := probe.budget.requests
	delete(pt.source, probe.a)
	frame_release(&probe)
	testing.expect(t, total >= 8, "a translation makes several allocation requests")
	failed := 0
	for at in 0 ..< total + 4 {
		f: Frame
		frame_init(&f, &cfg, context.allocator, Hooks{})
		f.budget.fail_at = at
		f.budget.fail_count = 1
		tr, fail := translate_latex(&f, m.Syntax.Latex, source, source)
		if fail == .None {
			delete(tr.source, f.a)
		} else {
			testing.expect_value(t, fail, Fail.Oom)
			failed += 1
		}
		frame_release(&f)
		testing.expect_value(t, f.budget.live, 0)
	}
	testing.expect(t, failed * 2 >= total, "most request indexes must fail the translation")
}

@(test)
references_do_not_touch_other_documents :: proc(t: ^testing.T) {
	source := "\\section{A}\\label{s}\ntext\n\n\\begin{figure}\nx\n\\caption{c}\\label{f}\n\\end{figure}"
	e: Emitter
	emitter_init(&e, context.allocator)
	defer emitter_destroy(&e)
	testing.expect(t, parse_blocks(&e, source, Blocks{}))
	before := strings.clone(string(e.buf[:]))
	defer delete(before)
	data := raw_data(e.buf)
	testing.expect(t, resolve_refs(&e))
	testing.expect(t, raw_data(e.buf) == data)
	testing.expect_value(t, string(e.buf[:]), before)
}
