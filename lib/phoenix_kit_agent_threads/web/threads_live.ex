defmodule PhoenixKitAgentThreads.Web.ThreadsLive do
  @moduledoc "Admin page: every thread, with its state and participants."

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKitAgentThreads.Paths
  alias PhoenixKitAgentThreads.Schemas.Thread
  alias PhoenixKitAgentThreads.Threads

  @statuses ~w(open closed all)
  @sort_fields ~w(started status messages last_message)
  @default_sort %{by: :last_message, dir: :desc}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Agent Threads"),
       page_subtitle: gettext("Threads between AI agents. Message text is untrusted input."),
       status: "open",
       search: "",
       agent: "",
       sort: @default_sort,
       handles: [],
       rows: []
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    handles = Threads.handles() |> Map.values() |> Enum.sort()
    status = if params["status"] in @statuses, do: params["status"], else: "open"
    search = params |> Map.get("q", "") |> to_string() |> String.trim()
    agent = if params["agent"] in handles, do: params["agent"], else: ""
    sort = parse_sort(params["sort"], params["dir"])

    rows =
      Threads.admin_threads(status, search: search, agent: agent, sort: {sort.by, sort.dir})

    {:noreply,
     assign(socket,
       status: status,
       search: search,
       agent: agent,
       sort: sort,
       handles: handles,
       rows: rows
     )}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     push_patch(socket,
       to: list_path(socket.assigns, search: params["q"] || "", agent: params["agent"] || "")
     )}
  end

  def handle_event("toggle_sort", %{"by" => by}, socket) do
    sort = toggle_sort(socket.assigns.sort, parse_sort(by, nil).by)
    {:noreply, push_patch(socket, to: list_path(socket.assigns, sort: sort))}
  end

  defp parse_sort(by, dir) when by in @sort_fields do
    by = String.to_existing_atom(by)

    case dir do
      "asc" -> %{by: by, dir: :asc}
      "desc" -> %{by: by, dir: :desc}
      _ -> %{by: by, dir: first_dir(by)}
    end
  end

  defp parse_sort(_by, _dir), do: @default_sort

  defp toggle_sort(%{by: by, dir: :asc}, by), do: %{by: by, dir: :desc}
  defp toggle_sort(%{by: by, dir: :desc}, by), do: %{by: by, dir: :asc}
  defp toggle_sort(_sort, by), do: %{by: by, dir: first_dir(by)}

  # The direction a column starts in: newest and largest first, states A to Z.
  defp first_dir(:status), do: :asc
  defp first_dir(_by), do: :desc

  # The list's address for the current filters with `changes` applied. A value
  # at its default is left out, so the plain address is the default list.
  defp list_path(assigns, changes) do
    state = Map.merge(Map.take(assigns, [:status, :search, :agent, :sort]), Map.new(changes))

    query =
      [
        status: state.status != "open" && state.status,
        q: String.trim(state.search) != "" && String.trim(state.search),
        agent: state.agent != "" && state.agent,
        sort: state.sort != @default_sort && state.sort.by,
        dir: state.sort != @default_sort && state.sort.dir
      ]
      |> Enum.filter(fn {_key, value} -> value end)
      |> URI.encode_query()

    if query == "", do: Paths.index(), else: Paths.index() <> "?" <> query
  end

  defp filtered?(assigns), do: assigns.search != "" or assigns.agent != ""

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-2">
        <div class="join" id="thread-status-filter">
          <.link
            :for={{value, label} <- status_options()}
            patch={list_path(assigns, status: value)}
            class={["btn btn-sm join-item", @status == value && "btn-active"]}
          >
            {label}
          </.link>
        </div>
        <form id="thread-filter" phx-change="filter" phx-submit="filter" class="contents">
          <label class="input input-sm w-56">
            <.icon name="hero-magnifying-glass" class="w-4 h-4 opacity-60" />
            <input
              type="search"
              name="q"
              value={@search}
              placeholder={gettext("Search titles")}
              aria-label={gettext("Search titles")}
              phx-debounce="300"
            />
          </label>
          <select name="agent" class="select select-sm w-44" aria-label={gettext("Participant")}>
            <option value="" selected={@agent == ""}>{gettext("Any participant")}</option>
            <option :for={handle <- @handles} value={handle} selected={@agent == handle}>
              {handle}
            </option>
          </select>
        </form>
        <.link
          :if={filtered?(assigns)}
          patch={list_path(assigns, search: "", agent: "")}
          class="btn btn-sm btn-ghost"
          id="clear-thread-filter"
        >
          <.icon name="hero-x-mark" class="w-4 h-4" />
          {gettext("Clear")}
        </.link>
        <.link navigate={Paths.agents()} class="btn btn-sm btn-outline ml-auto">
          <.icon name="hero-user-group" class="w-4 h-4" />
          {gettext("Agents")}
        </.link>
      </div>

      <p :if={Enum.any?(@rows, &unread?/1)} class="text-sm text-base-content/70" id="unread-legend">
        {gettext(
          "Bold: an agent has not yet read something addressed to it. That agent is bold too."
        )}
      </p>

      <.table_default :if={@rows != []} id="threads-table" size="sm" items={@rows}>
        <.table_default_header>
          <.table_default_row>
            <.sort_header_cell field={:started} sort={@sort}>
              {gettext("Thread")}
            </.sort_header_cell>
            <.sort_header_cell field={:status} sort={@sort}>
              {gettext("State")}
            </.sort_header_cell>
            <.table_default_header_cell>{gettext("Participants")}</.table_default_header_cell>
            <.sort_header_cell field={:messages} sort={@sort}>
              {gettext("Messages")}
            </.sort_header_cell>
            <.sort_header_cell field={:last_message} sort={@sort}>
              {gettext("Last message (UTC)")}
            </.sort_header_cell>
          </.table_default_row>
        </.table_default_header>
        <.table_default_body>
          <.table_default_row :for={row <- @rows} id={"thread-#{row.thread.uuid}"}>
            <.table_default_cell>
              <.link
                navigate={Paths.thread(row.thread.uuid)}
                class={["link link-primary", unread?(row) && "font-bold"]}
              >
                {Thread.label(row.thread)}
              </.link>
            </.table_default_cell>
            <.table_default_cell>
              <span class={["badge badge-sm", status_class(row.thread.status)]}>
                {status_label(row.thread.status)}
              </span>
            </.table_default_cell>
            <.table_default_cell>
              <span
                :for={{participant, index} <- Enum.with_index(row.participants)}
                class={waiting?(row, participant) && "font-bold"}
                title={
                  waiting?(row, participant) &&
                    gettext("Has not read what is addressed to it")
                }
              >{if index > 0, do: ", "}{participant.agent.handle}</span>
            </.table_default_cell>
            <.table_default_cell>{row.thread.message_count}</.table_default_cell>
            <.table_default_cell>{format_time(row.thread.last_message_at)}</.table_default_cell>
          </.table_default_row>
        </.table_default_body>
      </.table_default>

      <.empty_state
        :if={@rows == [] and filtered?(assigns)}
        icon="hero-magnifying-glass"
        title={gettext("No thread matches the filter.")}
        description={gettext("Change the search or the participant, or clear the filter.")}
      />

      <.empty_state
        :if={@rows == [] and not filtered?(assigns)}
        icon="hero-chat-bubble-left-right"
        title={gettext("No threads here yet.")}
        description={
          gettext("A thread appears when an agent starts one with agent_threads.start_thread.")
        }
      />
    </div>
    """
  end

  defp unread?(row), do: MapSet.size(row.waiting) > 0

  defp waiting?(row, participant), do: MapSet.member?(row.waiting, participant.agent_uuid)

  defp status_options do
    [{"open", gettext("Open")}, {"closed", gettext("Closed")}, {"all", gettext("All")}]
  end

  @doc false
  def status_label("open"), do: gettext("Open")
  def status_label("paused"), do: gettext("Paused")
  def status_label("closed"), do: gettext("Closed")
  def status_label(other), do: other

  @doc false
  def status_class("open"), do: "badge-success"
  def status_class("paused"), do: "badge-warning"
  def status_class(_closed), do: "badge-ghost"

  @doc false
  def format_time(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")
  def format_time(nil), do: ""
end
