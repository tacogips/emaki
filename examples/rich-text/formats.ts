import type { Rgba } from '../../src/index';
import type { Json, RichText } from '../../src/rich/index';

export function registerFormats(rt: RichText): () => void {
  const disposers = [
    rt.defineInline('bold', { style: () => ({ fontWeight: 700 }) }),
    rt.defineInline('italic', { style: () => ({ fontStyle: 'italic' }) }),
    rt.defineInline('underline', { style: () => ({ underline: {} }) }),
    rt.defineInline('color', { style: value => ({ color: value as Rgba }) }),
    rt.defineInline('size', { style: value => ({ fontSize: value as number }) }),
    rt.defineBlock('heading', { layout: value => ({ text: { fontSize: ({ 1: 28, 2: 22, 3: 18 } as Record<number, number>)[value as number] ?? 18, fontWeight: 700 }, spaceBefore: 8 }) }),
    rt.defineBlock('align', { layout: value => ({ align: value as 'left' | 'center' | 'right' | 'justify' }) }),
    rt.defineBlock('list', { layout: () => ({ indent: 24 }), marker(value, { line, state }) {
      const kind = (value as { kind: Json }).kind;
      if (kind !== 'ordered') return { text: '•' };
      let n = 1;
      for (let i = line - 1; i >= 0; i--) {
        const previous = rt.blockAt(state, i).list;
        if (!previous || (previous as { kind: Json }).kind !== 'ordered') break;
        n++;
      }
      return { text: `${n}.` };
    } }),
  ];
  return () => disposers.forEach(dispose => dispose());
}
