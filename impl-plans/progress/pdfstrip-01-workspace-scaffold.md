# pdfstrip-01-workspace-scaffold progress

## Acceptance Criteria
1. `mise run check-all` exits 0, and `Cargo.lock` contains `name = "hayro"` with version `0.9.0`.
2. `mise run clippy` exits 0 (stubs only).
3. `rg -n 'hayro|serde' crates/emaki-core/Cargo.toml crates/emaki-page-core/Cargo.toml` prints nothing.
4. `mise run fmt-check` exits 0.
5. Every path listed in writePaths exists.
6. `rg -n '^image' crates/emaki-pdf-gpui/Cargo.toml` prints `image.workspace = true`, and `rg -n 'emaki-gpui|hayro' crates/emaki-pdf-gpui/Cargo.toml` prints nothing.


## Implementation
- Scaffold aligned with design-pdf-viewer §§2, 7 and design-carousel-strip §3.

## Verification

- `check-all`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/check-all.log`.
```
   |
12 | gpui.workspace = true
   | ^^^^
   |
help: consider removing the dependency on `gpui`
warning: unused dependency `emaki-page-core`
  --> crates/emaki-pdf-hayro/Cargo.toml:11:1
   |
11 | emaki-page-core.workspace = true
   | ^^^^^^^^^^^^^^^
   |
   = note: `cargo::unused_dependencies` is set to `warn` by default
help: consider removing the dependency on `emaki-page-core`
warning: unused dependency `hayro`
  --> crates/emaki-pdf-hayro/Cargo.toml:12:1
   |
12 | hayro.workspace = true
   | ^^^^^
   |
help: consider removing the dependency on `hayro`
```

- `clippy`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/clippy.log`.
```
   |
12 | gpui.workspace = true
   | ^^^^
   |
help: consider removing the dependency on `gpui`
warning: unused dependency `emaki-page-core`
  --> crates/emaki-pdf-hayro/Cargo.toml:11:1
   |
11 | emaki-page-core.workspace = true
   | ^^^^^^^^^^^^^^^
   |
   = note: `cargo::unused_dependencies` is set to `warn` by default
help: consider removing the dependency on `emaki-page-core`
warning: unused dependency `hayro`
  --> crates/emaki-pdf-hayro/Cargo.toml:12:1
   |
12 | hayro.workspace = true
   | ^^^^^
   |
help: consider removing the dependency on `hayro`
```

- `fmt-check`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/fmt-check.log`.
```
[fmt-check] $ cargo fmt --all -- --check && RUST_LOG=warn taplo fmt --check Cargo.toml crates/*/Cargo.toml .config/*.toml
```

- `hayro`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/hayro.log`.
```
2405:name = "hayro"
2406-version = "0.9.0"
```

- `image`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/image.log`.
```
13:image.workspace = true
```

- `pdf-deps`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/pdf-deps.log`.
```

```

- `core-deps`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/core-deps.log`.
```

```

- `paths`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/paths.log`.
```
32 paths checked; missing: []
```

- `verify`: exit 0; log `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/verify.log`.
```
warning: unused dependency `emaki-page-core`
  --> crates/emaki-pdf-hayro/Cargo.toml:11:1
   |
11 | emaki-page-core.workspace = true
   | ^^^^^^^^^^^^^^^
   |
   = note: `cargo::unused_dependencies` is set to `warn` by default
help: consider removing the dependency on `emaki-page-core`
warning: unused dependency `hayro`
  --> crates/emaki-pdf-hayro/Cargo.toml:12:1
   |
12 | hayro.workspace = true
   | ^^^^^
   |
help: consider removing the dependency on `hayro`
────────────
 Nextest run ID 2ec2edbd-28e5-4b74-892b-7c1234107bb0 with nextest profile: default
    Starting 154 tests across 8 binaries
────────────
     Summary [   0.169s] 154 tests run: 154 passed, 0 skipped
```

## Hashes

Pre- and post-edit hashes and intentions are preserved in `tmp/pdfstrip-20261130/pdfstrip-01-workspace-scaffold/hashes.txt` and `intent-*.txt`; formatter and lockfile preimages are in `format-lock-intent-*.txt`.

STATUS: done — scaffold implementation and assigned checks complete; review and integration acceptance are downstream.
