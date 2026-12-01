# strippan-05-view-integration progress

## Acceptance criteria (plan)
- Every listed change is present.
- `grep -c "camera.position.round()" view.rs` ≤ 2, leaving only the culling `cam` and `commit_scroll`.
- `insert_hitbox` appears only inside the measuring canvas's prepaint closure.
- `on_mouse_event` registrations are only in `view/pan.rs`, inside a paint closure.
- `StripConfig::default()` behaviour for the wheel is unchanged.
- Both files are under 1000 lines.
- `git diff --exit-code 5dbd45e -- crates/emaki-gpui/src/app.rs` exits 0.

Implementation: view integration and wheel helper. Pre-edit snapshots and intentions are in `tmp/strippan-20261130/strippan-05-view-integration/`.

Final SHA-256: view.rs `94db7351a04ad09927d5ca5e210a77453b190cf4cc7864e5f15defba4413d831`; pan.rs `dddd1e767ceb92e90fbb13c1d44883f50df3684e9948dfd0b00e33bb5d0069e1`; input.rs `879a91ca6c7c9ef42baf26a19608638659b209ae70a903d626ce2d21e1028115`. Initial check failed while pan.rs was being authored; check-3 and final check passed.

## Verification

- `mise run check-gpui`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/check.log`.

```text
[check-gpui] $ cargo check --all-targets -p emaki-gpui
```

- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/carousel_strip/)'`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/nextest.log`.

```text
────────────
 Nextest run ID 0981fb23-ca93-4683-99c9-62c1dcbab49e with nextest profile: default
    Starting 32 tests across 2 binaries (102 tests skipped)
────────────
     Summary [   0.048s] 32 tests run: 32 passed, 102 skipped
```

- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/clippy.log`.

```text

```

- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip/view.rs crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs crates/emaki-gpui/src/kit/carousel_strip/input.rs`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/rustfmt.log`.

```text

```

- `wc -l crates/emaki-gpui/src/kit/carousel_strip/view.rs crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/lines.log`.

```text
     857 crates/emaki-gpui/src/kit/carousel_strip/view.rs
     278 crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs
    1135 total
```

- `mise run build`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/build.log`.

```text
[build] $ cargo build --workspace
```

- `git diff --exit-code 5dbd45e -- crates/emaki-gpui/src/app.rs`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/app-diff.log`.

```text

```

- `mise run verify`: exit 0; log `tmp/strippan-20261130/strippan-05-view-integration/verify.log`.

```text
[verify] $ mise run lint && mise run test
[lint] $ mise run fmt-check && mise run clippy
[fmt-check] $ cargo fmt --all -- --check && RUST_LOG=warn taplo fmt --check Cargo.toml crates/*/Cargo.toml .config/*.toml
[clippy] $ cargo clippy --workspace --all-targets -- -D warnings
[test] $ cargo nextest run --workspace
────────────
 Nextest run ID a0e03020-f008-4f5c-a0bd-05911f01330b with nextest profile: default
    Starting 238 tests across 14 binaries
────────────
     Summary [   3.984s] 238 tests run: 238 passed, 0 skipped
```

STATUS: done — plan implementation and owner-scoped verification complete; integration review and final formal/oracle gates remain downstream.
