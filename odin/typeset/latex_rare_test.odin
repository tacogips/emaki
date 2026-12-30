#+test
package typeset

import "core:math/rand"
import "core:strings"
import "core:testing"
import m "../markup"

@(private = "file")
rare_formula_rows := [?][2]string {
	{"x \\- y", "x y"},
	{"x \\\ny", "x space y"},
	{"x \\> y", "x med y"},
	{"x \\aa y", "x circle(a) y"},
	{"x \\AA y", "x circle(A) y"},
	{"x \\approxcolon y", "x approx: y"},
	{"x \\approxcoloncolon y", "x approx:: y"},
	{"x \\Colonapprox y", "x ::approx y"},
	{"x \\colonapprox y", "x :approx y"},
	{"x \\coloncolon y", "x :: y"},
	{"x \\coloncolonapprox y", "x ::approx y"},
	{"x \\coloncolonequals y", "x ::= y"},
	{"x \\coloncolonminus y", "x ::− y"},
	{"x \\coloncolonsim y", "x ::tilde.op y"},
	{"x \\Coloneq y", "x ::− y"},
	{"x \\coloneq y", "x :− y"},
	{"x \\Coloneqq y", "x ::= y"},
	{"x \\colonequals y", "x := y"},
	{"x \\colonminus y", "x :− y"},
	{"x \\Colonsim y", "x ::tilde.op y"},
	{"x \\colonsim y", "x :tilde.op y"},
	{"x \\dbcolon y", "x :: y"},
	{"x \\emph{x} y", "x #emph[#\"x\"] y"},
	{"x \\Eqcolon y", "x −:: y"},
	{"x \\Eqqcolon y", "x =:: y"},
	{"x \\eqqcolon y", "x =: y"},
	{"x \\equalscolon y", "x =: y"},
	{"x \\equalscoloncolon y", "x =:: y"},
	{"x \\gggtr y", "x >>> y"},
	{"x \\harr y", "x <-> y"},
	{"x \\hArr y", "x <=> y"},
	{"x \\Harr y", "x <=> y"},
	{"x \\larr y", "x <- y"},
	{"x \\llless y", "x <<< y"},
	{"x \\lrarr y", "x <-> y"},
	{"x \\lrArr y", "x <=> y"},
	{"x \\Lrarr y", "x <=> y"},
	{"x \\mathellipsis y", "x ... y"},
	{"x \\minuscoloncolon y", "x −:: y"},
	{"x \\newline y", "x \\ y"},
	{"x \\simcolon y", "x tilde.op: y"},
	{"x \\simcoloncolon y", "x tilde.op:: y"},
	{"x \\surd y", "x \\√ y"},
	{"x \\textasciicircum y", "x \\^ y"},
	{"x \\textasciitilde y", "x \\~ y"},
	{"x \\textbackslash y", "x \\\\ y"},
	{"x \\textbar y", "x \\| y"},
	{"x \\textbraceleft y", "x \\{ y"},
	{"x \\textbraceright y", "x \\} y"},
	{"x \\textdollarsign y", "x \\$ y"},
	{"x \\textellipsis y", "x ... y"},
	{"x \\textemdash y", "x #\"—\" y"},
	{"x \\textendash y", "x #\"–\" y"},
	{"x \\textunderscore y", "x \\_ y"},
	{"x \\* y", "x y"},
	{"\\begin{matrix}x\\cr y\\end{matrix}", "mat(delim: #none, x; y)"},
	{"x \\footnotesize y", "x y"},
	{"x \\hskip 3pt y", "x #h(3pt) y"},
	{"x \\huge y", "x y"},
	{"x \\Huge y", "x y"},
	{"x \\ignorespaces y", "x y"},
	{"x \\ignorespacesafterend y", "x y"},
	{"x \\kern 3pt y", "x #h(3pt) y"},
	{"x \\large y", "x y"},
	{"x \\Large y", "x y"},
	{"x \\LARGE y", "x y"},
	{"x \\mathstrut y", "x y"},
	{"x \\mkern -6mu y", "x #h(-6em / 18) y"},
	{"x \\mskip -6mu y", "x #h(-6em / 18) y"},
	{"x \\nobreak y", "x y"},
	{"x \\normalsize y", "x y"},
	{"x \\relax y", "x y"},
	{"x \\scriptsize y", "x y"},
	{"x \\small y", "x y"},
	{"x \\tiny y", "x y"},
}

@(private = "file")
rare_refused := [?]string {
	"\\+",
	"\\^",
	"\\section",
	"\\subsection",
	"\\subsubsection",
	"\\@ifstar",
	"\\begingroup",
	"\\centering",
	"\\CurrentOption",
	"\\documentclass",
	"\\ExecuteOptions",
	"\\expandafter",
	"\\hline",
	"\\if",
	"\\ifdim",
	"\\iffalse",
	"\\IfFileExists",
	"\\ifhbox",
	"\\ifhmode",
	"\\ifinner",
	"\\ifmmode",
	"\\ifnum",
	"\\ifodd",
	"\\iftrue",
	"\\ifvbox",
	"\\ifvmode",
	"\\ifvoid",
	"\\ifx",
	"\\InputIfFileExists",
	"\\LoadClass",
	"\\LoadClassWithOptions",
	"\\newcounter",
	"\\newfont",
	"\\newlength",
	"\\newsavebox",
	"\\newtheorem",
	"\\noexpand",
	"\\PassOptionsToClass",
	"\\PassOptionsToPackage",
	"\\ProcessOptions",
	"\\ProvidesClass",
	"\\ProvidesFile",
	"\\ProvideTextCommandDefault",
	"\\RequirePackage",
	"\\RequirePackageWithOptions",
	"\\vline",
	"\\arcctg",
	"\\arctg",
	"\\argmax",
	"\\argmin",
	"\\AtBeginDocument",
	"\\AtEndDocument",
	"\\AtEndOfClass",
	"\\AtEndOfPackage",
	"\\atop",
	"\\bcancel",
	"\\bf",
	"\\big",
	"\\Big",
	"\\bigcap",
	"\\bigdot",
	"\\bigg",
	"\\Bigg",
	"\\biggl",
	"\\Biggl",
	"\\biggm",
	"\\Biggm",
	"\\biggr",
	"\\Biggr",
	"\\bigl",
	"\\Bigl",
	"\\bigm",
	"\\Bigm",
	"\\bigodot",
	"\\bigoplus",
	"\\bigotimes",
	"\\bigplus",
	"\\bigr",
	"\\Bigr",
	"\\bigtimes",
	"\\bottomrule",
	"\\boxed",
	"\\bra",
	"\\Bra",
	"\\brace",
	"\\brack",
	"\\braket",
	"\\Braket",
	"\\cal",
	"\\Cap",
	"\\cap",
	"\\caption",
	"\\cfrac",
	"\\ch",
	"\\CheckCommand",
	"\\CheckCommand*",
	"\\circledast",
	"\\circledcirc",
	"\\circleddash",
	"\\cite",
	"\\color",
	"\\colorbox",
	"\\cosec",
	"\\cotg",
	"\\cth",
	"\\dashleftarrow",
	"\\dashrightarrow",
	"\\dbinom",
	"\\DeclareOption",
	"\\DeclareOption*",
	"\\DeclareRobustCommand",
	"\\DeclareRobustCommand*",
	"\\DeclareTextCommand",
	"\\DeclareTextCommandDefault",
	"\\def",
	"\\doublecap",
	"\\enspace",
	"\\eqref",
	"\\fbox",
	"\\footnote",
	"\\frak",
	"\\hbar",
	"\\hbox",
	"\\hphantom",
	"\\hslash",
	"\\hspace",
	"\\includegraphics",
	"\\injlim",
	"\\it",
	"\\item",
	"\\KaTeX",
	"\\ket",
	"\\Ket",
	"\\lang",
	"\\LaTeX",
	"\\llbracket",
	"\\mathbin",
	"\\mathclap",
	"\\mathclose",
	"\\mathinner",
	"\\mathop",
	"\\mathopen",
	"\\mathord",
	"\\mathpunct",
	"\\mathrel",
	"\\mathring",
	"\\mho",
	"\\midrule",
	"\\negmedspace",
	"\\negthickspace",
	"\\negthinmedspace",
	"\\negthinspace",
	"\\newcommand",
	"\\newcommand*",
	"\\newenvironment",
	"\\newenvironment*",
	"\\odot",
	"\\ominus",
	"\\operatorname*",
	"\\operatornamewithlimits",
	"\\oplus",
	"\\otimes",
	"\\overbrace",
	"\\overbracket",
	"\\overgroup",
	"\\overleftharpoon",
	"\\overleftrightarrow",
	"\\overlinesegment",
	"\\overrightharpoon",
	"\\overset",
	"\\phantom",
	"\\plim",
	"\\pmod",
	"\\pod",
	"\\projlim",
	"\\providecommand",
	"\\providecommand*",
	"\\ProvideTextCommand",
	"\\raisebox",
	"\\rang",
	"\\ref",
	"\\renewcommand",
	"\\renewcommand*",
	"\\renewenvironment",
	"\\renewenvironment*",
	"\\rm",
	"\\rrbracket",
	"\\scriptscriptstyle",
	"\\scriptstyle",
	"\\set",
	"\\Set",
	"\\sf",
	"\\sh",
	"\\smallint",
	"\\sout",
	"\\sqcap",
	"\\stackrel",
	"\\substack",
	"\\tag",
	"\\tbinom",
	"\\TeX",
	"\\textbf",
	"\\textcolor",
	"\\textit",
	"\\textmd",
	"\\textnormal",
	"\\textrm",
	"\\textsf",
	"\\texttt",
	"\\textup",
	"\\textwidth",
	"\\th",
	"\\thickapprox",
	"\\thicksim",
	"\\toprule",
	"\\tt",
	"\\underbar",
	"\\underbrace",
	"\\underbracket",
	"\\undergroup",
	"\\underset",
	"\\varDelta",
	"\\varGamma",
	"\\varLambda",
	"\\varOmega",
	"\\varPhi",
	"\\varPi",
	"\\varPsi",
	"\\varSigma",
	"\\varTheta",
	"\\varUpsilon",
	"\\varXi",
	"\\vphantom",
	"\\vspace",
	"\\xcancel",
	"\\xhookleftarrow",
	"\\xhookrightarrow",
	"\\xleftarrow",
	"\\xLeftarrow",
	"\\xleftharpoondown",
	"\\xleftharpoonup",
	"\\xleftrightarrow",
	"\\xLeftrightarrow",
	"\\xleftrightharpoons",
	"\\xlongequal",
	"\\xmapsto",
	"\\xrightarrow",
	"\\xRightarrow",
	"\\xrightharpoondown",
	"\\xrightharpoonup",
	"\\xrightleftharpoons",
	"\\xtofrom",
	"\\xtwoheadleftarrow",
	"\\xtwoheadrightarrow",
}

@(test)
rare_formula_commands :: proc(t: ^testing.T) {
	for row in rare_formula_rows {
		want := strings.concatenate({"$ ", row[1], " $\n"}, context.temp_allocator)
		expect_body(t, .Latex_Math, row[0], want)
	}
}

@(test)
rare_refused_commands :: proc(t: ^testing.T) {
	for name in rare_refused {
		src := strings.concatenate({"x\nz ", name, " y"}, context.temp_allocator)
		f := Frame{a = context.allocator}
		translated, fail := translate_latex(&f, .Latex_Math, src, src)
		delete(translated.source, f.a)
		testing.expectf(t, fail == .Reject && f.detail.reason == .Unsupported &&
			f.detail.line == 2 && f.detail.column == 3 && detail_message(&f.detail) == name,
			"%q: %v %v %d:%d %q", name, fail, f.detail.reason, f.detail.line, f.detail.column, detail_message(&f.detail))
	}
}

@(test)
rare_lengths :: proc(t: ^testing.T) {
	expect_body(t, .Latex_Math, "\\begin{matrix}x\\cr \\relax\\end{matrix}", "$ mat(delim: #none, x) $\n")
	expect_body(t, .Latex_Math, "\\begin{matrix}x\\cr \\large\\-\\mathstrut y\\end{matrix}", "$ mat(delim: #none, x; y) $\n")
	expect_body(t, .Latex_Math, "x \\mkern -6mu y", "$ x #h(-6em / 18) y $\n")
	expect_body(t, .Latex_Math, "x \\hskip +999,1234pt y", "$ x #h(999.1234pt) y $\n")
	expect_body(t, .Latex_Math, "x \\mskip -.5mu y", "$ x #h(-0.5em / 18) y $\n")
	expect_body(t, .Latex, "a\\kern 0.5em b", "#\"a\"#h(0.5em)#\"b\"\n\n")
	for source in ([]string{"x \\mkern 5pt y", "x \\kern 1mu y", "x \\kern 1000pt y", "x \\kern 0.12345pt y",
		"x \\hskip 1pt plus 2pt y", "x \\hskip 1pt minus 2pt y", "x \\hskip 5px y", "x \\kern 5 y",
		"x \\hskip 5. y", "x \\hskip +pt y", "x \\hskip 5;#read y", "x \\hskip 5pty"}) {
		expect_reject(t, .Latex_Math, source)
	}
	for source in ([]string{"a\\mkern 5mu b", "a\\>b", "a\\cr b"}) {
		expect_reject(t, .Latex, source)
	}
	for source in ([]string{"x \\over y \\newline z", "x \\displaystyle y \\newline z", "\\left( x \\newline y \\right)", "x \\cr y"}) {
		expect_reject(t, .Latex_Math, source)
	}
}

@(test)
rare_text_sizes :: proc(t: ^testing.T) {
	expect_body(t, .Latex, "a{\\large b\\tiny c}d", "#\"a\"#[#set text(size: 16.8pt);#\"b\"#set text(size: 7pt);#\"c\"]#\"d\"\n\n")
	expect_body(t, .Latex, "a\\href{https://e.test}{\\Large b}c", "#\"a\"#[#set text(size: 20.16pt);#\"b\"]#\"c\"\n\n")
	expect_body(t, .Latex, "\\emph{\\small x}\\AA \\aa \\textemdash", "#emph[#set text(size: 12.6pt);#\"x\"]#\"Å\"#\"å\"#\"—\"\n\n")
	expect_body(t, .Latex, "a\\newline b", "#\"a\"#linebreak()#\"b\"\n\n")
	expect_body(t, .Latex, "a\\\nb", "#\"a\"#\" \"#\"b\"\n\n")
	for row in ([]struct{source: string, width, height: u64}{
		{"\\Huge a\n\nb", LATEX_SIZED_ADVANCE, LATEX_SIZED_LINE},
		{"{\\Huge a}\n\nb", GLYPH_ADVANCE_PT, LINE_HEIGHT_PT},
		{"\\emph{\\Huge a}\n\nb", GLYPH_ADVANCE_PT, LINE_HEIGHT_PT},
	}) {
		e: Emitter
		emitter_init(&e, context.allocator)
		defer emitter_destroy(&e)
		if testing.expect(t, parse_blocks(&e, row.source, Blocks{})) &&
			testing.expect_value(t, len(e.est), 2) {
			testing.expect_value(t, e.est[1], Node_Est{kind = .Para, w = row.width, h = row.height})
		}
	}
}

@(test)
scanner_eof_random :: proc(t: ^testing.T) {
	alphabet := "a09{}\\^_&#\"$%~`'-[]()| \t\r\n"
	state := rand.create(194)
	// lifetime: state is owned by this test and used only by its local context.
	context.random_generator = rand.default_random_generator(&state)
	buf: [41]u8
	for _ in 0 ..< 4096 {
		n := rand.int_max(len(buf))
		for &byte in buf[:n] {
			byte = alphabet[rand.int_max(len(alphabet))]
		}
		if n > 0 && buf[n - 1] == '\n' {
			buf[n - 1] = '\\'
		}
		buf[n] = '\n'
		for size in n ..= n + 1 {
			source := string(buf[:size])
			for syntax in ([?]m.Syntax{.Latex, .Latex_Math}) {
				f := Frame{a = context.allocator}
				translated, fail := translate_latex(&f, syntax, source, source)
				delete(translated.source, f.a)
				testing.expectf(t, fail == .None || fail == .Reject, "%v %q: %v", syntax, source, fail)
			}
		}
	}
}

@(test)
rare_detail_text :: proc(t: ^testing.T) {
	d: Detail
	buf: [256]u8
	detail_refuse(&d, .Unsupported, 1, 3, "\\mkern")
	testing.expect_value(t, detail_text(&d, buf[:]), "Line 1, column 3: \\mkern is not supported.")
	detail_set_message(&d, "\\RequirePackage")
	testing.expect_value(t, detail_text(&d, buf[:]), "Line 1, column 3: \\RequirePackage would load a file or package, which is not allowed.")
	detail_set_message(&d, "\\iffalse")
	testing.expect_value(t, detail_text(&d, buf[:]), "Line 1, column 3: \\iffalse needs macros, which are not run.")
	d = {}
	detail_refuse(&d, .Compile_Error, message = "a 日")
	testing.expect_value(t, detail_text(&d, buf[:4]), "a ")
	testing.expect_value(t, detail_text(&d, buf[:5]), "a 日")
	testing.expect_value(t, detail_text(&d, buf[:0]), "")
}
