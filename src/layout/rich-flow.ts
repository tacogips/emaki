import type { Rgba, RichInlineStyle, RichLineInput } from '../types';
import type { FontVariantRange, LayoutFont, ShapedRow, ShapedRun } from './layout';

export interface RichFlowInput {
  text: string;
  from: number;
  input: RichLineInput;
  measure(text: string, font: string): number;
  font: LayoutFont;
  avail: number;
  isEdge(pos: number): boolean;
  variants?: readonly FontVariantRange[];
}

interface Token {
  run: ShapedRun;
  block: boolean;
  breakBefore: boolean;
  breakAfter: boolean;
  tab: boolean;
}

const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
const cjk = /[\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff]/u;

/** Shape one line without retaining state or touching the DOM. */
export function layoutRichLine(options: RichFlowInput): {
  runs: ShapedRun[]; rows: ShapedRow[]; width: number; height: number; background: Rgba | undefined;
} {
  const { text, from, input, measure, font, variants = [] } = options;
  const block = input.block;
  const match = /([\d.]+)px\s+(.+)$/.exec(font.font);
  const baseSize = match ? Number(match[1]) : 16;
  const family = match?.[2] ?? 'monospace';
  const prefix = match ? font.font.slice(0, match.index) : '';
  const baseStyle = /\b(?:italic|oblique)\b/.test(prefix) ? 'italic' : 'normal';
  const baseWeight = /\bbold\b/.test(prefix) ? 'bold' : /\b([1-9]00)\b/.exec(prefix)?.[1] ?? 'normal';
  const baseSpace = measure(' ', font.font);
  const indent = block?.indent ?? 0;
  const avail = Math.max(0, options.avail - indent);
  const lineSpacing = block?.lineSpacing ?? 1;
  const tokens: Token[] = [];
  const elements = new Map(input.elements.map(element => [element.pos, element]));
  const fontFor = (style: RichInlineStyle): string => `${style.fontStyle ?? baseStyle} ${style.fontWeight ?? baseWeight} ${style.fontSize ?? baseSize}px ${style.fontFamily ?? family}`;
  const makeToken = (start: number, end: number): void => {
    const pos = from + start;
    const element = elements.get(pos);
    const span = input.spans.find(item => item.from <= pos && item.to > pos);
    const style: RichInlineStyle = { ...block?.text, ...span?.style };
    const variant = variants.find(item => item.from <= pos && item.to > pos)?.variant;
    if (variant) {
      if (/\b(?:italic|oblique)\b/.test(variant)) style.fontStyle = 'italic';
      if (/\bbold\b/.test(variant)) style.fontWeight = 'bold';
      else { const weight = /\b([1-9]00)\b/.exec(variant); if (weight) style.fontWeight = Number(weight[1]); }
    }
    const css = fontFor(style), size = style.fontSize ?? baseSize;
    const value = text.slice(start, end);
    const metrics = element?.measure(avail);
    const run: ShapedRun = {
      text: value, from: pos, to: from + end, x: 0,
      width: metrics?.width ?? (value === '\t' ? 0 : measure(value, css)),
      font: css, box: metrics?.height ?? size * font.lineHeight / baseSize,
      baseline: metrics?.ascent ?? size * font.baseline / baseSize,
      style, ...(element ? { element: { id: element.id, type: element.type } } : {}),
    };
    tokens.push({ run, block: element?.display === 'block', breakBefore: !!element, breakAfter: !!element || /\s/u.test(value) || cjk.test(value), tab: value === '\t' });
  };
  // Split at explicit element boundaries even when a combining character joins an element.
  for (const part of segmenter.segment(text)) {
    let start = part.index;
    const end = start + part.segment.length;
    for (let at = start + 1; at < end; at++) {
      if (options.isEdge(from + at)) { makeToken(start, at); start = at; }
    }
    makeToken(start, end);
  }
  const groups: Token[][] = [];
  let current: Token[] = [];
  let currentWidth = 0;
  const widthAt = (token: Token, x: number): number => token.tab ? Math.max(1, baseSpace * 4) - x % Math.max(1, baseSpace * 4) : token.run.width;
  const push = (): void => { if (current.length) groups.push(current); current = []; currentWidth = 0; };
  for (const token of tokens) {
    if (token.block) { push(); current = [token]; push(); continue; }
    let width = widthAt(token, currentWidth);
    if (current.length && currentWidth + width > avail) {
      let split = token.breakBefore ? current.length : -1;
      if (split < 0) for (let i = current.length - 1; i >= 0; i--) if (current[i]!.breakAfter) { split = i + 1; break; }
      if (split <= 0) split = current.length;
      const rest = current.splice(split);
      push(); current = rest; currentWidth = 0;
      for (const item of current) { item.run.width = widthAt(item, currentWidth); currentWidth += item.run.width; }
      width = widthAt(token, currentWidth);
      if (current.length && currentWidth + width > avail) { push(); width = widthAt(token, 0); }
    }
    token.run.width = width; current.push(token); currentWidth += width;
  }
  push();
  if (!groups.length) groups.push([]);
  const rows: ShapedRow[] = [], runs: ShapedRun[] = [];
  let top = block?.spaceBefore ?? 0;
  let cursor = from;
  for (let rowIndex = 0; rowIndex < groups.length; rowIndex++) {
    const group = groups[rowIndex]!;
    let ascent = 0, descent = 0;
    for (const { run } of group) {
      const shift = run.style?.baselineShift ?? 0;
      ascent = Math.max(ascent, run.baseline! + Math.max(0, shift));
      descent = Math.max(descent, run.box! - run.baseline! + Math.max(0, -shift));
    }
    if (!group.length) {
      const size = block?.text?.fontSize ?? baseSize;
      ascent = size * font.baseline / baseSize;
      descent = size * (font.lineHeight - font.baseline) / baseSize;
    }
    const height = (ascent + descent) * lineSpacing;
    const baseline = (height - ascent - descent) / 2 + ascent;
    let width = group.reduce((sum, token) => sum + token.run.width, 0);
    const gaps = group.filter(token => !token.run.element && /\s/u.test(token.run.text));
    const justify = block?.align === 'justify' && rowIndex < groups.length - 1 && !group[group.length - 1]?.block && Number.isFinite(avail) && gaps.length > 0;
    const extra = justify ? Math.max(0, avail - width) / gaps.length : 0;
    let x = 0;
    for (const token of group) {
      const run = token.run;
      run.x = x; run.row = rowIndex;
      run.y = top + baseline - run.baseline! - (run.style?.baselineShift ?? 0);
      if (extra && gaps.includes(token)) run.width += extra;
      x += run.width; runs.push(run);
    }
    width = x;
    const offset = block?.align === 'center' ? (avail - width) / 2 : block?.align === 'right' ? avail - width : 0;
    const rowFrom = group[0]?.run.from ?? cursor;
    const rowTo = group[group.length - 1]?.run.to ?? cursor;
    rows.push({ from: rowFrom, to: rowTo, top, height, baseline, x: indent + (Number.isFinite(offset) ? Math.max(0, offset) : 0), width });
    cursor = rowTo; top += height;
  }
  return { runs, rows, width: rows.reduce((widest, row) => Math.max(widest, row.x + row.width), 0), height: top + (block?.spaceAfter ?? 0), background: block?.background };
}
