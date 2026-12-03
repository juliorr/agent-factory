---
name: tracker-jira
description: Factory tracker adapter for Jira - get, move, comment and link_pr on a Jira issue through the Atlassian MCP. Loaded by the factory orchestrator, intake and shipper when factory.yml says tracker jira.
user-invocable: false
---

# Tracker adapter: Jira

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

## Setup

- `config.board` is the Jira project key. A ticket without a key prefix becomes `<board>-<number>`.
- All tools share the prefix `mcp__claude_ai_Atlassian_Rovo__`. If a tool needs a `cloudId`, get it with `getAccessibleAtlassianResources` and keep it in memory only.

## Operations

- **get**: `getJiraIssue` with the issue key. Convert the description (ADF) to markdown. Acceptance criteria: a dedicated field if present, else the "Acceptance criteria" section of the description. URL: `https://<site>/browse/<key>`. Parent chain: read `fields.parent` (key, summary, issue type; older sites: the Epic Link field), then `getJiraIssue` on that key and repeat up to the epic. Stop at 5 levels or on a repeated key.
- **move**: `getTransitionsForJiraIssue`, pick the transition whose target status name equals `config.states[state]` (case-insensitive). None matches: stop and list the available target statuses. Then `transitionJiraIssue` with that transition id. Already in the target status: no-op.
- **comment**: `addCommentToJiraIssue`.
- **link_pr**: `addCommentToJiraIssue` with "Pull request: <url>".
- **whoami**: `atlassianUserInfo` -> `{id: account_id, name}`.
- **assignee**: `fields.assignee` of `getJiraIssue` -> `{id: accountId, name: displayName}`, or null.
- **assign**: `editJiraIssue` with `fields: { assignee: { accountId: <user.id> } }`. Already assigned to that account: no-op. A permission error: stop and report it (the project may restrict who can be assigned).
- **fields**: `getJiraIssue` with `expand: "names"`; match each display name against `names` to get the field id, then read `fields[<id>]`. Values: numbers as is; time fields (`timeoriginalestimate`, `timeestimate`) are seconds, convert to `config.estimate.unit` (8 h per day); options by `value`; users by `displayName`; ADF as plain text. Null, empty string or empty list = null.
- **open_links**: `fields.issuelinks` of `getJiraIssue`. A link matches `type` (case-insensitive) when `type` equals `link.type.inward` and the link has `inwardIssue`, or equals `link.type.outward` and it has `outwardIssue`. Open = the linked issue's status category is not "Done".
