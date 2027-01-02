

# Pipe table projection

`init_tables` copies document text and placed cell ranges into an owned View. It
validates UTF-8 boundaries, line starts and the four-space `GAP` between cells.
`init_pipe_table` projects one read table with a bold header. Callers that interpret
inline markup can supply their own finished text and use `init_tables`.

Natural widths and gaps use 1/64-point units. `fit_table` supplies pads for a table
that fits. For a wrapped table, callers can give `share_columns` the width of
each column's longest unbreakable piece. It caps the natural widths above those
minimums when their sum fits. Below that sum, the cap applies to the minimums
themselves. Spare units go to eligible columns in their displayed order.
If any narrowed column would be below 24 points or its natural width, whichever is smaller, the surface uses the
natural paragraph layout. The sharing arithmetic is covered by `proofs/MarkupView.lean`.

