# Shared text sprite ownership and admission for Emaki and Bukko

Run from this checkout with sibling Emaki and Bukko repositories.
Build Raven first. Astra designs, Neon reviews both gates, Muse Ember 1.1 implements
and tests on the first run through the launcher. A rejected design goes to
design-revision (gemini-4-neon on antigravity-agent) and then back to the
independent design review.

```sh
sh .riela/workflows/sprite-cache/prepare.sh
python3 -B .riela/workflows/sprite-cache/routes.py
python3 -B ../emaki/scripts/riela_terra.py sprite-cache
```
