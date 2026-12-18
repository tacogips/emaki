# Metal emits this startup notice when validation is explicitly enabled. Keep
# it in the captured log, but reject every other line on standard error.
# Empty stderr is a failure: validation must provably be enabled.
/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\.[0-9][0-9][0-9] Composer\[[0-9]+:[0-9]+\] Metal API Validation Enabled$/ { seen += 1; next }
{ bad = 1 }
END { exit (bad || seen != 1) }
