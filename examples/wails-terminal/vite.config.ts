import { defineConfig } from 'vite';
const repoRoot = new URL('../..', import.meta.url).pathname;
export default defineConfig({
  base: './', clearScreen: false,
  server: { port: 1422, strictPort: true, fs: { allow: [repoRoot] } },
  resolve: { alias: [{ find: /^emaki\/term$/, replacement: repoRoot + 'src/term/index.ts' }], dedupe: ['@codemirror/state', '@codemirror/commands'] },
  build: { target: 'es2022', outDir: 'dist', emptyOutDir: true },
});
