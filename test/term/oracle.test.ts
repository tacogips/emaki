// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { Terminal } from '../../src/term/terminal';
import { dumpTerminal, hex, rng, token } from './support';

/**
 * Differential test against the Lean model. `proofs/` proves the model's invariants; this test
 * checks that the TypeScript port computes the same state as the model for the same input.
 * It runs when the oracle has been built (`cd proofs && lake build oracle`) and is skipped otherwise.
 */
interface Spawned { status: number | null; stdout: string; stderr: string }
interface ChildProcess { spawnSync(command: string, args: string[], options: { input: string; encoding: 'utf8'; maxBuffer: number }): Spawned }
interface NodeFs { existsSync(path: string): boolean; readFileSync(path: string, encoding: 'utf8'): string; mkdtempSync(prefix: string): string; rmSync(path: string, options: { recursive: boolean }): void }
const cwd = (globalThis as unknown as { process: { cwd(): string } }).process.cwd();
const oraclePath = `${cwd}/proofs/.lake/build/bin/oracle`;
const fsSpec: string = 'node:fs', cpSpec: string = 'node:child_process';
const fs = await import(fsSpec) as NodeFs;
const available = fs.existsSync(oraclePath);

type Op = { kind: 'write'; bytes: Uint8Array } | { kind: 'resize'; cols: number; rows: number };
interface Case { cols: number; rows: number; limit: number; ops: Op[] }

function generate(seed: number): Case {
  const r = rng(seed), encoder = new TextEncoder();
  const test: Case = { cols: r.int(12) + 1, rows: r.int(6) + 1, limit: r.int(6), ops: [] };
  for (let i = r.int(6) + 1; i > 0; i--) {
    if (r.chance(0.15)) { test.ops.push({ kind: 'resize', cols: r.int(14), rows: r.int(8) }); continue; }
    let text = '';
    for (let j = r.int(40) + 1; j > 0; j--) text += token(r);
    test.ops.push({ kind: 'write', bytes: encoder.encode(text) });
  }
  return test;
}
const line = (test: Case): string => [test.cols, test.rows, test.limit,
  ...test.ops.map(op => op.kind === 'write' ? `W${hex(op.bytes)}` : `R${op.cols}x${op.rows}`)].join(' ');

function runTs(test: Case, seed: number): string {
  const r = rng(seed ^ 0x9e3779b9), terminal = new Terminal({ cols: test.cols, rows: test.rows, scrollback: test.limit });
  for (const op of test.ops) {
    if (op.kind === 'resize') { terminal.resize(op.cols, op.rows); continue; }
    // Split at arbitrary byte offsets: chunk boundaries must not matter, even inside a UTF-8 sequence.
    let at = 0;
    while (at < op.bytes.length) { const end = Math.min(op.bytes.length, at + 1 + r.int(9)); terminal.write(op.bytes.subarray(at, end)); at = end; }
  }
  return dumpTerminal(terminal);
}

describe.skipIf(!available)('Lean oracle', () => {
  it('generated the tables that are checked in', async () => {
    const { spawnSync } = await import(cpSpec) as ChildProcess;
    const osSpec: string = 'node:os', os = await import(osSpec) as { tmpdir(): string };
    const dir = fs.mkdtempSync(`${os.tmpdir()}/emaki-oracle-`);
    try {
      expect(spawnSync(oraclePath, ['gen', dir], { input: '', encoding: 'utf8', maxBuffer: 1 << 20 }).status).toBe(0);
      for (const name of ['parser-table.ts', 'width-table.ts', 'charset-table.ts'])
        expect(fs.readFileSync(`${cwd}/src/term/generated/${name}`, 'utf8'), name).toBe(fs.readFileSync(`${dir}/${name}`, 'utf8'));
    } finally { fs.rmSync(dir, { recursive: true }); }
  });
  it('computes the same state as the TypeScript terminal for random input', async () => {
    const { spawnSync } = await import(cpSpec) as ChildProcess;
    const count = 4000, cases = Array.from({ length: count }, (_, i) => generate(i + 1));
    const result = spawnSync(oraclePath, ['run'], { input: cases.map(line).join('\n') + '\n', encoding: 'utf8', maxBuffer: 1 << 30 });
    expect(result.status).toBe(0);
    const expected = result.stdout.split('END\n').slice(0, count).map(block => block + 'END');
    expect(expected).toHaveLength(count);
    for (let i = 0; i < count; i++) {
      const actual = runTs(cases[i]!, i + 1);
      if (actual !== expected[i]) throw new Error(`case ${i + 1} differs\ninput: ${line(cases[i]!)}\n--- lean\n${expected[i]}\n--- ts\n${actual}`);
    }
  }, 120000);
});
