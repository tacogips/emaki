declare global {
  interface Window {
    go: { main: { App: { TerminalEndpoint(): Promise<string>; Persistent(): Promise<boolean>; SessionCount(): Promise<number>; SelfTest(): Promise<boolean>; Report(stage: string, detail: string): Promise<void> } } };
    runtime: { WindowSetTitle(title: string): void };
  }
}
/** The Go side: where the terminal server listens, and whether sessions outlive the window. */
export const host = {
  endpoint: () => window.go.main.App.TerminalEndpoint(),
  persistent: () => window.go.main.App.Persistent(),
  setTitle: (title: string) => window.runtime.WindowSetTitle(title),
  selfTest: () => window.go.main.App.SelfTest(),
  report: (stage: string, detail: unknown) => window.go.main.App.Report(stage, JSON.stringify(detail)),
};
