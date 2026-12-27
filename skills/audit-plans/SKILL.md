---
name: audit-plans
description: "Audit spec-workflow plans after PRs merge: verify each against its default branch, write artifacts.md, mark completed and archive, with your confirmation."
user-invocable: true
allowed-tools: Write Edit Read Glob Grep Bash AskUserQuestion Agent Skill
---

# Audit Plans — Verify, Document, and Archive Plans

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)
**Archive folder:** `${ARCHIVE_DIR}` (= `${PLAN_ROOT}/completed-plans`)

You are auditing all plans in the plan root. The goal is to find plans that are actually completed (PRs merged to their repo's default branch), confirm with the user, write delivery artifacts, and archive them.

## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## GitHub CLI and Default Branch

This skill uses the GitHub CLI. If `gh auth status` fails, tell the user to install and log in to `gh`, and fall back to `git log` evidence only.

"Default branch" below always means each repo's real default branch, never an assumed `main` or `master`. Detect it per repo, first that works:

1. `gh repo view --json defaultBranchRef -q .defaultBranchRef.name` (run in the repo)
2. `git -C {repo} symbolic-ref --short refs/remotes/origin/HEAD`, with `origin/` stripped
3. whichever of `main`, `master`, `develop` or `trunk` exists (`git -C {repo} rev-parse --verify -q {name}`)

## Step 1: Discover All Plans

1. Use Glob to find all `task_plan.md` files: `${PLANS_DIR}/*/task_plan.md`
2. If none found, tell the user "No plans found." and stop.
3. Read the first 15 lines of each to extract:
   - `plan:` — plan name
   - `author:` — who created the plan (`unknown` if missing)
   - `status:` — current status (completed, active, paused, etc.)
   - `repo:` — primary repository path
   - `related_repos:` — additional repos (if present)
   - `updated:` — last updated date
   - `workspace:` — worktree path, if the plan used one
4. Also check if each plan folder already has an `artifacts.md` file (Glob: `{plan_folder}/artifacts.md`).
5. Glob `${PLANS_DIR}/*/spec.md` for folders with **no** `task_plan.md`. These are spec-only plans: read `plan:`, `author:`, `status:` and `updated:` from spec.md.

Categorize every plan into one of these buckets:
- **already-audited**: `status: completed` AND `artifacts.md` exists → nothing to verify; offer it for archiving in Step 6
- **needs-artifacts**: `status: completed` BUT no `artifacts.md`. `/spec-workflow:implement-plan` sets `completed` when the build finishes, not when the PR merges, so verify the merge exactly like an audit-candidate
- **audit-candidate**: any other status (`active`, `paused`, `in_progress`, or missing) → needs full audit
- **spec-only**: a spec.md with no task_plan.md. Never built, so there is no PR to find. List it as `stale spec` when `updated:` is more than 30 days ago, otherwise `spec in progress`. Report only: never archive, delete or change it. Suggest `/spec-workflow:decompose --plan {slug}` for an approved spec, or deleting the folder by hand if it is abandoned.

Several plans can be in progress at once, so there is no single active plan to skip. The audit protects in-progress work through evidence instead: a plan is only offered for completion when its PR is verified merged to the default branch, and every status change needs the user's confirmation. Plans still being built come back as `in progress` and are left untouched.

Present a summary table to the user:
```
| Plan | Author | Status | Has artifacts.md | Action |
|------|--------|--------|-------------------|--------|
| ... | ... | completed | Yes | Offer to archive |
| ... | ... | completed | No | Built — verify the merge |
| ... | ... | active | — | Audit for completion |
| ... | ... | paused | — | Audit for completion |
| ... | ... | spec (draft) | — | Stale spec — review manually |
```

If there are no audit-candidates and no needs-artifacts plans, list any spec-only plans. Then go to Step 6 if there are already-audited plans to archive; otherwise say "All plans are up to date. Nothing to audit." and stop.

## Step 2: Verify Merges via Parallel Agents

For each **audit-candidate** and **needs-artifacts** plan, dispatch an Agent (`subagent_type: "general-purpose"`, `model: "sonnet"`) with the prompt below. Group plans by repo when possible, and run `git -C {repo} fetch origin` once per repo first, so a stale local branch doesn't hide a merge.

**Agent prompt template:**
```
Check whether this spec-workflow plan has been delivered: built, and merged to the default branch. Do not edit any file.

Plan folder: {plan_folder_path}
Plan slug: {folder name}
Repo: {repo_path}
Default branch: {detected default branch, or "unknown"}
Related repos: {related_repos or "none"}

1. Read task_plan.md in full. Count the phases and the completed ones. Take the branch name from the "Workspace:" lines in progress.md; it is usually the plan slug. If task_plan.md has a "## Delivery" section, start from the PRs it names, but verify them the same way.
2. Check that the repo exists locally. If not, report "repo unavailable" and stop.
3. Find merged PRs, running gh inside the repo. Try the branch first:
   gh pr list --state merged --head {branch} --json number,title,url,mergedAt,baseRefName,mergeCommit
   Only if that is empty, search by keyword:
   gh pr list --state merged --search "{search terms}" --limit 10 --json number,title,url,mergedAt,baseRefName,mergeCommit
   A keyword hit counts only if its title or changed files match what the plan built.
4. Verify each PR: state MERGED and baseRefName equal to the default branch.
   If no PR is found, or gh is unavailable, take the plan's commit hashes from progress.md and run:
   git merge-base --is-ancestor {hash} origin/{default branch}
   If none are recorded, use: git log origin/{default branch} --oneline --grep="{keyword}"
   If the plan's last commit is on the default branch, the merge is verified: report "PR: none (direct commits)".
   If gh is unavailable and the hashes are not ancestors, it may be a squash or rebase merge. Run:
   git log origin/{default branch} --oneline -- {files the plan's commits added or changed}
   If a commit newer than the plan's first commit touches the same files, report "Unable to verify — possible squash merge {hash}"; otherwise report No.
   If {branch} still exists locally or on origin and is not the default branch, also run:
   git log --oneline origin/{default branch}..{branch}
   A commit there that is newer than the merge, or than the last commit in progress.md, is undelivered work: report "Merge verified: No — {n} later commits on {branch}".
   Commits found only with --all, or on another branch, are not evidence of a merge.
5. Repeat steps 2-4 for each related repo.

Report in this format:
Plan: {name}
Phases: {completed}/{total}
PR: #{number} — {title} — {url}   (one line per PR, or "none")
Merged: {date}
Base branch: {branch}
Merge verified: {Yes — commit {hash} on origin/{default branch} | No — reason | Unable to verify — reason}
Key commits: {hash} {description}, ...
Recommendation: {completed | built, not merged | in progress | paused | abandoned}
Reasoning: {one line}

Use "built, not merged" when every phase is complete but the merge is not verified. Use "in progress" when phases are incomplete and there is recent work (commits or an open PR). Use "completed" only when the merge is verified.
```

## Step 3: Present Findings and Confirm Completions

After all agents return, present the results to the user:

```
## Audit Results

| Plan | Phases | PR | Merged | Verified on default branch | Recommendation |
|------|--------|----|--------|-------------------|----------------|
| ... | 7/7 | #158 | 2026-04-13 | Yes | completed |
| ... | 4/4 | #161 (open) | — | No | built, not merged |
| ... | 2/5 | none | — | — | in progress |
```

For plans recommended as **completed** with verified merges, use AskUserQuestion (multiSelect) to confirm. This is the one confirmation for status changes: Steps 4 and 5 act only on the plans selected here and do not ask again.
- Question: "These plans have PRs verified merged to their default branch. Which ones should be marked completed?"
- AskUserQuestion takes 2-4 options. With one plan, offer "Yes" and "No". With more than four, print a numbered list and ask the user to reply with the numbers.
- Options: one per plan, labeled as `{plan name} ({author}) — PR #{number} merged to {branch} {date}` (or `direct commits, {hash}` when there is no PR)

Plans where the PR is NOT verified on the default branch: flag as "PR not on default branch — review manually" and do NOT include in the confirmation list.

Plans whose merge could not be checked at all ("Unable to verify", for example because the repo is not on this machine): list them separately. If the user says one is done, treat it as confirmed and record that in artifacts.md as shown in Step 4.

Plans the user doesn't select stay as-is: no artifacts.md, no status change.

## Step 4: Write artifacts.md

For each plan confirmed in Step 3, and no others:

Create `artifacts.md` in the plan folder:

```markdown
---
plan: "{plan name}"
author: "{author from task_plan.md, or empty}"
type: artifacts
created: {today's date YYYY-MM-DD}
tags:
  - plan
  - artifacts
---

# Delivery Artifacts

| Item | Details |
|------|---------|
| PR | [#{number} — {title}]({url}) |
| Merged | {YYYY-MM-DD} |
| Base branch | {default branch} |
| Merge verified | {Yes — commit {hash} found on default branch \| No — confirmed manually by the user on {today}} |
| Key commits | `{hash}` {description} |
| | `{hash}` {description} |
```

If the plan has multiple PRs, list them all in the table.

**Migration:** If the plan's task_plan.md already contains a `## Delivery` section:
1. Extract the data from it into the new artifacts.md
2. Remove the `## Delivery` section from task_plan.md (use Edit to delete it)

## Step 5: Update Plan Statuses

For each plan the user confirmed in Step 3 (and no others):
- Read task_plan.md
- Update frontmatter: `status: completed` and `updated: {today}`

Plans where the merge was NOT verified were never offered; list them as "Skipped — PR not verified on default branch. Review manually."

## Step 6: Archive Completed Plans

After all artifacts are written and statuses updated:

1. Collect the plans that have `status: completed` **and** an `artifacts.md` (newly confirmed or audited earlier). List completed plans without one as "built, PR not merged yet" and leave them in place.
2. **Leftover worktrees.** For each of these plans with a `workspace:` path that still exists and differs from `repo:`, check it with `git -C {workspace} status --porcelain --ignored`. A worktree is clean when only ignored files (`!!`) are listed. Skip any plan whose artifacts.md says the merge was not verified. Ask once with AskUserQuestion (multiSelect), listing only the clean ones: "Remove these worktrees? Their branches are merged." Removing one also deletes its ignored files, so name any that are not dependencies or build output (such as `.env*` or `*.db`) in that option's description. On yes, run `git -C {repo} worktree remove {workspace}` for each selected one; never pass `--force` and never delete the branch. List worktrees with uncommitted changes as "kept — has uncommitted changes". Also delete a leftover `{plan_folder}/.caffeinate.pid`.
3. Present the list and use AskUserQuestion: "Move these completed plans to `${ARCHIVE_DIR}/`?"
   - Options: "Yes, move all", "Let me pick which ones", "No, keep them in plans/"
4. If "Let me pick": ask which ones, with the same 2-4 option limit as Step 3.
5. If confirmed:
   - `mkdir -p "${ARCHIVE_DIR}"`
   - If `${ARCHIVE_DIR}/{folder_name}` already exists, use `{folder_name}-{today}` as the target (then `-2`, `-3`) and say so. Never move a plan into or over an existing folder.
   - `mv "{plan_folder}" "${ARCHIVE_DIR}/{target}"`
6. Archived plans stay part of plan memory: their spec, findings and lessons are what later plans learn from. If `SPEC_WORKFLOW_RAG` is not `none` and that server is connected with a `refresh_index` tool, call it once so the moved paths are indexed. A failure is reported, never fatal. Remind the user that their plan memory server must index `${ARCHIVE_DIR}` as well as `${PLANS_DIR}` (see the README's plan memory API).
7. Report what was moved and which worktrees were removed.

## Edge Cases

- **Repo doesn't exist locally**: report "repo unavailable — unable to verify merge" (see Step 3 for manual confirmation).
- **No PRs or commits found**: say so and recommend "paused" or "abandoned", or "built, not merged" when every phase is complete.
- **Default branch can't be detected** by any method in "GitHub CLI and Default Branch": report "default branch unknown — unable to verify merge" and do not recommend completed.

## Guidelines

- Always verify against the actual default branch — never trust plan status alone.
- User confirmation is required at three points, each asked once: (1) which plans to mark completed (Step 3), (2) which worktrees to remove (Step 6), (3) which plans to archive (Step 6).
- Absolute paths everywhere — no relative paths.
- Today's date for all timestamps: use the current date at runtime.
