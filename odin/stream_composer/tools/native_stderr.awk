# Metal emits this startup notice when validation is explicitly enabled. Keep
# it in the captured log, but reject every other line on standard error.
/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\.[0-9][0-9][0-9] Composer\[[0-9]+:[0-9]+\] Metal API Validation Enabled$/ { next }
{ bad = 1 }
END { exit bad }
