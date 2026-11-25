// @vitest-environment node
import { describe, expect, it, vi } from 'vitest';
import { EditorState, Text } from '@codemirror/state';
import { TextLayout, type LayoutViewport } from '../../src/layout/layout';
import type { LineStyler, RichBlockLayout, RichElementInput, RichStyleSpan } from '../../src/types';

const font = { font: '16px test', lineHeight: 20, baseline: 15 };
const view: LayoutViewport = { width: 400, height: 400, scrollLeft: 0, scrollTop: 0, gutter: 0 };
function setup(text: string, options: {
  block?: RichBlockLayout | null; spans?: RichStyleSpan[]; elements?: RichElementInput[]; wrap?: number | null;
} = {}) {
  const metrics = { font: '', measureText(value: string) {
    const size = Number(/(\d+(?:\.\d+)?)px/.exec(this.font)?.[1] ?? 16);
    return { width: value.length * 8 * size / 16 };
  } };
  const layout = new TextLayout(metrics, font);
  layout.setText(Text.of(text.split('\n')));
  const line = vi.fn(() => ({ block: options.block ?? null, spans: options.spans ?? [], elements: options.elements ?? [] }));
  const styler: LineStyler = { line, block: () => options.block ?? null, markers: () => [], elementContent: () => null };
  layout.setStyler(styler);
  if (options.wrap !== undefined) layout.setWrapWidth(options.wrap);
  return { layout, line, options };
}
function element(pos: number, width: number, display: 'inline' | 'block' = 'inline'): RichElementInput {
  return { id: 1, type: 'box', pos, display, measure: () => ({ width, height: 20, ascent: 15 }) };
}

describe('rich layout', () => {
  it('scales mixed run boxes and preserves the base line height', () => {
    const base = setup('ab').layout;
    expect(base.shape(0).rows![0]!.height).toBe(20);
    const layout = setup('ab', { spans: [{ from: 1, to: 2, style: { fontSize: 32 } }] }).layout;
    const shaped = layout.shape(0);
    expect(shaped.rows![0]!.height).toBe(40);
    expect(shaped.rows![0]!.baseline).toBe(30);
    expect(shaped.runs.find(run => run.from === 1)).toMatchObject({ box: 40, baseline: 30 });
  });

  it('accounts for baseline shifts and lets plugin font variants override style', () => {
    const layout = setup('ab', { spans: [{ from: 0, to: 2, style: { fontWeight: 'normal', baselineShift: 5 } }] }).layout;
    layout.setFontVariants(new Map([[0, [{ from: 1, to: 2, variant: 'bold italic' }]]]));
    const line = layout.shape(0);
    expect(line.rows![0]!.baseline).toBe(20);
    expect(line.rows![0]!.height).toBe(25);
    const marked = line.runs.find(run => run.from === 1)!;
    expect(marked.font).toContain('bold');
    expect(marked.font).toContain('italic');
  });

  it('measures tabs from the row start and returns viewport-local element boxes', () => {
    const layout = setup('a\t\ufffc', { elements: [element(2, 20)], wrap: 100 }).layout;
    const line = layout.shape(0);
    const box = layout.elementBoxes(0, 0, { ...view, gutter: 10, scrollLeft: 4 })[0]!;
    expect(line.runs.find(run => run.element)?.x).toBe(32);
    expect(box).toMatchObject({ id: 1, pos: 2, left: 38, width: 20, height: 20 });
  });

  it('breaks at whitespace, graphemes and CJK boundaries; unlimited width does not wrap', () => {
    const whitespace = setup('one two', { wrap: 32 }).layout.shape(0).rows!;
    expect(whitespace.length).toBeGreaterThan(1);
    expect(whitespace[0]!.to).toBe(4);
    const word = setup('abcdef', { wrap: 16 }).layout.shape(0).rows!;
    expect(word.map(row => [row.from, row.to])).toEqual([[0, 2], [2, 4], [4, 6]]);
    const cjk = setup('日本語', { wrap: 16 }).layout.shape(0).rows!;
    expect(cjk.map(row => [row.from, row.to])).toEqual([[0, 2], [2, 3]]);
    expect(setup('a long line', { wrap: null }).layout.shape(0).rows).toHaveLength(1);
  });

  it('applies indentation, spacing and alignment while clamping oversized offsets', () => {
    for (const [align, expected] of [['center', 32], ['right', 56]] as const) {
      const layout = setup('abc', { block: { align, indent: 8, spaceBefore: 4, spaceAfter: 6 }, wrap: 80 }).layout;
      const row = layout.shape(0).rows![0]!;
      expect(row.x).toBe(expected);
      expect(layout.lineHeight(0)).toBe(30);
      expect(row.top).toBe(4);
    }
    for (const align of ['center', 'right'] as const) {
      const oversized = setup('\ufffc', { block: { align }, elements: [element(0, 600)], wrap: 400 }).layout;
      expect(oversized.shape(0).rows![0]!.x).toBe(0);
      const fitting = setup('\ufffc', { block: { align }, elements: [element(0, 200)], wrap: 400 }).layout;
      expect(fitting.shape(0).rows![0]!.x).toBe(align === 'center' ? 100 : 200);
    }
  });

  it('justifies non-final rows and preserves last-row width', () => {
    const layout = setup('a b c d', { block: { align: 'justify' }, wrap: 40 }).layout;
    const rows = layout.shape(0).rows!;
    expect(rows.length).toBeGreaterThan(1);
    expect(rows[0]!.width).toBe(40);
    expect(rows.at(-1)!.width).toBeLessThan(40);
  });

  it('maps hits inside expanded justified whitespace to the gap end', () => {
    const layout = setup('a b cdef', { block: { align: 'justify' }, wrap: 48 }).layout;
    const line = layout.shape(0);
    const gap = line.runs.find(run => run.row === 0 && run.text === ' ' && run.width > 8)!;
    expect(gap).toBeDefined();
    const row = line.rows![0]!;
    const hit = layout.hitAt({ x: row.x + gap.x + 1, y: row.top + row.height / 2 }, view);
    expect(hit?.pos).toBe(gap.to);
  });

  it('keeps unchanged measured height after invalidation when the estimate is smaller', () => {
    const { layout } = setup('a\nb', { spans: [{ from: 0, to: 1, style: { fontSize: 32 } }] });
    layout.shape(0);
    expect(layout.lineHeight(0)).toBe(40);
    layout.visible({ ...view, scrollTop: 40, height: 20 });
    layout.takeHeightCorrections();
    layout.invalidateLines(0, 0);
    layout.shape(0);
    expect(layout.lineHeight(0)).toBe(40);
    expect(layout.takeHeightCorrections()).toEqual([]);
  });

  it('maps caret sides at soft breaks and returns row-local selection rectangles', () => {
    const layout = setup('abcdef', { wrap: 24 }).layout;
    const line = layout.shape(0), boundary = line.rows![0]!.to;
    expect(layout.rowAt(boundary, -1)).toEqual({ line: 0, row: 0 });
    expect(layout.rowAt(boundary, 1)).toEqual({ line: 0, row: 1 });
    const end = layout.coordsAtPos(boundary, view, -1)!;
    const start = layout.coordsAtPos(boundary, view, 1)!;
    expect(start.top).toBeGreaterThan(end.top);
    for (const pos of [0, 1, 2, 4, 5, 6]) {
      const rect = layout.coordsAtPos(pos, view)!;
      expect(layout.hitAt({ x: rect.left, y: (rect.top + rect.bottom) / 2 }, view)?.pos).toBe(pos);
    }
    const rects = layout.rangeRects({ from: 0, to: boundary }, view);
    expect(rects).toHaveLength(1);
    expect(rects[0]!.top).toBe(end.top);
  });

  it('recognizes element edges within a grapheme and block element hit sides', () => {
    const layout = setup('\ufffc\u0301x', { elements: [element(0, 40, 'block')], wrap: 100 }).layout;
    layout.setElementEdges((from, to) => [0, 1].filter(pos => pos >= from && pos <= to));
    expect(layout.boundary(1, -1)).toBe(1);
    const row = layout.shape(0).rows![0]!;
    expect([row.from, row.to]).toEqual([0, 1]);
    const y = row.top + row.height / 2;
    expect(layout.hitAt({ x: 1, y }, view)).toEqual({ pos: 0, side: 1 });
    expect(layout.hitAt({ x: 39, y }, view)).toEqual({ pos: 1, side: -1 });
  });

  it('hits both edges of an oversized aligned element with horizontal scroll', () => {
    for (const align of ['center', 'right'] as const) {
      const layout = setup('\ufffc', { block: { align }, elements: [element(0, 600)], wrap: 400 }).layout;
      const row = layout.shape(0).rows![0]!;
      const y = row.top + row.height / 2;
      expect(layout.hitAt({ x: 0, y }, view)).toEqual({ pos: 0, side: 1 });
      expect(layout.hitAt({ x: 400, y }, { ...view, scrollLeft: 200 })).toEqual({ pos: 1, side: -1 });
      expect(layout.widestShaped).toBeGreaterThanOrEqual(600);
    }
    const wide = setup('x', { wrap: 800, block: { align: 'right' } }).layout;
    wide.shape(0);
    expect(wide.widestShaped).toBeGreaterThanOrEqual(800);
  });

  it('moves between rows across line spacing and block widgets', () => {
    const layout = setup('a\nb', { block: { spaceAfter: 8 } }).layout;
    layout.heightmap.setBlocks([{ line: 0, above: 0, below: 12 }]);
    expect(layout.adjacentRow(0, 1, 1)).toEqual({ line: 1, row: 0 });
    expect(layout.adjacentRow(2, 1, -1)).toEqual({ line: 0, row: 0 });
  });

  it('retains cached rows at shifted document positions', () => {
    const { layout, line } = setup('a\nb\nc');
    layout.shape(2);
    const state = EditorState.create({ doc: 'a\nb\nc' });
    const transaction = state.update({ changes: { from: 0, insert: '\n' } });
    layout.setText(transaction.state.doc, transaction.changes);
    const shifted = layout.shape(3);
    expect(line).toHaveBeenCalledTimes(1);
    expect(shifted.rows!.map(row => [row.from, row.to])).toEqual([[5, 6]]);
    const rect = layout.coordsAtPos(5, view)!;
    expect(layout.hitAt({ x: rect.left, y: (rect.top + rect.bottom) / 2 }, view)?.pos).toBe(5);
  });

  it('invalidates only requested lines and records height corrections above the viewport', () => {
    const { layout, line, options } = setup('a\nb\nc');
    layout.shape(0); layout.shape(1); layout.shape(2);
    layout.visible({ ...view, scrollTop: 40, height: 20 });
    const revision = layout.styleRevision;
    options.block = { text: { fontSize: 32 } };
    layout.invalidateLines(0, 0);
    expect(layout.styleRevision).toBeGreaterThan(revision);
    layout.shape(0); layout.shape(1);
    expect(line).toHaveBeenCalledTimes(4);
    expect(layout.takeHeightCorrections()).toContainEqual({ line: 0, delta: 20 });
    expect(layout.takeHeightCorrections()).toEqual([]);
  });

  it('keeps new accessors compatible with the plain path', () => {
    const layout = new TextLayout({ font: '', measureText: text => ({ width: text.length * 8 }) }, font);
    layout.setText(Text.of(['abc']));
    expect(layout.rich).toBe(false);
    expect(layout.shape(0).rows).toBeUndefined();
    expect(layout.lineHeight(0)).toBe(font.lineHeight);
    const point = { x: 8, y: 10 };
    expect(layout.hitAt(point, view)).toEqual({ pos: layout.posAtCoords(point, view), side: 1 });
  });
});

describe('rich layout review regressions', () => {
  it('bounds selection shaping to the viewport for a large document', () => {
    const doc = Array.from({ length: 2000 }, () => 'line').join('\n');
    const { layout, line } = setup(doc);
    const viewport = { ...view, height: 400, top: 0 };
    const rects = layout.rangeRects({ from: 0, to: doc.length }, viewport);
    expect(line.mock.calls.length).toBeLessThanOrEqual(22);
    expect(rects.length).toBeGreaterThan(0);
    expect(rects.length).toBeLessThanOrEqual(22);
    for (const rect of rects) {
      expect(rect.top).toBeGreaterThanOrEqual(-font.lineHeight);
      expect(rect.top).toBeLessThanOrEqual(viewport.height);
    }
  });

  function uncachedHeightLayout() {
    const metrics = { font: '', measureText(value: string) {
      const size = Number(/(\d+(?:\.\d+)?)px/.exec(this.font)?.[1] ?? 16);
      return { width: value.length * 8 * size / 16 };
    } };
    const layout = new TextLayout(metrics, font, 0);
    const state = EditorState.create({ doc: 'a\nb\nc' });
    layout.setText(state.doc);
    const block = vi.fn(() => null);
    const styler: LineStyler = {
      block,
      line: (n, doc) => {
        const current = doc.line(n + 1);
        return { block: null, spans: current.text === 'c' ? [{ from: current.from, to: current.to, style: { fontSize: 32 } }] : [], elements: [] };
      },
      markers: () => [], elementContent: () => null,
    };
    layout.setStyler(styler);
    layout.shape(2);
    expect(layout.lineHeight(2)).toBe(40);
    block.mockClear();
    return { layout, state, block };
  }

  it('preserves an evicted measured height and estimates only changed lines', () => {
    const { layout, state, block } = uncachedHeightLayout();
    const tr = state.update({ changes: { from: 1, insert: 'x' } });
    layout.setText(tr.state.doc, tr.changes);
    expect(block.mock.calls.length).toBe(1);
    expect(layout.lineHeight(2)).toBe(40);
  });

  it('moves an evicted measured height when a newline is inserted above it', () => {
    const { layout, state, block } = uncachedHeightLayout();
    const tr = state.update({ changes: { from: 0, insert: '\n' } });
    layout.setText(tr.state.doc, tr.changes);
    expect(block.mock.calls.length).toBe(2);
    expect(layout.lineHeight(3)).toBe(40);
    expect(layout.heightmap.textHeight(3)).toBe(40);
  });
});
