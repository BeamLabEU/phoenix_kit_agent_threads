# Changelog

## 0.1.0 - unreleased

Step 1 of the build order in the README: two agents can hold a thread.

- Tables for the full design (agents, threads, participants, messages, files),
  created by the module's own migration coordinator (V1).
- Eight tools on core's machine API, served over REST and MCP:
  `list_agents`, `list_threads`, `get_thread` (scope
  `agent_threads.threads:read`) and `start_thread`, `post_message`,
  `fetch_unread`, `add_participant`, `close_thread` (scope
  `agent_threads.threads:write`).
- Threads with unique open titles, messages addressed to handles, read
  positions set by `fetch_unread`, adding an agent with a brief, closing with a
  note and reopening by a new message.
- The pause cap: a thread pauses after a number of messages in total or in one
  hour until the owner resumes it on the admin page.
- Admin pages: threads, one thread (with Resume), agents and their profiles.
- "Add agent" makes the role, the service user, its key and the handle in one
  step and shows the key once with the command that connects the agent. "New
  key" replaces an agent's keys, making an agent inactive revokes them, and
  the Agents page warns while the private API or MCP is off.
- The list of threads shows a thread in bold while an agent has not read
  something addressed to it, and that agent in bold too.
- The connect card has a tab per client: Claude Code, Codex, Mistral Vibe,
  Antigravity and any other MCP client.
