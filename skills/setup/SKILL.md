---
name: setup
description: Set up spec-workflow once after installing, or when a skill says the plan root is not configured. Picks the plan root (SPEC_WORKFLOW_ROOT), run-qa review skill and plan memory server, saves them to settings, installs required plugins, offers auto-update.
argument-hint: "[root-folder-path]"
user-invocable: true
allowed-tools: Read Write Edit Bash AskUserQuestion
---

# Setup — Configure spec-workflow

Gets a new user from "plugin installed" to "ready to run `/spec-workflow:spec`". Safe to re-run: each step checks the current state first and only changes what is missing. Ask before every change to the user's settings or plugins.

`SETTINGS` = `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json` (resolve the path with `echo`).

---

## Step 1: Plan Root Folder

Every plan lives under one root folder, `SPEC_WORKFLOW_ROOT`. Plans go in `$SPEC_WORKFLOW_ROOT/plans/<plan-slug>/`.

1. Find the current value, in order:
   - a path passed in `$ARGUMENTS`
   - the `env.SPEC_WORKFLOW_ROOT` key in `SETTINGS` (the saved value; it wins when this session still has an older one)
   - `echo "$SPEC_WORKFLOW_ROOT"` (set some other way)

   If the path came from `$ARGUMENTS` and differs from the saved root, first ask: "Switch the plan root from {old} to {new}? Plans in {old} are not moved, and the skills stop seeing them."
2. **Already set and the directory exists** → report it and keep it. Do not ask.
3. **Not set** → ask with AskUserQuestion: "Where should spec-workflow keep your plans?" Options:
   - `~/spec-workflow` (Recommended) — a plain folder
   - the value of `$OBSIDIAN_VAULT_PATH`, only if that variable is set (label it "Your Obsidian vault")
   - the user can type any other absolute path, such as an Obsidian vault or a synced folder
4. Expand `~` to an absolute path. If the folder does not exist, create it. Create its `plans/` subfolder.
5. **Set but the directory is missing** → ask whether to create it or choose a different folder.

## Step 2: Save to Settings

Skip if `SETTINGS` already has `env.SPEC_WORKFLOW_ROOT` equal to the chosen path.

Read `SETTINGS` (it may not exist). Add or update `"SPEC_WORKFLOW_ROOT": "<absolute path>"` inside its `env` object, preserving every other key and value exactly. If the file does not exist, create it as `{ "env": { "SPEC_WORKFLOW_ROOT": "<absolute path>" } }`. Confirm the result is valid JSON (`python3 -m json.tool "$SETTINGS" >/dev/null` if python3 exists).

Use `settings.json`, never a shell profile: the desktop app and IDE extensions do not read `.zshrc`.

## Step 3: Required Plugins

`decompose` uses planning-with-files; `run-qa` uses ralph-loop for its loop. Check what is installed:

```bash
claude plugin list 2>/dev/null
```

If that command fails, read `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json` instead.

A plugin counts as present only when it is enabled. If it is disabled, offer `claude plugin enable <plugin>@<marketplace>`. If it failed to load, show its error.

For each missing plugin, ask once (one AskUserQuestion listing all missing plugins) whether to install them now. On yes, check `claude plugin marketplace list` and add each marketplace that is not listed, then install:

| Plugin | Marketplace to add if missing | Install |
|---|---|---|
| planning-with-files | `claude plugin marketplace add OthmanAdi/planning-with-files` | `claude plugin install planning-with-files@planning-with-files` |
| ralph-loop | `claude plugin marketplace add anthropics/claude-plugins-official` | `claude plugin install ralph-loop@claude-plugins-official` |

Always add the marketplace first when it is missing: a fresh Claude config may not include `claude-plugins-official`, and the install error then says "not found in marketplace" rather than naming the missing marketplace.

On no, print the commands so the user can run them later. Report failures with their output; do not retry blindly.

When another spec-workflow skill invoked setup only to resolve a missing root, skip Steps 3b, 3c and 3d.

## Step 3b: Review Skill for run-qa

`/spec-workflow:run-qa` runs `/simplify` and then a review skill set by `SPEC_WORKFLOW_REVIEW_SKILL` (comma-separated for several, run in order). When unset it uses `pr-review-toolkit:review-pr`.

1. Read the current value from `env.SPEC_WORKFLOW_REVIEW_SKILL` in `SETTINGS`, then from `echo "$SPEC_WORKFLOW_REVIEW_SKILL"`.
2. Ask with AskUserQuestion: "Which review skill should /spec-workflow:run-qa use?" Options:
   - the current value, if set (label it "Keep {value}")
   - `pr-review-toolkit:review-pr` (Recommended, the default)
   - `code-review:code-review`
   - the user can type any other installed skill name, or a comma-separated list
3. Check each chosen skill is in this session's available skills. Collect the missing ones that name a plugin (`<plugin>:<skill>`):
   - `pr-review-toolkit:review-pr` → `claude plugin install pr-review-toolkit@claude-plugins-official`
   - any other `<plugin>:<skill>` → `claude plugin install <plugin>`, which searches every added marketplace

   Offer to install them now with one AskUserQuestion, using the same flow as Step 3: add `anthropics/claude-plugins-official` first if it is not in `claude plugin marketplace list`, then install. If an install reports the plugin is not found, say so and print the command; do not guess another marketplace.
4. A missing skill without a plugin prefix is a personal skill the user must create. Warn and ask whether to keep it anyway.
5. Check that the built-in `simplify` skill is in the available skills. If it is missing, say Claude Code is too old for `/spec-workflow:implement-plan` and `/spec-workflow:run-qa`, which both use it, and suggest updating it (`claude update`).
6. If the choice is exactly the default, remove `SPEC_WORKFLOW_REVIEW_SKILL` from `SETTINGS` `env` if present (unset means default). Otherwise write `"SPEC_WORKFLOW_REVIEW_SKILL": "<value>"` into `env`, preserving every other key, same as Step 2.

Newly installed plugins need a reload, which the Step 6 summary already asks for.

## Step 3c: Automatic Updates

Claude Code auto-updates plugins from Anthropic's official marketplaces, but not from third-party ones like `phongtlam`, which this plugin comes from. Without auto-update, users stay on their installed version until they run `claude plugin marketplace update phongtlam` and `claude plugin update spec-workflow@phongtlam`.

1. Read `extraKnownMarketplaces.phongtlam.autoUpdate` in `SETTINGS`. If it is `true`, report "Auto-update: on" and skip the rest of this step.
2. Ask with AskUserQuestion: "Turn on automatic updates for spec-workflow? Claude Code will check for a new version each time it starts." Options:
   - "Turn on" (Recommended)
   - "Leave off" — updates stay manual
3. On "Turn on", set `extraKnownMarketplaces.phongtlam` in `SETTINGS` to include `"autoUpdate": true`, preserving every other key and value exactly. If the entry is missing, create it with its source:

   ```json
   "phongtlam": {
     "source": { "source": "github", "repo": "Phongtlam/spec-workflow" },
     "autoUpdate": true
   }
   ```

   If the entry exists, keep its `source` as it is and only add `"autoUpdate": true`. Validate the JSON as in Step 2.
4. On "Leave off", print the two update commands above so the user can run them later. They can also turn auto-update on in `/plugin` → Marketplaces → `phongtlam` in an interactive `claude` terminal.

Updates apply after a restart (or `/reload-plugins`).

## Step 3d: Plan Memory (RAG) Server

`spec`, `decompose` and `implement-plan` pull lessons from past plans through an MCP server set by `SPEC_WORKFLOW_RAG`. When unset it uses `obsidian-plan-rag`. Any MCP server works if it provides the plan memory API in the README: a required `similar_plans` tool, plus optional `repo_memory`, `search_knowledge`, `get_plan_context`, `refresh_index` and `index_status`. The value `none` turns plan memory off.

1. Read the current value from `env.SPEC_WORKFLOW_RAG` in `SETTINGS`, then from `echo "$SPEC_WORKFLOW_RAG"`.
2. Look at this session's tools for MCP servers that provide `similar_plans` (tools named `mcp__…<server>__similar_plans`). Note each server name and which optional tools it has.
3. Ask with AskUserQuestion: "Which MCP server should spec-workflow use for plan memory?" Options:
   - the current value, if set (label it "Keep {value}")
   - each detected compatible server other than the current one (mark the first "(Recommended)" if nothing is set)
   - `obsidian-plan-rag` (the default), if not already listed
   - "None" — turn plan memory off
   - the user can type any other MCP server name
4. If the chosen server is not connected, or is connected without `similar_plans`, say so: skills will warn and skip plan memory until it is connected. Do not install or configure MCP servers. Point to the README section on plan memory, and mention the server must index both `$SPEC_WORKFLOW_ROOT/plans/` and `$SPEC_WORKFLOW_ROOT/completed-plans/`.
5. If the choice is exactly the default `obsidian-plan-rag`, remove `SPEC_WORKFLOW_RAG` from `SETTINGS` `env` if present (unset means default). For "None" write `"SPEC_WORKFLOW_RAG": "none"`. Otherwise write `"SPEC_WORKFLOW_RAG": "<server>"`. Preserve every other key, same as Step 2.

## Step 4: Optional MCP Servers

Look at the tools available in this session and report which of these are connected. Do not install anything.

| Server | Used for | Look for tools named like |
|---|---|---|
| Atlassian | `--jira`, `--confluence` context in `/spec-workflow:spec` | `getJiraIssue`, `getConfluencePage` |
| Figma | design values and visual comparison | `get_design_context`, `get_screenshot` |
| Playwright | implementation screenshots | `browser_navigate`, `browser_take_screenshot` |
| plan memory server (`SPEC_WORKFLOW_RAG`, default obsidian-plan-rag) | lessons from past plans and related notes | `similar_plans`, `repo_memory`, `search_knowledge` |

Everything works without them; each skill skips what is missing.

## Step 5: Leftovers from Older Setups

- If `~/.claude/active-plan-path` exists: it is no longer used (plans are found by repo or `--plan`). Ask whether to delete it.
- If `OBSIDIAN_VAULT_PATH` is set and was not chosen as the root, mention that spec-workflow no longer reads it.

## Step 6: Verify and Summarize

1. Confirm the root is writable: `touch "$ROOT/plans/.spec-workflow-check" && rm "$ROOT/plans/.spec-workflow-check"`.
2. Confirm `git` is installed (`git --version`). Then read `git config user.name`: plans record it as their `author` so teammates sharing a plan root can tell whose plan is whose. If it is empty, say plans will fall back to `$USER` and suggest `git config --global user.name "Your Name"`. Don't set it yourself.
3. Check the GitHub CLI with `gh auth status`. It is optional: only `/spec-workflow:audit-plans` uses it to verify merged PRs. If it is missing or logged out, say so and continue.
4. Present:

```
spec-workflow is set up.

Plan root:   {path}  (saved to {SETTINGS})
Plan author: {git user.name | $USER (git user.name not set)}
Plugins:     planning-with-files {✓|missing}, ralph-loop {✓|missing}
Auto-update: {on | off — update with claude plugin update spec-workflow@phongtlam}
QA review:   {skill list}  ({default | saved to SETTINGS}) {✓|missing}
Simplify:    built-in /simplify {✓ | missing — run claude update}
Plan memory: {server | off}  ({default | saved to SETTINGS}) {✓ connected | not connected}
Optional:    Atlassian {✓|–}, Figma {✓|–}, Playwright {✓|–}, gh {✓|–}

Next: {reload line, see below}
Run /spec-workflow:spec <plan-name> from inside the repo you want to work on.
```

Reload line, only when needed:

- Setup installed or enabled a plugin → "run `/reload-plugins` or restart Claude Code".
- Setup saved a setting and `echo "$SPEC_WORKFLOW_ROOT"` (run it again now) still does not print the new value → "restart Claude Code so the skills and the plan hook see your settings". This one replaces the line above.

When another spec-workflow skill invoked this one, end with the root path on its own line (`SPEC_WORKFLOW_ROOT={path}`) so the caller can continue with it in this session.
