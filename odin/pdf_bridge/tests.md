# Bridge verification

Run from the checkout root with initialized submodules on macOS.

```sh
mise exec -- python -B .riela/workflows/pdf-bridge/test_verify.py
mise exec -- python -B .riela/workflows/pdf-bridge/routes.py
mise exec -- python -B .riela/workflows/pdf-bridge/verify.py --prove
mise exec -- python -B .riela/workflows/pdf-bridge/verify.py
```

The first two commands exercise admission and mocked workflow transitions.
The proof command records the contract only after Lean and Quint succeed.
The final command compares the live contract to that record, checks package
boundaries, runs both build modes and the native consumer under Metal
validation, replays 100 traces and tests the mutation controls. Review the
verification log under the Raven build directory for each checkout.

The source branch passed 46 package cases in each mode and both consumers.
Repeat these checks after changing the Gekko pin. Page and host tests also
cover a real two-page PDF rendered with a crop at both display scales.
The host integration checks pixel regions and native handle balance.
These tests do not certify all providers or replace implementation review.
