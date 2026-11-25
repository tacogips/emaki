import { MindMap } from './model';
import { createMindMapScene } from './scene';

const host = document.querySelector<HTMLElement>('#scene');
if (!host) throw new Error('Scene element missing');
const map = new MindMap('Mind map');
const ideas = map.addChild(map.rootId); map.setText(ideas, 'Ideas');
const projects = map.addChild(map.rootId); map.setText(projects, 'Projects');
const notes = map.addChild(map.rootId); map.setText(notes, 'Notes');
for (const [parent, names] of [[ideas, ['Explore', 'Sketch']], [projects, ['Plan', 'Build']]] as const) {
  for (const name of names) { const id = map.addChild(parent); map.setText(id, name); }
}
const scene = createMindMapScene(host, map);
const initialCamera = scene.space.camera;
const button = (id: string, action: () => void) => document.querySelector(`#${id}`)!.addEventListener('click', action);
button('child', () => { scene.addChild(); });
button('sibling', () => { scene.addSibling(); });
button('delete', () => { scene.remove(); });
button('collapse', () => { scene.toggleCollapse(); });
button('focus', () => { void scene.space.flyTo({ element: scene.space.active?.id ?? scene.map.rootId }); });
button('reset', () => scene.space.setCamera(initialCamera));
button('save', () => {
  const url = URL.createObjectURL(new Blob([scene.save()], { type: 'application/json' }));
  const anchor = document.createElement('a'); anchor.href = url; anchor.download = 'mind-map.json'; anchor.click(); URL.revokeObjectURL(url);
});
const file = document.querySelector<HTMLInputElement>('#file')!;
button('load', () => file.click());
file.addEventListener('change', async () => {
  const selected = file.files?.[0]; if (!selected) return;
  try { scene.load(await selected.text()); } catch (error) { window.alert(`Could not load map: ${String(error)}`); }
  file.value = '';
});
declare global { interface Window { __emakiMindMap?: { scene: typeof scene; nodeClientCenter(id: string): { x: number; y: number; depth: number } | null } } }
window.__emakiMindMap = { scene, nodeClientCenter(id) { const element = scene.space.getElement(id); return element ? scene.space.project(element.position) : null; } };
