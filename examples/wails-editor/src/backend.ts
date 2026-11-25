declare global {
  interface Window {
    go: { main: { App: {
      InitialPath(): Promise<string>; PickOpenPath(): Promise<string>; PickSavePath(suggested: string): Promise<string>;
      ConfirmOpenPath(path: string): Promise<string>; ConfirmDiscard(): Promise<boolean>;
      ReadTextFile(path: string): Promise<string>; WriteTextFile(path: string, contents: string): Promise<void>;
      StartDirtySession(): Promise<number>; SetDirty(epoch: number, seq: number, dirty: boolean): Promise<void>; Quit(): Promise<void>;
    } } };
    runtime: { WindowSetTitle(title: string): void };
  }
}
export const backend = {
  initialPath: async () => (await window.go.main.App.InitialPath()) || null,
  pickOpenPath: async () => (await window.go.main.App.PickOpenPath()) || null,
  pickSavePath: async (s: string) => (await window.go.main.App.PickSavePath(s)) || null,
  confirmOpenPath: async (p: string) => (await window.go.main.App.ConfirmOpenPath(p)) || null,
  confirmDiscard: () => window.go.main.App.ConfirmDiscard(),
  readTextFile: (p: string) => window.go.main.App.ReadTextFile(p),
  writeTextFile: (p: string, c: string) => window.go.main.App.WriteTextFile(p, c),
  startDirtySession: () => window.go.main.App.StartDirtySession(),
  setDirty: (e: number, s: number, d: boolean) => window.go.main.App.SetDirty(e, s, d),
  quit: () => window.go.main.App.Quit(),
  setTitle: (t: string) => window.runtime.WindowSetTitle(t),
};
