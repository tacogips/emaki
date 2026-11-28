import { describe, expect, it, vi } from 'vitest';
import { GlyphAtlas } from '../../src/render/atlas';
import { InstanceWriter } from '../../src/render/geometry';
import { ResourceLedger } from '../../src/render/resources';
import { SegmentCache, type SegmentKey } from '../../src/render/segments';
import { recordingGL, rasterizer } from '../support/recording-gl';
import { rng } from '../term/support';

/**
 * The renderer's GPU bookkeeping against the Lean model `Emaki.Gpu` (proofs/Emaki/Gpu.lean), which
 * proves that atlas cells never overlap, that a geometry block is never owned twice, and that
 * instance writes stay inside their block. Skipped when the oracle has not been built.
 */
vi.setConfig({ testTimeout: 120000 });

interface Spawned { status: number | null; stdout: string }
interface ChildProcess { spawnSync(command: string, args: string[], options: { input: string; encoding: 'utf8'; maxBuffer: number }): Spawned }
const cwd = (globalThis as unknown as { process: { cwd(): string } }).process.cwd();
const oraclePath = `${cwd}/proofs/.lake/build/bin/oracle`;
const fsSpec: string = 'node:fs', cpSpec: string = 'node:child_process';
const available = (await import(/* @vite-ignore */ fsSpec) as { existsSync(path: string): boolean }).existsSync(oraclePath);
async function oracle(mode: string, lines: string[]): Promise<string[]> {
  const { spawnSync } = await import(/* @vite-ignore */ cpSpec) as ChildProcess;
  const result = spawnSync(oraclePath, [mode], { input: lines.join('\n') + '\n', encoding: 'utf8', maxBuffer: 1 << 28 });
  expect(result.status).toBe(0);
  return result.stdout.split('\n').slice(0, lines.length);
}

describe.skipIf(!available)('renderer bookkeeping against the Lean model', () => {
  it('places atlas cells where the model does, through frame budgets, growth and reset', async () => {
    const cases: string[] = [], actual: string[] = [];
    for (let seed = 1; seed <= 60; seed++) {
      const r = rng(seed), maxTexture = r.pick([1024, 2048, 4096]);
      const atlas = new GlyphAtlas(recordingGL(maxTexture).gl, new ResourceLedger(), rasterizer().createCanvas);
      const ops: string[] = [], out: string[] = [];
      for (let i = 0; i < 300; i++) {
        if (r.chance(0.25)) { ops.push('F'); atlas.beginFrame(); out.push('F'); continue; }
        const big = r.chance(0.5), w = big ? 200 + r.int(900) : 5 + r.int(60), h = big ? 20 + r.int(180) : 1 + r.int(40);
        ops.push(`P${w}x${h}`);
        // A fresh text each time, so the request is never a cache hit; at dpr 1 the cell is (width + 4) × lineHeight.
        const cell = atlas.cell({ kind: 'mask', text: `cell-${seed}-${i}`, font: { font: '13px monospace', lineHeight: h, baseline: 1 }, dpr: 1, width: w - 4 });
        const [width, height] = atlas.dimensions;
        if (cell) { expect([cell.width, cell.height]).toEqual([w, h]); out.push(`${Math.round(cell.u0 * width)},${Math.round(cell.v0 * height)},${cell.generation},${width},${height}`); }
        else out.push('-');
      }
      cases.push(`${maxTexture} ${ops.join(' ')}`); actual.push(out.join(' '));
      atlas.dispose();
    }
    const expected = await oracle('atlas', cases);
    for (let i = 0; i < cases.length; i++) expect(actual[i], `seed ${i + 1}`).toBe(expected[i]);
    // The cases reach a second texture size and at least one reset.
    expect(actual.some(line => line.includes(',2048,1024'))).toBe(true);
    // The ledger's 16 MiB atlas limit stops growth there: 2048×2048 is never reached (`no_growth_to_full_size`).
    expect(actual.some(line => line.includes(',2048,2048'))).toBe(false);
    expect(actual.some(line => /,(\d+),2048,1024 .*,(\d+),2048,1024/.test(line) && new Set([...line.matchAll(/,(\d+),2048,1024/g)].map(m => m[1])).size > 1)).toBe(true);
  }, 120000);

  it('allocates and reuses segment blocks as the model does', async () => {
    const cases: string[] = [], actual: string[] = [];
    const show = (blocks: readonly number[]): string => blocks.length === 0 ? '.' : blocks.join(',');
    for (let seed = 1; seed <= 60; seed++) {
      const r = rng(seed), cache = new SegmentCache<number>(), runs = Array.from({ length: 8 }, () => [] as never[]);
      const key = (id: number): SegmentKey => ({ runs: runs[id]!, chunk: 0, fontGeneration: 0, dpr: 1, styleHash: '', atlasGeneration: 0 });
      const ops: string[] = [], out: string[] = [];
      for (let i = 0; i < 60; i++) {
        const id = r.int(8), kind = r.int(10), n = r.chance(0.04) ? 600 + r.int(1000) : r.int(40);
        if (kind < 5) { ops.push(`S${id}:${n}`); const entry = cache.set(key(id), 0, n); out.push(entry ? show(entry.blocks) : '-'); }
        else if (kind < 7) { ops.push(`E${id}:${n}`); out.push(cache.ensureBlocks(key(id), n) ? show(cache.get(key(id))!.blocks) : '-'); }
        else if (kind < 9) { ops.push(`D${id}`); out.push(cache.delete(key(id)) ? 'D' : '-'); }
        else { ops.push('C'); cache.compact(); out.push('C', cache.entriesInOrder().map(entry => show(entry.blocks)).join(' ')); }
        // What the model proves, observed: no block is owned twice and none is beyond the limit.
        const owned = cache.entriesInOrder().flatMap(entry => entry.blocks);
        expect(new Set(owned).size).toBe(owned.length);
        expect(owned.every(block => block >= 0 && block < 1536)).toBe(true);
      }
      cases.push(ops.join(' ')); actual.push(out.filter(part => part !== '').join(' '));
    }
    const expected = await oracle('segments', cases);
    for (let i = 0; i < cases.length; i++) expect(actual[i], `seed ${i + 1}: ${cases[i]}`).toBe(expected[i]!.replace(/ +/g, ' ').trimEnd());
    // The cases include refusals at the block limit.
    expect(actual.some(line => line.split(' ').includes('-'))).toBe(true);
  }, 120000);

  it('pads the instance writer to whole blocks as the model does', async () => {
    const counts = Array.from({ length: 400 }, (_, n) => n * 3), expected = await oracle('pad', counts.map(String));
    for (let i = 0; i < counts.length; i++) {
      const writer = new InstanceWriter(); writer.setCount(counts[i]!); writer.padToBlock();
      expect(String(writer.count)).toBe(expected[i]);
    }
  });
});
