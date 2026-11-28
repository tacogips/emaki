import type { Row } from '../../src/term/screen';
import { keptCols, offsetOfCol, runs } from '../../src/term/render';
import { encodeModel } from '../../src/term/snapshot';
import type { Terminal } from '../../src/term/terminal';

const bit = (value: boolean): string => (value ? '1' : '0');
const dumpRow = (tag: string, row: Row): string => {
  const cells: string[] = [];
  for (let i = 0; i < row.cols; i++) cells.push(`${row.cp[i]},${row.fg[i]},${row.bg[i]},${row.flags[i]}`);
  return `${tag} ${bit(row.wrapped)} ${cells.join(' ')}`;
};

/** The terminal state in the format printed by the Lean oracle (`dump` in proofs/Main.lean). */
export function dumpTerminal(t: Terminal): string {
  const s = t.screen;
  const out = [`${s.cols} ${s.rows} ${s.x} ${s.y} ${bit(s.wrapPending)} ${s.top} ${s.bottom} ${bit(s.origin)} ${bit(s.autowrap)} ${bit(s.insert)} ${bit(s.alt)} ${s.pen.fg} ${s.pen.bg} ${s.pen.flags} ${bit(t.g0)} ${bit(t.g1)} ${bit(t.shiftOut)} ${t.last}`,
    `T ${Array.from(s.tabs, v => bit(v === 1)).join('')}`];
  for (let i = 0; i < s.scrollbackLength; i++) out.push(dumpRow('S', s.scrollbackRow(i)));
  for (const row of s.lines) out.push(dumpRow('L', row));
  s.lines.forEach((row, i) => {
    const kept = keptCols(row, i === s.y ? s.x + 1 : 0);
    out.push(`R ${kept} ${offsetOfCol(row, s.x, false)} ${runs(row, kept, false).map(run => `${run.length},${run.fg},${run.bg},${run.flags}`).join(' ')}`);
  });
  out.push(`Z ${encodeModel(t).join(' ')}`);
  out.push('END');
  return out.join('\n');
}

/** Deterministic generator (mulberry32). */
export function rng(seed: number): { int(n: number): number; pick<T>(items: readonly T[]): T; chance(p: number): boolean } {
  let a = seed >>> 0;
  const next = (): number => { a = (a + 0x6d2b79f5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  return { int: n => Math.floor(next() * n), pick: items => items[Math.floor(next() * items.length)]!, chance: p => next() < p };
}
type Rng = ReturnType<typeof rng>;

const FINALS = '@ABCDEFGHJKLMPSTXabcdefghlmnrsu`';
const TEXT = ['a', 'b', 'Z', ' ', '~', '_', 'q', 'x', '漢', 'あ', '字', '\u{1F600}', 'é', 'é', '│', 'Ａ'];

function number(r: Rng): string {
  const kind = r.int(10);
  if (kind < 6) return String(r.int(8));
  if (kind < 8) return String(r.int(40));
  if (kind === 8) return String(r.int(70000));
  return '';
}
function sgr(r: Rng): string {
  const parts: string[] = [];
  for (let i = r.int(4) + 1; i > 0; i--) {
    const kind = r.int(8);
    if (kind < 4) parts.push(String(r.pick([0, 1, 2, 3, 4, 5, 7, 8, 9, 21, 22, 23, 24, 25, 27, 28, 29, 39, 49, 31, 44, 92, 103, 38, 48, 6])));
    else if (kind === 4) parts.push(`${r.pick([38, 48])};5;${r.int(300)}`);
    else if (kind === 5) parts.push(`${r.pick([38, 48])};2;${r.int(300)};${r.int(256)};${r.int(256)}`);
    else if (kind === 6) parts.push(`${r.pick([38, 48])}:${r.pick(['5:' + r.int(256), '2:1:2:3', '2::9:8:7', '2:1', '7'])}`);
    else parts.push(`4:${r.int(4)}`);
  }
  return `\x1b[${parts.join(';')}m`;
}
/** One random piece of terminal output: text, a control, or a (not necessarily valid) sequence. */
export function token(r: Rng): string {
  const kind = r.int(100);
  if (kind < 30) { let text = ''; for (let i = r.int(6) + 1; i > 0; i--) text += r.pick(TEXT); return text; }
  if (kind < 42) return r.pick(['\b', '\t', '\n', '\r', '\r\n', '\x0e', '\x0f', '\x07', '\x18', '\x1b', '\x0b', '\x7f', '\x00']);
  if (kind < 70) {
    const prefix = r.pick(['', '', '', '', '', '', '?', '?', '!', '>', ' ', '$']);
    const params: string[] = [];
    for (let i = r.int(4); i > 0; i--) params.push(number(r));
    const final = r.chance(0.85) ? r.pick([...FINALS]) : String.fromCharCode(0x40 + r.int(0x3f));
    return `\x1b[${prefix.length === 1 && '?>'.includes(prefix) ? prefix : ''}${params.join(r.chance(0.9) ? ';' : ':')}${'! $'.includes(prefix) && prefix !== '' ? prefix : ''}${final}`;
  }
  if (kind < 78) return sgr(r);
  if (kind < 86) return `\x1b[?${r.pick([6, 7, 47, 1047, 1049, 25, 2004, 1])}${r.pick(['h', 'l'])}`;
  if (kind < 88) return `\x1b[4${r.pick(['h', 'l'])}`;
  if (kind < 94) return `\x1b${r.pick(['7', '8', 'D', 'E', 'H', 'M', 'c', '(0', '(B', ')0', ')B', '=', '>', '#8', 'Z'])}`;
  if (kind < 96) return `\x1b]${r.pick(['0;title', '2;x', '8;;http://a', '4'])}${r.pick(['\x07', '\x1b\\'])}`;
  if (kind < 98) return `\x1bP${r.pick(['1$r', 'q', '+q'])}data${r.pick(['\x1b\\', '\x18'])}`;
  // Any scalar value.
  let c = r.int(0x30000);
  if (c >= 0xd800 && c < 0xe000) c = 0x41;
  return String.fromCodePoint(c);
}

export const hex = (bytes: Uint8Array): string => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
