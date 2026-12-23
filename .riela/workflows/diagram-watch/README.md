# Odin port review loop

Run from the repository root with the reference tree and pinned toolchain prepared.

```sh
sh .riela/workflows/diagram-watch/prepare.sh
riela workflow run diagram-watch --workflow-definition-dir .riela/workflows --output jsonl
python3 -B .riela/workflows/diagram-watch/routes.py
```

The last command runs isolated mock histories for approval, three kinds of
rework, and persistent rejection. Run only one live writer per checkout.
Use `--entry-step verify` after an existing implementation finishes. This
starts with real checks and keeps the earlier design and reports in place.

Astra writes the initial design once. A rejected design goes to design-revision
(gemini-4-neon on antigravity-agent), which edits it and returns it to the
independent design review. Muse Ember 1.1 implements,
tests, and handles failed checks or review findings. The command node saves
the latest result in `.raven/diagram-watch-check.log`. Neon inspects the evidence
and the source. Only explicit approval reaches the terminal step. Require
both a completed run and `rootOutput.accepted == true`. The default execution
budget is Riela's default step limit, including retries, with an eight-hour wall clock limit. On exhaustion, inspect the last log and
review before resuming. Infrastructure failures require separate diagnosis.

The workflow does not publish changes or launch the GUI.
