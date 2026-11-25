declare global { interface Window { __wailsEditorMock: {
  files: Map<string, string>; nextOpen: string | null; nextSave: string | null; discard: boolean; confirmOpen: boolean; calls: string[];
  deferWrite: boolean; failWrite: boolean; releaseWrite(): void; text(): string; dispatchIdentity(): void; dirtyAtFocus?: boolean;
  dirty: boolean | null; dirtyCalls: [number, number, boolean][]; titles: string[]; epoch: number;
}; __wailsEditorMockSeed?: { initialPath?: string; files?: Record<string, string> } } }
export function install() {
  const seed = window.__wailsEditorMockSeed;
  const mock: Window['__wailsEditorMock'] = window.__wailsEditorMock = {
    files: new Map(Object.entries(seed?.files ?? {})), nextOpen: null, nextSave: null, discard: true, confirmOpen: true,
    calls: [], deferWrite: false, failWrite: false, releaseWrite() {}, text: () => '', dispatchIdentity() {},
    dirty: null, dirtyCalls: [], titles: [], epoch: 0,
  };
  let acceptedSeq = 0;
  window.go = { main: { App: {
    async InitialPath() { mock.calls.push('InitialPath'); return seed?.initialPath ?? ''; },
    async PickOpenPath() { mock.calls.push('PickOpenPath'); return mock.nextOpen ?? ''; },
    async PickSavePath(_suggested: string) { mock.calls.push('PickSavePath'); return mock.nextSave ?? ''; },
    async ConfirmOpenPath(p: string) { mock.calls.push('ConfirmOpenPath'); return mock.confirmOpen ? p : ''; },
    async ConfirmDiscard() { mock.calls.push('ConfirmDiscard'); return mock.discard; },
    async ReadTextFile(p: string) { mock.calls.push('ReadTextFile'); if (!mock.files.has(p)) throw `file not found: ${p}`; return mock.files.get(p)!; },
    async WriteTextFile(p: string, c: string) {
      mock.calls.push('WriteTextFile'); if (mock.failWrite) throw `write failed: ${p}: mock`;
      if (mock.deferWrite) return new Promise<void>(resolve => { mock.releaseWrite = () => { mock.files.set(p, c); resolve(); }; });
      mock.files.set(p, c);
    },
    async StartDirtySession() {
      mock.calls.push('StartDirtySession'); const key = 'emaki-wails-editor.mock.dirtyEpoch';
      mock.epoch = Number(sessionStorage.getItem(key) ?? '0') + 1; sessionStorage.setItem(key, String(mock.epoch));
      acceptedSeq = 0; mock.dirty = null; return mock.epoch;
    },
    async SetDirty(e: number, s: number, d: boolean) { mock.calls.push('SetDirty'); mock.dirtyCalls.push([e, s, d]); if (e === mock.epoch && s > acceptedSeq) { acceptedSeq = s; mock.dirty = d; } },
    async Quit() { mock.calls.push('Quit'); },
  } } };
  window.runtime = { WindowSetTitle(t: string) { mock.titles.push(t); } };
}
export {};
