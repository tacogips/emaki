import type { RichText } from '../../src/rich/index';

type ImageValue = { src: string; width: number; height: number };
export function registerElements(rt: RichText): () => void {
  const disposers = [
    rt.defineElement('image', { display: 'inline', measure(value, { maxWidth }) {
      const image = value as ImageValue; const width = Math.min(image.width, maxWidth);
      return { width, height: image.height * width / image.width };
    }, content(value) { const image = value as ImageValue; return { kind: 'dom', mount(el) {
      const img = document.createElement('img'); img.src = image.src; img.alt = 'Example image';
      img.style.width = '100%'; img.style.height = '100%'; el.append(img); return () => img.remove();
    } }; } }),
    rt.defineElement('separator', { display: 'block', measure: (_value, { maxWidth }) => ({ width: maxWidth, height: 12 }),
      content: () => ({ kind: 'canvas', draw(ctx, info) { ctx.strokeStyle = '#7b8794'; ctx.lineWidth = 1; ctx.beginPath(); ctx.moveTo(0, 6); ctx.lineTo(info.width, 6); ctx.stroke(); return false; } }) }),
  ];
  return () => disposers.forEach(dispose => dispose());
}
