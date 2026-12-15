#!/bin/sh
# Package-boundary check for odin/format. Run from the checkout root:
#
#   sh odin/format/oracle/visibility_check.sh
#
# 1. Static: format.odin declares exactly the documented public names, and
#    engine.odin and both test files start with the `#+private` file tag.
# 2. Control: an external importer that names only the public API compiles.
# 3. Negative: for every internal declaration (engine, test helpers) an external
#    importer that names it, and nothing else beyond the control's shape, must
#    fail to compile. Each probe differs from the passing control only in the
#    name, so a failure can only come from visibility.
#
# Generated probes live under .raven (they import ../../../odin/format, so the
# work directory must stay exactly two levels below the checkout root).
set -eu

mkdir -p .raven
work=$(mktemp -d "$PWD/.raven/format-visibility.XXXXXXXX")
fails=0

fail() {
  echo "FAIL: $*" >&2
  fails=$((fails + 1))
}

# --- 1. static -------------------------------------------------------------
want_public="Status Diagnostic Output output_bytes output_string output_destroy format_document format_document_checked"
got_public=$(grep -E '^[A-Za-z_][A-Za-z_0-9]* ::' odin/format/format.odin | cut -d' ' -f1 | tr '\n' ' ' | sed 's/ $//')
want_sorted=$(printf "%s\n" $want_public | sort | tr '\n' ' ' | sed 's/ $//')
got_sorted=$(printf "%s\n" $got_public | sort | tr '\n' ' ' | sed 's/ $//')
[ "$want_sorted" = "$got_sorted" ] || fail "format.odin declares [$got_sorted], want [$want_sorted]"
if grep -E '^@\(' odin/format/format.odin >/dev/null; then
  fail "format.odin has attributes on top-level declarations; the public file must stay plain"
fi
for f in engine.odin format_test.odin format_independent_test.odin; do
  [ "$(head -n 1 odin/format/$f)" = "#+private" ] || fail "$f must start with #+private"
done

# --- probe helpers -----------------------------------------------------------
# write_probe DIR BODY: a main package importing odin/format, with BODY in main.
write_probe() {
  mkdir -p "$1"
  {
    echo "package probe"
    echo 'import format "../../../odin/format"'
    echo "main :: proc() {"
    printf "%s\n" "$2"
    echo "}"
  } >"$1/main.odin"
}

# check_probe DIR: sets probe_status, stderr in DIR/err.
check_probe() {
  set +e
  odin check "$1" >"$1/out" 2>"$1/err"
  probe_status=$?
  set -e
}

# --- 2. control ---------------------------------------------------------------
control="$work/control"
write_probe "$control" "	a: format.Status
	b: format.Diagnostic
	c: format.Output
	_ = a
	_ = b
	_ = c
	_ = format.output_bytes
	_ = format.output_string
	_ = format.output_destroy
	_ = format.format_document
	_ = format.format_document_checked"
check_probe "$control"
if [ "$probe_status" -ne 0 ]; then
  fail "control importer using only the public API does not compile"
  cat "$control/err" >&2
fi

# --- 3. negative --------------------------------------------------------------
# Values (procs, constants) are referenced as `_ = format.NAME`; types are
# declared as `v: format.NAME`. Both forms are valid for a public declaration.
value_names="
format_impl run_pass status_diag kind_of sink_slice sink_str sink_byte sink_spaces
sink_indent ends_with_lf utf8_first_invalid index_lf next_line trim_horizontal
is_white_space trim_unicode emit_plain bracket_counts emit_code ends_with_lf_text
emit_markdown is_ascii_space json_newline emit_json v_peek v_take v_ws is_digit
is_hex v_digits v_literal v_string v_number json_error validate_json max_frames
frames_bytes_for frames_push frames_top_is_object
CODE_INDENT_WIDTH JSON_INDENT_WIDTH SPACES MSG_UTF8 MSG_OVERFLOW MSG_MEMORY
MSG_VALUE MSG_LITERAL MSG_STRING MSG_ESCAPE MSG_UNICODE MSG_CONTROL MSG_UNTERMINATED
MSG_LEADING_ZERO MSG_DIGIT MSG_FRACTION MSG_EXPONENT MSG_COLON MSG_SEPARATOR MSG_TRAILING
"
type_names="Kind Sink Lines Validator Parse_State Frames"
# Test helpers exist only in the package's own `odin test` build, so they are
# unreachable by construction; the names are probed anyway as a tripwire in case
# a helper ever moves into a non-test file.
helper_value_names="run_format expect_fmt expect_json_error fail_allocator fail_proc size_proc ref_format ref_validate gen_text check_text_case check_json_case"
helper_type_names="Fail_Allocator Size_Allocator Ref_Json Rng"
# ALL_LANGS is a constant array of the test fixtures.
helper_value_names="$helper_value_names ALL_LANGS"

negative() {
  name=$1
  body=$2
  dir="$work/neg_$name"
  write_probe "$dir" "$body"
  check_probe "$dir"
  if [ "$probe_status" -eq 0 ]; then
    fail "external importer can name internal declaration $name"
  elif ! grep -q "$name" "$dir/err"; then
    fail "probe for $name failed without mentioning it (see $dir/err)"
  fi
}

for name in $value_names $helper_value_names; do
  negative "$name" "	_ = format.$name"
done
for name in $type_names $helper_type_names; do
  negative "$name" "	v: format.$name
	_ = v"
done

if [ "$fails" -ne 0 ]; then
  echo "visibility_check: $fails failure(s); probes kept in $work" >&2
  exit 1
fi
rm -rf "$work"
echo "visibility_check: ok"
