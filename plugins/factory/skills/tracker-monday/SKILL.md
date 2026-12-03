---
name: tracker-monday
description: Factory tracker adapter for monday.com - get, move, comment and link_pr on a monday item through the monday MCP. Loaded by the factory orchestrator, intake and shipper when factory.yml says tracker monday.
user-invocable: false
---

# Tracker adapter: monday

## Contract

The orchestrator and the intake/shipper agents call these operations. Logical states are `in_progress` and `in_review`; map them through `config.states`.

| Operation | Effect |
|---|---|
| `get(ticket)` | Write `ticket.md` (format below), including the parent chain. |
| `move(ticket, logical_state)` | Set the tracker status to `config.states[logical_state]`. |
| `comment(ticket, text)` | Post `text` as a comment/update. |
| `link_pr(ticket, url)` | Post a comment "Pull request: <url>" (and set a link field if the board has one). |
| `whoami()` | The user the tracker MCP is authenticated as: `{id, name}`. Id in memory only. |
| `assignee(ticket)` | The current assignee `{id, name}`, or null when unassigned. Id in memory only. |
| `assign(ticket, user)` | Make `user` (from `whoami`) the ticket's assignee, replacing any previous one. |
| `fields(ticket, names)` | `{name: value or null}` for each display name. Matched case-insensitively; resolved ids stay in memory. Unknown name: `null` plus the closest names. |
| `open_links(ticket, type)` | Linked tickets of that link type that are not done: `[{key, status}]`. |

`ticket.md` format:

```markdown
# <ticket key>: <title>

URL: <tracker url>
Status: <current status>
Type: <story | bug | task | ...>
Labels: <labels, components or tags, comma-separated; "none">
Assignee: <display name; "unassigned">
Estimate: <value of `config.estimate.field` with `config.estimate.unit`; "none" when empty; omit the line when `estimate` is not configured>

## Description
<description, converted to markdown>

## Acceptance criteria
<list; "None stated" if absent>

## Parent chain
<nearest first, one per line: `- <key or item name>: <title> (<type>)`; "None" when there is no parent>

## Branch mentions
<verbatim sentences from the ticket or a parent description that name a target/base branch, each with its source key; "None">

## Comments
<last relevant comments, newest first, max 10>
```

## Rules

- Load the MCP tools with ToolSearch (or `searchTools`) when they are deferred.
- If the MCP server needs authentication or is not connected, stop and tell the user. Never fall back to scraping or another API.
- In dry run, only reads run (`get`, `whoami`, `assignee`, `fields`, `open_links`). `move`, `assign`, `comment` and `link_pr` are skipped and reported as skipped.
- Comments are in English, plain text, no Claude/Anthropic attribution.
- Never write tracker ids (board, item, column, issue ids) into any repository file.

## Resolving the board

1. If `<root>/USER_PREFERENCES.md` exists (local-only), read it for board ids. Use them only in memory.
2. Otherwise resolve `config.board` ("<Workspace> / <Board>" or just "<Board>") by name: use the monday workspace/board search tools (`workspace_info`, board search) and pick the exact name match. Ambiguous or no match: stop and ask.
3. Never persist the resolved id anywhere in the repo.

## Operations

- **get**: the ticket is an item id, or a name/key. Use `mcp__claude_ai_monday_com__get_board_items_page` on the resolved board (filter by id, or search the name). Include column values and updates. Item URL: `https://<account>.monday.com/boards/<board>/pulses/<item>` if the tool does not return one. Parent chain: the parent item when the item is a subitem, else the item linked by a connect-boards column that points to an epic/parent board; repeat on each parent, max 5 levels, stop on a repeat. None available: "None". Keys in the chain are item names.
- **move**: find the status column with the board's column info (`mcp__claude_ai_monday_com__get_column_type_info` / board columns). Confirm the label `config.states[state]` exists on that column; if not, stop and list the available labels. Then `mcp__claude_ai_monday_com__change_item_column_values` with `{"<status_column_id>": {"label": "<label>"}}`.
- **comment**: `mcp__claude_ai_monday_com__create_update` on the item.
- **link_pr**: `create_update` with "Pull request: <url>". If the board has a link column meant for PRs, also set it with `change_item_column_values`.
- **People column**: the column named `config.assignment.people_column` (case-insensitive); when unset, the board's only people column. Missing, or several and none configured: stop and list the people columns.
- **whoami**: the monday MCP tool that returns the authenticated user (find it with ToolSearch "monday current user", e.g. `get_user_context`) -> `{id, name}`.
- **assignee**: the people column's value on the item -> the first person `{id, name}`, or null when empty. Teams are reported by name, never matched as the user.
- **assign**: `change_item_column_values` with `{"<people_column_id>": {"personsAndTeams": [{"id": <user.id>, "kind": "person"}]}}`, replacing the previous owners. Already exactly that person: no-op.
- **fields**: column values of the item, matching each name against the board's column titles. Numbers as is; status/dropdown by label; people by name; empty = null. A monday item has no estimate unit: take the number as `config.estimate.unit`.
- **open_links**: only `type` "dependency" (case-insensitive) is supported: the items in the board's dependency column whose status is not the board's done label. Any other type, or no dependency column: report the check as unsupported (the orchestrator treats it as a failure with that reason).

If the repo has a work-item writing skill listed in `skills_by_phase.ship` (for example `writing-work-items`), load it before writing any update text.
