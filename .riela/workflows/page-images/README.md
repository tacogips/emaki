# Image deck and OCR sidecars

Run from Emaki with the pinned toolchain and initialized submodules.

```sh
mise run build:port-raven
sh .riela/workflows/page-images/prepare.sh
python3 -B .riela/workflows/page-images/routes.py
python3 -B scripts/riela_terra.py page-images
```

Astra writes the initial design once, Neon reviews the design, Muse Ember 1.1
implements and tests. A rejected design goes to design-revision (gemini-4-neon
on antigravity-agent) and then back to the independent design review.
The command node runs native tests and the package checks. Neon reviews
the evidence and returns any findings for repair. Inspect the last
session result and require explicit acceptance. The route tests exercise
success, repair after rejection or failed commands, and budget exhaustion.

Direct Riela launches and the wrapper both use Muse Ember 1.1 from the
first implementation and test attempt. For older checkouts with Sonnet
workers, the wrapper prepares a private Ember copy under `.raven`.
The legacy `--watch` option monitors an existing writer. On a confirmed
quota failure it retries once, renewing session-bound approvals as needed.
