/** Key events as escape sequences (xterm conventions). */
export interface KeyInput { key: string; ctrlKey: boolean; altKey: boolean; shiftKey: boolean; metaKey: boolean }
export interface KeyModes { applicationCursor: boolean }

const CURSOR: Record<string, string> = { ArrowUp: 'A', ArrowDown: 'B', ArrowRight: 'C', ArrowLeft: 'D', Home: 'H', End: 'F' };
const TILDE: Record<string, number> = { Insert: 2, Delete: 3, PageUp: 5, PageDown: 6, F5: 15, F6: 17, F7: 18, F8: 19, F9: 20, F10: 21, F11: 23, F12: 24 };
const SS3: Record<string, string> = { F1: 'P', F2: 'Q', F3: 'R', F4: 'S' };

/**
 * The bytes a key sends, or null when the key is not the terminal's to handle: plain text (it arrives
 * as an input event), bare modifiers, and Meta/Command shortcuts, which belong to the host.
 */
export function encodeKey(input: KeyInput, modes: KeyModes): string | null {
  const { key } = input;
  if (input.metaKey) return null;
  const modifier = 1 + (input.shiftKey ? 1 : 0) + (input.altKey ? 2 : 0) + (input.ctrlKey ? 4 : 0);
  const cursor = CURSOR[key];
  if (cursor) return modifier > 1 ? `\x1b[1;${modifier}${cursor}` : `\x1b${modes.applicationCursor ? 'O' : '['}${cursor}`;
  const tilde = TILDE[key];
  if (tilde) return modifier > 1 ? `\x1b[${tilde};${modifier}~` : `\x1b[${tilde}~`;
  const ss3 = SS3[key];
  if (ss3) return modifier > 1 ? `\x1b[1;${modifier}${ss3}` : `\x1bO${ss3}`;
  const prefix = input.altKey ? '\x1b' : '';
  if (key === 'Enter') return prefix + '\r';
  if (key === 'Escape') return prefix + '\x1b';
  if (key === 'Backspace') return prefix + (input.ctrlKey ? '\x08' : '\x7f');
  if (key === 'Tab') return input.shiftKey ? '\x1b[Z' : prefix + '\t';
  if (key.length !== 1) return null;
  if (input.ctrlKey) {
    const code = key.toUpperCase().charCodeAt(0);
    if (key === ' ' || key === '@') return prefix + '\x00';
    if (key === '?') return prefix + '\x7f';
    if (code >= 0x41 && code <= 0x5f) return prefix + String.fromCharCode(code - 0x40);
    return null;
  }
  if (input.altKey) return '\x1b' + key;
  return null;
}

/** Text pasted into the terminal: newlines become carriage returns, and the paste is bracketed when the application asked. */
export function encodePaste(text: string, bracketed: boolean): string {
  const body = text.replace(/\r\n?|\n/g, '\r');
  // An embedded end marker would let pasted text escape the bracket.
  return bracketed ? `\x1b[200~${body.replaceAll('\x1b[201~', '')}\x1b[201~` : body;
}
