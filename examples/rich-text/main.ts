import { createEditor } from '../../src/index';
import { richText } from '../../src/rich/index';
import { registerFormats } from './formats';
import { registerElements } from './elements';
import { commandsPlugin } from './commands';

const rich = richText();
registerFormats(rich); registerElements(rich);
const editor = createEditor(document.querySelector<HTMLElement>('#editor')!, { rich, plugins: [commandsPlugin(rich)], lineNumbers: false });
const doc = 'Rich text with emaki\nSelect text and try the controls.\nFirst item\nSecond item\nImage: \ufffc\n\ufffc\nA separator above.';
editor.setDoc(doc);
const first = doc.indexOf('First item'), second = doc.indexOf('Second item');
rich.load({ version: 1, inline: [{ type: 'bold', from: 0, to: 9, value: true }, { type: 'color', from: 10, to: 20, value: [0.3, 0.65, 1, 1] }],
  block: [{ line: 0, type: 'heading', value: 1 }, { line: 2, type: 'list', value: { kind: 'ordered' } }, { line: 3, type: 'list', value: { kind: 'ordered' } }],
  elements: [{ pos: doc.indexOf('\ufffc', second), type: 'image', value: { src: 'https://placehold.co/120x60', width: 120, height: 60 } }, { pos: doc.indexOf('\ufffc', doc.indexOf('\ufffc', first) + 1), type: 'separator', value: true }] });
const bar = document.querySelector<HTMLElement>('#toolbar')!;
const actions: [string, string, unknown][] = [
  ['Bold', 'format.toggle', 'bold'], ['Italic', 'format.toggle', 'italic'], ['Underline', 'format.toggle', 'underline'],
  ['Blue', 'format.toggle', { type: 'color', value: [0.3, 0.65, 1, 1] }], ['Large', 'format.toggle', { type: 'size', value: 32 }],
  ['Heading', 'block.set', { type: 'heading', value: 1 }], ['Center', 'block.set', { type: 'align', value: 'center' }],
  ['Bullets', 'block.set', { type: 'list', value: { kind: 'bullet' } }], ['Separator', 'insert.separator', true],
  ['Image', 'insert.image', { src: 'https://placehold.co/120x60', width: 120, height: 60 }],
];
for (const [label, command, args] of actions) {
  const button = document.createElement('button'); button.textContent = label; button.type = 'button';
  button.addEventListener('mousedown', event => event.preventDefault());
  button.addEventListener('click', () => { editor.runCommand(command, args); editor.focus(); });
  if (command === 'format.toggle') { const type = typeof args === 'string' ? args : (args as { type: string }).type;
    const update = () => button.setAttribute('aria-pressed', String(rich.inlineAt(editor.state, editor.state.selection.main.from).some(item => item.type === type)));
    editor.onUpdate(update); update();
  }
  bar.append(button);
}
