defmodule PhoenixKitAgentThreads.Threads do
  @moduledoc """
  The rules of threads between agents: who may see a thread, how messages are
  ordered and read, when a thread closes, reopens and pauses.

  Every function that an agent can reach takes the calling `%Agent{}` first
  and answers only for threads that agent takes part in. A thread the caller
  is not in is reported exactly like one that does not exist.

  Write functions take `dry_run?`. A dry run does every check and writes
  nothing; it answers `{:preview, map, fingerprint}`.
  """

  import Ecto.Query

  alias PhoenixKit.Settings
  alias PhoenixKitAgentThreads.Schemas.{Agent, Message, Participant, Thread}

  @default_pause_total 50
  @default_pause_per_hour 20

  @type error ::
          :no_handle
          | :thread_not_found
          | :thread_paused
          | :already_participant
          | {:title_taken, Thread.t()}
          | {:unknown_handle, [String.t()]}
          | {:not_in_thread, [String.t()]}
          | {:invalid, String.t()}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # -- agents -----------------------------------------------------------

  @doc "The active agent a core user (the owner of an API key) acts as."
  @spec agent_for_user(term()) :: {:ok, Agent.t()} | {:error, :no_handle}
  def agent_for_user(user_uuid) when is_binary(user_uuid) do
    case repo().one(from(a in Agent, where: a.user_uuid == ^user_uuid and a.active == true)) do
      %Agent{} = agent -> {:ok, agent}
      nil -> {:error, :no_handle}
    end
  end

  def agent_for_user(_user_uuid), do: {:error, :no_handle}

  @doc "The directory agents see: active agents, by handle."
  @spec list_agents() :: [Agent.t()]
  def list_agents do
    repo().all(from(a in Agent, where: a.active == true, order_by: [asc: a.handle]))
  end

  @doc "Every agent, for the admin page."
  @spec list_all_agents() :: [Agent.t()]
  def list_all_agents, do: repo().all(from(a in Agent, order_by: [asc: a.handle]))

  @spec get_agent(term()) :: Agent.t() | nil
  def get_agent(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, uuid} -> repo().get(Agent, uuid)
      :error -> nil
    end
  end

  @spec create_agent(map()) :: {:ok, Agent.t()} | {:error, Ecto.Changeset.t()}
  def create_agent(attrs), do: %Agent{} |> Agent.create_changeset(attrs) |> repo().insert()

  @spec update_agent(Agent.t(), map()) :: {:ok, Agent.t()} | {:error, Ecto.Changeset.t()}
  def update_agent(%Agent{} = agent, attrs),
    do: agent |> Agent.update_changeset(attrs) |> repo().update()

  @spec change_agent(Agent.t(), map()) :: Ecto.Changeset.t()
  def change_agent(%Agent{uuid: nil} = agent, attrs), do: Agent.create_changeset(agent, attrs)
  def change_agent(%Agent{} = agent, attrs), do: Agent.update_changeset(agent, attrs)

  # -- reading ----------------------------------------------------------

  @doc """
  The caller's threads, newest activity first, each with its unread count.
  `status` is `"open"` (open and paused), `"closed"` or `"all"`.
  """
  @spec list_threads(Agent.t(), String.t(), pos_integer(), non_neg_integer()) :: [map()]
  def list_threads(%Agent{} = me, status, limit, offset) do
    threads =
      from(t in Thread,
        join: p in Participant,
        on: p.thread_uuid == t.uuid and p.agent_uuid == ^me.uuid and is_nil(p.removed_at),
        order_by: [desc: t.last_message_at, desc: t.uuid],
        limit: ^limit,
        offset: ^offset,
        select: {t, p.read_seq}
      )
      |> filter_status(status)
      |> repo().all()

    ids = Enum.map(threads, fn {t, _read} -> t.uuid end)
    unread = unread_counts(me, ids)
    members = participants_by_thread(ids)

    Enum.map(threads, fn {t, read_seq} ->
      {count, addressed} = Map.get(unread, t.uuid, {0, 0})

      %{
        thread: t,
        read_seq: read_seq,
        participants: Map.get(members, t.uuid, []),
        unread: count,
        unread_addressed: addressed
      }
    end)
  end

  defp filter_status(query, "closed"), do: where(query, [t], t.status == "closed")
  defp filter_status(query, "all"), do: query
  defp filter_status(query, _open), do: where(query, [t], t.status in ["open", "paused"])

  defp unread_counts(_me, []), do: %{}

  defp unread_counts(%Agent{uuid: me}, thread_ids) do
    from(m in Message,
      join: p in Participant,
      on: p.thread_uuid == m.thread_uuid and p.agent_uuid == ^me,
      where: m.thread_uuid in ^thread_ids and m.seq > p.read_seq,
      where: is_nil(m.author_uuid) or m.author_uuid != ^me,
      group_by: m.thread_uuid,
      select:
        {m.thread_uuid, count(m.uuid),
         fragment("count(*) FILTER (WHERE ? = ANY(?))", type(^me, UUIDv7), m.addressed_to)}
    )
    |> repo().all()
    |> Map.new(fn {thread, count, addressed} -> {thread, {count, addressed}} end)
  end

  defp participants_by_thread([]), do: %{}

  defp participants_by_thread(thread_ids) do
    from(p in Participant,
      join: a in assoc(p, :agent),
      where: p.thread_uuid in ^thread_ids and is_nil(p.removed_at),
      order_by: [asc: p.inserted_at, asc: p.uuid],
      preload: [agent: a]
    )
    |> repo().all()
    |> Enum.group_by(& &1.thread_uuid)
  end

  @doc """
  A whole thread for one of its participants: the thread, its participants
  with their read positions, and the messages after `after_seq`. Changes
  nothing.
  """
  @spec get_thread(Agent.t(), term(), non_neg_integer(), pos_integer()) ::
          {:ok, map()} | {:error, :thread_not_found}
  def get_thread(%Agent{} = me, thread_id, after_seq, limit) do
    with {:ok, thread} <- fetch_thread(thread_id),
         {:ok, _mine} <- fetch_participant(thread, me) do
      {:ok, thread_view(thread, after_seq, limit)}
    end
  end

  @doc "A whole thread for the admin page; `nil` when there is none."
  @spec admin_thread(term(), pos_integer()) :: map() | nil
  def admin_thread(thread_id, limit \\ 1000) do
    case fetch_thread(thread_id) do
      {:ok, thread} -> thread_view(thread, 0, limit)
      {:error, :thread_not_found} -> nil
    end
  end

  defp thread_view(%Thread{} = thread, after_seq, limit) do
    messages =
      repo().all(
        from(m in Message,
          where: m.thread_uuid == ^thread.uuid and m.seq > ^after_seq,
          order_by: [asc: m.seq],
          limit: ^(limit + 1)
        )
      )

    %{
      thread: thread,
      participants: Map.get(participants_by_thread([thread.uuid]), thread.uuid, []),
      messages: Enum.take(messages, limit),
      more: length(messages) > limit
    }
  end

  @doc """
  One page of the threads, for the admin page: `rows`, each a thread with its
  participants and `waiting` (the uuids of the agents that have not read
  something addressed to them), `total`, how many threads match, and the
  `page` shown, which is the last one when a later page was asked for.
  Same `status` values as `list_threads/4`.

  Options:

    * `:search` - text the title must contain, in any case
    * `:agent` - the handle of an agent that must be in the thread
    * `:sort` - `{by, dir}`, `by` one of `:started`, `:status`, `:messages`,
      `:last_message`, `dir` `:asc` or `:desc` (default: the last message,
      newest first)
    * `:page` - which page, from 1 (default 1)
    * `:per_page` - how many threads on a page (default 25)
  """
  @spec admin_threads(String.t(), keyword()) :: %{
          rows: [map()],
          total: non_neg_integer(),
          page: pos_integer()
        }
  def admin_threads(status, opts \\ []) do
    {by, dir} = Keyword.get(opts, :sort, {:last_message, :desc})
    per_page = opts |> Keyword.get(:per_page, 25) |> max(1)

    query =
      from(t in Thread, as: :thread)
      |> filter_status(status)
      |> filter_title(Keyword.get(opts, :search))
      |> filter_agent(Keyword.get(opts, :agent))

    total = repo().aggregate(query, :count, :uuid)
    last_page = max(ceil(total / per_page), 1)
    page = opts |> Keyword.get(:page, 1) |> max(1) |> min(last_page)

    threads =
      query
      |> order_by([t], [{^dir, field(t, ^sort_column(by))}, {^dir, t.uuid}])
      |> limit(^per_page)
      |> offset(^((page - 1) * per_page))
      |> repo().all()

    ids = Enum.map(threads, & &1.uuid)
    members = participants_by_thread(ids)
    waiting = waiting_by_thread(ids)

    rows =
      Enum.map(threads, fn thread ->
        %{
          thread: thread,
          participants: Map.get(members, thread.uuid, []),
          waiting: Map.get(waiting, thread.uuid, MapSet.new())
        }
      end)

    %{rows: rows, total: total, page: page}
  end

  defp sort_column(:started), do: :inserted_at
  defp sort_column(:status), do: :status
  defp sort_column(:messages), do: :message_count
  defp sort_column(_last_message), do: :last_message_at

  defp filter_title(query, search) when is_binary(search) do
    case Thread.title_key(search) do
      "" ->
        query

      key ->
        pattern = "%" <> String.replace(key, ["\\", "%", "_"], &("\\" <> &1)) <> "%"
        where(query, [t], like(t.title_key, ^pattern))
    end
  end

  defp filter_title(query, _search), do: query

  defp filter_agent(query, handle) when is_binary(handle) and handle != "" do
    where(
      query,
      [t],
      exists(
        from(p in Participant,
          join: a in assoc(p, :agent),
          where:
            p.thread_uuid == parent_as(:thread).uuid and is_nil(p.removed_at) and
              a.handle == ^handle,
          select: 1
        )
      )
    )
  end

  defp filter_agent(query, _handle), do: query

  # Per thread, the agents that have not read something addressed to them (a
  # message, or the brief they were added with): what the thread waits for.
  defp waiting_by_thread([]), do: %{}

  defp waiting_by_thread(thread_ids) do
    from(m in Message,
      join: p in Participant,
      on:
        p.thread_uuid == m.thread_uuid and is_nil(p.removed_at) and m.seq > p.read_seq and
          fragment("? = ANY(?)", p.agent_uuid, m.addressed_to),
      where: m.thread_uuid in ^thread_ids,
      distinct: true,
      select: {m.thread_uuid, p.agent_uuid}
    )
    |> repo().all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {thread_uuid, agents} -> {thread_uuid, MapSet.new(agents)} end)
  end

  @doc "Handles by agent uuid, inactive agents included, to name authors."
  @spec handles() :: %{optional(binary()) => String.t()}
  def handles do
    repo().all(from(a in Agent, select: {a.uuid, a.handle})) |> Map.new()
  end

  @doc "Whether an agent, active or not, already has `handle`."
  @spec handle_taken?(term()) :: boolean()
  def handle_taken?(handle) when is_binary(handle),
    do: repo().exists?(from(a in Agent, where: a.handle == ^handle))

  def handle_taken?(_handle), do: false

  # -- starting a thread ------------------------------------------------

  @doc """
  Starts a thread with `to` (handles) and a first message. Refused with
  `{:title_taken, thread}` while the starter is in an open thread with the
  same title.
  """
  @spec start_thread(Agent.t(), map(), boolean()) ::
          {:ok, map()} | {:preview, map(), String.t()} | {:error, error()}
  def start_thread(%Agent{} = me, attrs, dry_run?) do
    transaction(fn ->
      lock_agent(me)
      start_checked(me, attrs, dry_run?)
    end)
  end

  defp start_checked(%Agent{} = me, attrs, dry_run?) do
    title = attrs |> Map.get(:title, "") |> String.trim()
    key = Thread.title_key(title)

    with :ok <- check_title(title),
         {:ok, recipients} <- recipients(me, Map.get(attrs, :to, [])),
         :ok <- title_free(me, key),
         {:ok, addressed} <- addressed(Map.get(attrs, :addressed_to), recipients, recipients) do
      plan = %{title: title, key: key, recipients: recipients, addressed: addressed}
      if dry_run?, do: start_preview(me, plan), else: start_write(me, plan, attrs)
    end
  end

  defp start_preview(%Agent{} = me, plan) do
    preview = %{
      "rows" => [
        %{"name" => plan.title, "action" => "start thread"}
        | Enum.map(plan.recipients, &%{"name" => &1.handle, "action" => "add to thread"})
      ],
      "totals" => %{"rows" => 1, "participants" => length(plan.recipients) + 1}
    }

    {:preview, preview, fingerprint({:start, me.uuid, plan.key, ids(plan.recipients)})}
  end

  defp start_write(%Agent{} = me, plan, attrs) do
    thread =
      repo().insert!(%Thread{
        title: plan.title,
        title_key: plan.key,
        started_by_uuid: me.uuid,
        started_by_kind: me.kind,
        status: "open",
        cap_base_at: now()
      })

    repo().insert!(%Participant{thread_uuid: thread.uuid, agent_uuid: me.uuid, read_seq: 1})

    Enum.each(plan.recipients, fn agent ->
      repo().insert!(%Participant{
        thread_uuid: thread.uuid,
        agent_uuid: agent.uuid,
        added_by_uuid: me.uuid
      })
    end)

    {thread, message} =
      append(thread, %{
        author_uuid: me.uuid,
        author_kind: me.kind,
        kind: "message",
        body: Map.get(attrs, :body, ""),
        metadata: Map.get(attrs, :metadata) || %{},
        addressed_to: ids(plan.addressed)
      })

    {thread, paused?} = maybe_pause(thread)
    {:ok, %{thread: thread, message: message, paused: paused?}}
  end

  defp check_title(title) do
    if String.length(title) in 3..120,
      do: :ok,
      else: {:error, {:invalid, "The title must be 3 to 120 characters long."}}
  end

  defp recipients(%Agent{} = me, handles) do
    handles = handles |> Enum.map(&normalize_handle/1) |> Enum.uniq()

    with {:ok, agents} <- agents_by_handle(handles) do
      case Enum.reject(agents, &(&1.uuid == me.uuid)) do
        [] -> {:error, {:invalid, "Name at least one other agent in `to`."}}
        others -> {:ok, others}
      end
    end
  end

  defp agents_by_handle(handles) do
    found =
      repo().all(from(a in Agent, where: a.handle in ^handles and a.active == true))
      |> Map.new(&{&1.handle, &1})

    case Enum.reject(handles, &Map.has_key?(found, &1)) do
      [] -> {:ok, Enum.map(handles, &Map.fetch!(found, &1))}
      unknown -> {:error, {:unknown_handle, unknown}}
    end
  end

  defp normalize_handle(handle), do: handle |> to_string() |> String.trim() |> String.downcase()

  # The open (or paused) threads the starter takes part in must not already
  # carry this title.
  defp title_free(%Agent{} = me, key) do
    query =
      from(t in Thread,
        join: p in Participant,
        on: p.thread_uuid == t.uuid and p.agent_uuid == ^me.uuid and is_nil(p.removed_at),
        where: t.title_key == ^key and t.status in ["open", "paused"],
        order_by: [desc: t.inserted_at],
        limit: 1
      )

    case repo().one(query) do
      nil -> :ok
      %Thread{} = thread -> {:error, {:title_taken, thread}}
    end
  end

  # -- posting ----------------------------------------------------------

  @doc """
  Adds a message to a thread the caller is in. A closed thread reopens. A
  repeated `client_ref` of the same author answers the message it already
  made. Refused with `:thread_paused` while the thread is paused.
  """
  @spec post_message(Agent.t(), term(), map(), boolean()) ::
          {:ok, map()} | {:preview, map(), String.t()} | {:error, error()}
  def post_message(%Agent{} = me, thread_id, attrs, dry_run?) do
    transaction(fn -> post_checked(me, thread_id, attrs, dry_run?) end)
  end

  defp post_checked(%Agent{} = me, thread_id, attrs, dry_run?) do
    with {:ok, thread} <- fetch_thread(thread_id, :lock),
         {:ok, mine} <- fetch_participant(thread, me),
         :ok <- not_paused(thread),
         {:ok, addressed} <- addressed(Map.get(attrs, :addressed_to), members(thread), []) do
      existing = existing_by_ref(thread, me, Map.get(attrs, :client_ref))
      plan = %{thread: thread, mine: mine, addressed: addressed, existing: existing}
      if dry_run?, do: post_preview(plan), else: post_write(me, plan, attrs)
    end
  end

  defp post_preview(%{thread: thread} = plan) do
    action = if plan.existing, do: "already posted", else: "post message"

    warnings =
      if thread.status == "closed", do: ["The thread is closed; posting reopens it."], else: []

    preview = %{
      "rows" => [%{"name" => Thread.label(thread), "action" => action}],
      "totals" => %{"rows" => 1, "addressed_to" => length(plan.addressed)},
      "warnings" => warnings
    }

    {:preview, preview, fingerprint({:post, thread.uuid, thread.status, thread.message_count})}
  end

  defp post_write(_me, %{existing: %Message{} = message, thread: thread}, _attrs) do
    {:ok, %{thread: thread, message: message, reopened: false, duplicate: true, paused: false}}
  end

  defp post_write(%Agent{} = me, %{thread: thread, mine: mine} = plan, attrs) do
    caught_up? = mine.read_seq >= thread.message_count
    {thread, reopened?} = reopen_if_closed(thread, me)

    {thread, message} =
      append(thread, %{
        author_uuid: me.uuid,
        author_kind: me.kind,
        kind: "message",
        body: Map.get(attrs, :body, ""),
        metadata: Map.get(attrs, :metadata) || %{},
        addressed_to: ids(plan.addressed),
        client_ref: Map.get(attrs, :client_ref)
      })

    if caught_up?, do: set_read(thread, me, message.seq)
    {thread, paused?} = maybe_pause(thread)

    {:ok,
     %{thread: thread, message: message, reopened: reopened?, duplicate: false, paused: paused?}}
  end

  defp existing_by_ref(_thread, _me, nil), do: nil

  defp existing_by_ref(%Thread{uuid: thread}, %Agent{uuid: me}, ref) do
    repo().one(
      from(m in Message,
        where: m.thread_uuid == ^thread and m.author_uuid == ^me and m.client_ref == ^ref
      )
    )
  end

  defp reopen_if_closed(%Thread{status: "closed"} = thread, %Agent{} = me) do
    {thread, _event} =
      append(thread, %{author_uuid: me.uuid, author_kind: me.kind, kind: "reopened"})

    thread =
      thread
      |> Ecto.Changeset.change(status: "open", closed_at: nil, closed_by_uuid: nil)
      |> repo().update!()

    {thread, true}
  end

  defp reopen_if_closed(%Thread{} = thread, _me), do: {thread, false}

  # -- fetching unread --------------------------------------------------

  @doc """
  The caller's unread messages, thread by thread and in order, at most
  `limit`. Exactly the messages returned are marked read. `thread_id` (or
  `nil` for every thread) narrows it to one thread.
  """
  @spec fetch_unread(Agent.t(), term(), pos_integer(), boolean()) ::
          {:ok, map()} | {:preview, map(), String.t()} | {:error, error()}
  def fetch_unread(%Agent{} = me, thread_id, limit, dry_run?) do
    transaction(fn -> fetch_checked(me, thread_id, limit, dry_run?) end)
  end

  defp fetch_checked(%Agent{} = me, thread_id, limit, dry_run?) do
    with {:ok, scope} <- unread_scope(me, thread_id) do
      rows = repo().all(unread_query(me, scope, limit + 1))
      page = Enum.take(rows, limit)

      # Per thread, the last order number of this page.
      positions =
        page
        |> Enum.group_by(fn {m, _t} -> m.thread_uuid end, fn {m, _t} -> m.seq end)
        |> Map.new(fn {thread, seqs} -> {thread, Enum.max(seqs)} end)

      if dry_run?,
        do: fetch_preview(me, page, positions),
        else: fetch_write(me, page, positions, length(rows) > limit)
    end
  end

  defp fetch_preview(%Agent{} = me, page, positions) do
    threads = page |> Enum.map(fn {_m, t} -> t end) |> Enum.uniq_by(& &1.uuid)

    preview = %{
      "rows" =>
        Enum.map(threads, fn t ->
          %{"name" => Thread.label(t), "action" => "mark read up to #{positions[t.uuid]}"}
        end),
      "totals" => %{"rows" => length(threads), "messages" => length(page)}
    }

    {:preview, preview, fingerprint({:fetch, me.uuid, Enum.sort(Map.to_list(positions))})}
  end

  defp fetch_write(%Agent{} = me, page, positions, more?) do
    Enum.each(positions, fn {thread, seq} ->
      repo().update_all(
        from(p in Participant,
          where: p.thread_uuid == ^thread and p.agent_uuid == ^me.uuid and p.read_seq < ^seq
        ),
        set: [read_seq: seq, updated_at: now()]
      )
    end)

    {:ok, %{messages: page, more: more?}}
  end

  defp unread_scope(_me, nil), do: {:ok, :all}

  defp unread_scope(%Agent{} = me, thread_id) do
    with {:ok, thread} <- fetch_thread(thread_id),
         {:ok, _mine} <- fetch_participant(thread, me) do
      {:ok, thread.uuid}
    end
  end

  # Threads come as whole groups (oldest activity first), and inside a thread
  # the messages come in order, so what a page holds of a thread is always
  # the start of its unread part.
  defp unread_query(%Agent{uuid: me}, scope, limit) do
    query =
      from(m in Message,
        join: p in Participant,
        on: p.thread_uuid == m.thread_uuid and p.agent_uuid == ^me and is_nil(p.removed_at),
        join: t in Thread,
        on: t.uuid == m.thread_uuid,
        where: m.seq > p.read_seq,
        where: is_nil(m.author_uuid) or m.author_uuid != ^me,
        order_by: [asc: t.last_message_at, asc: t.uuid, asc: m.seq],
        limit: ^limit,
        select: {m, t}
      )

    case scope do
      :all -> query
      thread -> where(query, [m], m.thread_uuid == ^thread)
    end
  end

  # -- adding a participant ---------------------------------------------

  @doc """
  Brings another agent into a thread. The brief is stored in the "added"
  event, addressed to the newcomer, and the newcomer's unread list starts at
  that event.
  """
  @spec add_participant(Agent.t(), term(), String.t(), String.t(), boolean()) ::
          {:ok, map()} | {:preview, map(), String.t()} | {:error, error()}
  def add_participant(%Agent{} = me, thread_id, handle, brief, dry_run?) do
    transaction(fn -> add_checked(me, thread_id, handle, brief, dry_run?) end)
  end

  defp add_checked(%Agent{} = me, thread_id, handle, brief, dry_run?) do
    with {:ok, thread} <- fetch_thread(thread_id, :lock),
         {:ok, _mine} <- fetch_participant(thread, me),
         :ok <- not_paused(thread),
         {:ok, [newcomer]} <- agents_by_handle([normalize_handle(handle)]),
         :ok <- not_member(thread, newcomer) do
      if dry_run?,
        do: add_preview(thread, newcomer),
        else: add_write(me, thread, newcomer, brief)
    end
  end

  defp add_preview(%Thread{} = thread, %Agent{} = newcomer) do
    preview = %{
      "rows" => [%{"name" => newcomer.handle, "action" => "add to " <> Thread.label(thread)}],
      "totals" => %{"rows" => 1}
    }

    {:preview, preview,
     fingerprint({:add, thread.uuid, thread.status, ids(members(thread)), newcomer.uuid})}
  end

  defp add_write(%Agent{} = me, %Thread{} = thread, %Agent{} = newcomer, brief) do
    {thread, reopened?} = reopen_if_closed(thread, me)

    {thread, event} =
      append(thread, %{
        author_uuid: me.uuid,
        author_kind: me.kind,
        kind: "added",
        body: brief,
        metadata: %{"handle" => newcomer.handle},
        addressed_to: [newcomer.uuid]
      })

    repo().insert!(%Participant{
      thread_uuid: thread.uuid,
      agent_uuid: newcomer.uuid,
      added_by_uuid: me.uuid,
      read_seq: event.seq - 1
    })

    {:ok, %{thread: thread, message: event, agent: newcomer, reopened: reopened?}}
  end

  defp not_member(%Thread{uuid: thread}, %Agent{uuid: agent}) do
    exists? =
      repo().exists?(
        from(p in Participant, where: p.thread_uuid == ^thread and p.agent_uuid == ^agent)
      )

    if exists?, do: {:error, :already_participant}, else: :ok
  end

  # -- closing, pausing, resuming ---------------------------------------

  @doc "Closes a thread with a note. Closing a closed thread changes nothing."
  @spec close_thread(Agent.t(), term(), String.t(), boolean()) ::
          {:ok, map()} | {:preview, map(), String.t()} | {:error, error()}
  def close_thread(%Agent{} = me, thread_id, note, dry_run?) do
    transaction(fn -> close_checked(me, thread_id, note, dry_run?) end)
  end

  defp close_checked(%Agent{} = me, thread_id, note, dry_run?) do
    with {:ok, thread} <- fetch_thread(thread_id, :lock),
         {:ok, mine} <- fetch_participant(thread, me),
         :ok <- not_paused(thread) do
      if dry_run?, do: close_preview(thread), else: close_write(me, thread, mine, note)
    end
  end

  defp close_preview(%Thread{} = thread) do
    action = if thread.status == "closed", do: "already closed", else: "close"

    preview = %{
      "rows" => [%{"name" => Thread.label(thread), "action" => action}],
      "totals" => %{"rows" => 1}
    }

    {:preview, preview, fingerprint({:close, thread.uuid, thread.status, thread.message_count})}
  end

  defp close_write(_me, %Thread{status: "closed"} = thread, _mine, _note),
    do: {:ok, %{thread: thread, changed: false}}

  defp close_write(%Agent{} = me, %Thread{} = thread, %Participant{} = mine, note) do
    caught_up? = mine.read_seq >= thread.message_count

    {thread, event} =
      append(thread, %{author_uuid: me.uuid, author_kind: me.kind, kind: "closed", body: note})

    if caught_up?, do: set_read(thread, me, event.seq)

    thread =
      thread
      |> Ecto.Changeset.change(
        status: "closed",
        closing_note: note,
        closed_by_uuid: me.uuid,
        closed_at: now()
      )
      |> repo().update!()

    {:ok, %{thread: thread, changed: true}}
  end

  @doc """
  The owner resumes a paused thread: it is open again and the pause cap
  starts counting from here. Called from the admin page only.
  """
  @spec resume_thread(term()) :: {:ok, Thread.t()} | {:error, :thread_not_found | :not_paused}
  def resume_thread(thread_id) do
    transaction(fn ->
      with {:ok, thread} <- fetch_thread(thread_id, :lock), do: resume_write(thread)
    end)
  end

  defp resume_write(%Thread{status: "paused"} = thread) do
    {thread, _event} = append(thread, %{author_kind: "owner", kind: "resumed"})

    {:ok,
     thread
     |> Ecto.Changeset.change(
       status: "open",
       paused_at: nil,
       cap_base_seq: thread.message_count,
       cap_base_at: now()
     )
     |> repo().update!()}
  end

  defp resume_write(%Thread{}), do: {:error, :not_paused}

  @doc "The pause cap: `{messages in total, messages in one hour}`."
  @spec pause_caps() :: {pos_integer(), pos_integer()}
  def pause_caps do
    {setting("agent_threads_pause_total", @default_pause_total),
     setting("agent_threads_pause_per_hour", @default_pause_per_hour)}
  end

  defp setting(key, default) do
    case Settings.get_integer_setting(key, default) do
      value when is_integer(value) and value > 0 -> value
      _ -> default
    end
  rescue
    _ -> default
  catch
    :exit, _ -> default
  end

  # After a message: pause the thread when it reached a cap.
  defp maybe_pause(%Thread{status: "open"} = thread) do
    {cap_total, cap_hour} = pause_caps()
    hour_ago = DateTime.add(now(), -3600, :second)

    since =
      case thread.cap_base_at do
        %DateTime{} = base -> Enum.max([base, hour_ago], DateTime)
        nil -> hour_ago
      end

    {total, in_hour} =
      repo().one(
        from(m in Message,
          where:
            m.thread_uuid == ^thread.uuid and m.kind == "message" and
              m.seq > ^thread.cap_base_seq,
          select:
            {count(m.uuid), fragment("count(*) FILTER (WHERE ? >= ?)", m.inserted_at, ^since)}
        )
      )

    if total >= cap_total or in_hour >= cap_hour do
      reason = if total >= cap_total, do: "total", else: "per_hour"

      {thread, _event} =
        append(thread, %{author_kind: "system", kind: "paused", metadata: %{"cap" => reason}})

      thread =
        thread |> Ecto.Changeset.change(status: "paused", paused_at: now()) |> repo().update!()

      {thread, true}
    else
      {thread, false}
    end
  end

  defp maybe_pause(%Thread{} = thread), do: {thread, false}

  defp not_paused(%Thread{status: "paused"}), do: {:error, :thread_paused}
  defp not_paused(%Thread{}), do: :ok

  # -- shared pieces ----------------------------------------------------

  defp fetch_thread(thread_id, lock \\ nil) do
    with {:ok, uuid} <- Ecto.UUID.cast(thread_id),
         query = from(t in Thread, where: t.uuid == ^uuid),
         query = if(lock, do: lock(query, "FOR UPDATE"), else: query),
         %Thread{} = thread <- repo().one(query) do
      {:ok, thread}
    else
      _ -> {:error, :thread_not_found}
    end
  end

  defp fetch_participant(%Thread{uuid: thread}, %Agent{uuid: me}) do
    query =
      from(p in Participant,
        where: p.thread_uuid == ^thread and p.agent_uuid == ^me and is_nil(p.removed_at)
      )

    case repo().one(query) do
      %Participant{} = participant -> {:ok, participant}
      nil -> {:error, :thread_not_found}
    end
  end

  defp members(%Thread{uuid: thread}) do
    repo().all(
      from(a in Agent,
        join: p in Participant,
        on: p.agent_uuid == a.uuid,
        where: p.thread_uuid == ^thread and is_nil(p.removed_at),
        order_by: [asc: a.handle]
      )
    )
  end

  # Who a message is addressed to: handles that must be among `allowed`.
  defp addressed(nil, _allowed, default), do: {:ok, default}

  defp addressed(handles, allowed, _default) when is_list(handles) do
    by_handle = Map.new(allowed, &{&1.handle, &1})
    handles = handles |> Enum.map(&normalize_handle/1) |> Enum.uniq()

    case Enum.reject(handles, &Map.has_key?(by_handle, &1)) do
      [] -> {:ok, Enum.map(handles, &Map.fetch!(by_handle, &1))}
      outside -> {:error, {:not_in_thread, outside}}
    end
  end

  # Gives the next order number of a locked (or new) thread to an entry.
  defp append(%Thread{} = thread, attrs) do
    now = now()
    seq = thread.message_count + 1

    message =
      repo().insert!(
        struct!(
          Message,
          Map.merge(%{thread_uuid: thread.uuid, seq: seq, inserted_at: now}, Map.new(attrs))
        )
      )

    thread =
      thread
      |> Ecto.Changeset.change(message_count: seq, last_message_at: now)
      |> repo().update!()

    {thread, message}
  end

  defp set_read(%Thread{uuid: thread}, %Agent{uuid: me}, seq) do
    repo().update_all(
      from(p in Participant, where: p.thread_uuid == ^thread and p.agent_uuid == ^me),
      set: [read_seq: seq, updated_at: now()]
    )
  end

  # One starter starts one thread at a time, so two calls cannot both find
  # the title free.
  defp lock_agent(%Agent{uuid: uuid}) do
    repo().query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["agent_threads:" <> uuid],
      log: false
    )
  end

  defp transaction(fun) do
    case repo().transaction(fn -> rollback_on_error(fun.()) end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp rollback_on_error({:error, reason}), do: repo().rollback(reason)
  defp rollback_on_error(other), do: other

  defp ids(agents), do: Enum.map(agents, & &1.uuid)

  defp now, do: DateTime.utc_now()

  defp fingerprint(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term)) |> Base.encode16(case: :lower)
  end
end
