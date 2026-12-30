#!/bin/sh
# Integration checks for the format oracle CLI (exit codes, raw stdout and stderr
# compared separately). Run from the checkout root:
#
#   sh odin/format/oracle/check.sh
#
# Builds in the Raven output directory. The Rust differential lives in tests/format_oracle and is
# owned by the coordinator; this script only checks the CLI contract.
set -eu
raven_output=$(bin/raven home --create)

work=$(mktemp -d "$raven_output/format-oracle-check.XXXXXXXX")
odin build odin/format/oracle -vet -out:"$work/oracle"
bin="$work/oracle"
fails=0

fail() {
  echo "FAIL: $*" >&2
  fails=$((fails + 1))
}

# run MODE: stdin from $work/in; sets status, stdout in $work/out, stderr in $work/err.
run() {
  set +e
  "$bin" "$1" <"$work/in" >"$work/out" 2>"$work/err"
  status=$?
  set -e
}

# ok MODE INPUT WANT: printf-style INPUT and WANT (octal escapes for bytes).
ok() {
  printf "%b" "$2" >"$work/in"
  printf "%b" "$3" >"$work/want"
  run "$1"
  [ "$status" -eq 0 ] || fail "$1 $2: exit $status, want 0"
  cmp -s "$work/out" "$work/want" || fail "$1 $2: stdout differs"
  [ ! -s "$work/err" ] || fail "$1 $2: stderr is not empty"
}

# offset_error MODE INPUT OFFSET: exit 2, stderr exactly "OFFSET\n", empty stdout.
offset_error() {
  printf "%b" "$2" >"$work/in"
  printf '%s\n' "$3" >"$work/want_err"
  run "$1"
  [ "$status" -eq 2 ] || fail "$1 $2: exit $status, want 2"
  [ ! -s "$work/out" ] || fail "$1 $2: stdout is not empty"
  cmp -s "$work/err" "$work/want_err" || fail "$1 $2: stderr is not '$3'"
}

# other_error LABEL [ARGS...]: exit 1, empty stdout, nonempty stderr (stdin is $work/in).
other_error() {
  label=$1
  shift
  set +e
  "$bin" "$@" <"$work/in" >"$work/out" 2>"$work/err"
  status=$?
  set -e
  [ "$status" -eq 1 ] || fail "$label: exit $status, want 1"
  [ ! -s "$work/out" ] || fail "$label: stdout is not empty"
  [ -s "$work/err" ] || fail "$label: stderr is empty"
}

# Every mode, exact bytes, no implicit trailing newline.
ok plain 'a \r\nb\t\n' 'a \r\nb\n'
ok plain '' ''
ok plain '\n\n\n' '\n\n\n'
ok plain 'x  ' 'x'
ok markdown 'a  \n\n\n b\n' 'a\n\n b\n'
ok markdown '```  \ncode \n```' '```\ncode\n```'
ok rust '{\nx\n}\n' '{\n    x\n}\n'
ok rust '}{\n' '}{\n'
ok typescript 'if (a) {\r\nb;\r\n}' 'if (a) {\n    b;\n}'
ok json '[{},[]]' '[\n  {},\n  []\n]\n'
ok json ' -0.50E+03 ' '-0.50E+03\n'
ok json '{"a":"\\\\","b":"\\""}' '{\n  "a": "\\\\",\n  "b": "\\""\n}\n'

# Embedded NUL and non-ASCII bytes survive. \303\251 is U+00E9, \360\237\230\200 is U+1F600.
ok plain 'A\000B \n' 'A\000B\n'
ok plain '\303\251 \t\n\360\237\230\200  ' '\303\251\n\360\237\230\200'
ok json '["\360\237\230\200","\\uD800"]' '[\n  "\360\237\230\200",\n  "\\uD800"\n]\n'
ok json '"\357\277\275"' '"\357\277\275"\n'

# Empty input: success with empty output in every mode but json (empty is invalid JSON).
for mode in plain markdown rust typescript; do
  ok "$mode" '' ''
done
offset_error json '' 0

# JSON errors: decimal offset and LF on stderr only. Offsets are bytes, not characters.
offset_error json '01' 1
offset_error json '1.' 2
offset_error json '1e+' 3
offset_error json 'truX' 3
offset_error json '[1,]' 3
offset_error json '{"a":1,}' 7
offset_error json '"\303\251"x' 4
offset_error json '["\346\227\245",]' 7
offset_error json '"\\q"' 2
offset_error json '"\\u12Z4"' 5
offset_error json '[1 2]' 3
offset_error json '"abc' 4

# Malformed UTF-8: the same offset protocol in json mode, a plain error elsewhere.
offset_error json '["\346\227' 2 # truncated sequence: offset of its lead byte
offset_error json '[1,]\377' 4
offset_error json '\200' 0
printf 'a\200' >"$work/in"
for mode in plain markdown rust typescript; do
  other_error "$mode with malformed UTF-8" "$mode"
done

# Usage errors.
printf '{}' >"$work/in"
other_error "no argument"
other_error "uppercase mode" JSON
other_error "unknown mode" yaml
other_error "extra argument" plain extra

# Chunked stdin: the read loop must reassemble input split across several reads.
{
  printf 'x  \nb '
  sleep 0.2
  printf ' \ny\t\n'
} | "$bin" plain >"$work/out" 2>"$work/err" || fail "chunked: nonzero exit"
printf 'x\nb\ny\n' >"$work/want"
cmp -s "$work/out" "$work/want" || fail "chunked: stdout differs"
[ ! -s "$work/err" ] || fail "chunked: stderr is not empty"

# Input larger than the 64 KiB read chunk, with no line ending and nothing to trim.
head -c 300000 /dev/zero | tr '\0' 'a' >"$work/in"
run plain
[ "$status" -eq 0 ] || fail "large: exit $status"
cmp -s "$work/out" "$work/in" || fail "large: stdout differs"

# Large input with trimming on every row: 20000 rows of "x   " become "x".
awk 'BEGIN { for (i = 0; i < 20000; i++) printf "x   \n" }' >"$work/in"
awk 'BEGIN { for (i = 0; i < 20000; i++) printf "x\n" }' >"$work/want"
run markdown
[ "$status" -eq 0 ] || fail "rows: exit $status"
cmp -s "$work/out" "$work/want" || fail "rows: stdout differs"

# Deep truncated JSON must report its offset without recursion or expansion.
awk 'BEGIN { for (i = 0; i < 100000; i++) printf "[" }' >"$work/in"
printf '100000\n' >"$work/want_err"
run json
[ "$status" -eq 2 ] || fail "deep: exit $status"
cmp -s "$work/err" "$work/want_err" || fail "deep: stderr differs"
[ ! -s "$work/out" ] || fail "deep: stdout is not empty"

# A closed stdout is a write error: exit 1, a diagnostic, nothing else claimed.
printf 'a \n' >"$work/in"
set +e
"$bin" plain <"$work/in" >&- 2>"$work/err"
status=$?
set -e
[ "$status" -eq 1 ] || fail "closed stdout: exit $status, want 1"
[ -s "$work/err" ] || fail "closed stdout: stderr is empty"

# A closed stdin is a read error: exit 1 and no stdout.
set +e
"$bin" plain <&- >"$work/out" 2>"$work/err"
status=$?
set -e
[ "$status" -eq 1 ] || fail "closed stdin: exit $status, want 1"
[ ! -s "$work/out" ] || fail "closed stdin: stdout is not empty"
[ -s "$work/err" ] || fail "closed stdin: stderr is empty"

if [ "$fails" -ne 0 ]; then
  echo "$fails check(s) failed; artifacts in $work" >&2
  exit 1
fi
echo "format oracle CLI checks passed ($work)"
