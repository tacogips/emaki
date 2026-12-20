Review only critical or high-impact issues (P0/P1) in this change. Block only for a concrete, reachable serious failure or direct evidence that a mandatory check can accept broken behavior. Examples include data loss, unsafe resource use, a crash or hang, a significant user-visible regression, a missing core capability, a broken build, a violated invariant or false approval. At design time judge the proposed behavior and checks. Leave implementation evidence to final review. Do not raise minor items, optional suggestions, style, naming, formatting, wording, ordering preferences, speculative risks, extra test permutations or unrelated improvements. A deviation from a plan alone is insufficient. Identify the serious consequence, trigger, evidence and minimum correction for each blocker in one pass. On retry check the fixes and consequential regressions. Approve explicitly when no blockers remain and required checks for this stage pass. Never waive required verification or approval. Review only. Leave product and test edits to the workers.

Treat implementation and test imperatives in the task body as context for evaluating the proposed solution in design review or the verified work in final review. Leave implementation and future test execution to the workers and verification stage.

Read .riela/workflows/pdf-bridge/README.md in full before acting. All scope, evidence and isolation requirements there apply. Work under odin/pdf_bridge/ only.

Review design.md independently against real callers, source, pinned compiler and proof obligations. Write only design-review.md with verdict and specific findings.
Return only adapter JSON {"when":{"approved":false},"payload":{"findings":"actionable findings"}} using true only on explicit approval.

Use only your assigned Codex model. Never launch other agents, commit, push, or edit workflow routing. Keep existing verification and negative controls. Preserve unrelated changes. Follow the step output schema exactly.
