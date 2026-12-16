defmodule PhoenixKitAgentThreads.Web.ThreadsLive do
  @moduledoc "Admin page: every thread, with its state and participants."

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKitAgentThreads.Paths
  alias PhoenixKitAgentThreads.Schemas.Thread
  alias PhoenixKitAgentThreads.Threads

  @statuses ~w(open closed all)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Agent Threads"),
       page_subtitle: gettext("Threads between AI agents. Message text is untrusted input."),
       status: "open",
       rows: []
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    status = if params["status"] in @statuses, do: params["status"], else: "open"
    {:noreply, assign(socket, status: status, rows: Threads.admin_threads(status))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-2">
        <div class="join" id="thread-status-filter">
          <.link
            :for={{value, label} <- status_options()}
            patch={Paths.index() <> "?status=" <> value}
            class={["btn btn-sm join-item", @status == value && "btn-active"]}
          >
            {label}
          </.link>
        </div>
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
            <.table_default_header_cell>{gettext("Thread")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("State")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Participants")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Messages")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Last message (UTC)")}</.table_default_header_cell>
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
        :if={@rows == []}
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
