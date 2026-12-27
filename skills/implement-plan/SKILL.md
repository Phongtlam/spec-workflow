---
name: implement-plan
description: Execute phases from a spec-workflow plan. Delegates BUILD to a build agent (Sonnet), runs 3-axis parallel REVIEW, handles quality gates, visual comparison, and error recovery. Requires /spec-workflow:spec + /spec-workflow:decompose to have been run first.
argument-hint: "[--plan <plan_name>] [--phase <phase_number>] [--figma <figma_url>] [--max-iterations <n>] [--max-quality-iterations <n>] [--quality-threshold <n>] [context...]"
user-invocable: true
allowed-tools: Write Edit Read Glob Grep Bash AskUserQuestion Skill Agent
hooks:
  UserPromptSubmit:
    - hooks:
        - type: command
          command: "S=\"$CLAUDE_PLUGIN_ROOT/scripts/plan-hook.sh\"; [ -f \"$S\" ] || S=$(ls \"${CLAUDE_CONFIG_DIR:-$HOME/.claude}\"/plugins/cache/*/spec-workflow/*/scripts/plan-hook.sh 2>/dev/null | sort -V | tail -1); [ -f \"$S\" ] && sh \"$S\"; true"
---

# Implementation Plan — Execute Phases with Build Agent

**Plan root:** `${PLAN_ROOT}` (from the `SPEC_WORKFLOW_ROOT` environment variable — required, see Root Resolution)
**Plans folder:** `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`)

**Architecture**: Orchestrator delegates BUILD to the `spec-workflow:build-agent` subagent (Sonnet), runs 3-axis REVIEW with parallel agents, handles quality gates and recovery inline.


## Root Resolution

Every plan lives under one root folder, set by the `SPEC_WORKFLOW_ROOT` environment variable. Any directory works: a plain folder, a synced folder, or an Obsidian vault. Plans go in `${PLANS_DIR}` (= `${PLAN_ROOT}/plans`).

At the start of the skill, run `echo "$SPEC_WORKFLOW_ROOT"`.

- **Set:** use it as `PLAN_ROOT`. If that directory does not exist, stop with: "`SPEC_WORKFLOW_ROOT` points to `{path}`, which does not exist. Create it, or fix the value in the `env` block of `~/.claude/settings.json`." Create `${PLANS_DIR}` if it is missing.
- **Unset:** the root is required. Never fall back to a default, the working directory, or the repo. Invoke `Skill("spec-workflow:setup")`, which asks for a folder, creates it, and saves it to settings. Continue with the `SPEC_WORKFLOW_ROOT=` path it reports. If the user cancels setup, stop with: "spec-workflow needs a plan root folder. Run `/spec-workflow:setup` when ready."

---

## Plan Resolution

Plans are independent: several can be open at once, in the same repo or different ones. There is no global active-plan pointer — never write one.

1. If `--plan <name>` was given, glob `${PLANS_DIR}/*/` and match the slug (case-insensitive; an exact match wins, else partial match OK).
2. Otherwise, get the current repo (`git rev-parse --show-toplevel`, else the working directory) and find plans whose `task_plan.md` frontmatter has `repo:` or `workspace:` equal to that path and a `status` other than `completed` or `paused`. A paused plan runs only when named with `--plan`.
3. One match → use it. Several → AskUserQuestion listing them (plan name, author, status, updated date). None → stop with: "No plan found for this repo. Run `/spec-workflow:spec` then `/spec-workflow:decompose` first, or pass `--plan <name>`."

Once resolved, `{PLAN_DIR}` is this plan for the rest of the session. Name the plan in summaries so parallel sessions stay distinguishable.

---

## Plan File Protocol

All plan files live at absolute paths under the plan root. NEVER write plan files to the repo.

| File | When to READ | When to WRITE |
|------|-------------|---------------|
| `{PLAN_DIR}/task_plan.md` | Session start + before each slice | After each slice: check off tasks, update status, `updated:` date |
| `{PLAN_DIR}/progress.md` | Session start + after errors | After each slice + errors + session end |
| `{PLAN_DIR}/findings.md` | Session start + before technical decisions | After each slice (if new discoveries) |
| `{PLAN_DIR}/spec.md` | Session start (if exists) | Rarely — only if spec boundaries change |
| `{PLAN_DIR}/lessons.md` | Session start (if exists) + Step 6.5 dedup | Step 6.5, after each phase (only when there is a lesson) |

## Plan RAG Policy

Plan memory comes from the MCP server named by `SPEC_WORKFLOW_RAG`. Run `echo "$SPEC_WORKFLOW_RAG"` once, call the result `{rag}`:

- **Unset:** `{rag}` is `obsidian-plan-rag`, the default.
- **`none`:** plan memory is off. Skip this policy and every plan RAG step below without logging anything.
- **Any other value:** that server name.

The server must provide the plan memory API documented in the README: `similar_plans` is required; `repo_memory`, `search_knowledge`, `get_plan_context`, `refresh_index` and `index_status` are optional. Its tools appear as `mcp__…{rag}__<tool>`. Read each tool's schema for its argument names, and skip any optional tool the server does not provide. Results cite `filePath`, `sourceLineStart` and `sourceLineEnd`.

- **`{rag}` is connected and has `similar_plans`:** use it as described below.
- **Default, not connected:** log "Plan RAG unavailable, skipping" and continue.
- **Set explicitly, but not connected or missing `similar_plans`:** tell the user once: "Plan RAG server `{rag}` (from `SPEC_WORKFLOW_RAG`) is not connected or does not provide `similar_plans`. Connect it, or run `/spec-workflow:setup` to choose another server or `none`." Log it and continue without plan memory. Never use a different server instead.

A failed RAG call never blocks the workflow: log it and continue.

Use it opportunistically at phase start. Prefer compact queries and never pass raw, large retrieval dumps to build agents.

Default retrievals:
- Call `refresh_index` or `index_status` when plan files were just updated.
- Call `repo_memory` with the repo path/basename and phase topics to recover prior gotchas, testing patterns, blockers, and reusable implementation notes.
- Call `similar_plans` with the phase goal and acceptance criteria when the work has a recognizable prior pattern.
- Call `search_knowledge`, if the server provides it, with the phase topics to find related notes and docs outside the plans.
- Call `get_plan_context` only for a specific plan that appears highly relevant.

Add only the useful citations to the phase context using `{filePath}:{sourceLineStart}-{sourceLineEnd}`. Log any "unavailable" message in the phase journal. Do not duplicate database/search logic inside the skill.

---

## Step 0: Initialize

Parse `$ARGUMENTS` for flags:

| Flag | Default | Purpose |
|------|---------|---------|
| `--plan <name>` | Plan matching the current repo | Plan slug (partial match OK) |
| `--phase <N>` | All incomplete phases | Specific phase number |
| `--figma <url>` | Auto-detect from findings.md | Figma design URL for visual comparison |
| `--max-iterations <N>` | `10` | Max recovery attempts when a build agent fails (see Step 3.5) |
| `--max-quality-iterations <N>` | `2` | Max rework loop-backs per phase (see Step 3.6) |
| `--quality-threshold <N>` | `10` | Minimum score out of 12 for phase completion |

Remaining text = additional context for the Spec step.

### 0a. Resolve the plan

1. Resolve the plan per **Plan Resolution** above, matching on `task_plan.md`.
2. **Read ALL plan files** — task_plan.md, findings.md, progress.md, spec.md and lessons.md (if they exist). Log brief summary. Pass any lesson from lessons.md whose **Next time** applies to the coming slices to the build agent, the same way as plan memory citations. Lessons from other plans come from Step 0b.3. Lessons are context, not authority: spec.md, the repo's CLAUDE.md and current code win when they conflict.
3. **Check the spec.** If spec.md is `status: draft`, stop with: "The spec is in draft. Run `/spec-workflow:spec {slug}` and choose Continue to approve it, then `/spec-workflow:decompose --plan {slug}`."

### 0b. Extract repo and configuration

1. **Repo path**: From `repo:` frontmatter. Verify it exists. Also read `related_repos:` for context.
2. **Detect tooling in one pass**. First read the repo's `CLAUDE.md` (and `AGENTS.md`, `CONTRIBUTING.md` if present): commands documented there win over anything inferred below. Then glob the repo root for build files and derive the package manager, test, lint and typecheck commands:

   | Build file | Package manager | Test | Lint / typecheck |
   |---|---|---|---|
   | `pnpm-lock.yaml`, `yarn.lock`, `package-lock.json`, `bun.lockb` + `package.json` | from the lockfile (pnpm > yarn > npm > bun) | `package.json` scripts, `jest.config.*`, `vitest.config.*` | scripts, `tsc` in devDependencies |
   | `pyproject.toml`, `requirements*.txt`, `uv.lock`, `poetry.lock` | uv / poetry / pip, from the lockfile | `pytest` (or `[tool.*]` test config) | `ruff`, `mypy`, `pyright` if configured |
   | `go.mod` | go | `go test ./...` | `go vet ./...`, `golangci-lint` if configured |
   | `Cargo.toml` | cargo | `cargo test` | `cargo clippy`, `cargo fmt --check` |
   | `Makefile`, `justfile`, `Taskfile.yml` | — | a `test` target | `lint` / `check` targets |

   A repo can match several rows (a monorepo, or a Makefile that wraps npm); prefer the top-level task runner when it has a `test` target. Log what was detected and why. Only when no row matches and nothing is documented is verification unable to run (a hard failure).
3. **Figma URL**: If `--figma` not provided, search findings.md for `figma.com/design/` or `figma.com/make/` URLs.
4. **Simplify skill**: Check that the built-in `simplify` skill is in this session's skills (Step 4 uses it). If it is missing, stop now with: "Claude Code is too old for `/spec-workflow:implement-plan`: the built-in `simplify` skill is missing. Run `claude update` and restart."

### 0b.1. Choose workspace (current branch, new branch, or worktree)

Apart from disambiguating the plan in 0a, this is the **only** user question in the run. Ask it once, before any code changes.

Run `git -C {repo} branch --show-current`, detect the default branch (`git -C {repo} symbolic-ref --short refs/remotes/origin/HEAD`, strip `origin/`; if that fails, whichever of `main`, `master`, `develop` or `trunk` exists), and check for uncommitted changes (`git -C {repo} status --porcelain`). Then use AskUserQuestion:

> Where should I implement **{Plan Name}**?

- **"Current branch ({branch})"** — commit directly in `{repo}` on `{branch}`. If `{branch}` is the default branch, say so in the option description.
- **"New branch ({plan-slug})"** — check out a new branch in the same checkout (no worktree), starting from the current commit. When `{branch}` is not the default branch, say in the description that the new branch will include its commits. Mark "(Recommended)" when on the default branch and the working tree is clean. If the working tree is dirty, note in the description that uncommitted changes will carry over to the new branch.
- **"New worktree branch"** — create an isolated worktree. Mark "(Recommended)" when the working tree is dirty.
- If task_plan.md has `workspace:` set, or progress.md logs a worktree for this plan from a prior session, and that path still exists, add **"Reuse worktree ({path})"** as the first option, marked "(Recommended)" (overrides the other recommendations).
- **Parallel plans:** if another open plan (see Plan Resolution) has the same `repo:` and no `workspace:` of its own, it is using this checkout. Mark "New worktree branch" as "(Recommended)" instead of the branch options, and say why in its description: two plans sharing one checkout switch branches under each other. Reuse-worktree still wins when it applies.

Branch name = plan slug for both new-branch options (never prefix with `codex/`).

**New branch setup:**
```bash
git -C {repo} checkout -b {plan-slug}
```
If `{plan-slug}` already exists, `git -C {repo} checkout {plan-slug}` instead. `{repo}` stays the same path.

**Worktree setup:**
```bash
git -C {repo} worktree add "{repo}/../{repo-basename}-{plan-slug}" -b {plan-slug}
git -C "{repo}/../{repo-basename}-{plan-slug}" rev-parse --show-toplevel
```
The last line prints the workspace path. Always use that exact output, never a path containing `..`: the hook and the other skills compare it as text. If the branch already exists, add the worktree without `-b`. If git says the branch is already checked out in another worktree, use that existing path instead (this applies to the new-branch option too). Install dependencies in the worktree with the detected package manager, if it has an install step, in the form that leaves the lockfile alone (`npm ci`, `pnpm install --frozen-lockfile`, or `npm install --no-package-lock` when there is no lockfile). Revert any tracked file the install changed.

When the workspace path differs from `repo:` (worktree), set `workspace:` to that path in task_plan.md frontmatter so hooks and later sessions opened in the worktree find this plan.

From here on, **`{repo}` means the chosen workspace path** — pass it to build agents, `simplify`, reviewers, and verification commands. In a worktree it differs from the session's working directory, so use absolute paths and `git -C {repo}`; never edit the original checkout. Log the choice (branch + path) in progress.md in Step 0e.

**Uncommitted changes:** if the chosen workspace already has some, log the `git status --porcelain` list in progress.md as **Pre-existing changes** and pass it to every build agent. They belong to the user: never stage, stash, revert or reformat them. If a slice must edit one of those files, stage only its own hunks and log a judgment call. Exception: files an earlier run of this plan logged as **Left by this run**, or that belong to the slice it was building when it stopped, are the plan's own work: finish and commit them. Every commit in this run stages named files only, never `git add -A` or `git commit -a`.

### 0b.2. Keep the computer awake

Run once, after the workspace is chosen (macOS; skip silently if `caffeinate` is missing). Prevents display, idle, disk, and system sleep for the whole run. `-w "$PPID"` ties it to this Claude Code process, so it ends with the session even if the run is interrupted; the 12h timeout is a second safety net. The PID file lives in the plan folder so parallel runs of different plans each hold and release only their own wake lock. A PID is killed only if it still belongs to `caffeinate`, since the OS may have reused a stale one.

```bash
PID_FILE="{PLAN_DIR}/.caffeinate.pid"
if command -v caffeinate >/dev/null 2>&1; then
  if [ -f "$PID_FILE" ]; then
    P=$(cat "$PID_FILE"); ps -p "$P" -o comm= 2>/dev/null | grep -q caffeinate && kill "$P" 2>/dev/null
  fi
  nohup caffeinate -dims -t 43200 -w "$PPID" >/dev/null 2>&1 &
  echo $! > "$PID_FILE"
fi
```

Release it (see Step 7 → "Release wake lock") when the run ends — on success **or** on a hard-failure stop.

### 0b.3. Retrieve plan memory

After repo/tooling detection, query plan RAG if available (see Plan RAG Policy):

1. Refresh or check index freshness.
2. Retrieve `repo_memory` for the primary repo and current phase keywords.
3. Retrieve `similar_plans` for the phase goal and acceptance criteria.
   If available, call `search_knowledge` with the phase topics.
4. Stage only high-signal citations in the phase journal. Pass compact citations to the build agent, not full retrieval dumps.

**Without plan memory** (`none`, not connected, or no `repo_memory`): read lessons from other plans directly. Glob `${PLANS_DIR}/*/lessons.md` and `${PLAN_ROOT}/completed-plans/*/lessons.md`, skip this plan's own, and keep files whose frontmatter `repo:` matches this plan's `repo:`, plus entries marked `**Scope:** any repo` from any file. Pick at most 5 lessons whose **Tags** or rule match this run's phases, cite each as `{file}:{line}`, and use them exactly like `repo_memory` results (build agent context and Step 6.5c dedup).

### 0b.4. Define phase quality contract

Before the first phase, define the evaluator contract for this run:

```markdown
## Phase Quality Contract
- Acceptance criteria:
- Required verification commands:
- Evaluator rubric: the six axes in Step 3.6
- Threshold: {quality_threshold}/12 and no rubric axis scored 0
- Max quality iterations: {max_quality_iterations}
- Keep condition: tests/checks pass and evaluator threshold is met
- Rework condition: evaluator finds fixable gaps within scope
- Stop condition: max quality iterations exceeded, or verification cannot run
```

Stage this in the phase journal. This is the implementation version of the generator-evaluator loop: build, verify, evaluate, revise, and repeat within the configured limits.

### 0c. Determine execution mode

**All-phases mode** (DEFAULT — no `--phase` flag):

**CRITICAL: Do NOT stop between phases. Do NOT ask "want me to continue?" Do NOT output per-phase summaries. Run ALL incomplete phases back-to-back in a single response until every phase is complete or one fails.**

1. Parse all phases from task_plan.md. Filter to status NOT `complete`.
2. Execute each through Steps 0d, 0e and 1–7. Transition directly to the next phase — no intermediate output, no user confirmation, no pause.
3. **MANDATORY after each phase**: Update the plan files as described in Step 7. Hard gate before next phase.
4. **Before each new phase**: Re-read task_plan.md, progress.md and lessons.md for current state, so lessons from earlier phases reach this phase's build agents.
5. If a phase fails (a hard failure, see Best-Judgment Rule), run Step 6.5 for that phase, release the wake lock, then stop and report.
6. When ALL phases complete, output a single consolidated summary covering all phases executed.

**Single-phase mode** (`--phase N`): Execute only that phase.

### Best-Judgment Rule (both modes)

After the workspace question in Step 0b.1, **never call AskUserQuestion or pause for the user**. The spec was approved and open questions were locked in by `/spec-workflow:spec`; anything left is an implementation call. Whenever a step would otherwise need user input (unclear requirement, many slices, product-judgment gap, visual discrepancy):

1. Pick the option most consistent with spec.md (success criteria, boundaries, key decisions) and existing repo patterns. When options are equal, choose the smaller, more reversible one.
2. Log it in progress.md under `### Judgment Calls`: question, choice, rationale.
3. Continue.

Stop only on hard failures: recovery attempts used up (Step 3.5), `--max-quality-iterations` exceeded, verification commands cannot run, or the only viable path violates a spec.md **Never Do** boundary (run Step 6.5 for the current phase, then release the wake lock, before reporting). Report all judgment calls in the final summary so the user can review them.

### 0d. Validate and activate the target phase

1. Extract target phase section from task_plan.md.
2. If already `complete` (single-phase mode) → re-implement it and log a judgment call.
3. If prior phases incomplete (single-phase mode) → log a dependency warning in progress.md and proceed.
4. Update frontmatter: `current_phase: {N}`, phase status to `in_progress`. If the plan's `status` is `paused` or `completed` (it was named with `--plan`), set it to `active` and log that. If it was `completed`, rename an existing `artifacts.md` to `artifacts-{today}.md`: it describes the earlier delivery, and `/spec-workflow:audit-plans` must verify the new work.

### 0e. Log session start

Append to progress.md (the session heading once per run, the phase block for every phase):
```markdown

## Implementation Session: {today}

### Phase {N}: {phase name}
- **Status:** in_progress
- **Started:** {today}
- **Repo:** {repo path}
- **Package manager:** {detected}
- **Workspace:** {branch} at {path} ({current branch | new branch | worktree})
- **Start commit:** {`git -C {repo} rev-parse HEAD` at phase start; Step 5 reviews the diff from here}
```

If this phase was already `in_progress` when this run began (a run stopped partway), reuse the Start commit progress.md has for it, so Step 5 also reviews the slices built before the stop. Otherwise record a new one. Ignore every phase record above the last `## Re-decomposed` heading: phase numbers restart there.

---

## Step 1: SPEC — Understand Requirements

**Goal**: Complete understanding before writing code.

1. List every unchecked checkbox from the target phase section (every checkbox when re-implementing a complete phase). When resuming a phase that was already `in_progress`, also list every unresolved quality gap, unfixed review finding and unfinished slice progress.md records for it since its Start commit. If that phase was being re-implemented, list every checkbox no finished slice in that record covers.
2. Refer to findings.md context for requirements, decisions, architecture notes.
3. If spec.md exists, use its success criteria as acceptance criteria and boundaries to constrain scope.
4. Check prior phase outputs if applicable.
5. Incorporate additional context from `$ARGUMENTS`.
6. If anything is unclear, resolve it with the Best-Judgment Rule.

Write a spec summary to progress.md.

---

## Step 2: PLAN — Break Into Vertical Slices

**Vertical slicing** (not layer-by-layer): each slice delivers a complete, testable piece.

1. Group phase tasks into slices. Target: 1-5 tasks, <150 lines per slice.
2. For each slice: tasks included, files to create/modify, verification criteria.
3. Order by dependency chain.
4. Log slice plan to progress.md.
5. If >5 slices, re-check that each slice is necessary and in scope, then proceed without asking.

---

## Step 3: BUILD+VERIFY — Delegate to Build Agent

For each slice, launch an Agent with `subagent_type: "spec-workflow:build-agent"` (`model: "sonnet"`). The agent definition ships with this plugin and carries the TDD protocol and journal format. The prompt contains:

- Slice tasks, files to create/modify, verification criteria
- Repo config: path, package manager, test/lint/typecheck commands
- Relevant patterns from findings.md (existing components, conventions, test patterns)
- Project-specific code quality rules if applicable (React composition, frontend patterns, etc.)
- Lessons from `{PLAN_DIR}/lessons.md` and plan memory whose **Next time** applies to this slice (one line each, compact citations), passed as context, not authority
- **Pre-existing changes** (Step 0b.1), if any: the user's files, not to be touched. Never list this plan's own **Left by this run** files here
- When resuming a stopped slice: its **Left by this run** files, to finish and commit, and every failed attempt from progress.md, not to be repeated

### 3.5: Process Build Journal

After the build agent returns:

1. **Parse the structured journal** from the agent's response (between `<!-- BUILD_JOURNAL_START -->` and `<!-- BUILD_JOURNAL_END -->` markers). If the markers are missing, or any result is FAIL while the status says `complete`, inspect `git -C {repo} status` and `git -C {repo} log`, run verification yourself, and treat a failure as `failed_after_3_strikes`.
2. **Update task_plan.md**: Once verification passes, check off completed tasks (`- [x]`), update `updated:` date.
3. **Append to progress.md**: Build journal contents — files, tests, commits, reuse decisions, and Gotchas (unless "none").
4. **Update findings.md**: Add any Gotchas that affect later slices.

**If agent returned `failed_after_3_strikes`:**

Recover yourself, in this turn, for up to `--max-iterations` attempts, counted from 0 in each run:

1. Read the current error, the journal's Failure Context and every earlier attempt.
2. Form a root-cause hypothesis that no earlier attempt tried.
3. Apply one targeted fix and run the failing verification command.
4. Append the attempt to progress.md: hypothesis, change, result.

Green → run the full verification, check the fix is sound (not a hack, no weakened test), commit it and continue. Attempts used up → log this run's uncommitted files in progress.md as **Left by this run**, then hard failure (see Best-Judgment Rule).

**Checkpoint commit** (if build agent didn't already commit): `git add` specific files, commit referencing phase + slice.

---

## Step 3.6: Slice Quality Loop

After each slice journal is processed, evaluate the changed slice against the Phase Quality Contract.

1. Score each axis 0-2:
   - correctness,
   - test coverage / verification,
   - architecture / readability,
   - security,
   - scope control,
   - maintainability.
2. If the score is at least `--quality-threshold` and no axis is 0, continue.
3. If the gaps are concrete and in scope, create a small rework slice and loop back to Step 3 for those fixes only.
4. If the gaps require product judgment, unclear scope, or risky tradeoffs, apply the Best-Judgment Rule.
5. Keep one counter per phase, starting at 0 in each run, logged in progress.md: every rework loop-back to Step 3 (from here, Step 6b or Step 7) uses one of `--max-quality-iterations`. When it is exceeded, stop as a hard failure (see Best-Judgment Rule) and report the unresolved gaps with the verification state. A visual discrepancy left at that point is reported in the final summary, not a hard failure.

Keep the loop journal compact: score, top gaps, action taken, verification command, result. Do not expand scope just to improve the score.

---

## Step 4: SIMPLIFY — Clean Up (before review, so reviewers see final code)

1. Invoke `Skill("simplify", args="Only the changes in git -C {repo} diff {Start commit}..HEAD. Edit only these files under {repo}: {files from the build journals}. Ignore every other change.")`. It removes dead code and duplication and simplifies logic without changing behaviour. Step 0b checked that it exists; never do the pass by hand instead. Without the scope it would pick up unrelated uncommitted work.
2. Verification run.
3. Commit: "Phase {N}: cleanup and simplification" (skip if nothing changed).

---

## Step 5: REVIEW — Three-Axis Parallel Review

Launch **3 Agent subagents in a single message**, each with `subagent_type: "general-purpose"`:

1. **Correctness + Performance** (`model: "opus"`): Logic, edge cases, test coverage, bugs, N+1 queries, unbounded loops, memory leaks, re-renders.
2. **Architecture + Readability** (`model: "sonnet"`): Pattern consistency, appropriate abstractions, naming clarity, code organization.
3. **Security** (`model: "opus"`): Input validation, injection risks, credential handling, dependency vulnerabilities.

Each agent gets: the phase's diff range (`git -C {repo} diff {Start commit from progress.md}..HEAD`), the list of files changed, repo path, spec.md **Boundaries**, and instructions to focus on its axis only and not edit files. Each must end with findings in this format, one per line, or `NO FINDINGS`:

```
[blocking|important|minor] {file}:{line} — {problem} — {concrete failure scenario} — {suggested fix}
```

**After agents return:**
1. Consolidate. Fix every `blocking` and `important` finding you can confirm against the code; never downgrade a reviewer's severity while consolidating. Drop `minor` findings unless the fix is trivial and in scope. A finding you reject needs a one-line reason in the log.
2. Fix legitimate issues and commit.
3. Re-run verification if fixes were made.
4. Log review findings in progress.md.

---

## Step 6: VISUAL COMPARISON (Conditional)

**Only if** Figma URL provided. Skip if Figma or Playwright MCPs unavailable.

**Circuit breaker**: Max **1 Figma attempt**. If it fails, skip and log.

### 6a. Figma Values Verification

Cross-check implementation against design values in findings.md (**Design System Findings**). Verify colors map to tokens, spacing uses scale, typography references theme.

If findings.md has no Figma values, attempt a single `get_design_context` call. If that fails, skip to 6b.

### 6b. Screenshot Comparison

1. **Figma screenshot**: Extract fileKey/nodeId. If nodeId missing, skip. Call `get_screenshot` once.
2. **Implementation screenshot**: Start dev server, poll HTTP 200 (max 30s), screenshot via Playwright MCP to `{repo}/impl-plan-screenshot-{phase}.png`, stop dev server. Never commit these files.
3. **Compare**: Compare both screenshots yourself (do not pause for the user). If discrepancies: list specifics, create fix tasks, loop back to Step 3 for those tasks only. Describe any unresolved discrepancies in the final summary. **Stop dev server before looping.**
4. **Cleanup**: Close Playwright browser.

---

## Step 6.5: LEARN — Record Lessons

Runs after every phase, in both modes, without output or user questions. It turns what went wrong or surprised you in this phase into short lessons that `repo_memory` and `similar_plans` can return to later plans. It also runs once for the current phase before any hard-failure stop; on a failed phase, the `failed_after_3_strikes` journal and the recovery attempts are the main signals. It never blocks the run: if writing fails, log `Lessons: failed ({reason})` in progress.md and continue.

### 6.5a. Collect signals

Scan only this phase's records in progress.md and the build journals. If this phase already has a `Lessons:` line (for example after a Step 7 loop-back), consider only signals added since then:

- build journals with `failed_after_3_strikes`, and what the recovery attempts changed to fix them
- **Gotchas** sections in build journals
- Slice Quality Loop rework slices and the gaps that caused them
- review findings from Step 5 that you fixed (not the ones you filtered as nitpicks)
- visual discrepancies from Step 6
- judgment calls whose rationale relied on something the spec or findings.md did not say
- verification commands that failed for reasons unrelated to the code (wrong command, missing env, flaky test)

No signals → write nothing and log `Lessons: none` in progress.md.

### 6.5b. Filter

Keep at most **3 lessons per phase**. A lesson must be:

- **Actionable:** its **Next time** line is an instruction an agent can follow on a future plan.
- **Non-obvious:** not already in the repo's CLAUDE.md, README, lint config or findings.md, and not general good practice ("write tests"). Exception: a known lesson that recurred anyway stays in, for 6.5c.
- **Reusable:** useful beyond the exact slice where it happened. Prefer repo-level facts (how tests run, which pattern the codebase expects, what reviewers keep catching).
- **Safe:** name env vars and config keys, never their values. No secrets, API keys, tokens, passwords, cookies, connection strings, internal hostnames or URLs, customer data, or personal data (names, emails, home-directory paths). Strip these from quoted errors; if a lesson can't be stated without them, drop it.

Drop anything that only restates what the code now does.

### 6.5c. Deduplicate

Compare each candidate with entries already in `{PLAN_DIR}/lessons.md` and with the `repo_memory` and `similar_plans` results from Step 0b.3 (retrieved once per session).

- Same lesson already in this plan's lessons.md → add the new evidence to its **Trigger** line instead of a new entry. If that lesson was passed to the build agent for this phase, also add `**Recurred:** L{n}`.
- A retrieved lesson from another plan predicted this problem and it happened anyway → still write the entry and add `**Recurred:** {filePath}:{sourceLineStart}-{sourceLineEnd}`. Recurring lessons are the strongest signal that the build agent or a skill needs changing.

### 6.5d. Write

Create `{PLAN_DIR}/lessons.md` if it is missing:

```markdown
---
plan: "{Plan Name}"
type: lessons
author: "{author from task_plan.md}"
repo: {repo from task_plan.md}
related_repos: {related_repos from task_plan.md}
created: {today}
updated: {today}
tags:
  - plan
  - lessons
---

# Lessons: {Plan Name}
```

Append each lesson, numbering on from the last entry:

```markdown

## L{n}: {the rule, in one line}
- **Phase:** {N} — {phase name}
- **Tags:** {2-4 short topics, e.g. testing, api, build, ui}
- **Scope:** this repo | any repo
- **Trigger:** {what happened, with evidence: commit hash, test name, or reviewer axis}
- **Next time:** {the concrete instruction for a future build agent or orchestrator}
- **Recurred:** {citation, only if 6.5c found one}
```

Update `updated:` in the frontmatter. Copy `author` from task_plan.md, never the current user. Then log `Lessons: L{a}–L{b}`, `Lessons: none new (updated L{n})` or `Lessons: none` under the phase in progress.md.

### 6.5e. Refresh plan memory

If plan RAG is available (see Plan RAG Policy) and the server provides `refresh_index`, call it once so the next phase and later plans can find the new lessons. A failure is logged, never fatal.

---

## Step 7: FINALIZE

### Cleanup
```bash
find "{repo}" -maxdepth 1 -name 'impl-plan-screenshot-*.png' -delete
```

### Release wake lock

Run after the final phase completes (or on any hard-failure stop), before the report. In all-phases mode do this only once, after the last phase.

```bash
PID_FILE="{PLAN_DIR}/.caffeinate.pid"
if [ -f "$PID_FILE" ]; then
  P=$(cat "$PID_FILE"); ps -p "$P" -o comm= 2>/dev/null | grep -q caffeinate && kill "$P" 2>/dev/null
  rm -f "$PID_FILE"
fi
```

### Quality gates

Verify all prior gates passed (tests, lint, typecheck, simplify, review, visual, Slice Quality Loop) and that Step 6.5 logged its `Lessons:` line for this phase. If that line is missing, run Step 6.5 once now; this never fails the gate or counts against an iteration limit. If any other gate failed, loop back to the relevant step, using the Step 3.6 counter.

### Update plan files (MANDATORY hard gate)

1. **task_plan.md**: Check off ALL tasks. Set phase `**Status:** complete`. Set `current_phase` to the lowest phase that is not complete. Update `updated:` date. Only when **every** phase is complete, set `status: completed` and leave `current_phase` unchanged. `completed` means built; `/spec-workflow:audit-plans` checks the merge later.
2. **progress.md**: Session summary — slices, files, tests, commits, review findings.
3. **findings.md**: Append new discoveries. Update `updated:` date.

### Report

**Single-phase mode**: Log phase name, slices completed, files, tests, commits, review issues.

**All-phases mode**: One consolidated summary after all phases are complete, nothing between phases (see Step 0c).

Both modes: end the summary with a **Judgment Calls** list (from progress.md) so the user can review decisions made without asking, then a **Lessons** list: one line per lesson written this run (`L{n}: {rule}`), marking any with **Recurred**. Write "Lessons: none" when there were none. A hard-failure stop report ends with both lists too.

When every phase is complete, close with the next steps:

```
Next steps:
  1. /spec-workflow:run-qa                  — optional whole-branch simplify + review pass (run it from {workspace path})
  2. Push {branch} and open a pull request
  3. /spec-workflow:audit-plans             — after the PR merges, records it and archives the plan
```

After a hard-failure stop, close instead with: "Fix the blocker, then run `/spec-workflow:implement-plan --plan {slug}{ --phase {N}, if this run used --phase}` to continue from Phase {N}, or `/spec-workflow:plan-status {slug} --pause` to set the plan aside."

---

## Parallelization Rules

**Do parallelize** (one message, several tool calls):
- The three Step 5 reviewers.
- Step 0 reads: all plan files, the build files in 0b, and the plan memory calls in 0b.3.
- Verification commands that don't share state (lint and typecheck alongside each other; tests only if the suite is safe to run concurrently with them).

**Do NOT parallelize**:
- Build agent slices: they run in dependency order, and each starts from the previous slice's commit.
- Plan file updates: one writer, so concurrent edits never overwrite each other.
- Anything after a step whose result decides it (a rework slice waits for the quality score; fixes wait for review).
