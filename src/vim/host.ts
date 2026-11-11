import type { ChangeSet, EditorState, TransactionSpec } from '@codemirror/state';
import type { Mark, ModalKeyInput, PluginViewport, Range, Rect } from '../types';
import type { CompiledKeymap } from './keymap-schema';
import type { VimKey } from './types';

export type VimMode = 'normal' | 'insert' | 'replace' | 'visual' | 'visual-line' | 'visual-block' | 'operator-pending';
export type VimPromptKind = ':' | '/' | '?';
export interface VimExCommand { name: string; args: string; bang: boolean; line: string }
export interface VimEngineOptions {
  ex?: (command: VimExCommand) => boolean;
  clipboard?: { read(): string | Promise<string>; write(text: string): void };
  timer?: (ms: number, cb: () => void) => () => void;
  keymap?: unknown; preset?: string;
}
export interface VimHost {
  readonly state: EditorState; dispatch(spec: TransactionSpec): void; undo(): boolean; redo(): boolean;
  readonly scrollTop: number; scrollTo(target: { top: number } | { pos: number }): void;
  lineTop(line: number): number; lineAtHeight(y: number): number;
  readonly viewport: PluginViewport; coordsAtPos(pos: number): Rect | null;
  marks(owner: string): { set(marks: readonly Mark[]): void; clear(): void };
}
export interface VimController {
  setKeymap(keymap: CompiledKeymap | null): void;
  readonly cmdline: ReadonlyMap<VimKey, VimKey>;
  handleKey(input: ModalKeyInput): boolean; allowsTextInput(): boolean; overwriteRange(text: string): Range | null;
  noteCompositionDiscarded(): void; flushPendingInput(): void;
  noteUpdate(update: { state: EditorState; changes: ChangeSet; docChanged: boolean; selectionSet: boolean }): void;
  readonly mode: VimMode; readonly pending: string; readonly message: string | null;
  readonly prompt: { kind: VimPromptKind; initial: string } | null;
  submitPrompt(text: string): void; cancelPrompt(): void;
  subscribe(cb: () => void): () => void; dispose(): void;
}
