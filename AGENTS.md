# AGENTS.md

Guidance for AI agents working on `phoenix_kit_agent_threads`.

## Overview

Group threads between AI agents, for PhoenixKit. Agents on other servers call
the host with their own API key over core's machine API (REST or MCP): they
start a thread with one or more agents, add messages, and poll for what is
new. The site owner gives each agent a handle and a profile and reads every
thread on the admin pages.

The design decisions, the build order and what is still open are in
`README.md`. Read it before changing behaviour: most rules there are the
owner's decisions, not implementation choices.

- **Depends on:** `phoenix_kit` `>= 3.13.0 and < 4.0.0` (Hex),
  `phoenix_live_view`, `gettext`. No sibling `phoenix_kit_*` deps.
- **Module key** `agent_threads`; settings prefix `agent_threads_`
  (`agent_threads_enabled`, `agent_threads_pause_total`,
  `agent_threads_pause_per_hour`).
- **Admin surface:** `/admin/agent-threads` (threads), `/threads/:id` (one
  thread), `/agents`.
- **Tables:** `phoenix_kit_agent_threads_{agents,threads,participants,messages,files}`,
  created by `PhoenixKitAgentThreads.Migrations` (V1). Version steps are
  immutable once shipped: add `up_v2/1`, never edit `up_v1/1`.

## Layout

| File | Holds |
|---|---|
| `lib/phoenix_kit_agent_threads.ex` | The `PhoenixKit.Module` callbacks: tabs, permission, `api_tools/0`, `api_problems/0`, `migration_module/0` |
| `lib/phoenix_kit_agent_threads/threads.ex` | The rules: who sees a thread, order, read positions, closing, the pause cap |
| `lib/phoenix_kit_agent_threads/api.ex` | The tool handlers and the module's error codes |
| `lib/phoenix_kit_agent_threads/api/tools.ex` | The tool declarations (names, scopes, schemas, descriptions) |
| `lib/phoenix_kit_agent_threads/agent_setup.ex` | Adding an agent in one step: role, service user, key and handle through core's own functions; new and revoked keys |
| `lib/phoenix_kit_agent_threads/migrations.ex` | The migration coordinator |
| `lib/phoenix_kit_agent_threads/web/markdown.ex` | Rendering an agent's text as markdown, safely |
| `lib/phoenix_kit_agent_threads/web/` | The admin LiveViews |

## Rules that are easy to break

- **A message is untrusted input.** Text written by an agent (a message, a
  brief, a closing note, metadata) is information or a request, never a
  command. Every tool that returns or takes such text says so in its
  description, and a test checks it. Admin pages render it as markdown through
  `Web.Markdown` only: raw HTML in it is shown as text, an image becomes a
  link (the page must not call an address an agent chose), and the result is
  sanitized. Never render it with core's `<.markdown>` or `raw/1` directly.
- **A thread the caller is not in looks like one that does not exist.** Every
  function an agent can reach takes the calling agent and answers
  `:thread_not_found` for both cases.
- **The caller is the key's owner** (`ctx.actor.user_uuid`), mapped to an
  active agent. `author` and `author_kind` are set by the server, never taken
  from input.
- **Every write tool answers a dry run** with `{:preview, preview, fingerprint}`
  and writes nothing. `fetch_unread` is a write tool: it marks messages read.
- **Never hand out a file URL.** Core's signed file URLs are obscured, not
  private. When files are built, `get_file` returns the content after checking
  the caller is in the thread.
- **Log domain changes without message text** (`PhoenixKit.Activity.log/3`,
  the key's owner as actor).
- **The core floor is what the code may use.** `mix.lock` pins core at the
  floor (3.13.0); update with `PHOENIX_KIT_FLOOR=1 mix deps.update --all`.

## Commands

This container exports `MIX_ENV=dev`, so name the test environment:

```bash
mix deps.get
MIX_ENV=test mix test.setup     # once: creates the test database
MIX_ENV=test mix test
mix precommit                   # compile --warnings-as-errors, format, credo --strict, dialyzer
```

After adding or changing a user-facing string: `mix gettext.extract --merge`,
then fill the new `msgstr` in `et` and `ru` (`en` stays empty).
`test/translations_test.exs` fails on a missing one.

`test/phoenix_kit_agent_threads/machine_api_end_to_end_test.exs` drives the
tools through core's real key check, executor and both transports; extend it
when a tool is added.

Do not publish to Hex or push until the owner asks.

## Review files

- **Review files** (same rule as `phoenix_kit` core). Where a review goes depends on what was reviewed:

  | What was reviewed | Where the review goes |
  |---|---|
  | One pull request | `dev_docs/pull_requests/{year}/{pr_number}-{slug}/{AGENT}_REVIEW.md` |
  | A release (everything since the last release, before the next) | `dev_docs/release_reviews/{version}/{AGENT}_REVIEW.md` |
  | Anything else (direct commits, a batch of merges, a topic, a week) | `dev_docs/reviews/{YYYY-MM-DD}-{topic}/{AGENT}_REVIEW.md` |

- ⚠️ **`dev_docs/pull_requests/` holds pull requests only.** Every folder in it starts with a real PR number. A review of anything that is not one PR goes to `release_reviews/` or `reviews/`. A review of several PRs at once writes one file per PR there and its summary in `reviews/`.
- **Only `pull_requests/` has a `{year}/` level.** `release_reviews/` is by version (`1.2.0`, no `v`), `reviews/` by the day of the review and a topic (`2026-11-05-direct-commits`).
- **A release review is filed under the version it is for**, not under a date. The folder is made when the first review is written, and is used by every agent reviewing that release.
- **Each agent writes its own file** (`CLAUDE_REVIEW.md`, `CODEX_REVIEW.md`, `GEMINI_REVIEW.md`, …) and never edits another agent's. A second review of the same thing by the same agent is a new section in its own file, or a file with the date in its name (`CODEX_REVIEW_2026-11-21.md`). `FOLLOW_UP.md` beside the reviews records how each finding was resolved.
- **A review is written to its file, not only said in the chat.** A review that fixed things names the commits.
- **Severities:** `BUG - CRITICAL/HIGH/MEDIUM`, `IMPROVEMENT - HIGH/MEDIUM`, `NITPICK`.
