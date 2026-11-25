import { createEditor, type EditorHandle, type EditorOptions } from '../editor';
import { createSharedGl, type SharedGl } from '../render/shared-gl';
import type { ClientPoint } from '../types';
import { cameraBasis, DEFAULT_CAMERA, dolly as cameraDolly, easeInOutCubic, focalLength, interpolateCamera, normalizeCamera, orbit as cameraOrbit, pan as cameraPan, projectPoint, projectionMatrix, rayAt, viewDepth, viewMatrix, viewportMatrix, type SpaceCamera } from './camera';
import { anchorPoint, normalizeConnectors, tessellate, type ElementFrame, type SpaceAnchor, type SpaceConnectorSpec } from './connectors';
import { inDepthRange, pickTop, stackOrder, type DepthItem } from './depth';
import { createElementDom, SPACE_THEME } from './element';
import { add, cross, dot, multiply, quatNormalize, quatRotate, rayPlane, scale, sub, toFloat32, type Quat, type Vec3 } from './math';
import { createOverlay, type Overlay, type SpaceLayerSpec } from './overlay';

export type SpaceEditorOptions = Omit<EditorOptions, 'doc' | 'scale' | 'sharedGl' | 'inputAnchor' | 'clientMapper'>;
export interface SpaceElementSpec { id?: string; position: Vec3; orientation?: 'billboard' | Quat; width?: number; height?: number; scale?: number; hidden?: boolean; readOnly?: boolean; doc?: string; editor?: SpaceEditorOptions }
export interface SpaceElement { readonly id: string; readonly element: HTMLElement; readonly editor: EditorHandle; readonly position: Vec3; readonly orientation: 'billboard' | Quat; readonly width: number; readonly height: number; readonly scale: number; readonly hidden: boolean; update(patch: Partial<Pick<SpaceElementSpec, 'position' | 'orientation' | 'width' | 'height' | 'scale' | 'hidden'>>): void; focus(): void; remove(): void }
export interface SpaceElementSnapshot { id: string; position: Vec3; orientation: 'billboard' | Quat; width: number; height: number; scale: number; hidden: boolean; readOnly: boolean; doc: string }
export interface SpaceSnapshot { version: 1; camera: SpaceCamera; elements: SpaceElementSnapshot[]; connectors: SpaceConnectorSpec[] }
export type SpaceEvent = { type: 'camera'; camera: SpaceCamera } | { type: 'add' | 'remove' | 'update'; element: SpaceElement } | { type: 'active'; element: SpaceElement | null };
export interface SpacePick { element: SpaceElement; local: ClientPoint; world: Vec3; distance: number }
export interface SpaceOptions { version?: number; camera?: Partial<SpaceCamera>; elements?: readonly SpaceElementSpec[]; connectors?: readonly SpaceConnectorSpec[]; minDistance?: number; maxDistance?: number; editor?: SpaceEditorOptions; sharedGl?: boolean | SharedGl }
export interface SpaceHandle { readonly element: HTMLElement; readonly elements: readonly SpaceElement[]; readonly active: SpaceElement | null; readonly camera: SpaceCamera; readonly connectors: readonly SpaceConnectorSpec[]; addElement(spec: SpaceElementSpec): SpaceElement; getElement(id: string): SpaceElement | undefined; removeElement(id: string): boolean; setCamera(patch: Partial<SpaceCamera>): void; orbit(dYaw: number, dPitch: number): void; pan(dx: number, dy: number): void; dolly(factor: number): void; flyTo(to: Partial<SpaceCamera> | { element: string; distance?: number }, options?: { duration?: number; easing?: (t: number) => number }): Promise<boolean>; project(world: Vec3): { x: number; y: number; depth: number } | null; ray(client: ClientPoint): { origin: Vec3; direction: Vec3 }; pick(client: ClientPoint): SpacePick | null; setConnectors(specs: readonly SpaceConnectorSpec[]): void; renderLayer(spec: SpaceLayerSpec): () => void; onFrame(cb: (info: { frameMs: number; deltaMs: number }) => boolean | void): () => void; requestFrame(): void; focus(id: string | null): void; onChange(cb: (event: SpaceEvent) => void): () => void; snapshot(): SpaceSnapshot; destroy(): void }

type Values = { position: Vec3; orientation: 'billboard' | Quat; width: number; height: number; scale: number; hidden: boolean };
interface Item { id: string; element: HTMLElement; body: HTMLElement; editor: EditorHandle; handle: SpaceElement; values: Values; readOnly: boolean; removed: boolean; frame: ElementFrame; corners: [Vec3, Vec3, Vec3, Vec3]; state: 'displayed' | 'depth' | 'side' | 'hidden'; raster: number; offset: ClientPoint }
function values(spec: Partial<SpaceElementSpec>, base?: Values): Values {
  const p = spec.position ?? base?.position;
  if (!Array.isArray(p) || p.length !== 3 || !p.every(Number.isFinite)) throw new RangeError('Invalid element position');
  const width = spec.width ?? base?.width ?? 240, height = spec.height ?? base?.height ?? 48, s = spec.scale ?? base?.scale ?? 1;
  if (![width, height, s].every(Number.isFinite) || width < 16 || height < 16 || s <= 0) throw new RangeError('Invalid element size or scale');
  const orientation = spec.orientation ?? base?.orientation ?? 'billboard';
  if (orientation !== 'billboard' && (!Array.isArray(orientation) || orientation.length !== 4)) throw new RangeError('Invalid element orientation');
  return { position: [...p], width, height, scale: s, orientation: orientation === 'billboard' ? orientation : quatNormalize(orientation), hidden: spec.hidden ?? base?.hidden ?? false };
}
const copyCamera = (c: SpaceCamera): SpaceCamera => ({ ...c, target: [...c.target] });
const copyJson = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;

export function createSpace(host: HTMLElement, options: SpaceOptions = {}): SpaceHandle {
  const doc = host.ownerDocument, win = doc.defaultView;
  if (!win) throw new Error('Space requires a window');
  if (options.version !== undefined && options.version !== 1) throw new RangeError('Invalid snapshot version');
  const limits = { minDistance: options.minDistance ?? 50, maxDistance: options.maxDistance ?? 50000 };
  if (!Number.isFinite(limits.minDistance) || !Number.isFinite(limits.maxDistance) || limits.minDistance <= 0 || limits.maxDistance < limits.minDistance) throw new RangeError('Invalid distance limits');
  let camera = normalizeCamera(options.camera ?? {}, DEFAULT_CAMERA, limits);
  const frames = options.editor?.frameHost ?? win;
  const previousPosition = host.style.position;
  if (win.getComputedStyle(host).position === 'static') host.style.position = 'relative';
  const root = doc.createElement('div'); root.className = 'emaki-space'; root.tabIndex = 0; root.setAttribute('role', 'application');
  Object.assign(root.style, { position: 'absolute', inset: '0', overflow: 'hidden', touchAction: 'none', userSelect: 'none', background: SPACE_THEME.background });
  const container = doc.createElement('div'); container.className = 'emaki-space-elements'; Object.assign(container.style, { position: 'absolute', inset: '0', isolation: 'isolate' }); root.append(container); host.append(root);
  // The root must not have a transformed ancestor: all client work assumes its rect is axis aligned.
  const rect = () => root.getBoundingClientRect();
  let width = 1, height = 1;
  const size = () => { const r = rect(); width = r.width || root.clientWidth || 1; height = r.height || root.clientHeight || 1; return r; };
  let owned: SharedGl | null = null;
  const shared = () => typeof options.sharedGl === 'object' ? options.sharedGl : options.sharedGl === false ? null : (owned ??= createSharedGl(doc));
  const items: Item[] = [], listeners = new Set<(e: SpaceEvent) => void>(), hooks = new Set<(i: { frameMs: number; deltaMs: number }) => boolean | void>(), layers = new Set<SpaceLayerSpec>();
  const cleanups: (() => void)[] = []; let connectorList: Required<SpaceConnectorSpec>[] = [], idCounter = 0, connectorCounter = 0;
  let active: Item | null = null, overlay: Overlay | null = null, raf: number | null = null, timer: ReturnType<typeof setTimeout> | null = null, settlePending = false, dirty = true, overlayDirty = true, cameraDirty = false, destroyed = false, previousFrame = 0;
  let depthItems: DepthItem[] = [], order: number[] = [];
  let flight: { from: SpaceCamera; to: SpaceCamera; duration: number; easing: (t: number) => number; start: number | null; resolve: (value: boolean) => void } | null = null;
  const emit = (e: SpaceEvent) => { for (const cb of [...listeners]) cb(e); };
  const listen = (target: EventTarget, name: string, fn: EventListener, opts?: AddEventListenerOptions) => { target.addEventListener(name, fn, opts); cleanups.push(() => target.removeEventListener(name, fn, opts)); };
  const schedule = () => { if (!destroyed && raf === null) raf = frames.requestAnimationFrame(frame); };
  const settleLater = () => { if (timer !== null) clearTimeout(timer); settlePending = false; timer = setTimeout(() => { timer = null; settlePending = true; schedule(); }, 140); };
  const invalidate = (cameraChanged = false) => { dirty = true; overlayDirty = true; cameraDirty ||= cameraChanged; settleLater(); schedule(); };
  const stopFlight = () => { if (flight) { const f = flight; flight = null; f.resolve(false); } };
  const find = (id: string) => items.find(item => item.id === id);
  const setActive = (item: Item | null) => { if (active === item) return; if (active) { delete active.element.dataset.emakiSpaceActive; active.element.style.borderColor = SPACE_THEME.elementBorder; } active = item; if (item) { item.element.dataset.emakiSpaceActive = ''; item.element.style.borderColor = SPACE_THEME.accent; } emit({ type: 'active', element: item?.handle ?? null }); };
  const focus = (id: string | null) => { if (id === null) { const focused = doc.activeElement; if (focused instanceof win.HTMLElement && root.contains(focused)) focused.blur(); setActive(null); root.focus(); } else { const item = find(id); if (item) { item.editor.focus(); setActive(item); } } };
  const worldAt = (item: Item, x: number, y: number): Vec3 => add(item.values.position, add(scale(item.frame.right as Vec3, (x - item.values.width / 2) * item.values.scale), scale(item.frame.up as Vec3, (item.values.height / 2 - y) * item.values.scale)));
  const hit = (item: Item, point: ClientPoint, r: DOMRect) => { const ray = rayAt(camera, width, height, { x: point.x - r.left, y: point.y - r.top }); const n = cross(item.frame.right as Vec3, item.frame.up as Vec3); const distance = rayPlane(ray.origin, ray.direction, item.values.position, n); if (distance === null || distance < 0 || item.state === 'depth') return null; const world = add(ray.origin, scale(ray.direction, distance)); const depth = viewDepth(camera, world); if (depth < camera.near || depth > camera.far) return null; const d = sub(world, item.values.position); return { world, distance, local: { x: dot(d, item.frame.right as Vec3) / item.values.scale + item.values.width / 2 - item.offset.x, y: item.values.height / 2 - dot(d, item.frame.up as Vec3) / item.values.scale - item.offset.y } }; };
  const updateOverlay = () => { if (connectorList.length || layers.size) { const gl = shared(); if (!overlay && gl) overlay = createOverlay({ parent: root, shared: gl, reportError: error => { if (typeof win.reportError === 'function') win.reportError(error); else console.error(error); } }); } else { overlay?.dispose(); overlay = null; } };
  const setConnectors = (specs: readonly SpaceConnectorSpec[]) => {
    const taken = new Set(specs.flatMap(s => s.id === undefined ? [] : [s.id]));
    connectorList = normalizeConnectors(specs, id => !!find(id), () => { let id: string; do { id = `connector-${++connectorCounter}`; } while (taken.has(id)); return id; });
    updateOverlay(); overlayDirty = true; if (overlay) schedule();
  };
  const removeElement = (id: string): boolean => { const item = find(id); if (!item) return false; if (active === item) focus(null); item.removed = true; items.splice(items.indexOf(item), 1); item.editor.destroy(); item.element.remove(); connectorList = connectorList.filter(c => !('element' in c.from && c.from.element === id) && !('element' in c.to && c.to.element === id)); updateOverlay(); invalidate(); emit({ type: 'remove', element: item.handle }); return true; };
  const addElement = (spec: SpaceElementSpec): SpaceElement => {
    const v = values(spec); let id = spec.id; if (id === undefined) { do { id = `element-${++idCounter}`; } while (find(id)); } if (find(id)) throw new RangeError(`Duplicate element id: ${id}`);
    const dom = createElementDom(doc, id); container.append(dom.element); let item: Item;
    const mapper = { toClient(local: ClientPoint) { const r = size(); if (dirty && items.includes(item)) layout(true); if (item.state === 'depth') return null; const p = projectPoint(camera, width, height, worldAt(item, local.x + item.offset.x, local.y + item.offset.y)); return p ? { x: p.x + r.left, y: p.y + r.top } : null; }, toLocal(client: ClientPoint) { const r = size(); if (dirty && items.includes(item)) layout(true); return hit(item, client, r)?.local ?? null; } };
    const basis = cameraBasis(camera); const emptyFrame: ElementFrame = { center: v.position, right: basis.right, up: basis.up, width: v.width, height: v.height, scale: v.scale };
    item = { id, element: dom.element, body: dom.body, values: v, editor: null as unknown as EditorHandle, handle: null as unknown as SpaceElement, readOnly: spec.readOnly ?? false, removed: false, frame: emptyFrame, corners: [[0,0,0],[0,0,0],[0,0,0],[0,0,0]], state: 'displayed', raster: 1, offset: { x: 0, y: 0 } };
    const handle: SpaceElement = { id, element: dom.element, get editor() { return item.editor; }, get position() { return [...item.values.position] as Vec3; }, get orientation() { const o = item.values.orientation; return o === 'billboard' ? o : [...o] as Quat; }, get width() { return item.values.width; }, get height() { return item.values.height; }, get scale() { return item.values.scale; }, get hidden() { return item.values.hidden; }, update(patch) { if (item.removed) return; item.values = values(patch, item.values); invalidate(); emit({ type: 'update', element: handle }); }, focus() { if (!item.removed) focus(id); }, remove() { if (!item.removed) removeElement(id); } };
    item.handle = handle;
    try { const gl = shared(); item.editor = createEditor(dom.body, { ...options.editor, ...spec.editor, doc: spec.doc ?? '', readOnly: item.readOnly, ...(gl ? { sharedGl: gl } : {}), inputAnchor: 'host', clientMapper: mapper }); } catch (error) { dom.element.remove(); throw error; }
    items.push(item); invalidate(); emit({ type: 'add', element: handle }); return handle;
  };
  const layout = (measured = false) => {
    if (!measured) size(); depthItems = [];
    const view = viewMatrix(camera), projection = projectionMatrix(camera, width, height), vp = multiply(projection, view), screen = multiply(viewportMatrix(width, height), vp), basis = cameraBasis(camera);
    items.forEach((item, index) => {
      const v = item.values, right = v.orientation === 'billboard' ? basis.right : quatRotate(v.orientation, [1, 0, 0]), up = v.orientation === 'billboard' ? basis.up : quatRotate(v.orientation, [0, 1, 0]);
      item.frame = { center: v.position, right, up, width: v.width, height: v.height, scale: v.scale };
      item.corners = [worldAt(item, 0, 0), worldAt(item, v.width, 0), worldAt(item, v.width, v.height), worldAt(item, 0, v.height)];
      const depths = item.corners.map(p => viewDepth(camera, p));
      const projected = item.corners.map(p => projectPoint(camera, width, height, p));
      const points = projected.map(p => [p?.x ?? 0, p?.y ?? 0] as [number, number]);
      const xs = points.map(p => p[0]), ys = points.map(p => p[1]);
      item.state = v.hidden ? 'hidden' : !inDepthRange(depths, camera.near, camera.far) ? 'depth' : Math.max(...xs) < 0 || Math.min(...xs) > width || Math.max(...ys) < 0 || Math.min(...ys) > height ? 'side' : 'displayed';
      item.element.style.visibility = item.state === 'displayed' ? 'visible' : 'hidden';
      if (item.state === 'depth' || item.state === 'side') item.element.dataset.emakiSpaceCulled = item.state; else delete item.element.dataset.emakiSpaceCulled;
      if (item.state !== 'displayed' && item === active) focus(null);
      const offset = win.getComputedStyle(item.element); item.offset = { x: item.element.clientLeft + (parseFloat(offset.paddingLeft) || 0), y: item.element.clientTop + (parseFloat(offset.paddingTop) || 0) };
      item.element.style.width = `${v.width}px`; item.element.style.height = `${v.height}px`;
      const origin = worldAt(item, 0, 0), rx = scale(right, v.scale), ry = scale(up, -v.scale), normal = cross(right, up);
      const model = new Float64Array([...rx, 0, ...ry, 0, ...normal, 0, ...origin, 1]);
      const transform = `matrix3d(${Array.from(multiply(screen, model)).join(',')})`; if (item.element.style.transform !== transform) item.element.style.transform = transform;
      if (item.state === 'displayed') depthItems.push({ index, screen: points, centerDepth: viewDepth(camera, v.position), depthAt(x, y) { const r = rayAt(camera, width, height, { x, y }), t = rayPlane(r.origin, r.direction, v.position, normal); return t === null ? Infinity : viewDepth(camera, add(r.origin, scale(r.direction, t))); } });
    });
    order = stackOrder(depthItems); order.forEach((index, rank) => { const value = `${rank + 1}`; if (items[index].element.style.zIndex !== value) items[index].element.style.zIndex = value; });
  };
  const drawOverlay = (time: number) => {
    if (!overlay) return false;
    const resolve = (a: SpaceAnchor): Vec3 | null => { if ('point' in a) return [...a.point]; const item = find(a.element); return !item || item.state === 'hidden' || item.state === 'depth' ? null : anchorPoint(item.frame, a.at ?? [0.5, 0.5]); };
    const polylines = connectorList.flatMap(c => { const a = resolve(c.from), b = resolve(c.to); return a && b ? [{ points: tessellate(a, b, c.curve), color: c.color, width: c.width }] : []; });
    const view = viewMatrix(camera), projection = projectionMatrix(camera, width, height);
    try { return overlay.draw({ width, height, dpr: win.devicePixelRatio || 1, frameMs: time, camera: copyCamera(camera), view: toFloat32(view), projection: toFloat32(projection), viewProjection: toFloat32(multiply(projection, view)), project: p => projectPoint(camera, width, height, p), planes: items.filter(i => i.state === 'displayed').map(i => i.corners), polylines, layers: [...layers] }); }
    catch (error) { if (typeof win.reportError === 'function') win.reportError(error); else console.error(error); return false; }
  };
  function frame(time: number) {
    raf = null; if (destroyed) return;
    const delta = previousFrame ? time - previousFrame : 0; previousFrame = time;
    let repeat = false; for (const hook of [...hooks]) if (hook({ frameMs: time, deltaMs: delta }) === true) repeat = true;
    if (flight) { const f = flight; if (f.start === null) f.start = time; const t = Math.min(1, Math.max(0, (time - f.start) / f.duration)); camera = interpolateCamera(f.from, f.to, f.easing(t)); dirty = overlayDirty = cameraDirty = true; if (t >= 1) { flight = null; f.resolve(true); settleLater(); } else repeat = true; }
    if (dirty) { layout(); dirty = false; }
    if (cameraDirty) { cameraDirty = false; emit({ type: 'camera', camera: copyCamera(camera) }); }
    if (overlayDirty && overlay) { overlayDirty = false; if (drawOverlay(time)) repeat = true; }
    if (settlePending) { const pending = items.filter(i => i.state === 'displayed').map(i => { const d = Math.min(...i.corners.map(p => viewDepth(camera, p))); const v = focalLength(camera, height) * i.values.scale / (camera.projection === 'orthographic' ? camera.distance : d); return { item: i, value: Math.max(0.25, Math.min(4, 2 ** (Math.round(4 * Math.log2(v)) / 4))) }; }).filter(x => x.value !== x.item.raster); if (active) pending.sort((a, b) => Number(b.item === active) - Number(a.item === active)); for (const p of pending.slice(0, 6)) { p.item.editor.setScale(p.value); p.item.raster = p.value; } settlePending = pending.length > 6; }
    if (repeat) overlayDirty = true; if (repeat || settlePending) schedule();
  }
  const setCamera = (patch: Partial<SpaceCamera>) => { stopFlight(); camera = normalizeCamera(patch, camera, limits); invalidate(true); };
  const orbit = (x: number, y: number) => { stopFlight(); camera = cameraOrbit(camera, x, y); invalidate(true); };
  const pan = (x: number, y: number) => { stopFlight(); size(); camera = cameraPan(camera, x, y, height); invalidate(true); };
  const dolly = (factor: number) => { stopFlight(); camera = cameraDolly(camera, factor, limits); invalidate(true); };
  const project = (world: Vec3) => { const r = size(), p = projectPoint(camera, width, height, world); return p && { ...p, x: p.x + r.left, y: p.y + r.top }; };
  const ray = (client: ClientPoint) => { const r = size(); return rayAt(camera, width, height, { x: client.x - r.left, y: client.y - r.top }); };
  const pick = (client: ClientPoint): SpacePick | null => { const r = size(); if (client.x < r.left || client.x >= r.right || client.y < r.top || client.y >= r.bottom) return null; if (dirty) layout(true); const index = pickTop(depthItems, order, client.x - r.left, client.y - r.top); if (index === null) return null; const item = items[index], result = hit(item, client, r); return result ? { ...result, element: item.handle } : null; };
  const flyTo: SpaceHandle['flyTo'] = (to, opts = {}) => { stopFlight(); let patch: Partial<SpaceCamera>; if ('element' in to) { const item = find(to.element); if (!item) throw new RangeError(`Unknown element: ${to.element}`); size(); patch = { target: [...item.values.position], distance: to.distance ?? focalLength(camera, height) * item.values.scale }; } else patch = to; const target = normalizeCamera(patch, camera, limits), duration = opts.duration ?? 600; if (!Number.isFinite(duration) || duration < 0) throw new RangeError('Invalid duration'); if (duration === 0) { camera = target; invalidate(true); return Promise.resolve(true); } return new Promise(resolve => { flight = { from: copyCamera(camera), to: target, duration, easing: opts.easing ?? easeInOutCubic, start: null, resolve }; schedule(); }); };
  const resize = typeof win.ResizeObserver === 'function' ? new win.ResizeObserver(() => invalidate()) : null; resize?.observe(root);
  let gesture: { id: number; x: number; y: number; startX: number; startY: number; pan: boolean } | null = null;
  const touches = new Map<number, { x: number; y: number; target: EventTarget | null }>(); const ignoredTouches = new Set<number>(); let pinch: { distance: number; x: number; y: number } | null = null; let cancellingEditor = false;
  const insideElement = (target: EventTarget | null) => target instanceof win.Element && !!target.closest('.emaki-space-element');
  const capture = (id: number) => { try { root.setPointerCapture(id); } catch { /* unsupported */ } };
  listen(root, 'wheel', ((e: WheelEvent) => { if (!e.ctrlKey && !e.metaKey && active && e.target instanceof win.Node && active.body.contains(e.target)) return; dolly(Math.exp(e.deltaY * (e.deltaMode === 1 ? 16 : 1) * 0.002)); e.preventDefault(); e.stopPropagation(); }) as EventListener, { capture: true, passive: false });
  listen(root, 'contextmenu', ((e: MouseEvent) => { if (!insideElement(e.target)) e.preventDefault(); }) as EventListener);
  listen(root, 'pointerdown', ((e: PointerEvent) => {
    if (e.pointerType === 'touch') { if (touches.size >= 2) { ignoredTouches.add(e.pointerId); e.stopPropagation(); return; } touches.set(e.pointerId, { x: e.clientX, y: e.clientY, target: e.target }); if (touches.size === 2) { stopFlight(); gesture = null; const entries = [...touches.entries()]; for (const [id, touch] of entries) { if (insideElement(touch.target) && touch.target instanceof win.Element) { const Pointer = win.PointerEvent ?? win.Event; cancellingEditor = true; try { touch.target.dispatchEvent(new Pointer('pointercancel', { bubbles: false, pointerId: id } as PointerEventInit)); } finally { cancellingEditor = false; } } capture(id); } const [a, b] = entries.map(x => x[1]); pinch = { distance: Math.max(1, Math.hypot(a.x - b.x, a.y - b.y)), x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }; e.stopPropagation(); return; } }
    if ((insideElement(e.target) && e.button !== 1) || (e.button !== 0 && e.button !== 1 && e.button !== 2)) return;
    stopFlight(); gesture = { id: e.pointerId, x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY, pan: e.button === 1 || e.button === 2 || e.shiftKey }; capture(e.pointerId); if (e.button === 1) { e.preventDefault(); e.stopPropagation(); }
  }) as EventListener, { capture: true });
  listen(root, 'pointermove', ((e: PointerEvent) => { if (ignoredTouches.has(e.pointerId)) { e.stopPropagation(); return; } const touch = touches.get(e.pointerId); if (touch) { touch.x = e.clientX; touch.y = e.clientY; } if (pinch && touches.size >= 2) { const [a, b] = [...touches.values()], distance = Math.max(1, Math.hypot(a.x - b.x, a.y - b.y)), x = (a.x + b.x) / 2, y = (a.y + b.y) / 2; dolly(pinch.distance / distance); pan(x - pinch.x, y - pinch.y); pinch = { distance, x, y }; e.stopPropagation(); return; } if (gesture?.id === e.pointerId) { const dx = e.clientX - gesture.x, dy = e.clientY - gesture.y; gesture.x = e.clientX; gesture.y = e.clientY; if (gesture.pan) pan(dx, dy); else orbit(dx * 0.25, dy * 0.25); } }) as EventListener, { capture: true });
  const pointerEnd = ((e: PointerEvent) => { if (cancellingEditor) return; if (ignoredTouches.delete(e.pointerId)) { e.stopPropagation(); return; } touches.delete(e.pointerId); if (pinch) { if (touches.size < 2) pinch = null; e.stopPropagation(); } else if (gesture?.id === e.pointerId) { if (Math.hypot(e.clientX - gesture.startX, e.clientY - gesture.startY) <= 8) focus(null); gesture = null; } }) as EventListener;
  listen(root, 'pointerup', pointerEnd, { capture: true }); listen(root, 'pointercancel', pointerEnd, { capture: true });
  listen(root, 'focusin', ((e: FocusEvent) => { const item = items.find(i => e.target instanceof win.Node && i.element.contains(e.target)); if (item) setActive(item); }) as EventListener);
  listen(root, 'focusout', ((e: FocusEvent) => { if (active && !(e.relatedTarget instanceof win.Node && active.element.contains(e.relatedTarget))) setActive(null); }) as EventListener);
  const destroy = () => { if (destroyed) return; destroyed = true; stopFlight(); if (raf !== null) frames.cancelAnimationFrame(raf); if (timer !== null) clearTimeout(timer); resize?.disconnect(); for (const cleanup of cleanups) cleanup(); for (const item of items) { item.removed = true; item.editor.destroy(); } items.length = 0; overlay?.dispose(); owned?.dispose(); root.remove(); host.style.position = previousPosition; };
  const handle: SpaceHandle = { element: root, get elements() { return items.map(i => i.handle); }, get active() { return active?.handle ?? null; }, get camera() { return copyCamera(camera); }, get connectors() { return copyJson(connectorList); }, addElement, getElement: id => find(id)?.handle, removeElement, setCamera, orbit, pan, dolly, flyTo, project, ray, pick, setConnectors, renderLayer(spec) { layers.add(spec); updateOverlay(); overlayDirty = true; schedule(); let live = true; return () => { if (!live) return; live = false; layers.delete(spec); updateOverlay(); if (overlay) { overlayDirty = true; schedule(); } }; }, onFrame(cb) { hooks.add(cb); schedule(); return () => { hooks.delete(cb); }; }, requestFrame() { overlayDirty = true; schedule(); }, focus, onChange(cb) { listeners.add(cb); return () => { listeners.delete(cb); }; }, snapshot() { return { version: 1, camera: copyCamera(camera), elements: items.map(i => ({ id: i.id, ...copyJson(i.values), readOnly: i.readOnly, doc: i.editor.state.doc.toString() })), connectors: copyJson(connectorList) }; }, destroy };
  try { for (const spec of options.elements ?? []) addElement(spec); setConnectors(options.connectors ?? []); invalidate(); } catch (error) { destroy(); throw error; }
  return handle;
}
