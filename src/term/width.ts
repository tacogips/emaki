import { WIDE_RANGES, WIDTH_FIRST_SPECIAL, ZERO_WIDTH_RANGES } from './generated/width-table';

/** Binary search over inclusive `[lo, hi]` pairs; the Lean model proves the tables ascending and disjoint. */
export function inRanges(ranges: Uint32Array, c: number): boolean {
  let lo = 0, hi = (ranges.length >> 1) - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (c < ranges[mid * 2]!) hi = mid - 1;
    else if (c > ranges[mid * 2 + 1]!) lo = mid + 1;
    else return true;
  }
  return false;
}

/** Cells occupied by a code point: 0, 1 or 2. Mirrors `Emaki.Width.width`. */
export function charWidth(c: number): number {
  if (c < WIDTH_FIRST_SPECIAL) return 1;
  if (inRanges(ZERO_WIDTH_RANGES, c)) return 0;
  if (inRanges(WIDE_RANGES, c)) return 2;
  return 1;
}
