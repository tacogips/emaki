# Shared text sprite ownership and admission for Emaki and Bukko

Run from this checkout with sibling Emaki and Bukko repositories.
Build Raven first. Astra designs, Neon reviews both gates, Sonnet implements
and tests. The launcher handles Sonnet usage limits with GPT Terra.

```sh
sh .riela/workflows/sprite-cache/prepare.sh
python3 -B .riela/workflows/sprite-cache/routes.py
python3 -B ../emaki/scripts/riela_terra.py sprite-cache
```
