import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { fileURLToPath } from 'node:url';
import { chromium, webkit } from 'playwright';

// Runs the renderer's real shaders on a real WebGL context and compares every pixel with the Lean
// model `Emaki.Shader` (proofs/Emaki/Shader.lean). The model is proved; this checks that the GPU
// agrees with it for the scenes generated here. Exit code 2 means the oracle is not built.
const root = fileURLToPath(new URL('..', import.meta.url));
const oraclePath = `${root}proofs/.lake/build/bin/oracle`;
if (!existsSync(oraclePath)) { console.error('proofs/.lake/build/bin/oracle is missing; build it in proofs/ first'); process.exit(2); }
const oracle = (mode, lines) => {
  const result = spawnSync(oraclePath, [mode], { input: lines.join('\n') + '\n', encoding: 'utf8', maxBuffer: 1 << 30 });
  if (result.status !== 0) throw new Error(`oracle ${mode} failed`);
  return result.stdout.split('\n').slice(0, lines.length);
};

function rng(seed) {
  let a = seed >>> 0;
  const next = () => { a = (a + 0x6d2b79f5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  return { int: n => Math.floor(next() * n), pick: items => items[Math.floor(next() * items.length)], chance: p => next() < p };
}
const WIDTH = 32, HEIGHT = 24;
function scene(seed) {
  const r = rng(seed), tex = r.pick([2, 4]);
  const alpha = () => r.pick([0, 255, 255, r.int(256), r.int(256)]);
  const texels = Array.from({ length: tex * tex }, (_, i) => i === 0 ? [255, 255, 255, 255] : [r.int(256), r.int(256), r.int(256), alpha()]);
  const slots = [[0, 0], ...Array.from({ length: 3 }, () => [r.int(9) - 4, r.int(9) - 4])];
  const centre = Math.round(65535 * 0.5 / tex);
  const instances = Array.from({ length: 1 + r.int(5) }, () => {
    const textured = r.chance(0.35);
    const w = textured ? tex * (1 + r.int(4)) : 1 + r.int(16), h = textured ? tex * (1 + r.int(3)) : 1 + r.int(12);
    return { x: r.int(37) - 6, y: r.int(29) - 6, w, h, uv: textured ? [0, 0, 65535, 65535] : [centre, centre, centre, centre],
      color: [r.int(256), r.int(256), r.int(256), alpha()], slot: r.int(4), flags: r.pick([0, 0, 1, 2, 3, 16, 17]) };
  });
  return { width: WIDTH, height: HEIGHT, gutter: r.pick([0, 6, 13]), tex, texels, slots, instances };
}
const sceneLine = s => [s.width, s.height, s.gutter, s.tex, s.tex, ...s.texels.map(t => `T${t.join(',')}`), ...s.slots.map(p => `S${p.join(',')}`),
  ...s.instances.map(i => `I${[i.x, i.y, i.w, i.h, ...i.uv, ...i.color, i.slot, i.flags].join(',')}`)].join(' ');

/** In the page: draw the scenes with the renderer's own shader sources and instance writer. */
async function drawScenes(modulePath, scenes) {
  const { VERTEX_SOURCE, FRAGMENT_SOURCE, InstanceWriter } = await import(modulePath);
  const canvas = document.createElement('canvas'); canvas.width = scenes[0].width; canvas.height = scenes[0].height;
  const gl = canvas.getContext('webgl2', { antialias: false, alpha: true, premultipliedAlpha: true, preserveDrawingBuffer: true });
  if (!gl) return { error: 'no webgl2' };
  const compile = (type, source) => { const shader = gl.createShader(type); gl.shaderSource(shader, source); gl.compileShader(shader); if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader)); return shader; };
  const program = gl.createProgram(); gl.attachShader(program, compile(gl.VERTEX_SHADER, VERTEX_SOURCE)); gl.attachShader(program, compile(gl.FRAGMENT_SHADER, FRAGMENT_SOURCE));
  gl.linkProgram(program); if (!gl.getProgramParameter(program, gl.LINK_STATUS)) return { error: gl.getProgramInfoLog(program) };
  gl.useProgram(program);
  // The same vertex layout as CanvasRenderer.
  const quad = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, quad); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 0, 1, 1, 0, 1, 1]), gl.STATIC_DRAW);
  const corner = gl.getAttribLocation(program, 'a_corner'); gl.enableVertexAttribArray(corner); gl.vertexAttribPointer(corner, 2, gl.FLOAT, false, 0, 0);
  const buffer = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  for (const [name, size, type, normalized, offset] of [['a_rect', 4, gl.FLOAT, false, 0], ['a_uv', 4, gl.UNSIGNED_SHORT, true, 16], ['a_color', 4, gl.UNSIGNED_BYTE, true, 24]]) {
    const location = gl.getAttribLocation(program, name); gl.enableVertexAttribArray(location); gl.vertexAttribPointer(location, size, type, normalized, 32, offset); gl.vertexAttribDivisor(location, 1);
  }
  const meta = gl.getAttribLocation(program, 'a_meta'); gl.enableVertexAttribArray(meta); gl.vertexAttribIPointer(meta, 2, gl.UNSIGNED_SHORT, 32, 28); gl.vertexAttribDivisor(meta, 1);
  const texture = gl.createTexture(), slotTexture = gl.createTexture();
  for (const [unit, target] of [[gl.TEXTURE0, texture], [gl.TEXTURE1, slotTexture]]) {
    gl.activeTexture(unit); gl.bindTexture(gl.TEXTURE_2D, target);
    for (const [name, value] of [[gl.TEXTURE_MIN_FILTER, gl.NEAREST], [gl.TEXTURE_MAG_FILTER, gl.NEAREST], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, name, value);
  }
  gl.uniform1i(gl.getUniformLocation(program, 'u_texture'), 0); gl.uniform1i(gl.getUniformLocation(program, 'u_slots'), 1);
  gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
  const results = [];
  for (const s of scenes) {
    gl.viewport(0, 0, s.width, s.height); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
    gl.uniform2f(gl.getUniformLocation(program, 'u_view'), s.width, s.height); gl.uniform2f(gl.getUniformLocation(program, 'u_device'), 1, 1);
    gl.uniform1f(gl.getUniformLocation(program, 'u_gutter'), s.gutter);
    gl.activeTexture(gl.TEXTURE0); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, s.tex, s.tex, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(s.texels.flat()));
    const slotData = new Float32Array(32); s.slots.forEach((p, i) => { slotData[i * 2] = p[0]; slotData[i * 2 + 1] = p[1]; });
    gl.activeTexture(gl.TEXTURE1); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RG32F, 16, 1, 0, gl.RG, gl.FLOAT, slotData);
    const writer = new InstanceWriter();
    for (const i of s.instances) writer.push([i.x, i.y, i.w, i.h], i.uv.map(v => v / 65535), i.color.map(v => v / 255), i.slot, i.flags);
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, writer.bytes(), gl.DYNAMIC_DRAW);
    gl.drawArraysInstanced(gl.TRIANGLES, 0, 6, writer.count);
    const raw = new Uint8Array(s.width * s.height * 4); gl.readPixels(0, 0, s.width, s.height, gl.RGBA, gl.UNSIGNED_BYTE, raw);
    // readPixels starts at the bottom row.
    const pixels = [];
    for (let j = s.height - 1; j >= 0; j--) for (let i = 0; i < s.width; i++) { const at = (j * s.width + i) * 4; pixels.push(`${raw[at]},${raw[at + 1]},${raw[at + 2]},${raw[at + 3]}`); }
    results.push({ pixels: pixels.join(' '), bytes: [...writer.bytes()], error: gl.getError() });
  }
  return { results, renderer: gl.getParameter(gl.RENDERER) };
}

const COUNT = 300, TOLERANCE = 2;
const scenes = Array.from({ length: COUNT }, (_, i) => scene(i + 1));
const expected = oracle('shade', scenes.map(sceneLine));
// The renderer's geometry module with its types removed, loaded into the page as it is. `LayerBuffer`
// (not used here) declares constructor parameter properties, which type stripping cannot erase, so that
// one class is cut out first; the shader sources and `InstanceWriter` are the shipped text.
const geometrySource = readFileSync(`${root}src/render/geometry.ts`, 'utf8');
const cutFrom = geometrySource.indexOf('/** Ledger-owned growable GPU instance buffer'), cutTo = geometrySource.indexOf('/** Reusable little-endian writer');
if (cutFrom < 0 || cutTo < cutFrom) { console.error('src/render/geometry.ts no longer has the expected layout'); process.exit(1); }
const moduleUrl = `data:text/javascript;base64,${Buffer.from(stripTypeScriptTypes(geometrySource.slice(0, cutFrom) + geometrySource.slice(cutTo))).toString('base64')}`;
const report = [];
let failed = false;
for (const [name, engine] of [['chromium', chromium], ['webkit', webkit]]) {
  let browser;
  try { browser = await engine.launch(); } catch (error) { report.push({ browser: name, status: 'unavailable', detail: String(error).split('\n')[0] }); continue; }
  try {
    const page = await browser.newPage();
    const output = await page.evaluate(`(${drawScenes.toString()})(${JSON.stringify(moduleUrl)}, ${JSON.stringify(scenes)})`);
    if (output.error) { report.push({ browser: name, status: 'unavailable', detail: output.error }); continue; }
    let exact = 0, within = 0, wrong = 0, maxDiff = 0, covered = 0, glErrors = 0; const examples = [];
    output.results.forEach((result, index) => {
      if (result.error !== 0) glErrors++;
      const got = result.pixels.split(' '), want = expected[index].split(' ');
      for (let p = 0; p < want.length; p++) {
        const a = got[p].split(',').map(Number), b = want[p].split(',').map(Number);
        const diff = Math.max(...a.map((value, channel) => Math.abs(value - b[channel])));
        if (b[3] !== 0 || a[3] !== 0) covered++;
        maxDiff = Math.max(maxDiff, diff);
        if (diff === 0) exact++; else if (diff <= TOLERANCE) within++;
        else { wrong++; if (examples.length < 5) examples.push({ scene: index + 1, x: p % WIDTH, y: Math.floor(p / WIDTH), gpu: got[p], model: want[p] }); }
      }
    });
    // The instance bytes the writer produced, against the model's encoding.
    const wireLines = [], wireGot = [];
    output.results.forEach((result, index) => scenes[index].instances.forEach((inst, k) => {
      const bytes = result.bytes.slice(k * 32, k * 32 + 32);
      wireLines.push([...bytes.slice(0, 16), ...inst.uv, ...inst.color, inst.slot, inst.flags].join(' ')); wireGot.push(bytes.join(' '));
    }));
    const wireWant = oracle('wire', wireLines), wireWrong = wireGot.filter((line, i) => line !== wireWant[i]).length;
    const ok = wrong === 0 && wireWrong === 0 && glErrors === 0;
    failed ||= !ok;
    report.push({ browser: name, status: ok ? 'passed' : 'failed', renderer: output.renderer, scenes: COUNT, pixels: exact + within + wrong, coveredPixels: covered,
      exact, withinTolerance: within, wrong, maxChannelDifference: maxDiff, tolerance: TOLERANCE, instances: wireLines.length, instanceBytesWrong: wireWrong, glErrors, examples });
  } catch (error) { failed = true; report.push({ browser: name, status: 'failed', detail: String(error?.stack ?? error) }); }
  finally { await browser.close(); }
}
console.log(JSON.stringify(report, null, 1));
process.exit(failed ? 1 : 0);
