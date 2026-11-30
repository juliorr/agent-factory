# agent-factory

A Claude Code plugin marketplace with one plugin, `factory`: a ticket-to-PR pipeline of subagents. Each phase runs in a fresh agent with the model that fits its cost and difficulty, reads only the artifacts of earlier phases, and stops at human gates.

Runs locally, started by you. Project-specific settings live in each repo's `.claude/factory.yml`; the plugin itself is generic.

## Install

```sh
claude plugin marketplace add /Users/juliorodriguez/Datos/Code/personal/agent-factory
claude plugin install factory@agent-factory     # user scope: available in every repo
claude plugin update factory@agent-factory      # pick up later changes to the plugin
```

Validate after editing: `claude plugin validate /Users/juliorodriguez/Datos/Code/personal/agent-factory`.

## Per-repo setup

1. Run `/factory:setup` in the repo. It detects the base branch, checks, skills, EGM and app type, asks the rest one question at a time (in Spanish), shows the YAML and writes `.claude/factory.yml`. With an existing file it can fill only the missing keys. `/factory:factory` without a config stops and points here.
2. Reference for every key: `plugins/factory/templates/factory.config.yml`.
3. Ignore the artifacts dir globally once: add `.factory/` to `~/.config/git/ignore`.

## Usage

```
/factory:setup
/factory:factory <ticket> [--from <phase>] [--dry-run]
```

- `--dry-run`: runs through review. No push, no PR, no tracker writes. Screenshots still run (local only).
- `--from <phase>`: resume from artifacts in `.factory/<ticket>/`. Phases: `intake`, `research`, `plan`, `plan-review`, `screenshots-before`, `implement`, `verify`, `screenshots-after`, `review`, `ship`.

## Pipeline

| # | Phase | Agent / model | Output in `.factory/<ticket>/` | Gate |
|---|---|---|---|---|
| 1 | Intake | `factory-intake` / haiku | `ticket.md`; ticket moved to in_progress | - |
| 2 | Research | `factory-researcher` / sonnet, read-only | `research.md` (CodeGraph first) | - |
| 3 | Plan (Elephant) | `factory-planner` / opus, effort xhigh | `plan.md` | - |
| 3b | Goldfish review | `egm:*` agents, clean context | `plan-review.md`; planner revises once | Human approves |
| 3c | Screenshots before | `factory-screenshotter` / sonnet | `screenshots-before.md`; PNGs of the base branch | - |
| 4 | Implement | `factory-implementer` / sonnet | branch + one commit per work unit, TDD | - |
| 5 | Verify | `factory-verifier` / sonnet, no edits | `verify.md` (checks + plan coverage) | On FAIL: one fix loop, then human |
| 5b | Screenshots after | `factory-screenshotter` / sonnet | `screenshots-after.md`; PNGs of the feature branch | - |
| 6 | Review | `factory-reviewer` / opus, read-only | `review.md` | Human approves (or one correction) |
| 7 | Ship | `factory-shipper` / haiku | push, PR via `gh`, ticket link + comment, moved to in_review | - |

State lives in `.factory/<ticket>/state.json` (phase, status, timestamps, branch, PR url, corrections used).

Fixed rules: no Claude attribution in commits or PRs; never commit `CLAUDE.md`, `USER_PREFERENCES.md`, secrets or `.factory/`; never push to the base branch or merge the PR; at most one correction per gate; chat in Spanish, artifacts in English.

## Screenshots (optional)

Captures the app before and after the change. Enabled by a `screenshots` block in `.claude/factory.yml`; without the block, the first run asks (Sí / No / Preguntar después) and writes the answer.

```yaml
screenshots:
  enabled: true
  platform: web                 # web | mobile | desktop | cli
  driver: playwright            # web: playwright | chrome-mcp | chrome-cdp; mobile: maestro | simctl | adb;
                                # desktop: playwright-electron | screencapture; cli: vhs | freeze; any: custom
  output_dir: "~/Ticket/{ticket}"
  before: auto                  # auto (only when plan.md "UI impact" is yes) | always | never
  start: "npm run dev"          # optional, stopped afterwards
  ready: "http://localhost:3000"
  base_url: "http://localhost:3000"
  targets:
    - { name: home, path: "/" }
```

- Targets = config `targets` + the screens the planner lists under "UI impact" in `plan.md`.
- Before captures the base branch: in place when you are on it with a clean tree, otherwise in a temporary git worktree that is removed afterwards. After captures the feature branch.
- A failed capture never fails the pipeline; the phase reports `partial` or `unavailable`.
- The PR body lists the target names only; images stay local. Gate B shows the manifest path.
- Driver details: `skills/screenshots/SKILL.md`.

Layout:

```
~/Ticket/<ticket>/
  before/01-home.png
  after/01-home.png
  screenshots.md        # driver, ref + commit per mode, target | before | after table, notes
```

## Live view in herdr (optional)

[Agent Flow](https://herdr.dev/mods/MarcozVD/herdr-agent-flow/) (MIT, by MarcozVD) draws the agents of a Claude Code session as a live diagram, including in-process subagents, with each agent's type, model and description. The orchestrator sets every phase's description to `<ticket> · <phase>`, so the diagram shows which ticket and phase each agent is on.

Install it (pinned commit; `/factory:setup` offers this when it detects herdr):

```sh
bash plugins/factory/scripts/install-agent-flow.sh            # or --ref <commit>
```

It copies the mod to `~/.config/herdr-app/mods/agent-flow/` (an existing copy is moved to a `.bak.<timestamp>` dir) and binds `ctrl-shift-g` in `keys.json` unless that key is taken. Needs Node on PATH.

## Trackers

Both adapters implement `get`, `move`, `comment`, `link_pr`. Logical states (`in_progress`, `in_review`) map to real names through `states`.

- monday (`skills/tracker-monday`): monday MCP. The board is resolved by name; ids are never written to a repo (a local-only `USER_PREFERENCES.md` may hold them).
- Jira (`skills/tracker-jira`): Atlassian MCP. `board` is the project key; moves use the transition whose target status matches.

### monday example

```yaml
tracker: monday
board: "WorkCurrent Development / Tasks"
states: { in_progress: "Working on it", in_review: "In review" }
base_branch: main
checks: ["make lint", "make typecheck", "make test"]
skills_by_phase:
  plan: [writing-plans]
  implement: [lean-code, testing-quality, writing-comments]
  ship: [writing-commits, writing-prs, writing-work-items]
models: { implement: sonnet }
egm: full
```

### Jira example

```yaml
tracker: jira
board: "ABC"
states: { in_progress: "In Progress", in_review: "Code Review" }
base_branch: develop
checks: ["npm run lint", "npm test"]
skills_by_phase: {}
models: { implement: opus }
egm: lite
```

## EGM (optional dependency)

Phase 3b uses the Goldfish reviewers from [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model). `egm: full` runs zoom-out, comprehension, design, codebase-details and implementation-readiness in parallel; `egm: lite` runs zoom-out and implementation-readiness. The agents are called directly because the `egm-review` skill sets `disable-model-invocation: true`. Without the plugin installed, the phase is skipped with a notice. EGM reviews documents, not diffs, so code review (phase 6) stays in this plugin.

Keep it current with `claude plugin update egm@egm`.
