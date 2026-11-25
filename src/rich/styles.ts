import type { RichBlockLayout, RichInlineStyle } from '../types';

function object(value: unknown, name: string): asserts value is Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new RangeError(`Invalid ${name}`);
}
function bounded(value: unknown, min: number, max: number, name: string): asserts value is number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) throw new RangeError(`Invalid ${name}`);
}
function color(value: unknown): void {
  if (!Array.isArray(value) || value.length !== 4 || !value.every(v => typeof v === 'number' && Number.isFinite(v))) throw new RangeError('Invalid color');
}

export function validateInlineStyle(style: RichInlineStyle): RichInlineStyle {
  object(style, 'inline style');
  if (style.fontFamily !== undefined && typeof style.fontFamily !== 'string') throw new RangeError('Invalid fontFamily');
  if (style.fontSize !== undefined) bounded(style.fontSize, 1, 400, 'fontSize');
  if (style.fontWeight !== undefined && style.fontWeight !== 'normal' && style.fontWeight !== 'bold') bounded(style.fontWeight, 1, 1000, 'fontWeight');
  if (style.fontStyle !== undefined && style.fontStyle !== 'normal' && style.fontStyle !== 'italic') throw new RangeError('Invalid fontStyle');
  if (style.baselineShift !== undefined) bounded(style.baselineShift, -Infinity, Infinity, 'baselineShift');
  if (style.color !== undefined) color(style.color);
  if (style.highlight !== undefined) color(style.highlight);
  for (const decoration of [style.underline, style.strike]) {
    if (decoration !== undefined) {
      object(decoration, 'decoration');
      if (decoration.color !== undefined) color(decoration.color);
    }
  }
  return style;
}

export function mergeInline(a: RichInlineStyle, b: RichInlineStyle): RichInlineStyle {
  return { ...a, ...b };
}

export function validateBlockLayout(layout: RichBlockLayout): RichBlockLayout {
  object(layout as unknown, 'block layout');
  if (layout.text !== undefined) validateInlineStyle(layout.text);
  if (layout.align !== undefined && !['left', 'center', 'right', 'justify'].includes(layout.align)) throw new RangeError('Invalid alignment');
  for (const key of ['indent', 'spaceBefore', 'spaceAfter'] as const) {
    if (layout[key] !== undefined) bounded(layout[key], 0, 4000, key);
  }
  if (layout.background !== undefined) color(layout.background);
  if (layout.lineSpacing !== undefined) {
    bounded(layout.lineSpacing, -Infinity, Infinity, 'lineSpacing');
    // The design specifies a minimum but no rejection rule; clamp to the minimum.
    return { ...layout, lineSpacing: Math.max(0.5, layout.lineSpacing) };
  }
  return layout;
}

export function validateElementSize(size: { width: number; height: number; ascent?: number }): { width: number; height: number; ascent: number } {
  object(size, 'element size');
  bounded(size.width, Number.MIN_VALUE, 4000, 'element width');
  bounded(size.height, Number.MIN_VALUE, 10000, 'element height');
  const ascent = size.ascent ?? size.height;
  bounded(ascent, 0, size.height, 'element ascent');
  return { width: size.width, height: size.height, ascent };
}
