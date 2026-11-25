import { Text, type ChangeSet } from '@codemirror/state';
import type { Rect as CodeRect, Range as CodeRange, LineStyler, ElementEdges, RichInlineStyle, Rgba } from '../types';
import { layoutRichLine } from './rich-flow';
import { Heightmap } from './heightmap';
import { RESOURCE_LIMITS } from '../render/resources';
import type { PhaseTimer } from '../render/frame';
import { AdvanceTable } from './advances';

export interface TextMetricsSource { font: string; measureText(text: string): { width: number } }
export interface LayoutFont { font: string; fallback?: string; generation?: number; lineHeight: number; baseline: number }
export interface LayoutViewport { width: number; height: number; scrollLeft: number; scrollTop: number; left?: number; top?: number; gutter?: number }
export interface ShapedRun { text: string; from: number; to: number; x: number; width: number; variant?: string; font?: string; box?: number; baseline?: number; y?: number; row?: number; element?: { id: number; type: string }; style?: RichInlineStyle }
export interface ShapedRow { from: number; to: number; top: number; height: number; baseline: number; x: number; width: number }
export interface FontVariantRange { from: number; to: number; variant: string }
export interface ShapedLine { number: number; from: number; to: number; runs: readonly ShapedRun[]; width: number; rtlUnsupported: boolean; rows?: readonly ShapedRow[]; height?: number; background?: Rgba }
export interface GeometrySegment { chunk: number; runs: ShapedRun[] }
interface LineIndex { from: number; to: number; next: number }
interface RunWidthChunk {
  start: number; end: number; width: number; cumulative: number;
  prefixWidths: Map<number, number>; boundaries?: number[];
}
interface MeasuredChunk { start: number; end: number; width: number }
interface RunWidthIndex { chunks: RunWidthChunk[]; clusterRanges: Array<[number, number]>; additive: boolean }
const rtl = /[\u0590-\u08ff\ufb1d-\ufdff\ufe70-\ufeff]/u;
const complexScript = /[\u0590-\u08ff\u0900-\u0dff\u0e00-\u0eff\u1000-\u109f\u1780-\u17ff\ufb1d-\ufeff]/u;
const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
const MAX_CLUSTERS_PER_LINE = 4096;
const MAX_RUN_CHARS = 256;
function splitsSurrogatePair(text: string, index: number): boolean {
  const before = text.charCodeAt(index - 1), after = text.charCodeAt(index);
  return before >= 0xd800 && before <= 0xdbff && after >= 0xdc00 && after <= 0xdfff;
}

/** No per-character geometry arrays: huge lines are measured lazily, drawn as cropped run tiles. */
export class TextLayout {
  readonly heightmap: Heightmap;
  private styler: LineStyler | null = null;
  private wrapWidth: number | null = null;
  private edges: ElementEdges | null = null;
  private heights = new Map<number, number>();
  private heightsDirty = false;
  private previousHeights = new Map<number, number>();
  private visibleTop = 0;
  private corrections: { line: number; delta: number }[] = [];
  styleRevision = 0;
  get rich(): boolean { return this.styler !== null; }
  private richDoc(): Text { return this.text ?? Text.of(this.source.split(/\r\n|\r|\n/)); }
  private estimate(number: number): number {
    if (!this.styler) return this.font.lineHeight;
    const block = this.styler.block(number, this.richDoc());
    const size = Number.parseFloat(/([\d.]+)px/.exec(this.font.font)?.[1] ?? '16');
    const ratio = (block?.text?.fontSize ?? size) / size;
    this.selectVariant();
    const space = this.measureDirect(' ');
    const avail = this.wrapWidth === null ? Infinity : Math.max(1, this.wrapWidth - (block?.indent ?? 0));
    const index = this.lineIndex(number)!;
    const rows = Math.max(1, Math.ceil((index.to - index.from) * space * ratio / avail));
    return (block?.spaceBefore ?? 0) + (block?.spaceAfter ?? 0) + rows * this.font.lineHeight * ratio * (block?.lineSpacing ?? 1);
  }
  private resetEstimates(): void {
    this.heights.clear();
    if (this.styler) for (let i = 0; i < this.lineCount; i++) this.heights.set(i, this.estimate(i));
    this.heightsDirty = true;
  }
  private flushHeights(): void {
    if (!this.heightsDirty) return;
    this.heightmap.setTextHeights([...this.heights].map(([line, height]) => ({ line, height })));
    this.heightsDirty = false;
  }
  setStyler(styler: LineStyler | null): void { if (this.styler === styler) return; this.styler = styler; this.styleRevision++; this.invalidate(); this.resetEstimates(); }
  setWrapWidth(px: number | null): void { if (px !== null && (!Number.isFinite(px) || px <= 0)) throw new RangeError('Invalid wrap width'); if (px === this.wrapWidth) return; this.wrapWidth = px; this.styleRevision++; if (this.styler) { this.invalidate(); this.resetEstimates(); } }
  setElementEdges(fn: ElementEdges | null): void { if (this.edges === fn) return; this.edges = fn; this.styleRevision++; if (this.styler) { this.invalidate(); this.resetEstimates(); } }
  invalidateLines(fromLine: number, toLine: number): void {
    this.styleRevision++;
    if (this.styler) for (let n = Math.max(0, fromLine); n <= Math.min(this.lineCount - 1, toLine); n++) {
      const entry = this.cache.get(n); if (entry) { this.bytes -= entry.bytes; this.cache.delete(n); }
      if (!this.previousHeights.has(n)) this.previousHeights.set(n, this.heights.get(n) ?? this.font.lineHeight);
      this.heights.set(n, this.estimate(n)); this.heightsDirty = true;
    }
  }
  takeHeightCorrections(): { line: number; delta: number }[] { return this.corrections.splice(0); }
  lineHeight(line: number): number { if (this.styler) { this.flushHeights(); return this.heightmap.textHeight(line); } return this.font.lineHeight; }
  private source = '';
  private text: Text | null = null;
  private documentCache: { doc: Text; value: string } | null = null;
  private lines: LineIndex[] = [{ from: 0, to: 0, next: 0 }];
  private cache = new Map<number, { line: ShapedLine; bytes: number; clusters: number[] | null }>();
  private runWidths = new WeakMap<ShapedRun, RunWidthIndex>();
  private runClusters = new WeakMap<ShapedRun, { lineFrom: number; clusters: number[] | null }>();
  private geometryPartitions = new WeakMap<readonly ShapedRun[], Array<Array<{ run: number; from: number; to: number }>>>();
  private bytes = 0;
  private widest = 0;
  private metricsFont = '';
  private advances: AdvanceTable | null = null;
  private advanceTables = new Map<string, AdvanceTable>();
  private fontVariants = new Map<number, readonly FontVariantRange[]>();
  private stringDocumentMode = false;
  private measuredSpace: number | null = null;
  phases: PhaseTimer | null = null;
  private readonly cacheLimit: number;
  readonly stats = { builds: 0, evictions: 0, segmentations: 0, measuredTextCalls: 0, measuredTextChars: 0, maxMeasuredTextLength: 0 };
  constructor(private metrics: TextMetricsSource, public font: LayoutFont, cacheLimit = RESOURCE_LIMITS.layout) {
    this.cacheLimit = Math.min(RESOURCE_LIMITS.layout, Math.max(0, cacheLimit));
    this.validateFont(font);
    this.heightmap = new Heightmap(font.lineHeight);
    this.heightmap.setLineCount(1);
    this.setMetricsFont(font.font);
  }
  get document(): string {
    if (!this.text) return this.source;
    if (!this.documentCache || this.documentCache.doc !== this.text) this.documentCache = { doc: this.text, value: this.text.toString() };
    return this.documentCache.value;
  }
  get lineCount(): number { return this.text?.lines ?? this.lines.length; }
  get cacheBytes(): number { return this.bytes; }
  get widestShaped(): number { return this.widest; }
  isRunLine(run: ShapedRun): boolean { return complexScript.test(run.text); }
  textCells(run: ShapedRun, visibleFrom = 0, visibleTo = run.width): Array<{ text: string; from: number; to: number; x: number; width: number }> {
    const index = this.runWidthIndex(run);
    const pieces: Array<{ text: string; start: number; end: number }> = [];
    let ascii = true; for (const char of run.text) if (char.codePointAt(0)! > 0x7f) { ascii = false; break; }
    if (ascii) {
      let start = Math.max(0, this.offsetInRun(run, visibleFrom, -1) - run.from);
      while (start < run.text.length) {
        const left = this.widthAt(run, index, start);
        if (left > visibleTo) break;
        pieces.push({ text: run.text[start]!, start, end: start + 1 }); start++;
      }
    } else {
      for (const part of segmenter.segment(run.text)) {
        const end = part.index + part.segment.length;
        const left = this.widthAt(run, index, part.index), right = this.widthAt(run, index, end);
        if (right >= visibleFrom && left <= visibleTo) pieces.push({ text: part.segment, start: part.index, end });
        if (left > visibleTo) break;
      }
    }
    return pieces.map(piece => {
      const left = this.widthAt(run, index, piece.start), right = this.widthAt(run, index, piece.end);
      return { text: piece.text, from: piece.start, to: piece.end, x: left, width: Math.max(1, right - left) };
    });
  }
  resetWidestShaped(): void { this.widest = 0; }
  setDocument(text: string): void {
    if (!this.text && text === this.source) return;
    this.stringDocumentMode = true;
    const previous = this.source; const previousLines = this.lines; this.widest = 0;
    this.text = null; this.documentCache = null;
    this.source = text; this.lines = [];
    let from = 0;
    for (const match of text.matchAll(/\r\n|\r|\n/g)) {
      const to = match.index!; const next = to + match[0].length;
      this.lines.push({ from, to, next }); from = next;
    }
    this.lines.push({ from, to: text.length, next: text.length });
    this.heightmap.setLineCount(this.lines.length);
    if (this.styler) this.resetEstimates();
    // Keep unchanged shaped runs by identity; edits invalidate only changed lines.
    for (const [n, entry] of this.cache) {
      const before = previousLines[n], after = this.lines[n];
      if (!before || !after || before.from !== after.from || before.to !== after.to || previous.slice(before.from, before.to) !== text.slice(after.from, after.to)) {
        this.bytes -= entry.bytes; this.cache.delete(n);
      }
    }
  }
  setText(doc: Text, changes?: ChangeSet): void {
    if (doc === this.text) return;
    const previous = this.text;
    this.heightmap.setLineCount(doc.lines);
    if (!previous || !changes || changes.length !== previous.length || changes.newLength !== doc.length) {
      this.stringDocumentMode = false;
      this.text = doc; this.source = ''; this.documentCache = null;
      this.invalidate();
      if (this.styler) this.resetEstimates();
      return;
    }
    this.stringDocumentMode = false;
    const changed: Array<{ from: number; to: number }> = [];
    changes.iterChangedRanges((fromA, toA) => {
      changed.push({ from: previous.lineAt(fromA).number - 1, to: previous.lineAt(Math.min(previous.length, toA)).number - 1 });
    });
    this.text = doc; this.source = ''; this.documentCache = null;
    const moved = new Map<number, { line: ShapedLine; bytes: number; clusters: number[] | null }>();
    for (const [number, entry] of this.cache) {
      if (changed.some((range) => number >= range.from && number <= range.to)) {
        this.bytes -= entry.bytes; this.cache.delete(number);
        continue;
      }
      const from = changes.mapPos(entry.line.from, 1);
      const to = changes.mapPos(entry.line.to, -1);
      if (from > to || from > doc.length) { this.bytes -= entry.bytes; this.cache.delete(number); continue; }
      const lineNumber = doc.lineAt(from).number - 1;
      const after = doc.line(lineNumber + 1);
      if (after.to - after.from !== entry.line.to - entry.line.from) { this.bytes -= entry.bytes; this.cache.delete(number); continue; }
      const delta = after.from - entry.line.from;
      if (delta !== 0 || lineNumber !== number) {
        const runs = entry.line.runs;
        for (const run of runs) { run.from += delta; run.to += delta; const metadata = this.runClusters.get(run); if (metadata) metadata.lineFrom += delta; }
        const rows = entry.line.rows?.map(row => ({ ...row, from: row.from + delta, to: row.to + delta }));
        entry.line = { ...entry.line, number: lineNumber, from: after.from, to: after.to, runs, rows };
      }
      this.cache.delete(number);
      moved.set(lineNumber, entry);
    }
    for (const [number, entry] of moved) this.cache.set(number, entry);
    if (this.styler) {
      const remapHeights = (entries: Map<number, number>): Map<number, number> => {
        const result = new Map<number, number>();
        for (const [number, height] of entries) {
          if (number >= previous.lines || changed.some(range => number >= range.from && number <= range.to)) continue;
          const before = previous.line(number + 1);
          const from = changes.mapPos(before.from, 1);
          const to = changes.mapPos(before.to, -1);
          if (from > to || from > doc.length) continue;
          const after = doc.lineAt(from);
          if (after.to - after.from !== before.to - before.from) continue;
          result.set(after.number - 1, height);
        }
        return result;
      };
      this.heights = remapHeights(this.heights);
      this.previousHeights = remapHeights(this.previousHeights);
      for (let number = 0; number < doc.lines; number++) if (!this.heights.has(number)) this.heights.set(number, this.estimate(number));
      for (const [number, entry] of this.cache) if (entry.line.height !== undefined) this.heights.set(number, entry.line.height);
      this.heightsDirty = true;
    }
  }
  private lineIndex(number: number): LineIndex | null {
    if (!this.text) return this.lines[number] ?? null;
    if (number < 0 || number >= this.text.lines) return null;
    const line = this.text.line(number + 1);
    return { from: line.from, to: line.to, next: line.to + (number + 1 < this.text.lines ? 1 : 0) };
  }
  private slice(from: number, to: number): string { return this.text ? this.text.sliceString(from, to) : this.source.slice(from, to); }
  private get length(): number { return this.text?.length ?? this.source.length; }
  private setMetricsFont(font: string): void {
    if (font === this.metricsFont) return;
    this.metrics.font = font;
    this.metricsFont = font;
    this.advances = null;
    this.measuredSpace = null;
  }
  private selectVariant(variant = 'normal', font?: string): void {
    const name = font ?? (variant === 'normal' ? this.font.font : `${variant} ${this.font.font}`);
    this.setMetricsFont(name);
    this.advances = this.advanceTables.get(name) ?? null;
  }
  setFontVariants(ranges: ReadonlyMap<number, readonly FontVariantRange[]>): void {
    for (const number of ranges.keys()) {
      const index = this.lineIndex(number);
      const signature = (items: readonly FontVariantRange[] | undefined): string => JSON.stringify((items ?? []).map(r => [r.from - (index?.from ?? 0), r.to - (index?.from ?? 0), r.variant]));
      if (signature(this.fontVariants.get(number)) !== signature(ranges.get(number))) {
        const entry = this.cache.get(number); if (entry) { this.bytes -= entry.bytes; this.cache.delete(number); }
      }
    }
    for (const [number, items] of ranges) {
      if (items.length) this.fontVariants.set(number, items);
      else this.fontVariants.delete(number);
    }
  }
  private measureText(text: string, clusters: number[] | null = null, lineOffset = 0, measured?: MeasuredChunk[]): number {
    let width = 0;
    this.eachMeasurePart(text, (part, start, end) => {
      const partWidth = this.measureDirect(part); width += partWidth;
      measured?.push({ start, end, width: partWidth });
    }, clusters, lineOffset);
    return width;
  }
  private eachMeasurePart(text: string, visit: (part: string, from: number, to: number) => void,
    clusters: number[] | null, lineOffset: number): void {
    if (text.length <= MAX_RUN_CHARS) { visit(text, 0, text.length); return; }
    let start = 0, clusterIndex = 0;
    while (start < text.length) {
      let end = Math.min(text.length, start + MAX_RUN_CHARS);
      if (clusters) {
        while (clusterIndex < clusters.length && clusters[clusterIndex + 1]! <= lineOffset + start) clusterIndex += 2;
        if (clusterIndex < clusters.length) {
          const clusterStart = clusters[clusterIndex]!, clusterEnd = clusters[clusterIndex + 1]!;
          if (clusterStart < lineOffset + end && clusterEnd > lineOffset + end) {
            end = clusterStart > lineOffset + start ? clusterStart - lineOffset : clusterEnd - lineOffset;
          }
        }
      }
      if (end - start > MAX_RUN_CHARS || (end > 0 && end < text.length && splitsSurrogatePair(text, end))) {
        end = Math.min(text.length, start + MAX_RUN_CHARS);
        if (end < text.length && splitsSurrogatePair(text, end)) end--;
      }
      if (end <= start) end = Math.min(text.length, start + MAX_RUN_CHARS);
      visit(text.slice(start, end), start, end);
      start = end;
    }
  }
  private runWidthIndex(run: ShapedRun, measured?: readonly MeasuredChunk[], additive = false): RunWidthIndex {
    const cached = this.runWidths.get(run);
    if (cached) return cached;
    this.selectVariant(run.variant, run.font);
    const metadata = this.runClusters.get(run);
    const clusterRanges: Array<[number, number]> = [];
    if (metadata?.clusters) {
      for (let i = 0; i < metadata.clusters.length; i += 2) {
        const start = metadata.clusters[i]! + metadata.lineFrom - run.from;
        const end = metadata.clusters[i + 1]! + metadata.lineFrom - run.from;
        if (end > 0 && start < run.text.length) clusterRanges.push([Math.max(0, start), Math.min(run.text.length, end)]);
      }
    } else if (metadata?.clusters === null) {
      for (const part of segmenter.segment(run.text)) {
        if (part.segment.length > 1) clusterRanges.push([part.index, part.index + part.segment.length]);
      }
    }
    const index: RunWidthIndex = { chunks: [], clusterRanges, additive };
    let cumulative = 0;
    if (measured) {
      for (const chunk of measured) {
        const prefixWidths = new Map<number, number>([[0, 0], [chunk.end - chunk.start, chunk.width]]);
        cumulative += chunk.width;
        index.chunks.push({ ...chunk, cumulative, prefixWidths });
      }
    } else {
      let start = 0, clusterIndex = 0;
      while (start < run.text.length) {
        let end = Math.min(run.text.length, start + MAX_RUN_CHARS);
        while (clusterIndex < clusterRanges.length && clusterRanges[clusterIndex]![1] <= start) clusterIndex++;
        const cluster = clusterRanges[clusterIndex];
        if (cluster && cluster[0] < end && cluster[1] > end) end = cluster[0] > start ? cluster[0] : cluster[1];
        let width: number;
        if (start === 0 && end === run.text.length) width = run.width;
        else if (additive && this.advances) {
          const localClusters: number[] = [];
          for (const [clusterStart, clusterEnd] of clusterRanges) {
            if (clusterStart >= start && clusterEnd <= end) localClusters.push(clusterStart - start, clusterEnd - start);
          }
          width = this.advances.width(run.text.slice(start, end), localClusters);
        } else width = this.measureDirect(run.text.slice(start, end));
        const prefixWidths = new Map<number, number>([[0, 0], [end - start, width]]);
        cumulative += width;
        index.chunks.push({ start, end, width, cumulative, prefixWidths });
        start = end;
      }
    }
    this.runWidths.set(run, index);
    return index;
  }
  private chunkBoundaries(index: RunWidthIndex, chunk: RunWidthChunk): number[] {
    if (chunk.boundaries) return chunk.boundaries;
    const boundaries = [chunk.start];
    let clusterIndex = 0;
    while (clusterIndex < index.clusterRanges.length && index.clusterRanges[clusterIndex]![1] <= chunk.start) clusterIndex++;
    for (let position = chunk.start + 1; position <= chunk.end; position++) {
      while (clusterIndex < index.clusterRanges.length && index.clusterRanges[clusterIndex]![1] <= position) clusterIndex++;
      const cluster = index.clusterRanges[clusterIndex];
      if (!cluster || position <= cluster[0] || position >= cluster[1]) boundaries.push(position);
    }
    chunk.boundaries = boundaries;
    return boundaries;
  }
  private widthAt(run: ShapedRun, index: RunWidthIndex, offset: number): number {
    this.selectVariant(run.variant, run.font);
    let lo = 0, hi = index.chunks.length;
    while (lo < hi) { const mid = Math.floor((lo + hi) / 2); if (index.chunks[mid]!.end < offset) lo = mid + 1; else hi = mid; }
    const chunk = index.chunks[Math.min(lo, index.chunks.length - 1)]!;
    if (offset >= chunk.end) return chunk.cumulative;
    if (offset <= chunk.start) return chunk.cumulative - chunk.width;
    const local = offset - chunk.start;
    let width = chunk.prefixWidths.get(local);
    if (width === undefined) {
      if (index.additive && this.advances) {
        const clusters: number[] = [];
        for (const [start, end] of index.clusterRanges) {
          if (start >= chunk.start && end <= offset) clusters.push(start - chunk.start, end - chunk.start);
        }
        width = this.advances.width(run.text.slice(chunk.start, offset), clusters);
      } else width = this.measureDirect(run.text.slice(chunk.start, offset));
      chunk.prefixWidths.set(local, width);
    }
    return chunk.cumulative - chunk.width + width;
  }
  private measureDirect(text: string): number {
    this.stats.measuredTextCalls++;
    this.stats.measuredTextChars += text.length;
    this.stats.maxMeasuredTextLength = Math.max(this.stats.maxMeasuredTextLength, text.length);
    const width = this.metrics.measureText(text).width;
    if (Number.isFinite(width)) return width;
    const font = this.metrics.font; this.metrics.font = this.font.font;
    const fallback = this.metrics.measureText(text).width; this.metrics.font = font;
    return Number.isFinite(fallback) ? fallback : 0;
  }
  setFont(font: LayoutFont): void {
    this.validateFont(font);
    if (JSON.stringify(font) === JSON.stringify(this.font)) return;
    this.heightmap.setLineHeight(font.lineHeight);
    this.font = font; this.advanceTables.clear(); this.setMetricsFont(font.font); this.invalidate();
    if (this.styler) this.resetEstimates();
  }
  invalidate(): void { this.cache.clear(); this.bytes = 0; this.widest = 0; this.advances = null; }
  private validateFont(font: LayoutFont): void {
    if (!font.font || !Number.isFinite(font.lineHeight) || font.lineHeight <= 0 || !Number.isFinite(font.baseline) || font.baseline < 0 || font.baseline > font.lineHeight) throw new RangeError('Invalid layout font');
  }
  private clustersForLine(lineText: string): number[] | null {
    let nonAscii = false;
    for (let i = 0; i < lineText.length; i++) {
      if (lineText.charCodeAt(i) > 0x7f) { nonAscii = true; break; }
    }
    if (!nonAscii) return [];
    const clusters: number[] = [];
    this.stats.segmentations++;
    for (const part of segmenter.segment(lineText)) {
      const end = part.index + part.segment.length;
      if (end - part.index > 1) {
        clusters.push(part.index, end);
        if (clusters.length / 2 > MAX_CLUSTERS_PER_LINE) return null;
      }
    }
    if (this.styler && this.edges) {
      const lineFrom = this.lineIndex(this.lineAt(this.clusterLineFrom))?.from ?? this.clusterLineFrom;
      const edges = this.edges(lineFrom, lineFrom + lineText.length);
      const split: number[] = [];
      for (let i = 0; i < clusters.length; i += 2) {
        let start = clusters[i]!, end = clusters[i + 1]!;
        for (const edge of edges) { const at = edge - lineFrom; if (at > start && at < end) { if (at - start > 1) split.push(start, at); start = at; } }
        if (end - start > 1) split.push(start, end);
      }
      return split;
    }
    return clusters;
  }
  private clusterLineFrom = 0;
  shape(number: number): ShapedLine {
    const hit = this.cache.get(number);
    if (hit) { this.cache.delete(number); this.cache.set(number, hit); this.widest = Math.max(this.widest, hit.line.width); return hit.line; }
    this.phases?.begin('shaping');
    try {
    const index = this.lineIndex(number);
    if (!index) throw new RangeError('Line outside document');
    this.selectVariant();
    if (!this.stringDocumentMode && !this.advances) { this.advances = new AdvanceTable(text => this.measureDirect(text)); this.advanceTables.set(this.metricsFont, this.advances); }
    const regularAdvances = this.advances;
    const lineText = this.slice(index.from, index.to);
    if (this.styler) {
      const shaped = layoutRichLine({ text: lineText, from: index.from, input: this.styler.line(number, this.richDoc()),
        measure: (text, font) => { this.setMetricsFont(font); return this.measureDirect(text); }, font: this.font,
        avail: this.wrapWidth ?? Infinity, isEdge: pos => (this.edges?.(pos, pos) ?? []).includes(pos), variants: this.fontVariants.get(number) ?? [] });
      this.clusterLineFrom = index.from;
      const clusters = this.clustersForLine(lineText);
      for (const run of shaped.runs) { this.runClusters.set(run, { lineFrom: index.from, clusters }); if (!run.element) this.runWidthIndex(run); }
      const line: ShapedLine = { number, from: index.from, to: index.to, rtlUnsupported: rtl.test(lineText), ...shaped };
      const bytes = 128 + shaped.runs.reduce((n, r) => n + 64 + r.text.length * 2, 0);
      while (this.bytes + bytes > this.cacheLimit && this.cache.size) { const first = this.cache.keys().next().value!; this.bytes -= this.cache.get(first)!.bytes; this.cache.delete(first); this.stats.evictions++; }
      if (bytes <= this.cacheLimit) { this.cache.set(number, { line, bytes, clusters }); this.bytes += bytes; }
      const old = this.previousHeights.get(number) ?? this.heights.get(number) ?? this.font.lineHeight;
      this.previousHeights.delete(number);
      if (old !== shaped.height && number < this.visibleTop) this.corrections.push({ line: number, delta: shaped.height - old });
      if (this.heights.get(number) !== shaped.height) { this.heights.set(number, shaped.height); this.heightsDirty = true; }
      this.stats.builds++; this.widest = Math.max(this.widest, line.width); return line;
    }
    const clusters = this.clustersForLine(lineText);
    const runs: ShapedRun[] = [];
    const space = regularAdvances?.ascii[0x20] ?? (this.measuredSpace ??= this.measureDirect(' '));
    const stop = Math.max(1, space * 4);
    let x = 0;
    let from = index.from;
    while (from < index.to) {
      const tabOffset = lineText.indexOf('\t', from - index.from);
      const tab = tabOffset < 0 ? -1 : index.from + tabOffset;
      const variants = this.fontVariants.get(number) ?? [];
      const active = variants.find(range => range.from <= from && range.to > from);
      const variant = active?.variant ?? 'normal';
      let to = tab < 0 ? index.to : Math.min(tab, index.to);
      for (const range of variants) {
        if (range.from > from) to = Math.min(to, range.from);
        if (range.to > from) to = Math.min(to, range.to);
      }
      if (to > from) {
        this.selectVariant(variant);
        if (!this.stringDocumentMode && !this.advances) { this.advances = new AdvanceTable(text => this.measureDirect(text)); this.advanceTables.set(this.metricsFont, this.advances); }
        const advances = this.advances;
        const additive = !!advances && advances.additive && !complexScript.test(lineText) && clusters !== null;
        const text = this.slice(from, to), measured: MeasuredChunk[] = [];
        const offset = from - index.from;
        const localClusters: number[] = [];
        if (clusters) for (let i = 0; i < clusters.length; i += 2) {
          const start = clusters[i]!, end = clusters[i + 1]!;
          if (start >= offset && end <= offset + text.length) localClusters.push(start - offset, end - offset);
        }
        let width: number;
        if (additive) {
          const parts = advances.chunks(text, localClusters, MAX_RUN_CHARS);
          measured.push(...parts);
          width = parts.reduce((sum, part) => sum + part.width, 0);
        } else width = this.measureText(text, clusters, offset, measured);
        const run = { text, from, to, x, width, variant };
        this.runClusters.set(run, { lineFrom: index.from, clusters });
        this.runWidthIndex(run, measured).additive = additive;
        runs.push(run); x += width;
      }
      if (to === index.to) break;
      if (to === tab) { x = (Math.floor(x / stop) + 1) * stop; from = to + 1; }
      else from = to;
    }
    const line: ShapedLine = { number, from: index.from, to: index.to, runs, width: x, rtlUnsupported: rtl.test(lineText) };
    const clusterBytes = clusters === null ? 0 : clusters.length * 4;
    const bytes = 128 + runs.reduce((n, r) => n + 64 + r.text.length * 2, 0) + clusterBytes;
    while (this.bytes + bytes > this.cacheLimit && this.cache.size) {
      const first = this.cache.keys().next().value!; this.bytes -= this.cache.get(first)!.bytes; this.cache.delete(first); this.stats.evictions++;
    }
    if (bytes <= this.cacheLimit) { this.cache.set(number, { line, bytes, clusters }); this.bytes += bytes; }
    this.stats.builds++; this.widest = Math.max(this.widest, line.width); return line;
    } finally { this.phases?.end('shaping'); }
  }
  visible(view: LayoutViewport): ShapedLine[] {
    if (this.styler) { this.flushHeights(); this.visibleTop = this.heightmap.lineAtHeight(view.scrollTop).line; }
    const first = Math.max(0, this.heightmap.lineAtHeight(view.scrollTop).line);
    const last = Math.min(this.lineCount, (this.heightmap.lineAtHeight(view.scrollTop + view.height).line + 1));
    const out: ShapedLine[] = [];
    for (let i = first; i < last; i++) {
      const top = this.heightmap.lineTop(i);
      if (top < view.scrollTop + view.height && top + (this.styler ? this.lineHeight(i) : this.font.lineHeight) > view.scrollTop) out.push(this.shape(i));
    }
    return out;
  }
  /** Split stable line runs into bounded grapheme chunks for retained GPU geometry. */
  geometrySegments(line: ShapedLine, maxClusters = 256): GeometrySegment[] {
    if (!Number.isSafeInteger(maxClusters) || maxClusters < 1) throw new RangeError('Invalid geometry segment size');
    let partitions = this.geometryPartitions.get(line.runs);
    if (!partitions) {
      partitions = [];
      let current: Array<{ run: number; from: number; to: number }> = [];
      let count = 0;
      const flush = (): void => { if (current.length) { partitions!.push(current); current = []; count = 0; } };
      const append = (run: number, from: number, to: number, clusters: number): void => {
        if (count >= maxClusters) flush();
        const last = current[current.length - 1];
        if (last && last.run === run && last.to === from) last.to = to;
        else current.push({ run, from, to });
        count += clusters;
      };
      line.runs.forEach((run, runIndex) => {
        let ascii = true; for (const char of run.text) if (char.codePointAt(0)! > 0x7f) { ascii = false; break; }
        if (ascii) {
          for (let from = 0; from < run.text.length;) {
            if (count >= maxClusters) flush();
            const clusters = Math.min(maxClusters - count, run.text.length - from);
            append(runIndex, from, from + clusters, clusters); from += clusters;
          }
        } else {
          for (const part of segmenter.segment(run.text)) append(runIndex, part.index, part.index + part.segment.length, 1);
        }
      });
      flush();
      if (partitions.length === 0) partitions.push([]);
      this.geometryPartitions.set(line.runs, partitions);
    }
    return partitions.map((parts, chunk) => ({ chunk, runs: parts.map(part => {
      const parent = line.runs[part.run]!;
      const from = parent.from + part.from, to = parent.from + part.to;
      const left = this.runOffset(parent, part.from), right = this.runOffset(parent, part.to);
      const derived = { ...parent, text: parent.text.slice(part.from, part.to), from, to, x: parent.x + left, width: right - left, variant: parent.variant };
      const metadata = this.runClusters.get(parent);
      if (metadata) this.runClusters.set(derived, { lineFrom: line.from, clusters: metadata.clusters });
      this.runWidthIndex(derived, undefined, this.runWidthIndex(parent).additive);
      return derived;
    }) }));
  }
  private lineAt(pos: number): number {
    let lo = 0, hi = this.lineCount - 1;
    while (lo < hi) { const mid = Math.ceil((lo + hi) / 2); if (this.lineIndex(mid)!.from <= pos) lo = mid; else hi = mid - 1; }
    return lo;
  }
  /** Snap within a whole browser-shaped run, preserving surrogate/combining clusters. */
  boundary(pos: number, bias: -1 | 1 = -1): number {
    pos = Math.max(0, Math.min(this.length, pos));
    const lineNumber = this.lineAt(pos), index = this.lineIndex(lineNumber)!;
    if (pos > index.to) return bias < 0 ? index.to : index.next;
    if (this.styler && this.edges?.(pos, pos).includes(pos)) return pos;
    const relative = pos - index.from;
    const cached = this.cache.get(lineNumber)?.clusters;
    if (cached !== undefined && cached !== null) {
      let lo = 0, hi = cached.length / 2;
      while (lo < hi) {
        const mid = Math.floor((lo + hi) / 2), start = cached[mid * 2]!, end = cached[mid * 2 + 1]!;
        if (relative <= start) hi = mid;
        else if (relative >= end) lo = mid + 1;
        else return index.from + (bias < 0 ? start : end);
      }
      return pos;
    }
    const text = this.slice(index.from, index.to);
    if (!/[^\x00-\x7f]/u.test(text)) return pos;
    this.stats.segmentations++;
    for (const part of segmenter.segment(text)) {
      const end = part.index + part.segment.length;
      if (part.index === relative || end === relative) return pos;
      if (part.index < relative && relative < end) return index.from + (bias < 0 ? part.index : end);
    }
    return pos;
  }
  advance(line: ShapedLine, pos: number): number {
    pos = this.boundary(Math.max(line.from, Math.min(line.to, pos)));
    for (const run of line.runs) {
      if (pos < run.from) return run.x;
      if (pos <= run.to) {
        const offset = pos - run.from;
        if (offset === 0) return run.x;
        const index = this.runWidthIndex(run);
        return run.x + this.widthAt(run, index, offset);
      }
    }
    return line.width;
  }
  offsetInRun(run: ShapedRun, x: number, bias: -1 | 1): number {
    if (x <= 0) return run.from; if (x >= run.width) return run.to;
    const index = this.runWidthIndex(run);
    let chunkLo = 0, chunkHi = index.chunks.length;
    while (chunkLo < chunkHi) {
      const mid = Math.floor((chunkLo + chunkHi) / 2);
      if (index.chunks[mid]!.cumulative < x) chunkLo = mid + 1; else chunkHi = mid;
    }
    const chunkAt = Math.min(chunkLo, index.chunks.length - 1);
    const chunk = index.chunks[chunkAt]!;
    const boundaries = this.chunkBoundaries(index, chunk);
    let lo = 0, hi = boundaries.length;
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2);
      if (this.widthAt(run, index, boundaries[mid]!) < x) lo = mid + 1; else hi = mid;
    }
    return run.from + boundaries[Math.min(bias < 0 ? Math.max(0, lo - 1) : lo, boundaries.length - 1)]!;
  }
  runOffset(run: ShapedRun, offset: number): number {
    return this.widthAt(run, this.runWidthIndex(run), Math.max(0, Math.min(run.text.length, offset)));
  }
  rowAt(pos: number, side: -1 | 1 = 1): { line: number; row: number } | null {
    if (!Number.isInteger(pos) || pos < 0 || pos > this.length) return null;
    const line = this.lineAt(pos), rows = this.shape(line).rows;
    if (!rows) return { line, row: 0 };
    let row = rows.findIndex((r, i) => pos < r.to || (pos === r.to && (side < 0 || i === rows.length - 1)));
    if (row < 0) row = rows.length - 1;
    return { line, row };
  }
  adjacentRow(pos: number, side: -1 | 1, dir: -1 | 1): { line: number; row: number } | null {
    const target = this.rowAt(pos, side); if (!target) return null;
    const rows = this.shape(target.line).rows; const next = target.row + dir;
    if (next >= 0 && next < (rows?.length ?? 1)) return { line: target.line, row: next };
    const line = target.line + dir; if (line < 0 || line >= this.lineCount) return null;
    return { line, row: dir > 0 ? 0 : (this.shape(line).rows?.length ?? 1) - 1 };
  }
  private richAdvance(line: ShapedLine, row: ShapedRow, pos: number): number {
    for (const run of line.runs) {
      if (run.row !== line.rows!.indexOf(row)) continue;
      if (pos <= run.from) return row.x + run.x;
      if (pos <= run.to) return row.x + run.x + (run.element ? (pos === run.to ? run.width : 0) : this.runOffset(run, pos - run.from));
    }
    return row.x + row.width;
  }
  coordsAtPos(pos: number, view: LayoutViewport, side: -1 | 1 = 1): CodeRect | null {
    if (this.styler) {
      this.flushHeights(); const target = this.rowAt(pos, side); if (!target) return null;
      const line = this.shape(target.line), row = line.rows![target.row]!; this.flushHeights();
      const left = (view.left ?? 0) + (view.gutter ?? 48) + this.richAdvance(line, row, pos) - view.scrollLeft;
      const top = (view.top ?? 0) + this.heightmap.lineTop(target.line) + row.top - view.scrollTop;
      return { left, right: left + 1, top, bottom: top + row.height };
    }
    if (!Number.isInteger(pos) || pos < 0 || pos > this.length) return null;
    const number = this.lineAt(pos); const line = this.shape(number);
    const left = (view.left ?? 0) + (view.gutter ?? 48) + this.advance(line, pos) - view.scrollLeft;
    const top = (view.top ?? 0) + this.heightmap.lineTop(number) - view.scrollTop;
    return { left, right: left + 1, top, bottom: top + this.font.lineHeight };
  }
  hitInRow(target: { line: number; row: number }, x: number, view: LayoutViewport): { pos: number; side: -1 | 1 } {
    const line = this.shape(target.line), row = line.rows?.[target.row];
    if (!row) return { pos: this.posAtCoords({ x, y: (view.top ?? 0) + this.heightmap.lineTop(target.line) - view.scrollTop }, view) ?? line.from, side: 1 };
    const local = x - (view.left ?? 0) - (view.gutter ?? 48) + view.scrollLeft;
    for (const run of line.runs) {
      if (run.row !== target.row || run.element || !/^\s+$/u.test(run.text)) continue;
      this.selectVariant(run.variant, run.font);
      if (run.width > this.measureDirect(run.text) && local > row.x + run.x && local < row.x + run.x + run.width) {
        return { pos: run.to, side: run.to === row.to && target.row < line.rows!.length - 1 ? -1 : 1 };
      }
    }
    let best = row.from, distance = Infinity;
    for (let p = row.from; p <= row.to; p++) { if (this.boundary(p, -1) !== p) continue; const d = Math.abs(this.richAdvance(line, row, p) - local); if (d < distance) { best = p; distance = d; } }
    const trailingElement = line.runs.some(run => run.row === target.row && run.element && run.to === best);
    return { pos: best, side: best === row.to && (target.row < line.rows!.length - 1 || trailingElement) ? -1 : 1 };
  }
  hitAt(coords: { x: number; y: number }, view: LayoutViewport): { pos: number; side: -1 | 1 } | null {
    if (!this.styler) { const pos = this.posAtCoords(coords, view); return pos === null ? null : { pos, side: 1 }; }
    if (!Number.isFinite(coords.x) || !Number.isFinite(coords.y)) return null;
    this.flushHeights(); const line = this.heightmap.lineAtHeight(coords.y - (view.top ?? 0) + view.scrollTop).line;
    const shaped = this.shape(line); if (shaped.rtlUnsupported) return null; this.flushHeights();
    const y = coords.y - (view.top ?? 0) + view.scrollTop - this.heightmap.lineTop(line);
    let row = shaped.rows!.findIndex(r => y < r.top + r.height); if (row < 0) row = shaped.rows!.length - 1;
    return this.hitInRow({ line, row }, coords.x, view);
  }
  elementBoxes(fromLine: number, toLine: number, view: LayoutViewport): { id: number; type: string; pos: number; left: number; top: number; width: number; height: number }[] {
    if (!this.styler) return [];
    this.flushHeights(); const out: { id: number; type: string; pos: number; left: number; top: number; width: number; height: number }[] = [];
    for (let n = Math.max(0, fromLine); n <= Math.min(toLine, this.lineCount - 1); n++) { const line = this.shape(n); this.flushHeights(); for (const run of line.runs) if (run.element) { const row = line.rows![run.row!]!; out.push({ ...run.element, pos: run.from, left: (view.left ?? 0) + (view.gutter ?? 48) + row.x + run.x - view.scrollLeft, top: (view.top ?? 0) + this.heightmap.lineTop(n) + (run.y ?? 0) - view.scrollTop, width: run.width, height: run.box! }); } }
    return out;
  }
  posAtCoords(coords: { x: number; y: number }, view: LayoutViewport): number | null {
    if (this.styler) return this.hitAt(coords, view)?.pos ?? null;
    if (!Number.isFinite(coords.x) || !Number.isFinite(coords.y)) return null;
    const n = Math.max(0, Math.min(this.lineCount - 1, this.heightmap.lineAtHeight(coords.y - (view.top ?? 0) + view.scrollTop).line));
    const line = this.shape(n); if (line.rtlUnsupported) return null;
    const x = coords.x - (view.left ?? 0) - (view.gutter ?? 48) + view.scrollLeft;
    if (x <= 0) return line.from;
    if (x >= line.width) return line.to;
    // Binary search measured prefixes, then choose the nearest grapheme boundary.
    let lo = line.from, hi = line.to;
    while (lo < hi) { const mid = Math.floor((lo + hi) / 2); if (this.advance(line, mid) < x) lo = mid + 1; else hi = mid; }
    const after = this.boundary(lo, 1); const before = this.boundary(Math.max(line.from, after - 1), -1);
    return Math.abs(this.advance(line, before) - x) <= Math.abs(this.advance(line, after) - x) ? before : after;
  }
  rangeRects(range: CodeRange, view: LayoutViewport): CodeRect[] {
    if (this.styler) {
      this.flushHeights(); const out: CodeRect[] = [];
      const first = Math.max(this.lineAt(range.from), this.heightmap.lineAtHeight(view.scrollTop).line, 0);
      const last = Math.min(this.lineAt(range.to), this.heightmap.lineAtHeight(view.scrollTop + view.height).line + 1, this.lineCount - 1);
      for (let n = first; n <= last; n++) {
        const line = this.shape(n); this.flushHeights();
        for (const row of line.rows!) {
          const from = Math.max(range.from, row.from), to = Math.min(range.to, row.to);
          if (to <= from) continue;
          const origin = (view.left ?? 0) + (view.gutter ?? 48) - view.scrollLeft;
          const left = Math.max((view.left ?? 0) + (view.gutter ?? 48), origin + this.richAdvance(line, row, from));
          const right = Math.min((view.left ?? 0) + view.width, origin + this.richAdvance(line, row, to) + (range.to > line.to && row === line.rows![line.rows!.length - 1] ? 8 : 0));
          const top = (view.top ?? 0) + this.heightmap.lineTop(n) + row.top - view.scrollTop;
          if (top > (view.top ?? 0) + view.height || top + row.height < (view.top ?? 0)) continue;
          if (right >= left) out.push({ left, right: Math.max(left + 1, right), top, bottom: top + row.height });
        }
      }
      return out;
    }
    const from = this.boundary(range.from); const to = this.boundary(range.to, 1);
    if (to < from) return [];
    const first = Math.max(this.lineAt(from), this.heightmap.lineAtHeight(view.scrollTop).line, 0);
    const last = Math.min(this.lineAt(to), (this.heightmap.lineAtHeight(view.scrollTop + view.height).line + 1), this.lineCount - 1);
    const out: CodeRect[] = [];
    for (let n = first; n <= last; n++) {
      const line = this.shape(n); const a = this.coordsAtPos(Math.max(from, line.from), view)!;
      const b = this.coordsAtPos(Math.min(to, line.to), view)!;
      const left = Math.max((view.left ?? 0) + (view.gutter ?? 48), a.left);
      const right = Math.min((view.left ?? 0) + view.width, b.left + (to > line.to ? 8 : 0));
      if (right >= left) out.push({ left, right: Math.max(left + 1, right), top: a.top, bottom: a.bottom });
    }
    return out;
  }
}
