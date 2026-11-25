import type { EditorState } from '@codemirror/state';
import type { JsonValue, RichBlockLayout, RichInlineStyle, WidgetContent } from '../types';

export type Json = JsonValue;
export type InlineStyle = RichInlineStyle;
export type BlockLayout = RichBlockLayout;

export interface InlineFormat { type: string; from: number; to: number; value: Json }
export interface ElementRecord { id: number; type: string; pos: number; value: Json }
export interface BlockFormat { line: number; type: string; value: Json }
export interface RichFormatsJSON {
  version: 1;
  inline: InlineFormat[];
  elements: { pos: number; type: string; value: Json }[];
  block: BlockFormat[];
}

export interface InlineFormatSpec { style(value: Json): InlineStyle; inclusive?: boolean }
export interface BlockMarker { text: string; style?: InlineStyle }
export interface BlockFormatSpec {
  layout?(value: Json): BlockLayout;
  marker?(value: Json, ctx: { line: number; state: EditorState }): BlockMarker | null;
}
export interface ElementSpec {
  display: 'inline' | 'block';
  measure(value: Json, ctx: { maxWidth: number }): { width: number; height: number; ascent?: number };
  content(value: Json): WidgetContent;
  interactive?: boolean;
  label?(value: Json): string;
}
export interface RichTextOptions { wrap?: boolean | number }
