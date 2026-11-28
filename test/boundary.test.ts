// @vitest-environment node
import { describe, expect, it } from 'vitest';

interface DirEntry { name: string; isDirectory(): boolean; isFile(): boolean }
interface NodeFs { readdirSync(path: string, options: { withFileTypes: true }): DirEntry[]; readFileSync(path: string, encoding: 'utf8'): string }
interface NodeProcess { cwd(): string }
const processApi = (globalThis as unknown as { process: NodeProcess }).process;
const forbidden = ['solid' + '-js', 'vac' + 'tr', '/' + 'editor/'];
const commonPackages = ['@codemirror/state', '@codemirror/commands'];
const testPackages = [...commonPackages, 'vitest', 'jsdom', 'playwright'];

const importPattern = () => /\b(?:import\s*(?:[^'";]*?\sfrom\s*)?|export\s+[^'";]*?\sfrom\s*|import\s*\(\s*)['"]([^'"]+)['"]/g;

function importsVim(file: string, source: string): string[] {
  if (file.startsWith('src/vim/')) return [];
  const issues: string[] = [];
  for (const match of source.matchAll(importPattern())) {
    const spec = match[1];
    if (!spec.startsWith('.')) continue;
    const parts = file.split('/').slice(0, -1);
    for (const component of spec.split('/')) {
      if (component === '..') parts.pop();
      else if (component !== '.' && component !== '') parts.push(component);
    }
    const path = parts.join('/');
    if (path === 'src/vim' || path.startsWith('src/vim/')) issues.push(`vim import: ${spec}`);
  }
  return issues;
}

function classify(file: string, source: string): string[] {
  const issues: string[] = [];
  for (const text of forbidden) if (source.includes(text)) issues.push(`forbidden text: ${text}`);
  for (const match of source.matchAll(importPattern())) {
    const spec = match[1];
    if (spec.startsWith('.')) {
      const parts = file.split('/').slice(0, -1);
      for (const component of spec.split('/')) {
        if (component === '..') { if (parts.length === 0) { issues.push(`escaping import: ${spec}`); break; } parts.pop(); }
        else if (component !== '.' && component !== '') parts.push(component);
      }
    } else {
      const allowed = file.startsWith('src/') ? commonPackages : file.endsWith('.config.ts') ? [...testPackages, 'vite', 'vitest/config'] : testPackages;
      if (!allowed.includes(spec) && !(spec.startsWith('node:') && !file.startsWith('src/'))) issues.push(`disallowed import: ${spec}`);
    }
  }
  return issues;
}

describe('package boundary', () => {
  it('classifies escaping paths, forbidden text and external packages', () => {
    expect(classify('src/a.ts', "im" + "port x from '../../" + 'editor/src/a' + "' ")).toContain("escaping import: ../../" + 'editor/src/a');
    expect(classify('src/a.ts', "const x = 'solid" + "-js'")).not.toEqual([]);
    expect(classify('src/a.ts', "im" + "port x from '@codemirror/" + "view'")).not.toEqual([]);
    expect(classify('src/a.ts', "im" + "port x from './ok'")).toEqual([]);
  });

  it('classifies vim imports', () => {
    expect(importsVim('src/editor.ts', "import { vim } from './vim/index'")).toEqual(['vim import: ./vim/index']);
    expect(importsVim('src/input/a.ts', "export { vim } from '../vim'")).toEqual(['vim import: ../vim']);
    expect(importsVim('src/a.ts', "import('./vim/index')")).toEqual(['vim import: ./vim/index']);
    expect(importsVim('src/vim/a.ts', "import x from './b'")).toEqual([]);
    expect(importsVim('src/a.ts', "import x from './vimish'")).toEqual([]);
  });

  it('keeps vim out of core', async () => {
    const spec: string = 'node:fs';
    const fs = await import(/* @vite-ignore */ spec) as NodeFs;
    const root = processApi.cwd();
    const violations: string[] = [];
    const walk = (relative: string): void => {
      for (const entry of fs.readdirSync(`${root}/${relative}`, { withFileTypes: true })) {
        const path = `${relative}/${entry.name}`;
        if (entry.isDirectory()) walk(path);
        else if (entry.isFile() && /\.(?:ts|mjs|html)$/.test(entry.name)) {
          for (const issue of importsVim(path, fs.readFileSync(`${root}/${path}`, 'utf8'))) violations.push(`${path}: ${issue}`);
        }
      }
    };
    walk('src');
    expect(violations, violations.join('\n')).toEqual([]);
  });

  it('keeps the package independent', async () => {
    const spec: string = 'node:fs';
    const fs = await import(/* @vite-ignore */ spec) as NodeFs;
    const root = processApi.cwd();
    const violations: string[] = [];
    const walk = (relative: string): void => {
      for (const entry of fs.readdirSync(`${root}/${relative}`, { withFileTypes: true })) {
        if (entry.name === 'node_modules' || entry.name === 'dist') continue;
        const path = relative ? `${relative}/${entry.name}` : entry.name;
        if (path === 'examples/tauri-editor' || path === 'examples/wails-editor' || path === 'examples/wails-terminal') continue; // standalone subproject with its own package.json
        if (entry.isDirectory()) walk(path);
        else if (entry.isFile() && /\.(?:ts|mjs|html)$/.test(entry.name)) {
          for (const issue of classify(path, fs.readFileSync(`${root}/${path}`, 'utf8'))) violations.push(`${path}: ${issue}`);
        }
      }
    };
    walk('');
    expect(violations, violations.join('\n')).toEqual([]);
  });
});

function resolveImport(file: string, spec: string): string {
  const parts = file.split('/').slice(0, -1);
  for (const component of spec.split('/')) {
    if (component === '..') parts.pop();
    else if (component !== '.' && component !== '') parts.push(component);
  }
  return parts.join('/');
}

function nativeCoreIssues(file: string, source: string): string[] {
  const issues: string[] = [];
  if (/tauri|wails/i.test(source)) issues.push('native host reference');
  if (/\bwindow\s*(?:\.\s*(?:go|runtime|__TAURI\w*)\b|\[\s*['"](?:go|runtime)['"])/.test(source)) issues.push('native window binding');
  for (const match of source.matchAll(importPattern())) {
    if (match[1].startsWith('.') && resolveImport(file, match[1]).startsWith('examples/')) issues.push(`example import: ${match[1]}`);
  }
  return issues;
}

const watcher = "server: { watch: { ignored: ['**/tauri-editor/src-tauri/**'] } }";
function rootToolchainIssues(name: string, source: string): string[] {
  const issues: string[] = [];
  const banned = /tauri|wails|cargo|rustup|rustc|\bgo\s+(?:build|run|test|vet|install|mod)\b|mise\s+x/i;
  if (name === 'tsconfig.json') {
    const config = JSON.parse(source);
    const allowed = ['test/fixtures/languages', 'examples/tauri-editor', 'examples/wails-editor', 'examples/wails-terminal'];
    if (!Array.isArray(config.exclude) || config.exclude.some((entry: string) => !allowed.includes(entry))) issues.push('invalid exclude');
    delete config.exclude;
    source = JSON.stringify(config);
  } else if (name === 'vite.config.ts') {
    const occurrences = source.split(watcher).length - 1;
    if (occurrences !== 1) issues.push('watcher count');
    if (occurrences === 1) source = source.replace(watcher, '');
  } else if (name === 'package.json') {
    const pkg = JSON.parse(source);
    for (const section of ['dependencies', 'devDependencies', 'peerDependencies']) {
      if (Object.keys(pkg[section] ?? {}).some(key => /tauri|wails/i.test(key))) issues.push(`native dependency: ${section}`);
    }
  }
  if (banned.test(source)) issues.push('native toolchain reference');
  return issues;
}

function misplacedNativeFile(path: string): string | null {
  if (path === 'test/fixtures/languages/go.go' || path === 'test/fixtures/languages/rust.rs') return null;
  const name = path.split('/').pop() ?? '';
  if ((name.endsWith('.go') || ['go.mod', 'go.sum', 'wails.json'].includes(name)) && !path.startsWith('examples/wails-editor/') && !path.startsWith('examples/wails-terminal/')) return path;
  if ((name.endsWith('.rs') || ['Cargo.toml', 'Cargo.lock', 'tauri.conf.json'].includes(name))
    && !path.startsWith('examples/tauri-editor/src-tauri/')
    && !path.startsWith('crates/')
    && path !== 'Cargo.toml'
    && path !== 'Cargo.lock') return path;
  return null;
}

function nativeExampleImportIssues(example: 'tauri-editor' | 'wails-editor' | 'wails-terminal', file: string, source: string, exportKeys: string[]): string[] {
  const issues: string[] = [];
  for (const match of source.matchAll(importPattern())) {
    const spec = match[1];
    if (spec.startsWith('.')) {
      if (!resolveImport(file, spec).startsWith(`examples/${example}/`)) issues.push(`escaping import: ${spec}`);
    } else if (!exportKeys.some(key => key === './languages/*' ? spec.startsWith('emaki/languages/') : !key.includes('*') && spec === `emaki${key.slice(1)}`)
      && !(example === 'tauri-editor' && (spec === '@tauri-apps/api' || spec.startsWith('@tauri-apps/api/')))) issues.push(`disallowed import: ${spec}`);
  }
  return issues;
}

describe('native toolchain boundary', () => {
  const readFs = async (): Promise<NodeFs> => {
    const spec: string = 'node:fs';
    return await import(/* @vite-ignore */ spec) as NodeFs;
  };
  it('B1: keeps native hosts out of core', async () => {
    const fs = await readFs(); const root = processApi.cwd(); const issues: string[] = [];
    const walk = (dir: string): void => {
      for (const entry of fs.readdirSync(`${root}/${dir}`, { withFileTypes: true })) {
        const path = `${dir}/${entry.name}`;
        if (entry.isDirectory()) walk(path);
        else if (entry.isFile() && path.endsWith('.ts')) issues.push(...nativeCoreIssues(path, fs.readFileSync(`${root}/${path}`, 'utf8')).map(issue => `${path}: ${issue}`));
      }
    };
    walk('src'); expect(issues, issues.join('\n')).toEqual([]);
  });
  it('B2: keeps native toolchains out of root configuration and scripts', async () => {
    const fs = await readFs(); const root = processApi.cwd();
    const files = ['package.json', 'package-lock.json', 'tsconfig.json', 'vite.config.ts', 'vitest.config.ts', ...fs.readdirSync(`${root}/scripts`, { withFileTypes: true }).filter(entry => entry.isFile() && entry.name.endsWith('.mjs')).map(entry => `scripts/${entry.name}`)];
    const issues = files.flatMap(file => rootToolchainIssues(file, fs.readFileSync(`${root}/${file}`, 'utf8')).map(issue => `${file}: ${issue}`));
    expect(issues, issues.join('\n')).toEqual([]);
  });
  it('B3: confines native files to their examples', async () => {
    const fs = await readFs(); const root = processApi.cwd(); const issues: string[] = [];
    const walk = (dir: string): void => {
      for (const entry of fs.readdirSync(dir ? `${root}/${dir}` : root, { withFileTypes: true })) {
        const path = dir ? `${dir}/${entry.name}` : entry.name;
        // These ignored build outputs are inside their permitted roots and may change concurrently.
        if (['.git', '.mise', 'node_modules', 'dist', 'target'].includes(entry.name) || ['tmp', 'examples/wails-editor/build', 'examples/wails-terminal/build', 'examples/tauri-editor/src-tauri/target'].includes(path)) continue;
        if (entry.isDirectory()) walk(path);
        else if (entry.isFile()) { const issue = misplacedNativeFile(path); if (issue) issues.push(issue); }
      }
    };
    walk(''); expect(issues, issues.join('\n')).toEqual([]);
  });
  it('B4: uses public imports in native examples', async () => {
    const fs = await readFs(); const root = processApi.cwd(); const issues: string[] = [];
    const keys = Object.keys(JSON.parse(fs.readFileSync(`${root}/package.json`, 'utf8')).exports);
    for (const example of ['tauri-editor', 'wails-editor', 'wails-terminal'] as const) {
      const walk = (dir: string): void => {
        for (const entry of fs.readdirSync(`${root}/${dir}`, { withFileTypes: true })) {
          const path = `${dir}/${entry.name}`;
          if (entry.isDirectory()) walk(path);
          else if (entry.isFile() && path.endsWith('.ts')) issues.push(...nativeExampleImportIssues(example, path, fs.readFileSync(`${root}/${path}`, 'utf8'), keys).map(issue => `${path}: ${issue}`));
        }
      };
      walk(`examples/${example}/src`);
    }
    expect(issues, issues.join('\n')).toEqual([]);
  });
  it('B5: detects synthetic boundary violations without false positives', async () => {
    const fs = await readFs(); const root = processApi.cwd();
    const tsconfig = fs.readFileSync(`${root}/tsconfig.json`, 'utf8'); const vite = fs.readFileSync(`${root}/vite.config.ts`, 'utf8');
    for (const source of ['"@tauri-apps/api"', 'window.go.main', 'wails', "import x from '../examples/x'"]) expect(nativeCoreIssues('src/a.ts', source)).not.toEqual([]);
    for (const source of ["const cargoLockName = 'Cargo.lock'", '{ id: "go", aliases: ["golang"] }']) expect(nativeCoreIssues('src/a.ts', source)).toEqual([]);
    expect(rootToolchainIssues('tsconfig.json', tsconfig)).toEqual([]);
    expect(rootToolchainIssues('vite.config.ts', vite)).toEqual([]);
    for (const script of ['npm --prefix examples/wails-editor run build', 'npm --prefix examples/tauri-editor run build', 'node examples/tauri-editor/scripts/smoke.mjs']) expect(rootToolchainIssues('package.json', JSON.stringify({ scripts: { build: script } }))).not.toEqual([]);
    expect(rootToolchainIssues('tsconfig.json', JSON.stringify({ include: ['examples/wails-editor'], exclude: [] }))).not.toEqual([]);
    expect(rootToolchainIssues('tsconfig.json', JSON.stringify({ exclude: ['examples/other'] }))).not.toEqual([]);
    expect(rootToolchainIssues('vite.config.ts', vite + "\nconst input = 'examples/wails-editor/index.html';")).not.toEqual([]);
    expect(rootToolchainIssues('vite.config.ts', vite + watcher)).not.toEqual([]);
    expect(rootToolchainIssues('vite.config.ts', vite.replace(watcher, '') + "\nconst x = { ignored: ['**/tauri-editor/src-tauri/**'] };\nnew URL('./examples/' + x.ignored[0].split('/')[1] + '/index.html', import.meta.url).pathname;")).not.toEqual([]);
    expect(rootToolchainIssues('scripts/a.mjs', 'invoke cargo build')).not.toEqual([]);
    expect(rootToolchainIssues('package.json', JSON.stringify({ devDependencies: { '@tauri-apps/cli': '1' } }))).not.toEqual([]);
    expect(misplacedNativeFile('src/x.go')).not.toBeNull();
    expect(misplacedNativeFile('examples/wails-editor/app.go')).toBeNull();
    expect(misplacedNativeFile('examples/wails-terminal/session.go')).toBeNull();
    expect(misplacedNativeFile('test/fixtures/languages/rust.rs')).toBeNull();
    expect(misplacedNativeFile('examples/tauri-editor/src-tauri/src/lib.rs')).toBeNull();
    expect(misplacedNativeFile('examples/wails-editor/x.rs')).not.toBeNull();
    const file = 'examples/wails-editor/src/main.ts'; const keys = ['.', './vim', './languages/*'];
    const check = (example: 'tauri-editor' | 'wails-editor', spec: string): string[] => nativeExampleImportIssues(example, file, `im` + `port x from '${spec}'`, keys);
    expect(check('wails-editor', '../../src/index.ts')).not.toEqual([]);
    expect(check('wails-editor', 'emaki/vim')).toEqual([]);
    expect(check('wails-editor', 'emaki/internal')).not.toEqual([]);
    expect(check('tauri-editor', '@tauri-apps/api/core')).toEqual([]);
    expect(check('wails-editor', '@tauri-apps/api/core')).not.toEqual([]);
    expect(check('wails-editor', './backend')).toEqual([]);
  });
});
