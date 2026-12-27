# spec-workflow

A Claude Code plugin for spec-driven development. It researches and writes a spec, breaks it into phases, then builds each phase with a TDD subagent and parallel review. All plan files live in one root folder you choose, not in the repo.

```
/spec-workflow:spec  →  /spec-workflow:decompose  →  /spec-workflow:implement-plan
   spec.md                task_plan.md                  code, commits,
   findings.md            progress.md                   updated progress,
                                                        lessons.md
```

| Skill | What it does |
|---|---|
| `spec` | Gathers context (Jira, Figma, Confluence, codebase), writes `spec.md` + `findings.md`, walks you through open questions one at a time, and waits for your approval. |
| `decompose` | Turns an approved spec into vertical-slice phases in `task_plan.md`. |
| `implement-plan` | Runs every phase unattended: a Sonnet build agent does RED-GREEN-REFACTOR per slice, `/simplify` cleans up, then three parallel reviewers (correctness, architecture, security) check the result. Finds test and lint commands for JavaScript, Python, Go and Rust repos, Makefile-style task runners, or whatever the repo's CLAUDE.md documents. After each phase it records up to 3 lessons in `lessons.md` for future plans. Optional Figma visual comparison. |
| `resume-plan` | Lists plans in the root folder and reloads one into the session. |
| `plan-status` | "Where am I?" view of the plan for the current repo, or any plan by name. `--pause` sets a plan aside (asks first); `resume-plan` or `implement-plan --plan` brings it back. |
| `audit-plans` | Checks open and finished plans against GitHub, confirms with you which ones merged to the repo's default branch, writes delivery notes, offers to remove merged worktrees, and archives the plans. Plans that are built but not merged stay put. Lists stale spec-only plans without touching them. |
| `run-qa` | Optional final pass before a PR, over everything the branch changed since the default branch: `/simplify`, then your chosen review skill(s), fixing issues each round. Stops at the first clean round, after at most 3 by default. |
| `setup` | One-time setup: picks your root folder, review skill and plan memory server, saves them to settings, installs the required plugins, offers to turn on automatic updates, and reports optional MCP servers. |

### Options

| Skill | Option | Default |
|---|---|---|
| `spec` | `--jira <ticket>`, `--figma <url>`, `--confluence <url>`: context to research | asks |
| `spec` | `--repos <path1,path2>`: related repos to research too | none |
| `decompose`, `implement-plan` | `--plan <name>`: which plan to use | matched by repo |
| `implement-plan` | `--phase <N>`: run one phase only | every unfinished phase |
| `implement-plan` | `--figma <url>`: design for the visual comparison | found in `findings.md` |
| `implement-plan` | `--max-iterations <N>`: recovery attempts when a build agent fails | 10 |
| `implement-plan` | `--max-quality-iterations <N>`: rework rounds per phase | 2 |
| `implement-plan` | `--quality-threshold <N>`: score out of 12 a slice needs | 10 |
| `run-qa` | `--review <skill>[,<skill>...]`, `--max-iterations <N>` | your setting, 3 |
| `plan-status` | `[plan-name]`, `--pause` | matched by repo |
| `resume-plan` | `[plan-name]` | asks |
| `setup` | `[root-folder-path]` | asks |

## Install

```
/plugin marketplace add Phongtlam/spec-workflow
/plugin install spec-workflow@phongtlam
```

Then run:

```
/spec-workflow:setup
```

Setup handles everything below for you and asks before changing anything. It ends by telling you whether to reload plugins or restart Claude Code. The rest of this section explains what it does, in case you'd rather do it by hand.

### Required plugins

`decompose` calls planning-with-files, and `run-qa` calls ralph-loop:

```
/plugin marketplace add OthmanAdi/planning-with-files
/plugin install planning-with-files@planning-with-files
/plugin marketplace add anthropics/claude-plugins-official
/plugin install ralph-loop@claude-plugins-official
```

### Choose a root folder (required)

Every plan lives under one folder you pick. Any directory works: `~/spec-workflow`, a synced Dropbox or iCloud folder, or an Obsidian vault if you want to browse plans there. Plans go in `$SPEC_WORKFLOW_ROOT/plans/<plan-slug>/`.

Set it in the `env` block of `~/.claude/settings.json`:

```json
{
  "env": {
    "SPEC_WORKFLOW_ROOT": "/absolute/path/to/your/folder"
  }
}
```

The skills won't run without it. If it's unset when you run one, it starts `/spec-workflow:setup` first. If you edit the file by hand, restart Claude Code so the skills and the plan-context hook see it.

To move to another folder later, run `/spec-workflow:setup /new/path`. Existing plans are not moved.

Use `settings.json` rather than your shell profile: the desktop app and IDE extensions don't read `.zshrc`.

### Choose a review skill for run-qa (optional)

`/spec-workflow:run-qa` runs `/simplify` and then a review skill. Pick the review skill with `SPEC_WORKFLOW_REVIEW_SKILL`, in the same `env` block, for example `"SPEC_WORKFLOW_REVIEW_SKILL": "code-review:code-review"`.

- **Unset:** uses `pr-review-toolkit:review-pr`. Install it with `/plugin install pr-review-toolkit@claude-plugins-official`.
- **Any installed skill:** use the name as it appears in your skills list, e.g. `code-review:code-review` or one of your own.
- **Several:** separate them with commas, e.g. `pr-review-toolkit:review-pr,code-review:code-review`. They run in that order after `/simplify`.
- **For one run:** `/spec-workflow:run-qa --review <skill>` overrides the setting.

If a named skill isn't installed, run-qa stops and tells you, rather than quietly using another one.

### Choose a plan memory server (optional)

`spec`, `decompose` and `implement-plan` pull lessons from your past plans (similar plans, repo gotchas, phase patterns) through an MCP server. Pick it with `SPEC_WORKFLOW_RAG`, in the same `env` block, for example `"SPEC_WORKFLOW_RAG": "my-plan-memory"`.

- **Unset:** uses `obsidian-plan-rag`. If it isn't connected, the skills skip plan memory quietly.
- **A server name:** the name you registered the MCP server under (as in `claude mcp list`). If it isn't connected, the skills warn you and continue without plan memory. They never fall back to another server.
- **`none`:** turns plan memory off.

#### Plan memory API

Any MCP server works if it provides these tools. Argument names can differ: the skills read each tool's schema. Only `similar_plans` is required; the skills skip whichever optional tools are missing.

| Tool | Required | Input | Returns |
|---|---|---|---|
| `similar_plans` | yes | a text query (plan goal, description, repo and domain keywords); optionally a result limit or status filter | past plans or plan sections ranked by relevance |
| `repo_memory` | no | a repo path or name, plus topic keywords | prior gotchas, testing patterns, blockers and notes for that repo |
| `search_knowledge` | no | a text query (domain or phase keywords) | related notes and docs from the wider knowledge base, beyond plan files |
| `get_plan_context` | no | a plan path or id from a search result | that plan's phases, acceptance criteria and outcome |
| `refresh_index` | no | — | re-indexes the plan root so new plan files are searchable |
| `index_status` | no | — | how fresh the index is |

Each search result should include `filePath`, `sourceLineStart`, `sourceLineEnd` and a short snippet; a plan `status` (such as completed or active) helps the skills prefer finished plans. The skills cite results as `{filePath}:{sourceLineStart}-{sourceLineEnd}` in `findings.md`, `progress.md` and phase journals. A server should index the files under both `SPEC_WORKFLOW_ROOT/plans/` and `SPEC_WORKFLOW_ROOT/completed-plans/` (where `audit-plans` archives finished plans, which are the ones the skills learn from most): `spec.md`, `findings.md`, `task_plan.md`, `progress.md` and `lessons.md`.

Without a plan memory server, `implement-plan` still reads `lessons.md` from your other plans in both folders, matched by repo.

### Optional MCP servers

Each one is used when present and skipped when not:

- **Atlassian** for `--jira` and `--confluence` context
- **Figma** for design values and visual comparison
- **Playwright** for implementation screenshots
- **A plan memory server** (`obsidian-plan-rag` by default, see above) for pulling lessons from your past plans

## Updating

Claude Code does not auto-update plugins from third-party marketplaces by default, so you stay on your installed version until you update:

```bash
claude plugin marketplace update phongtlam
```

```bash
claude plugin update spec-workflow@phongtlam
```

Then restart Claude Code. `/spec-workflow:setup` offers to turn on automatic updates instead, by setting `autoUpdate: true` for the `phongtlam` entry under `extraKnownMarketplaces` in `~/.claude/settings.json`. Claude Code then checks for a new version each time it starts. You can also toggle it in `/plugin` → Marketplaces → `phongtlam`. If your installed version predates this option, update once by hand and re-run setup.

## Running several plans at once

There is no global "active plan". A skill picks its plan in this order:

1. `--plan <name>` (partial match on the folder slug)
2. otherwise, the open plan whose `repo:` (or `workspace:`, for worktrees) matches the git repo the session is in
3. if more than one matches, it asks

Paused plans (`/spec-workflow:plan-status <name> --pause`) are skipped in step 2 and by the hook, but `--plan` still finds them.

So you can run plans in different repos in parallel, or in one repo using `implement-plan`'s worktree option. When another open plan is already using a repo's main checkout, `implement-plan` recommends a worktree, since two plans sharing one checkout would switch branches under each other. After `implement-plan` or `resume-plan` runs, a hook adds the current phase to each prompt you send, using the same repo lookup.

`run-qa` can run once per folder at a time, because ralph-loop keeps its state in the folder. Run it from each plan's own worktree.

## Plan authors

Every plan records who created it in an `author:` frontmatter field, taken from `git config user.name` (or `$USER` if that is empty). If teammates share one plan root, `plan-status`, `resume-plan`, `audit-plans` and the plan hook show the author next to each plan so you can tell whose is whose. Plans created before this field existed show as `unknown`; add `author: "Name"` to their frontmatter to fix that.

## Platform notes

- `implement-plan` keeps a Mac awake with `caffeinate` during a run. Elsewhere it skips that step.
- The hook script needs a POSIX shell, `git`, `sed`, `awk` and `grep`.
- `audit-plans` uses the GitHub CLI (`gh`) to verify merged PRs and find each repo's default branch. Without it, it falls back to `git log` and `origin/HEAD`.
- `implement-plan` and `run-qa` use Claude Code's built-in `simplify` skill. If it is missing, run `claude update`.

## License

MIT
