# Changelog

What changed for people who use the plugin, newest first.

## 0.12.0

- `audit-plans` verifies that a finished plan's PR merged before it records delivery, offers to remove its worktree or archives it. Plans archived under a name that is already taken get a dated folder.
- `implement-plan` recovers from a failed build inside the run instead of through ralph-loop, which could end the run early. ralph-loop is now needed only by `run-qa`.
- `implement-plan` keeps your uncommitted changes out of its commits, works only in the chosen worktree, and no longer marks a plan completed when `--phase` skipped earlier phases.
- `run-qa` reviews everything the branch changed since the default branch, committed or not.
- `spec` and `decompose` keep your progress, findings, author and worktree when re-run on an existing plan.
- Worktree plans are found by the hook and by repo lookup: the saved path no longer contains `..`.
- `audit-plans` notices commits added after the merge and re-verifies plans that were reopened. `setup <path>` asks before it switches the plan root.
- One hook remains, adding the current phase to each prompt. The others had no effect.
- `setup` recognizes disabled plugins and asks for a restart only when one is needed.
- Removed the "metric autoresearch" section from `implement-plan`.
