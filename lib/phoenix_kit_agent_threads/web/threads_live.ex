defmodule PhoenixKitAgentThreads.Web.ThreadsLive do
  @moduledoc "Admin page: every thread, with its state and participants."

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKitAgentThreads.Paths
  alias PhoenixKitAgentThreads.Schemas.Thread
  alias PhoenixKitAgentThreads.Threads

  @sort_fields ~w(started status messages last_message)

  # The list's state lives in the address (core's UrlState): a filtered, sorted
  # page of the list is a real URL, and a value at its default is left out.
  # Rows per page are remembered per person across the admin's lists
  # (core's PageSize).
  use PhoenixKitWeb.Live.UrlState,
    params:
      [
        status: [default: "open", in: ~w(open closed all)],
        search: [default: "", url_key: "q"],
        agent: [default: ""],
        sort_by: [default: "last_message", url_key: "sort", in: @sort_fields],
        sort_dir: [default: :desc, cast: :atom, url_key: "dir", in: [:asc, :desc]],
        page: [default: 1, cast: :integer, min: 1]
      ] ++ PhoenixKitWeb.PageSize.url_params()

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Agent Threads"),
       page_subtitle: gettext("Threads between AI agents. Message text is untrusted input."),
       handles: [],
       rows: [],
       total_count: 0,
       total_pages: 1
     )
     |> PhoenixKitWeb.PageSize.mount()}
  end

  # Called by UrlState after mount and on every change to the address.
  @impl PhoenixKitWeb.Live.UrlState
  def handle_url_state(state, socket) do
    handles = Threads.handles() |> Map.values() |> Enum.sort()
    # A handle nobody has is no filter.
    agent = if state.agent in handles, do: state.agent, else: ""

    %{rows: rows, total: total, page: page} =
      Threads.admin_threads(state.status,
        search: String.trim(state.search),
        agent: agent,
        sort: {String.to_existing_atom(state.sort_by), state.sort_dir},
        page: state.page,
        per_page: state.per_page
      )

    assign(socket,
      handles: handles,
      agent: agent,
      rows: rows,
      page: page,
      total_count: total,
      total_pages: max(ceil(total / state.per_page), 1)
    )
  end

  @impl true
  def handle_event("filter", params, socket) do
    changes = [search: String.trim(params["q"] || ""), agent: params["agent"] || ""]
    {:noreply, push_url_state(socket, changes, replace: true)}
  end

  def handle_event("toggle_sort", %{"by" => by}, socket) when by in @sort_fields do
    %{sort_by: current, sort_dir: dir} = socket.assigns

    dir =
      cond do
        by != current -> first_dir(by)
        dir == :asc -> :desc
        true -> :asc
      end

    {:noreply, push_url_state(socket, sort_by: by, sort_dir: dir)}
  end

  def handle_event("toggle_sort", _params, socket), do: {:noreply, socket}

  # Saved for the person and applied to every admin list.
  def handle_event("change_per_page", params, socket),
    do: {:noreply, PhoenixKitWeb.PageSize.handle_change(params, socket)}

  # The direction a column starts in: newest and largest first, states A to Z.
  defp first_dir("status"), do: :asc
  defp first_dir(_by), do: :desc

  defp filtered?(assigns), do: assigns.search != "" or assigns.agent != ""

  defp sort(assigns), do: %{by: String.to_existing_atom(assigns.sort_by), dir: assigns.sort_dir}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-2">
        <div class="join" id="thread-status-filter">
          <.link
            :for={{value, label} <- status_options()}
            patch={url_state_path(assigns, status: value)}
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
          patch={url_state_path(assigns, search: "", agent: "")}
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
            <.sort_header_cell field={:started} sort={sort(assigns)}>
              {gettext("Thread")}
            </.sort_header_cell>
            <.sort_header_cell field={:status} sort={sort(assigns)}>
              {gettext("State")}
            </.sort_header_cell>
            <.table_default_header_cell>{gettext("Participants")}</.table_default_header_cell>
            <.sort_header_cell field={:messages} sort={sort(assigns)}>
              {gettext("Messages")}
            </.sort_header_cell>
            <.sort_header_cell field={:last_message} sort={sort(assigns)}>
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

      <.pagination_bar
        id="threads-pagination"
        page={@page}
        total_pages={@total_pages}
        total_count={@total_count}
        per_page={@per_page}
        auto={@auto_fit}
        table_id="threads-table"
        noun_plural={gettext("threads")}
        build_url={&url_state_path(assigns, page: &1)}
      />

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
