import { expect, it } from 'vitest';
import { Text } from '@codemirror/state';
import { TextLayout } from '../../src/layout/layout';
import { CanvasRenderer } from '../../src/render/renderer';
import { ResourceLedger } from '../../src/render/resources';
import { recordingGL, rasterizer, width } from '../support/recording-gl';
import type { LineStyler } from '../../src/types';

it('renders mixed font glyphs and row decorations', () => {
  const gl = recordingGL(), raster = rasterizer();
  const layout = new TextLayout({ font: '', measureText: text => ({ width: width(text) }) }, { font: '16px mono', lineHeight: 20, baseline: 15 });
  layout.setText(Text.of(['abcd']));
  const block = { spaceBefore: 3, spaceAfter: 4, background: [0.1, 0.2, 0.3, 1] as [number, number, number, number] };
  const styler: LineStyler = { line: () => ({ block, spans: [{ from: 0, to: 4, style: { fontSize: 28, highlight: [1, 0, 0, 1], underline: {}, strike: {} } }], elements: [] }), block: () => block, markers: () => [], elementContent: () => null };
  layout.setStyler(styler); layout.setWrapWidth(16);
  const renderer = new CanvasRenderer(document.createElement('canvas'), layout, { gl: gl.gl, ledger: new ResourceLedger(), createCanvas: raster.createCanvas });
  renderer.setViewport({ width: 240, height: 240, scrollLeft: 0, scrollTop: 0, gutter: 0 }, 1);
  expect(renderer.render({ cursor: 2, cursorSide: -1 })).toBe(true);
  expect(raster.text.some(item => item.font.includes('28px'))).toBe(true);
  expect(gl.draws.some(item => item.layer === 'background' && item.color[0] === 1 && item.color[1] === 0)).toBe(true);
  expect(gl.draws.filter(item => item.layer === 'overlay').length).toBeGreaterThan(2);
  renderer.dispose();
});

function fixture(options: { text?: string; wrap?: number; block?: import('../../src/types').RichBlockLayout; style?: import('../../src/types').RichInlineStyle; gutter?: number } = {}) {
  const gl = recordingGL(), raster = rasterizer(), text = options.text ?? 'abcd';
  const layout = new TextLayout({ font: '', measureText: value => ({ width: width(value) }) }, { font: '16px mono', lineHeight: 20, baseline: 15 });
  layout.setText(Text.of([text]));
  const block = options.block ?? null;
  const styler: LineStyler = { line: () => ({ block, spans: options.style ? [{ from: 0, to: text.length, style: options.style }] : [], elements: [] }), block: () => block, markers: () => [], elementContent: () => null };
  layout.setStyler(styler); if (options.wrap) layout.setWrapWidth(options.wrap);
  const renderer = new CanvasRenderer(document.createElement('canvas'), layout, { gl: gl.gl, ledger: new ResourceLedger(), createCanvas: raster.createCanvas });
  const view = { width: 240, height: 240, scrollLeft: 0, scrollTop: 0, gutter: options.gutter ?? 0 };
  renderer.setViewport(view, 1);
  return { gl, raster, layout, renderer, view };
}

it('requests run font and vertical metrics from the atlas', () => {
  const { gl, raster, layout, renderer } = fixture({ text: 'ab', style: { fontSize: 32 } });
  expect(renderer.render()).toBe(true);
  const run = layout.shape(0).runs[0]!;
  expect(raster.text.find(item => item.text === 'a')?.font).toBe(run.font);
  const glyphs = gl.draws.filter(item => item.layer === 'text' && item.rect[2]! > 0);
  expect(glyphs[0]!.absTop).toBe(run.y);
  // The recorded atlas raster baseline reflects the supplied run baseline.
  expect(raster.text.find(item => item.text === 'a')?.y).toBe(run.baseline);
  expect(glyphs[0]!.rect[3]).toBe(run.box);
  renderer.dispose();
});

it('paints highlights and rules at each wrapped row geometry', () => {
  const { gl, layout, renderer } = fixture({ wrap: 16, style: { fontSize: 28, highlight: [1, 0, 0, 1], underline: { color: [0, 1, 0, 1] }, strike: { color: [0, 0, 1, 1] } } });
  expect(renderer.render()).toBe(true);
  const line = layout.shape(0);
  const highlights = gl.draws.filter(item => item.layer === 'background' && item.color[0] === 1 && item.color[1] === 0 && item.color[2] === 0);
  expect(highlights.length).toBe(line.runs.length);
  for (const [index, run] of line.runs.entries()) {
    const row = line.rows![run.row!]!;
    expect(highlights[index]!.rect[1]).toBe(row.top);
    expect(highlights[index]!.rect[3]).toBe(row.height);
  }
  const under = gl.draws.filter(item => item.layer === 'overlay' && item.color[1] === 1 && item.color[0] === 0);
  const strike = gl.draws.filter(item => item.layer === 'overlay' && item.color[2] === 1 && item.color[0] === 0);
  expect(under.length).toBe(line.runs.length); expect(strike.length).toBe(line.runs.length);
  for (const [index, run] of line.runs.entries()) {
    const row = line.rows![run.row!]!, baseline = row.top + row.baseline;
    expect(under[index]!.rect[1]).toBeCloseTo(baseline + 2);
    expect(under[index]!.rect[3]).toBe(2);
    expect(strike[index]!.rect[1]).toBeCloseTo(baseline - 8.4);
    expect(strike[index]!.rect[3]).toBe(2);
  }
  renderer.dispose();
});

it('extends block and line-format backgrounds through line spacing', () => {
  const { gl, layout, renderer } = fixture({ block: { spaceBefore: 3, spaceAfter: 7, background: [1, 0, 0, 1] }, style: { fontSize: 32 } });
  expect(renderer.render({ lineFormats: [{ line: 0, style: { background: [0, 1, 0, 1] } }] })).toBe(true);
  const background = gl.draws.filter(item => item.layer === 'background');
  const block = background.find(item => item.color[0] === 1 && item.color[1] === 0)!;
  const format = background.find(item => item.color[1] === 1 && item.color[0] === 0)!;
  expect(block.rect[1]).toBe(0); expect(block.rect[3]).toBe(layout.lineHeight(0));
  expect(format.rect[1]).toBe(0); expect(format.rect[3]).toBe(layout.lineHeight(0));
  renderer.dispose();
});

it('places caret on either side of a soft row boundary', () => {
  const { gl, layout, renderer, view } = fixture({ wrap: 16 });
  const row = layout.shape(0).rows![0]!, pos = row.to;
  expect(renderer.render({ cursor: pos, cursorSide: -1 })).toBe(true);
  const first = gl.draws.filter(item => item.layer === 'overlay').at(-1)!;
  const expectedFirst = layout.coordsAtPos(pos, view, -1)!;
  expect(first.rect[0]).toBe(expectedFirst.left); expect(first.rect[1]).toBe(expectedFirst.top);
  const start = gl.draws.length;
  expect(renderer.render({ cursor: pos, cursorSide: 1 })).toBe(true);
  const second = gl.draws.slice(start).filter(item => item.layer === 'overlay').at(-1)!;
  const expectedSecond = layout.coordsAtPos(pos, view, 1)!;
  expect(second.rect[0]).toBe(expectedSecond.left); expect(second.rect[1]).toBe(expectedSecond.top);
  expect(expectedFirst.top).not.toBe(expectedSecond.top);
  renderer.dispose();
});

it('places a list marker before the first row indent', () => {
  const { gl, renderer } = fixture({ block: { indent: 24 }, gutter: 48 });
  expect(renderer.render({ markers: [{ line: 0, text: '1.' }] })).toBe(true);
  const glyphs = gl.draws.filter(item => item.layer === 'overlayText' && item.rect[2]! > 0);
  expect(glyphs.length).toBeGreaterThan(0);
  // Glyph cells include 2px atlas padding beyond their ink bounds.
  expect(Math.max(...glyphs.map(item => item.rect[0]! + item.rect[2]! - 2))).toBeLessThanOrEqual(48 + 24 - 6);
  renderer.dispose();
});


it('aligns indented glyphs and decorations with layout geometry under horizontal scroll', () => {
  const { gl, layout, renderer, view } = fixture({ block: { indent: 24 }, gutter: 48, style: { highlight: [1, 0, 0, 1], underline: { color: [0, 1, 0, 1] } } });
  view.scrollLeft = 7; renderer.setViewport(view, 1);
  expect(renderer.render()).toBe(true);
  const x = layout.coordsAtPos(0, view)!.left;
  const glyph = gl.draws.find(item => item.layer === 'text' && item.rect[2]! > 0 && item.flags !== 0)!;
  const highlight = gl.draws.find(item => item.layer === 'background' && item.color[0] === 1 && item.color[1] === 0)!;
  const underline = gl.draws.find(item => item.layer === 'overlay' && item.color[1] === 1 && item.color[0] === 0)!;
  expect(glyph.absLeft + 2).toBeCloseTo(x, 0);
  expect(highlight.rect[0]).toBeCloseTo(x);
  expect(underline.rect[0]).toBeCloseTo(x);
  renderer.dispose();
});

it('aligns right-wrapped glyphs with layout geometry', () => {
  const { gl, layout, renderer, view } = fixture({ text: 'ab', wrap: 200, block: { align: 'right' }, gutter: 48 });
  expect(renderer.render()).toBe(true);
  const glyphs = gl.draws.filter(item => item.layer === 'text' && item.rect[2]! > 0 && item.flags !== 0);
  expect(glyphs[0]!.absLeft + 2).toBeCloseTo(layout.coordsAtPos(0, view)!.left, 0);
  expect(layout.coordsAtPos(2, view, -1)!.left).toBeCloseTo(248);
  renderer.dispose();
});


it('uses first row text metrics for marker glyphs', () => {
  const { gl, raster, layout, renderer } = fixture({ block: { indent: 24 }, style: { fontSize: 28 }, gutter: 48 });
  expect(renderer.render({ markers: [{ line: 0, text: '1.' }] })).toBe(true);
  const run = layout.shape(0).runs[0]!;
  const marker = raster.text.find(item => item.text === '.');
  expect(marker?.font).toBe(run.font);
  expect(marker?.y).toBe(run.baseline);
  const glyphs = gl.draws.filter(item => item.layer === 'overlayText' && item.rect[2]! > 0);
  expect(glyphs.length).toBeGreaterThan(0);
  expect(glyphs.every(item => (item.flags & 1) === 1)).toBe(true);
  renderer.dispose();
});


it('preserves the pre-rich plain rendering command list', () => {
  const gl = recordingGL(), raster = rasterizer();
  const layout = new TextLayout({ font: '', measureText: text => ({ width: width(text) }) }, { font: '16px mono', lineHeight: 20, baseline: 15 });
  layout.setDocument('abcd\nef');
  const renderer = new CanvasRenderer(document.createElement('canvas'), layout, { gl: gl.gl, ledger: new ResourceLedger(), createCanvas: raster.createCanvas });
  renderer.setViewport({ width: 240, height: 100, scrollLeft: 3, scrollTop: 0, gutter: 48 }, 1);
  expect(renderer.render({ cursor: 2, selection: [{ from: 1, to: 3 }], lineFormats: [{ line: 0, style: { background: [0.2, 0.3, 0.4, 1] } }] })).toBe(true);
  const commands = gl.draws.filter(d => d.rect[2]! > 0 && d.rect[3]! > 0).map(({ layer, rect, color, flags, absLeft, absTop }) => ({ layer, rect, color, flags, absLeft, absTop }));
  // Captured from the identical fixture at local pre-implementation commit 1af490a.
  expect(commands).toEqual([{"layer":"background","rect":[0,0,240,100],"color":[0.047058823529411764,0.058823529411764705,0.08235294117647059,0.8509803921568627],"flags":0,"absLeft":0,"absTop":0},{"layer":"background","rect":[48,0,192,20],"color":[0.2,0.30196078431372547,0.4,1],"flags":0,"absLeft":48,"absTop":0},{"layer":"background","rect":[53,0,16,20],"color":[0.2196078431372549,0.4,0.5803921568627451,0.5490196078431373],"flags":0,"absLeft":53,"absTop":0},{"layer":"text","rect":[46,0,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":43,"absTop":0},{"layer":"text","rect":[54,0,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":51,"absTop":0},{"layer":"text","rect":[62,0,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":59,"absTop":0},{"layer":"text","rect":[70,0,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":67,"absTop":0},{"layer":"text","rect":[5,0,44,20],"color":[0.47843137254901963,0.4980392156862745,0.5294117647058824,1],"flags":16,"absLeft":2,"absTop":0},{"layer":"text","rect":[46,20,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":43,"absTop":20},{"layer":"text","rect":[54,20,12,20],"color":[0.8470588235294118,0.8705882352941177,0.9137254901960784,1],"flags":17,"absLeft":51,"absTop":20},{"layer":"text","rect":[5,20,44,20],"color":[0.47843137254901963,0.4980392156862745,0.5294117647058824,1],"flags":16,"absLeft":2,"absTop":20},{"layer":"overlay","rect":[61,0,1,20],"color":[0.9019607843137255,0.9215686274509803,0.9411764705882353,1],"flags":0,"absLeft":61,"absTop":0}]);
  renderer.dispose();
});
