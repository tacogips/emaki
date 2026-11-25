import type { SharedGl } from '../render/shared-gl';
import type { Rgba } from '../types';
import type { SpaceCamera } from './camera';
import type { Vec3 } from './math';
import { resetSharedGlState } from './gl-state';

export interface SpaceLayerContext { gl: WebGL2RenderingContext; width: number; height: number; dpr: number; frameMs: number; camera: SpaceCamera; view: Float32Array; projection: Float32Array; viewProjection: Float32Array; project(world: Vec3): { x: number; y: number; depth: number } | null; contextGeneration: number }
export interface SpaceLayerSpec { draw(ctx: SpaceLayerContext): boolean | void }
export interface OverlayPolyline { points: readonly Vec3[]; color: Rgba; width: number }
export interface OverlayFrame { width: number; height: number; dpr: number; frameMs: number; camera: SpaceCamera; view: Float32Array; projection: Float32Array; viewProjection: Float32Array; project: SpaceLayerContext['project']; planes: readonly (readonly [Vec3, Vec3, Vec3, Vec3])[]; polylines: readonly OverlayPolyline[]; layers: readonly SpaceLayerSpec[] }
export interface Overlay { readonly canvas: HTMLCanvasElement; readonly contextGeneration: number; draw(frame: OverlayFrame): boolean; dispose(): void }

const planeVertex = `#version 300 es
in vec3 position;
uniform mat4 matrix;
void main() { gl_Position = matrix * vec4(position, 1.0); }`;
const lineVertex = `#version 300 es
uniform mat4 matrix;
uniform vec3 a;
uniform vec3 b;
uniform vec2 viewportSize;
uniform float halfWidth;
void main() {
  vec4 p = matrix * vec4(a, 1.0), q = matrix * vec4(b, 1.0);
  vec2 delta = (q.xy / q.w - p.xy / p.w) * viewportSize;
  vec2 dir = length(delta) > 0.00001 ? normalize(delta) : vec2(1.0, 0.0);
  vec2 normal = vec2(-dir.y, dir.x);
  int id = gl_VertexID;
  bool endPoint = id == 1 || id == 2 || id == 4;
  float side = (id == 0 || id == 1 || id == 3) ? -1.0 : 1.0;
  vec4 v = endPoint ? q : p;
  vec2 offset = (normal * side + dir * (endPoint ? 1.0 : -1.0)) * halfWidth * 2.0 / viewportSize;
  v.xy += offset * v.w;
  gl_Position = v;
}`;
const fragment = `#version 300 es
precision mediump float;
uniform vec4 color;
out vec4 outColor;
void main() { outColor = color; }`;

interface Resources { plane: WebGLProgram; line: WebGLProgram; buffer: WebGLBuffer; vao: WebGLVertexArrayObject; framebuffer: WebGLFramebuffer; color: WebGLRenderbuffer; depth: WebGLRenderbuffer; width: number; height: number }
function program(gl: WebGL2RenderingContext, vertex: string): WebGLProgram {
  const vs = gl.createShader(gl.VERTEX_SHADER), fs = gl.createShader(gl.FRAGMENT_SHADER), p = gl.createProgram();
  if (!vs || !fs || !p) {
    if (vs) gl.deleteShader(vs); if (fs) gl.deleteShader(fs); if (p) gl.deleteProgram(p);
    throw new Error('Could not create overlay shader');
  }
  try {
    gl.shaderSource(vs, vertex); gl.compileShader(vs);
    gl.shaderSource(fs, fragment); gl.compileShader(fs);
    if (!gl.getShaderParameter(vs, gl.COMPILE_STATUS) || !gl.getShaderParameter(fs, gl.COMPILE_STATUS)) throw new Error('Could not compile overlay shader');
    gl.attachShader(p, vs); gl.attachShader(p, fs); gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error('Could not link overlay program');
    return p;
  } catch (error) { gl.deleteProgram(p); throw error; }
  finally { gl.deleteShader(vs); gl.deleteShader(fs); }
}
function createResources(gl: WebGL2RenderingContext): Resources {
  let plane: WebGLProgram | null = null, line: WebGLProgram | null = null;
  let buffer: WebGLBuffer | null = null, vao: WebGLVertexArrayObject | null = null, framebuffer: WebGLFramebuffer | null = null;
  let color: WebGLRenderbuffer | null = null, depth: WebGLRenderbuffer | null = null;
  try {
    plane = program(gl, planeVertex); line = program(gl, lineVertex);
    buffer = gl.createBuffer(); vao = gl.createVertexArray(); framebuffer = gl.createFramebuffer(); color = gl.createRenderbuffer(); depth = gl.createRenderbuffer();
    if (!buffer || !vao || !framebuffer || !color || !depth) throw new Error('Could not create overlay resources');
    return { plane, line, buffer, vao, framebuffer, color, depth, width: 0, height: 0 };
  } catch (error) {
    if (plane) gl.deleteProgram(plane); if (line) gl.deleteProgram(line); if (buffer) gl.deleteBuffer(buffer);
    if (vao) gl.deleteVertexArray(vao); if (framebuffer) gl.deleteFramebuffer(framebuffer);
    if (color) gl.deleteRenderbuffer(color); if (depth) gl.deleteRenderbuffer(depth);
    throw error;
  }
}
function deleteResources(gl: WebGL2RenderingContext, r: Resources): void {
  gl.deleteProgram(r.plane); gl.deleteProgram(r.line); gl.deleteBuffer(r.buffer); gl.deleteVertexArray(r.vao); gl.deleteFramebuffer(r.framebuffer); gl.deleteRenderbuffer(r.color); gl.deleteRenderbuffer(r.depth);
}

export function createOverlay({ parent, shared, reportError }: { parent: HTMLElement; shared: SharedGl; reportError: (error: unknown) => void }): Overlay {
  const canvas = parent.ownerDocument.createElement('canvas'); canvas.className = 'emaki-space-overlay';
  Object.assign(canvas.style, { position: 'absolute', inset: '0', pointerEvents: 'none', width: '100%', height: '100%' }); parent.appendChild(canvas);
  let resources: Resources | null = null, generation = 0, lost = false, disposed = false;
  let presenter: (() => void) | null | undefined;
  const onLost = () => { lost = true; resources = null; };
  const onRestored = () => { lost = false; generation++; };
  shared.canvas.addEventListener('webglcontextlost', onLost); shared.canvas.addEventListener('webglcontextrestored', onRestored);
  return {
    canvas,
    get contextGeneration() { return generation; },
    draw(frame) {
      const gl = shared.gl; if (!gl || lost || disposed) return false;
      try {
        const width = Math.max(1, Math.round(frame.width * frame.dpr)), height = Math.max(1, Math.round(frame.height * frame.dpr));
        const bottom = shared.begin(width, height); canvas.width = width; canvas.height = height;
        const r = resources ??= createResources(gl);
        gl.bindFramebuffer(gl.FRAMEBUFFER, r.framebuffer);
        if (r.width !== width || r.height !== height) {
          gl.bindRenderbuffer(gl.RENDERBUFFER, r.color); gl.renderbufferStorage(gl.RENDERBUFFER, gl.RGBA8, width, height); gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.RENDERBUFFER, r.color);
          gl.bindRenderbuffer(gl.RENDERBUFFER, r.depth); gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT24, width, height); gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, r.depth);
          r.width = width; r.height = height;
        }
        gl.viewport(0, 0, width, height); gl.colorMask(true, true, true, true); gl.depthMask(true); gl.clearColor(0, 0, 0, 0); gl.clearDepth(1); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.LESS); gl.colorMask(false, false, false, false); gl.depthMask(true); gl.enable(gl.POLYGON_OFFSET_FILL); gl.polygonOffset(-1, -2);
        if (frame.planes.length) {
          const vertices: number[] = [];
          for (const [a, b, c, d] of frame.planes) vertices.push(...a, ...b, ...c, ...a, ...c, ...d);
          gl.useProgram(r.plane); gl.bindVertexArray(r.vao); gl.bindBuffer(gl.ARRAY_BUFFER, r.buffer); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(vertices), gl.DYNAMIC_DRAW);
          const loc = gl.getAttribLocation(r.plane, 'position'); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 3, gl.FLOAT, false, 0, 0);
          gl.uniformMatrix4fv(gl.getUniformLocation(r.plane, 'matrix'), false, frame.viewProjection); gl.drawArrays(gl.TRIANGLES, 0, vertices.length / 3);
        }
        gl.disable(gl.POLYGON_OFFSET_FILL); gl.colorMask(true, true, true, true); gl.depthMask(false); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        if (frame.polylines.length) {
          gl.useProgram(r.line); gl.bindVertexArray(r.vao); gl.uniformMatrix4fv(gl.getUniformLocation(r.line, 'matrix'), false, frame.viewProjection); gl.uniform2fv(gl.getUniformLocation(r.line, 'viewportSize'), [width, height]);
          for (const poly of frame.polylines) {
            const [red, green, blue, alpha] = poly.color;
            gl.uniform4fv(gl.getUniformLocation(r.line, 'color'), [red * alpha, green * alpha, blue * alpha, alpha]); gl.uniform1f(gl.getUniformLocation(r.line, 'halfWidth'), poly.width * frame.dpr / 2);
            for (let i = 1; i < poly.points.length; i++) { gl.uniform3fv(gl.getUniformLocation(r.line, 'a'), poly.points[i - 1]); gl.uniform3fv(gl.getUniformLocation(r.line, 'b'), poly.points[i]); gl.drawArrays(gl.TRIANGLES, 0, 6); }
          }
        }
        const entry = () => { gl.bindFramebuffer(gl.FRAMEBUFFER, r.framebuffer); gl.viewport(0, 0, width, height); gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.LESS); gl.depthMask(false); gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA); };
        const ctx: SpaceLayerContext = { gl, width: frame.width, height: frame.height, dpr: frame.dpr, frameMs: frame.frameMs, camera: frame.camera, view: frame.view, projection: frame.projection, viewProjection: frame.viewProjection, project: frame.project, contextGeneration: generation };
        let animating = false;
        for (const layer of frame.layers) {
          entry();
          try { if (layer.draw(ctx) === true) animating = true; } catch (error) { reportError(error); }
          finally { resetSharedGlState(gl); entry(); }
        }
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, r.framebuffer); gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, null);
        gl.blitFramebuffer(0, 0, width, height, 0, bottom, width, bottom + height, gl.COLOR_BUFFER_BIT, gl.NEAREST);
        if (presenter === undefined) presenter = shared.presenter(canvas); presenter?.();
        return animating;
      } finally { resetSharedGlState(gl); }
    },
    dispose() {
      if (disposed) return; disposed = true;
      shared.canvas.removeEventListener('webglcontextlost', onLost); shared.canvas.removeEventListener('webglcontextrestored', onRestored);
      if (resources && shared.gl && !lost && !shared.gl.isContextLost()) deleteResources(shared.gl, resources);
      resources = null; canvas.remove();
    },
  };
}
