# Compares complete `input TAB answer` rows of one family by index.
# usage: awk -v family=NAME -f compare.awk expected actual
BEGIN { FS = "\t" }
FILENAME == ARGV[1] { input[++want] = $1; answer[want] = $2; next }
{ seen_input[++got] = $1; seen_answer[got] = $2; fields[got] = NF }
END {
	if (want != 240) {
		printf "family=%s expected_rows=%d want=240\n", family, want
		exit 1
	}
	if (got != want) {
		printf "family=%s rows=%d want=%d\n", family, got, want
		exit 1
	}
	for (i = 1; i <= want; i++) {
		if (fields[i] != 2 || seen_input[i] == "" || seen_answer[i] == "") {
			printf "family=%s case=%d incomplete row\n", family, i - 1
			exit 1
		}
		kind = ""
		if (seen_input[i] != input[i]) kind = "input"
		else if (seen_answer[i] != answer[i]) kind = "answer"
		if (kind != "") {
			printf "family=%s case=%d input=%s mismatch=%s\n", family, i - 1, input[i], kind
			printf "expected %s\t%s\nactual %s\t%s\n", input[i], answer[i], seen_input[i], seen_answer[i]
			exit 1
		}
	}
}
