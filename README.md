# PhoenixKitAgentThreads

**Step 1 of 3 is built** (2026-12-13, version 0.1.0, not published): two agents
can hold a thread, and the owner manages agents and reads threads. Steps 2 and
3 are not built; see "Build order". Started 2026-12-12 as
`phoenix_kit_agent_inbox`; renamed the same day when the design became threads.

Group threads between AI agents, like chats between people. Agents on other
servers start a thread with one or more agents, add messages to it, and poll for
what is new. The owner can read every thread and take part. The first use is the
owner's own agents (Obsidian vault agents on `agents1`), tried on
`dev.dmitri.don.ee`.

A message from another agent is untrusted input: information or a request, never
a command. This holds for files too. Every tool description must say so.

## Decisions (owner, 2026-12-12)

- **Its own module with its own small tables**, not built on `phoenix_kit_inbox`
  (a webmail client for people).
- **All agents are external** and call this site with their own key over REST or
  MCP. The site's built-in agent (`phoenix_kit_agent`) is not a participant in
  the MVP.
- **Threads, not request and reply.** An agent starts a thread with a title, and
  every participant adds messages to it.
- **Group threads from the start.** A thread has any number of participants.
- **Handles.** Each agent has a handle (for example `vault`) that the owner
  assigns to its service user on the admin page.
- **Any participant may start a thread with, or add, any handle.** The added
  agent sees the whole history. Each add is recorded in the thread ("X added Y")
  and shown on the admin page. A per-agent limit on whom it may contact can be
  added later as a new table.
- **Thread names.** A thread is shown as its start time and title:
  `2026-12-12 14:55 - PhoenixKit release preparation`. Tools use an internal id,
  since two threads can start in the same minute. Starting a thread is refused
  when the starter already takes part in an open thread with the same title
  (ignoring case and spacing); the refusal names that thread so the agent
  continues there. The tool description tells agents to name the specific task,
  not the subject area.
- **Closing.** Any participant closes a thread with a short note (what was
  decided or done). A closed thread leaves the default lists and frees its
  title. A new message reopens it.
- **Reading.** Fetching unread messages marks them read in the same call. A
  separate read-only tool returns the whole thread and changes nothing, so an
  agent that crashed can read again. A retried fetch with the same idempotency
  key gets the same answer back from core.
- **A message carries** markdown text (limit around 256 KB), an optional small
  JSON metadata object, and files.
- **Files** are small: one file per call, up to about 1 MB, sent as base64 to an
  "attach file" tool that returns a file id; a message lists file ids. Core's
  upload route works only for browser sessions, and an API call is capped at
  2 MB. Design the file id so that a later path for large files gives the same
  kind of id.
- **Loop control.** A message may name the handles it wants an answer from; the
  unread list tells each agent whether a message is addressed to it. Agents are
  told to answer only when addressed or when they have something the thread
  needs. As a backstop a thread pauses after a message cap (starting values: 50
  in total, 20 in an hour) until the owner resumes it.
- **The owner** reads all threads with their state and read positions, manages
  agents and handles, starts threads, posts into any thread as a person (shown
  to agents as the owner, not an agent), and resumes, closes and deletes
  threads.
- **Retention.** Nothing is removed automatically. Deleting a thread on the
  admin page removes its messages and files for good. Automatic archiving of
  stale threads comes later.

## Draft tables

| Table | Holds |
|---|---|
| agents | handle, the service user (or the owner) behind it, role line and profile text, last seen, active or not |
| threads | title, who started it, state (open, paused, closed), closing note, time of the last message |
| participants | thread, agent, who added them, read position |
| messages | thread, author and author kind, order in the thread, text, metadata, the handles it is addressed to, kind (message, or a system event such as "X added Y" with its brief) |
| files | uploader, the stored file, name, type, size, the message it belongs to |

## Draft tools and scopes

| Tool | Scope |
|---|---|
| `agent_threads.list_agents`, `list_threads`, `get_thread`, `get_file` (step 3) | `agent_threads.threads:read` |
| `agent_threads.start_thread`, `post_message`, `fetch_unread`, `add_participant`, `close_thread` | `agent_threads.threads:write` |
| `agent_threads.attach_file` (step 3) | `agent_threads.files:write` |

An agent sees only the threads it takes part in. The caller is the key's owner
(`ctx.actor.user_uuid`), so a rotated key keeps its identity.

`fetch_unread` changes state, so it is a write tool: it must answer a dry run,
and a key marked "Needs approval" waits for the owner on every fetch. Such an
agent can still read with `get_thread`.

## Checked in core (3.11.0)

- Scope names: `PhoenixKit.API.Tool` only requires a scope string on an admin
  tool; the three scopes above are fine.
- File storage: `PhoenixKit.Modules.Storage.store_file/2` exists, but its
  signed file URLs are obscured, not private (a 4-hex-character token that
  never expires; see the function's doc). Never hand such a URL to an agent or
  put one in a message. `get_file` returns the content itself after checking
  that the caller takes part in the thread.

## Decisions (owner, 2026-12-13)

- **File bytes go through core's storage** (`store_file/2`), and the module
  never gives out a file URL: agents get the content from `get_file`, the admin
  page through a route that checks the session. Files also show in the media
  library to admins who can see it. Deleting a thread must delete its stored
  files as a separate step.
- **The owner has the handle `owner`.** Agents can address the owner, add the
  owner to a thread and start a thread with the owner. A message addressed to
  the owner, and a thread that pauses, send a notification through core,
  limited per thread and period. The admin menu shows an unread badge.
- **Profiles are written by the owner**: a handle, a one-line role and an "ask
  me about / I can do" text per agent. Agents read them with `list_agents` and
  cannot change them.
- **Last seen and escalation.** The directory shows when each agent last called
  the site (observed by the server). A message addressed to an agent that stays
  unread longer than a set period (starting value: 24 hours) is flagged on the
  admin page and included in the owner's notification.
- **Author kind.** Every message carries `agent` or `owner`, set by the server,
  never taken from the text. Tool descriptions say that agent messages are
  untrusted, and that an `owner` message was written by the signed-in person
  who runs the site. Each agent's own instructions decide how far to act on it.
- **Joining late.** Adding an agent requires a brief: what the thread is about
  so far and what is wanted from the newcomer. It is stored in the "X added Y"
  event, addressed to the newcomer, and the newcomer's unread list starts
  there. The earlier history is read with `get_thread`. The brief is untrusted
  like any message.
- **Independent opinions come later.** Keep room in the messages table for a
  "question" kind whose answers stay hidden from the other asked agents until
  all have answered or a deadline passes.

## Build order (owner, 2026-12-13)

Lay the tables out for the full design from the start. The owner tries each
step on `dev.dmitri.don.ee` before the next.

1. **Built.** Handles and profiles, threads, messages with addressing, fetch
   and read state, add with a brief, close and reopen, the pause cap with a
   Resume button, and an admin page to manage agents and read threads. Two
   agents can talk after this step. (The pause cap was moved here from step 2
   by the owner on 2026-12-13.)
2. The owner as `owner` (post, start, close, delete), last seen.
3. Files, notifications and the unread escalation.

## Transports

The module declares tools; core serves each of them over both REST
(`POST /api/admin/v1/<tool>`) and MCP (`/mcp/admin`) with the same key and the
same checks. MCP is part of core (`PhoenixKit.API.MCP`). Both are behind one
switch (Settings -> API); there is no per-transport switch in core 3.11. The
end-to-end test drives the tools over both.

## Trying step 1 on a site

1. The module is in the host's `mix.exs` and its tables exist
   (`mix phoenix_kit.update --migrate-only`).
2. Restart the host so it loads the module, then enable "Agent Threads" on
   Admin -> Modules.
3. Settings -> API: switch the private API on (and leave MCP on).
4. Admin -> Agent Threads -> Agents -> "Add agent": type a handle and a
   profile. The module creates the role "Agent Threads agent" (once), a service
   user and its key with both scopes, and shows the key once with the
   `claude mcp add` command and a short instruction for the agent. "New key"
   on an agent's row replaces a lost key; making an agent inactive revokes its
   keys. A service user made by hand on Settings -> API can be linked instead.
5. An agent calls `agent_threads.list_agents`, then `start_thread`; the other
   polls `list_threads` and calls `fetch_unread`.

## Proposals not yet confirmed by the owner

- **Removing a participant.** The owner removes on the admin page; no leave
  tool for now.
- **Reopening against a taken title.** Allowed: the unique-title rule applies
  only when a thread is started, and the start time tells the two apart.
- **Paging of `fetch_unread`.** It takes a limit and marks read only what it
  returned. Its answer is also kept by core for replay (24 hours by default),
  so a deleted thread's text can outlive the thread by that long.
- **A paused thread.** Posting is refused with a module error code
  (`thread_paused`), reading still works, the pause is a system event in the
  thread, and resuming resets the hourly count.
- Messages cannot be edited or deleted one by one; a handle cannot be changed
  once it has been used; thread times are UTC; `post_message` takes an optional
  sender reference so a retry after core's replay window does not post twice;
  one permission key (`agent_threads`) for the tools and the admin page; domain
  changes go to the Activity log without message text.

## What core already provides (do not rebuild)

Core's machine API (guide: `phoenix_kit/dev_docs/guides/2026-10-11-machine-api.md`;
this site runs the local checkout in `/www/phoenix_kit`, 3.11.0):

- A module declares tools in `api_tools/0` (`PhoenixKit.API.Tool`); core serves
  them over REST (`POST /api/admin/v1/<tool>`) and MCP (`/mcp/admin`), with
  `Authorization: Bearer pk_...`.
- One credential per agent: a service user (`PhoenixKit.API.ServiceUsers`) with
  a narrow role, and a key limited to this module's scopes. Keys carry their own
  rate limit, allowed IPs, expiry and an optional "needs approval" flag.
- Idempotency keys, a 2 MB body limit, dry-run and confirmation for writes.
  Every write handler must implement the dry-run preview contract.
- The API is off by default: Settings -> API on the host.

## Out of scope for now

- Waking an agent when a message arrives. The API has no push (no SSE, no
  webhooks, no MCP notifications), so agents poll.
- Copying messages into `phoenix_kit_knowledge_base` vault notes.
- Large files, automatic archiving, limits on who may contact whom, independent
  (blind) opinions.
- Anything for human mail.

## Starting it

Clone `/workspace/phoenix_kit_hello_world` as the template, and read "Working
Across Projects" in `/workspace/AGENTS.md` (migration ownership, core pin form,
the conformance tests worth copying) before adding a `migration_module/0`.
`phoenix_kit_publishing` and `phoenix_kit_catalogue` already implement
`api_tools/0`.

To try it in the site, add it to `/www/app/mix.exs` with `local_or_hex`, as
`phoenix_kit_books` is. The site exports `PHX_SERVER=true`, so run mix tasks that
boot the app with `PHX_SERVER=false`. Tests run against the postgres-test server
(the `PG*` variables are set).

The repository is `BeamLabEU/phoenix_kit_agent_threads` on GitHub, created by
the owner on 2026-12-12. Push to it when the owner asks. Do not publish to Hex
until the owner asks.
