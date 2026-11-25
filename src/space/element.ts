/** Space theme properties, with defaults for hosts that do not set them. */
const token = (name: string, fallback: string) => `var(--emaki-space-${name}, ${fallback})`;
export const SPACE_THEME = {
  background: token('bg', '#0c0f15'),
  elementBackground: token('element-bg', '#111723'),
  elementBorder: token('element-border', '#2b3646'),
  elementRadius: token('element-radius', '8px'),
  accent: token('accent', '#71b4ff'),
  text: token('text', '#e6ebf2'),
} as const;

/** Create an element frame and its editor host using CSSOM styles. */
export function createElementDom(doc: Document, id: string): { element: HTMLElement; body: HTMLElement } {
  const element = doc.createElement('section');
  element.className = 'emaki-space-element';
  element.dataset.elementId = id;
  element.setAttribute('role', 'group');
  Object.assign(element.style, {
    position: 'absolute', left: '0', top: '0', transformOrigin: '0 0', boxSizing: 'border-box',
    border: `1px solid ${SPACE_THEME.elementBorder}`, borderRadius: SPACE_THEME.elementRadius,
    background: SPACE_THEME.elementBackground, color: SPACE_THEME.text,
  });
  const body = doc.createElement('div');
  body.className = 'emaki-space-element-body';
  Object.assign(body.style, { position: 'absolute', inset: '0' });
  element.append(body);
  return { element, body };
}
