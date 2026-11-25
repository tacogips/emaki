import type { ChangeSet, EditorState } from '@codemirror/state';
import type { Extension, Text, Transaction, TransactionSpec } from '@codemirror/state';
import type { Palette } from './render/palette';

export interface ClientPoint { x: number; y: number }
export interface ClientMapper { toLocal(client: ClientPoint): ClientPoint | null; toClient(local: ClientPoint): ClientPoint | null }

export type Rgba = [number, number, number, number];
export interface Rect { left: number; right: number; top: number; bottom: number }
export interface Range { from: number; to: number }
export type CursorShape = 'bar' | 'block' | 'underline';
export interface ModalKeyInput { key: string; code?: string; ctrlKey: boolean; metaKey: boolean; altKey: boolean; shiftKey: boolean }
export interface ModalKeyHook { handleKey(input: ModalKeyInput): boolean; allowsTextInput(): boolean; overwriteRange(text: string): Range | null; noteCompositionDiscarded(): void; flushPendingInput?(): void }
export interface MarkStyle {
  color?: Rgba; background?: Rgba; fontWeight?: 'normal' | 'bold'; fontStyle?: 'normal' | 'italic';
  underline?: { color: Rgba; thickness: 1 | 2 | 3 }; strike?: { color: Rgba }; opacity?: number;
  glow?: { color: Rgba; radius: number }; label?: { text: string; fill?: Rgba; color?: Rgba }; minWidth?: number;
}
export type AnimatedMarkStyle = Pick<MarkStyle, 'background' | 'glow' | 'underline' | 'strike' | 'label' | 'minWidth'>;
export interface Mark extends Range { style: MarkStyle }
export interface AnimatedMark extends Range { style: AnimatedMarkStyle }
export interface LineFormatStyle {
  background?: Rgba; color?: Rgba; fontWeight?: 'normal' | 'bold'; fontStyle?: 'normal' | 'italic'; opacity?: number;
  bar?: { color: Rgba; width: number }; gutterMarker?: { text: string; color: Rgba }; gutterBackground?: Rgba;
}
export interface LineFormat { pos: number; style: LineFormatStyle }
export interface ResolvedLineFormat { line: number; style: LineFormatStyle }
export interface TokenSpan extends Range { tag: string }
export interface LineToken { from: number; to: number; tag: string }
/**
 * Canvas content is redrawn while `draw` returns true. When `version` is given, an animating widget is
 * repainted only when the returned value changes (compared with `Object.is`), so content that changes at
 * a lower rate than the display (step grids, telemetry frames) does not repaint every frame.
 */
export type WidgetContent = { kind: 'dom'; mount(el: HTMLElement): () => void } | { kind: 'canvas'; draw(ctx: CanvasRenderingContext2D, info: { width: number; height: number; dpr: number; frameMs: number }): boolean; version?(): unknown };
export interface BlockWidgetSpec { key: string; pos: number; side: 'above' | 'below'; height: number; content: WidgetContent; interactive?: boolean; label?: string }
export interface EolWidgetSpec { key: string; pos: number; width: number; content: WidgetContent; interactive?: boolean; label?: string }
export interface LineLanguage<S> { kind: 'lines'; name: string; startState(): S; tokenizeLine(text: string, state: S): { tokens: readonly LineToken[]; state: S }; sameState(a: S, b: S): boolean }
export interface SpanLanguage { kind: 'spans'; name: string; spans(state: EditorState, from: number, to: number, limit: number): { spans: readonly TokenSpan[]; truncated: boolean }; noteChanges?(changes: ChangeSet, state: EditorState): void; setInvalidate?(cb: () => void): void; dispose?(): void }
export type LanguageProvider = LineLanguage<unknown> | SpanLanguage;
export interface PluginViewport { fromLine: number; toLine: number; top: number; height: number }
export interface PluginUpdate { state: EditorState; changes: ChangeSet; docChanged: boolean; selectionSet: boolean }
export interface PluginInstance { docChanged?(u: PluginUpdate): void; viewportChanged?(v: PluginViewport): void; frame?(frameMs: number): boolean; destroy?(): void }
export interface PluginHost {
  readonly state: EditorState;
  marks(owner: string): { set(marks: readonly Mark[]): void; clear(): void };
  animatedMarks(provider: (frameMs: number) => readonly AnimatedMark[]): () => void;
  lineFormats(owner: string): { set(formats: readonly LineFormat[]): void; clear(): void };
  widgets(owner: string): { set(blocks: readonly BlockWidgetSpec[], eol?: readonly EolWidgetSpec[]): void; clear(): void };
  requestFrame(): void; setActive(active: boolean): void;
  coordsAtPos(pos: number): Rect | null; lineTop(line: number): number;
  readonly viewport: PluginViewport; readonly theme: { palette: Palette; tokens: Readonly<Record<string, Rgba>> };
  reportError(error: unknown): void;
  command(id: string, run: CommandHandler): () => void; runCommand(id: string, args?: unknown): boolean;
  keymap(bindings: readonly KeyBindingSpec[], precedence?: 'highest' | 'default'): () => void;
  on<K extends keyof EditorEventMap>(type: K, listener: (event: EditorEventMap[K]) => boolean | void): () => void;
  renderLayer(spec: RenderLayerSpec): () => void; lineHeight(line: number): number;
}
export interface EmakiPlugin { name: string; attach(host: PluginHost): PluginInstance | void }

export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue };
export interface RichInlineStyle { fontFamily?: string; fontSize?: number; fontWeight?: number | 'normal' | 'bold'; fontStyle?: 'normal' | 'italic'; color?: Rgba; highlight?: Rgba; underline?: { color?: Rgba }; strike?: { color?: Rgba }; baselineShift?: number }
export interface RichBlockLayout { text?: RichInlineStyle; align?: 'left' | 'center' | 'right' | 'justify'; indent?: number; spaceBefore?: number; spaceAfter?: number; lineSpacing?: number; background?: Rgba }
export interface RichStyleSpan { from: number; to: number; style: RichInlineStyle }
export interface RichElementInput { id: number; type: string; pos: number; display: 'inline' | 'block'; measure(maxWidth: number): { width: number; height: number; ascent: number } }
export interface RichLineInput { block: RichBlockLayout | null; spans: readonly RichStyleSpan[]; elements: readonly RichElementInput[] }
export interface RichMarker { line: number; text: string; style?: RichInlineStyle }
export interface RichElementContent { type: string; pos: number; value: JsonValue; content: WidgetContent; interactive: boolean; label?: string }
export type ElementEdges = (from: number, to: number) => readonly number[];
export interface LineStyler {
  line(line: number, doc: Text): RichLineInput; block(line: number, doc: Text): RichBlockLayout | null;
  markers(fromLine: number, toLine: number, doc: Text): readonly RichMarker[]; elementContent(id: number): RichElementContent | null;
}
export interface RichBridge {
  readonly state: EditorState; dispatch(spec: TransactionSpec): void; onTransaction(cb: (tr: Transaction) => void): () => void;
  resetHistory(): void; compositionRange(): Range | null; requestFrame(): void; setStyler(styler: LineStyler | null): void;
  setElementEdges(fn: ElementEdges | null): void; invalidateLines(fromLine: number, toLine: number): void;
  readOnly<T>(fn: () => T): T; reportError(error: unknown): void;
}
export interface RichAttachment { readonly extension: Extension; readonly wrap: boolean | number; attach(bridge: RichBridge): void; flushInvalidations(doc: Text): void; detach(): void }
export interface CommandContext { readonly state: EditorState; dispatch(spec: TransactionSpec): void; focus(): void }
export type CommandHandler = (ctx: CommandContext, args?: unknown) => boolean;
export interface KeyBindingSpec { key: string; command: string; args?: unknown }
export interface ElementHit { id: number; type: string; pos: number; value: JsonValue; box: { left: number; top: number; width: number; height: number }; x: number; y: number }
export interface PointerHit { event: MouseEvent; pos: number | null; side: -1 | 1; element?: ElementHit }
export interface EditorEventMap { pointerdown: PointerHit; dblclick: PointerHit; contextmenu: PointerHit; focus: Record<string, never>; blur: Record<string, never> }
export interface RenderLayerInfo { width: number; height: number; dpr: number; frameMs: number; scrollTop: number; scrollLeft: number; gutter: number; contentHeight: number; fromLine: number; toLine: number; lineTop(line: number): number; lineHeight(line: number): number }
export interface RenderLayerSpec { draw(ctx: CanvasRenderingContext2D, info: RenderLayerInfo): boolean | void; version?(): unknown }
