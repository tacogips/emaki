import type { EmakiPlugin, JsonValue } from '../../src/index';
import type { RichText } from '../../src/rich/index';

export function commandsPlugin(rt: RichText): EmakiPlugin {
  return { name: 'rich-example-commands', attach(host) {
    host.command('format.toggle', ({ state, dispatch }, args) => {
      const type = typeof args === 'string' ? args : (args as { type: string }).type;
      const value = typeof args === 'string' ? true : (args as { value: JsonValue }).value;
      const { from, to } = state.selection.main; if (from === to) return false;
      const active = rt.inlineAt(state, from).some(item => item.type === type);
      dispatch({ effects: rt.effects.inline(type, from, to, active ? null : value) }); return true;
    });
    host.command('block.set', ({ state, dispatch }, args) => {
      const { type, value } = args as { type: string; value: JsonValue };
      const { from, to } = state.selection.main;
      const start = state.doc.lineAt(from).number, end = state.doc.lineAt(to > from ? to - 1 : to).number;
      const effects = []; for (let line = start; line <= end; line++) effects.push(rt.effects.block(type, state.doc.line(line).from, value));
      dispatch({ effects }); return true;
    });
    const insert = (type: string) => host.command(`insert.${type}`, ({ state, dispatch }, args) => {
      const { from, to } = state.selection.main;
      dispatch({ changes: { from, to, insert: '\ufffc' }, selection: { anchor: from + 1 }, effects: rt.effects.element(type, from, (args ?? true) as JsonValue) }); return true;
    });
    insert('image'); insert('separator');
    host.keymap(['bold', 'italic', 'underline'].map((type, i) => ({ key: ['Mod-b', 'Mod-i', 'Mod-u'][i]!, command: 'format.toggle', args: type })));
    host.renderLayer({ draw(ctx, info) { ctx.save(); ctx.fillStyle = 'rgba(90, 110, 130, 0.13)'; ctx.font = '20px sans-serif'; ctx.fillText('EMAKI', Math.max(0, info.width - 100), Math.max(24, info.height - 18)); ctx.restore(); } });
  } };
}
