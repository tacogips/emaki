import { expect, it } from 'vitest';
import { createVimController } from '../../src/vim/controller';
import { createVimHost } from '../support/vim-host';

it('keeps plain keymap options local to each controller', () => {
  const first = createVimHost('abc'), second = createVimHost('abc');
  const mapped = createVimController(first, { keymap: { version: 1, maps: { n: [{ lhs: 'Q', rhs: 'l' }] } } });
  const plain = createVimController(second);
  const key = { key: 'Q', ctrlKey: false, metaKey: false, altKey: false, shiftKey: false };
  mapped.handleKey(key); plain.handleKey(key);
  expect(first.state.selection.main.head).toBe(1);
  expect(second.state.selection.main.head).toBe(0);
  mapped.dispose(); plain.dispose();
});
