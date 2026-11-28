import type { CsiParams } from './parser';

/** Attribute bits of a cell; values match `Emaki.Sgr` and `Emaki.flagWide`/`flagTrail`. */
export const BOLD = 1, DIM = 2, ITALIC = 4, UNDERLINE = 8, BLINK = 16, INVERSE = 32, INVISIBLE = 64, STRIKE = 128;
export const WIDE = 256, WIDE_TRAIL = 512;

/** Colours: 0 is the default, `COLOR_INDEXED + n` a palette entry, `COLOR_RGB + rgb` a direct colour. */
export const COLOR_INDEXED = 0x1000000, COLOR_RGB = 0x2000000;
export const indexed = (n: number): number => COLOR_INDEXED + (n % 256);
export const rgb = (r: number, g: number, b: number): number => COLOR_RGB + (r % 256) * 65536 + (g % 256) * 256 + (b % 256);

export interface Pen { fg: number; bg: number; flags: number }

/** Mirrors `Emaki.Sgr.one`. `sub` is the first colon sub-parameter, or -1. */
function one(pen: Pen, code: number, sub: number): void {
  if (code === 0) { pen.fg = 0; pen.bg = 0; pen.flags = 0; }
  else if (code === 1) pen.flags |= BOLD;
  else if (code === 2) pen.flags |= DIM;
  else if (code === 3) pen.flags |= ITALIC;
  else if (code === 4) { if (sub === 0) pen.flags &= ~UNDERLINE; else pen.flags |= UNDERLINE; }
  else if (code === 5 || code === 6) pen.flags |= BLINK;
  else if (code === 7) pen.flags |= INVERSE;
  else if (code === 8) pen.flags |= INVISIBLE;
  else if (code === 9) pen.flags |= STRIKE;
  else if (code === 21) pen.flags |= UNDERLINE;
  else if (code === 22) pen.flags &= ~(BOLD | DIM);
  else if (code === 23) pen.flags &= ~ITALIC;
  else if (code === 24) pen.flags &= ~UNDERLINE;
  else if (code === 25) pen.flags &= ~BLINK;
  else if (code === 27) pen.flags &= ~INVERSE;
  else if (code === 28) pen.flags &= ~INVISIBLE;
  else if (code === 29) pen.flags &= ~STRIKE;
  else if (code >= 30 && code <= 37) pen.fg = indexed(code - 30);
  else if (code === 39) pen.fg = 0;
  else if (code >= 40 && code <= 47) pen.bg = indexed(code - 40);
  else if (code === 49) pen.bg = 0;
  else if (code >= 90 && code <= 97) pen.fg = indexed(code - 90 + 8);
  else if (code >= 100 && code <= 107) pen.bg = indexed(code - 100 + 8);
}

/** Apply `CSI … m` to the pen in place. Mirrors `Emaki.Sgr.apply`. */
export function applySgr(pen: Pen, params: CsiParams): void {
  const values = params.values, sub = params.sub, count = params.count;
  if (count === 0) { one(pen, 0, -1); return; }
  let i = 0;
  while (i < count) {
    const code = values[i]!;
    i++;
    // The colon sub-parameters that follow this code.
    let end = i;
    while (end < count && sub[end] === 1) end++;
    if (code === 38 || code === 48) {
      let color = -1;
      if (end > i) {
        const n = end - i;
        if (n >= 2 && values[i] === 5) color = indexed(values[i + 1]!);
        else if (n === 4 && values[i] === 2) color = rgb(values[i + 1]!, values[i + 2]!, values[i + 3]!);
        else if (n >= 5 && values[i] === 2) color = rgb(values[i + 2]!, values[i + 3]!, values[i + 4]!);
        i = end;
      } else if (i + 1 < count && values[i] === 5 && sub[i + 1] === 0) {
        color = indexed(values[i + 1]!); i += 2;
      } else if (i + 3 < count && values[i] === 2 && sub[i + 1] === 0 && sub[i + 2] === 0 && sub[i + 3] === 0) {
        color = rgb(values[i + 1]!, values[i + 2]!, values[i + 3]!); i += 4;
      }
      if (color >= 0) { if (code === 38) pen.fg = color; else pen.bg = color; }
    } else {
      one(pen, code, end > i ? values[i]! : -1);
      i = end;
    }
  }
}
