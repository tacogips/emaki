import { EditorState } from '@codemirror/state';
import type { EmakiPlugin } from '../../src/index';
import { createSpace, type SpaceHandle, type SpaceOptions, type SpaceCamera, type SpaceConnectorSpec, type SpaceLayerSpec } from '../../src/space/index';
import { MindMap } from './model';
import { layout, linkTangents } from './layout';

/** A host-owned mind map built exclusively from the public space and editor APIs. */
export function createMindMapScene(host: HTMLElement, initialMap: MindMap, options: SpaceOptions = {}) {
  let map = initialMap;
  let space: SpaceHandle;
  let stopTween: (() => void) | undefined;
  let stopGrid: (() => void) | undefined;
  const singleLine = EditorState.transactionFilter.of(tr => {
    const text = tr.newDoc.toString();
    return tr.docChanged && /[\r\n]/.test(text)
      ? { changes: { from: 0, to: tr.startState.doc.length, insert: text.replace(/[\r\n]+/g, ' ') } }
      : tr;
  });
  const width = (text: string) => Math.max(80, Math.min(360, text.length * 8 + 24));
  const current = (id?: string) => id ?? space.active?.id ?? map.rootId;
  const focusNode = (id: string) => space.focus(id);
  const relayout = (animate = true) => {
    stopTween?.(); stopTween = undefined;
    const positions = layout(map), visible = new Set(positions.keys());
    for (const element of [...space.elements]) if (!map.nodes.has(element.id)) element.remove();
    for (const node of map.nodes.values()) {
      if (!space.getElement(node.id)) {
        const item = space.addElement({ id: node.id, position: positions.get(node.id) ?? [0, 0, 0], orientation: 'billboard', width: width(node.text), height: 36, doc: node.text, hidden: !visible.has(node.id), editor: { lineNumbers: false, extensions: singleLine, plugins: [plugin(node.id)] } });
        item.editor.onUpdate(update => { if (update.docChanged) { const text = update.state.doc.toString(); map.setText(node.id, text); item.update({ width: width(text) }); } });
      }
    }
    const starts = new Map(space.elements.map(e => [e.id, e.position]));
    for (const element of space.elements) element.update({ hidden: !visible.has(element.id) });
    const connectors: SpaceConnectorSpec[] = [];
    for (const node of map.visible()) {
      if (!node.parent || !visible.has(node.parent)) continue;
      const p = positions.get(node.parent)!, q = positions.get(node.id)!;
      let depth = 0; let ancestor: string | null = node.parent;
      while (ancestor) { depth++; ancestor = map.nodes.get(ancestor)?.parent ?? null; }
      const colors: [number, number, number, number][] = [[0.45, 0.7, 1, 1], [0.56, 0.84, 0.73, 1], [0.84, 0.68, 0.95, 1]];
      connectors.push({ id: `link-${node.id}`, from: { element: node.parent, at: [1, 0.5] }, to: { element: node.id, at: [0, 0.5] }, curve: { tangents: linkTangents(p, q) }, color: colors[depth % colors.length], width: 2 });
    }
    space.setConnectors(connectors);
    if (!animate) { for (const e of space.elements) { const p = positions.get(e.id); if (p) e.update({ position: p }); } return; }
    let start: number | undefined;
    stopTween = space.onFrame(({ frameMs }) => {
      start ??= frameMs; const t = Math.min(1, Math.max(0, (frameMs - start) / 250)); const ease = t * t * (3 - 2 * t);
      for (const e of space.elements) { const a = starts.get(e.id), b = positions.get(e.id); if (a && b) e.update({ position: [a[0] + (b[0] - a[0]) * ease, a[1] + (b[1] - a[1]) * ease, a[2] + (b[2] - a[2]) * ease] }); }
      if (t >= 1) { stopTween?.(); stopTween = undefined; return false; } return true;
    });
  };
  const addChild = (id?: string) => { const parent = current(id); if (map.nodes.get(parent)?.collapsed) map.toggleCollapse(parent); const next = map.addChild(parent); relayout(); focusNode(next); return next; };
  const addSibling = (id?: string) => { const node = current(id); if (node === map.rootId && map.nodes.get(node)?.collapsed) map.toggleCollapse(node); const next = map.addSibling(node); relayout(); focusNode(next); return next; };
  const remove = (id?: string) => { const next = map.remove(current(id)); if (next) { relayout(); focusNode(next); } return next; };
  const toggleCollapse = (id?: string) => { map.toggleCollapse(current(id)); relayout(); };
  function plugin(id: string): EmakiPlugin {
    return { name: `mind-map-${id}`, attach(h) {
      const actions: Record<string, () => void> = {
        child: () => { addChild(id); }, sibling: () => { addSibling(id); }, remove: () => { remove(id); }, collapse: () => { toggleCollapse(id); },
        camera: () => { void space.flyTo({ element: id }); },
        parent: () => { const p = map.nodes.get(id)?.parent; if (p) focusNode(p); },
        firstChild: () => { const n = map.nodes.get(id); if (n && !n.collapsed && n.children[0]) focusNode(n.children[0]); },
        previous: () => siblingFocus(-1), next: () => siblingFocus(1),
      };
      function siblingFocus(offset: number) { const node = map.nodes.get(id), siblings = node?.parent ? map.nodes.get(node.parent)?.children : undefined; if (siblings) { const target = siblings[siblings.indexOf(id) + offset]; if (target) focusNode(target); } }
      for (const [name, action] of Object.entries(actions)) h.command(`mind.${name}`, () => { action(); return true; });
      h.keymap([['Tab','child'], ['Enter','sibling'], ['Mod-Backspace','remove'], ['Mod-.','collapse'], ['Alt-Enter','camera'], ['Alt-ArrowLeft','parent'], ['Alt-ArrowRight','firstChild'], ['Alt-ArrowUp','previous'], ['Alt-ArrowDown','next']].map(([key, command]) => ({ key: key!, command: `mind.${command}` })), 'highest');
    } };
  }
  function grid(): SpaceLayerSpec {
    let generation = -1, program: WebGLProgram | null = null, buffer: WebGLBuffer | null = null, vao: WebGLVertexArrayObject | null = null;
    return { draw({ gl, contextGeneration, viewProjection }) {
      if (generation !== contextGeneration) {
        generation = contextGeneration;
        const vertex = gl.createShader(gl.VERTEX_SHADER), fragment = gl.createShader(gl.FRAGMENT_SHADER); program = gl.createProgram(); buffer = gl.createBuffer(); vao = gl.createVertexArray();
        if (!vertex || !fragment || !program || !buffer || !vao) return;
        gl.shaderSource(vertex, '#version 300 es\nin vec3 position; uniform mat4 matrix; void main(){gl_Position=matrix*vec4(position,1.0);}'); gl.compileShader(vertex);
        gl.shaderSource(fragment, '#version 300 es\nprecision mediump float; out vec4 color; void main(){color=vec4(0.22,0.29,0.37,0.65);}'); gl.compileShader(fragment);
        gl.attachShader(program, vertex); gl.attachShader(program, fragment); gl.linkProgram(program); gl.deleteShader(vertex); gl.deleteShader(fragment);
        const points: number[] = []; for (let i = -10; i <= 10; i++) { const n = i * 200; points.push(-2000,-240,n, 2000,-240,n, n,-240,-2000, n,-240,2000); }
        gl.bindVertexArray(vao); gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(points), gl.STATIC_DRAW);
        const location = gl.getAttribLocation(program, 'position'); gl.enableVertexAttribArray(location); gl.vertexAttribPointer(location, 3, gl.FLOAT, false, 0, 0);
      }
      if (!program || !vao) return; gl.useProgram(program); gl.bindVertexArray(vao); gl.uniformMatrix4fv(gl.getUniformLocation(program, 'matrix'), false, viewProjection); gl.drawArrays(gl.LINES, 0, 84);
    } };
  }
  function build(camera?: Partial<SpaceCamera>) { space = createSpace(host, { ...options, ...(camera ? { camera } : {}) }); stopGrid = space.renderLayer(grid()); relayout(false); }
  build();
  return {
    get space() { return space; }, get map() { return map; }, focusNode, addChild, addSibling, remove, toggleCollapse,
    save() { return JSON.stringify(map.toJSON(space.snapshot().camera), null, 2); },
    load(json: string) { const parsed = MindMap.fromJSON(JSON.parse(json)); const camera = parsed.camera as SpaceCamera; const replacement = createSpace(host, { ...options, camera }); const position = host.style.position; stopTween?.(); stopGrid?.(); space.destroy(); host.style.position = position; map = parsed.map; space = replacement; stopGrid = space.renderLayer(grid()); relayout(false); },
    destroy() { stopTween?.(); stopGrid?.(); space.destroy(); },
  };
}
