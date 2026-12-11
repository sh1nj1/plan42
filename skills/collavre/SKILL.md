---
name: collavre
description: Manage Collavre Creatives (hierarchical tasks/content blocks) via CLI. Use when creating, retrieving, updating, importing, or batch-operating on Creatives. Creatives are tree-structured items with automatic progress rollup — like a smart to-do list that doubles as a structured document.
---

# Collavre

CLI for managing Collavre Creatives via MCP protocol.

## Setup

```bash
# Configure (once)
collavre auth --url https://collavre.example.com --token <oauth_token>

# Verify
collavre list
```

The `collavre` script lives in `scripts/collavre`. Config is stored at `~/.config/collavre/config.json`.

When you work on a dispatched task (the message carries a `task_id`), set `COLLAVRE_TASK_ID` so every request names its task (`X-Collavre-Task` header). A write for a document-mode review or question is refused when the agent has several active tasks and the task is not named:

```bash
COLLAVRE_TASK_ID=<task_id> collavre update 123 --desc "Revised"
```

## Commands

### List root creatives
```bash
collavre list
collavre list --level 5              # deeper tree
collavre list --format json          # structured output
```

### Get a creative subtree
```bash
collavre get 123
collavre get 123 --level 5 --comments
```

### Search
```bash
collavre search "project name"
collavre search "urgent" --tags "v2"
```

### Create
```bash
collavre create --parent 123 --desc "New task"
collavre create --parent 123 --file note.md
collavre create --parent 123 --stdin < note.md
```
Before writing, read the parent and its siblings (`collavre get <parent> --level 2`)
and match their shape. Where the siblings are one-line titles, write a one-line
title and put the detail in child Creatives under it (`collavre import --parent
<new id>`, or further `create` calls).

A Creative is one block: a title, or one short piece of information of at most
5 lines. When the content is longer than that, or carries an image, table or
code block besides its first line, the server keeps the first line as the
block's title and files the rest under it as child Creatives (headings nest,
each table or code block stays one block, plain lines become one block each).
The response lists them under `children`. A first line that is not a short title
(100 characters or fewer) is refused: put a one-line title first. One table or
one code block on its own, raw HTML such as a slide, a Ruby tool definition and
a workflow rule are stored whole.

### Update
```bash
collavre update 456 --desc "Updated title"
collavre update 456 --progress 1.0        # mark complete (leaf only)
collavre update 456 --parent 789           # move
```
The same shape and block rules apply to `--desc`: content longer than one block
keeps its first line as the title, and the rest is added under the Creative as
children, after any existing children (which are kept).

### Import markdown
```bash
collavre import --parent 123 --file plan.md
collavre import --parent 123 --stdin < plan.md
echo "# Quick\n## Plan" | collavre import --parent 123 --stdin
```

### Attach a file
```bash
collavre attach --creative 123 --file ./hero.png    # png/mp4/pdf/svg
```
Uploads the raw bytes over a bearer multipart endpoint. Each file goes into its
own new child Creative under the target, named after the file; the target's own
description is not changed. The response returns the child's id as
`creative_id`. Use this for binary files on disk. For inline agent-generated
text (markdown/html/svg source), use the `creative_attach_files_service` tool
with `files: [{ filename, content }]`; it files each one under the target the
same way.

### Batch operations
```bash
collavre batch --file ops.json
```

ops.json format:
```json
[
  { "action": "create", "parent_id": 100, "description": "Task A" },
  { "action": "update", "id": 200, "progress": 1.0 },
  { "action": "delete", "id": 300 }
]
```

### Topics and messages

Topics are conversation threads on a Creative — and the unit of agent
concurrency. Tasks in the same topic are serialized (one runs, the rest queue);
tasks in different topics run in parallel. There is no dedicated CLI verb yet;
drive them through `collavre tool run`:

```bash
# See what topics exist and how much conversation each holds
collavre tool run topic_list --json '{"creative_id": 8849}'

# Summarize three topics at once — first page only; offset/limit apply per topic
collavre tool run topic_messages --json '{"topic_ids": "12,45,78", "limit": 100}'

# Continue each topic separately with its own cursor and snapshot id
collavre tool run topic_messages --json '{"topic_ids": 12, "offset": 100, "cursor": "1770000000000000:989:1770000001000000:1770000002000000", "max_message_id": 9931}'

# Continue inside one clipped message, preserving its row cursor
collavre tool run topic_messages --json '{"topic_ids": 12, "offset": 100, "cursor": "1770000000000000:989:1770000001000000:1770000002000000", "content_offset": 28400, "max_message_id": 9931}'

# Fan work out: one topic per unit of work, with an agent pinned to each;
# keep each returned topic id for the initial-message calls
collavre tool run topic_create --json '{"creative_id": 8849, "name": "Research", "primary_agent": "Dev1Claude"}'
collavre tool run topic_create --json '{"creative_id": 8849, "name": "Delivery", "primary_agent": "Dev1Claude"}'

# Start the pinned agent independently in both topics
collavre tool run topic_message_create --json '{"topic_id": 12, "content": "Research the API options and report your recommendation."}'
collavre tool run topic_message_create --json '{"topic_id": 13, "content": "Build the selected approach and verify it."}'

# Inspect current work, or check the comment_id returned by topic_message_create
collavre tool run topic_tasks --json '{"topic_id": 12}'
collavre tool run task_status --json '{"comment_id": 991}'

# Put a finished thread away (messages are kept and stay readable by id)
collavre tool run topic_update --json '{"topic_id": 12, "archived": true}'

# Move a complete thread, including its messages and read cursors
collavre tool run topic_move --json '{"topic_id": 13, "creative_id": 9023}'

# Carry the messages that still matter into a fresh topic
collavre tool run topic_branch --json '{"source_topic_id": 12, "comment_ids": "991,994"}'
```

`topic_messages` includes each comment image as a URL-bearing marker in the
message content. Image-only comments are not blank, and a long attachment list
uses the same `content_offset` continuation as long prose.

`task_status` includes descendant work. `not_started` means no task exists yet;
check again later if dispatch is pending. `needs_attention` takes priority over
`in_progress`, and `cancelled` is separate. `done` means the agent turns ended
successfully; read the returned reply summaries to verify the requested outcome.

### GitHub: git and gh without a local GitHub token
Collavre lends the GitHub account of the person who requested your task to local `git` and `gh`. The collavre helper keeps nothing on disk; git talks to GitHub directly.

```bash
# Once per machine (or --local for one repository)
collavre git-setup

# Name your task on every git / gh call
COLLAVRE_TASK_ID=<task_id> git push origin my-branch
COLLAVRE_TASK_ID=<task_id> collavre gh pr create --title "..." --body "..."
```

- Works only when the requester turned on "Allow AI agents to use my GitHub account" in the GitHub integration settings, and only for repositories linked to the task's creative (or its ancestors). The linked repository is a condition for lending, not a limit on the token: use it only for the repository you asked for.
- Never print or capture the token: do not call `/github/api/token` yourself, do not run `collavre git-credential get` by hand, and do not echo `GH_TOKEN`.
- A refusal is printed by git as `collavre: <reason>`; report it to the requester instead of working around it.

### Discover & run tools (meta)
```bash
collavre tool list                                # list available tools
collavre tool list --full                         # list with full details
collavre tool search "github"                     # search by name/description
collavre tool info <tool_name>                    # show tool parameters
collavre tool run <tool_name> --json '{"k":"v"}'  # run with JSON args
collavre tool run <tool_name> --key value         # run with flag args
```

## Create or edit a Ruby MCP tool

Use `meta_tool` to invoke `creative_create_service` or `creative_update_service`
with a Markdown Ruby code block following the `rails_mcp_engine` DSL. The
Creative is the source of truth; owner approval enables discovery and execution.
Read [Ruby tool authoring](references/tool-authoring.md) for the copyable example,
exact MCP calls, approval states, and edit workflow. Do not use CLI authoring
commands or bypass owner approval.

## Key Concepts

- **Tree structure**: Creatives nest via `parent_id`. Use `--level` to control depth.
- **Topics**: conversation threads on a Creative, and the concurrency unit — same
  topic serializes, different topics run in parallel. One topic = one thread
  reaching one conclusion; archive it when it gets there rather than reusing it.
- **Primary agent**: pinning an agent to a topic is exclusive — that agent alone
  answers there. Use it for a dedicated 1:1 channel; leave it unset for a thread
  several participants should hear.
- **Starting topic work**: after creating and pinning a topic, call
  `topic_message_create` with its initial instruction. Agent-authored messages
  dispatch as A2A work, so one coordinating agent can start independent work in
  several topics without impersonating a human. Do not call it on the topic the
  caller is currently handling; continue that work in the current turn instead.
- **Moving topics**: `topic_move` keeps the thread and its messages together,
  but Creative permissions stay with each Creative. Verify that participants
  can access the destination after moving. Wait for or cancel active agent work
  in the topic before moving it, and wait for dropped-message restoration to
  settle. Cancel recurring cron jobs that target the topic and recreate them
  after the move. Topics referenced by a Drop Trigger loop cannot move.
- **Progress**: Leaf = manual (0.0 or 1.0). Parent = auto-calculated from children.
- **Import**: Markdown headings/bullets become nested Creatives.
- **Batch**: All-or-nothing transaction. Requires approval.
- **Block size**: one Creative is a title or at most 5 lines, shaped like its siblings. Longer content is filed under its first line as children automatically; attachments always go into their own child.
- **Description format**: Written as Markdown (GitHub-Flavored: headings, bold/italic, lists, links, tables, code blocks, task lists). A single newline is a line break. Plain text is stored as-is.

For detailed MCP tool parameters, see [references/tool-reference.md](references/tool-reference.md).

### Start a keep loop

```bash
collavre tool run keep --max 10 --goal "Complete the task" --topic_id 123
```

The tool schema is `keep(max, agent_name, goal, topic_id)`: `topic_id` is
the final, required parameter; the others are optional. No `creative_id` is
needed. Omit `agent_name` to use normal topic routing. Requires write permission.

```json
{"action":"run","tool_name":"keep","arguments":{"max":10,"goal":"Complete the task","topic_id":123}}
```

This uses the same bounded loop as `/keep` in chat. Archived and reserved
topics and a second active loop are rejected. Agents cannot start work in
the topic they are currently handling.
