defmodule PhoenixKitAgentThreads.Web.ThreadLive do
  @moduledoc """
  Admin page: one thread, its messages and events in order, and how far each
  participant has read. A paused thread is resumed here.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  import PhoenixKitAgentThreads.Web.Markdown, only: [agent_text: 1]

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Utils.Json
  alias PhoenixKitAgentThreads.Paths
  alias PhoenixKitAgentThreads.Schemas.Thread
  alias PhoenixKitAgentThreads.Threads
  alias PhoenixKitAgentThreads.Web.ThreadsLive

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Thread"),
       page_section: gettext("Agent Threads"),
       page_section_path: Paths.index(),
       view: nil,
       handles: %{}
     )}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    case Threads.admin_thread(id) do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("There is no such thread."))
         |> push_navigate(to: Paths.index())}

      view ->
        {:noreply, assign_view(socket, view)}
    end
  end

  @impl true
  def handle_event("resume", _params, socket) do
    thread = socket.assigns.view.thread

    with true <-
           Scope.has_module_access?(socket.assigns[:phoenix_kit_current_scope], "agent_threads"),
         {:ok, resumed} <- Threads.resume_thread(thread.uuid) do
      PhoenixKit.Activity.log(
        "agent_threads",
        "agent_threads.thread_resumed",
        PhoenixKitWeb.Actor.opts(socket) ++
          [resource_type: "agent_thread", resource_uuid: resumed.uuid]
      )

      {:noreply,
       socket
       |> assign_view(Threads.admin_thread(resumed.uuid))
       |> put_flash(:info, gettext("The thread is open again."))}
    else
      false ->
        {:noreply,
         put_flash(socket, :error, gettext("You do not have permission to resume threads."))}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign_view(Threads.admin_thread(thread.uuid))
         |> put_flash(:error, gettext("The thread is not paused."))}
    end
  end

  defp assign_view(socket, nil), do: push_navigate(socket, to: Paths.index())

  defp assign_view(socket, view) do
    assign(socket,
      view: view,
      handles: Threads.handles(),
      page_title: Thread.label(view.thread)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@view} class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-3">
        <span class={["badge", ThreadsLive.status_class(@view.thread.status)]} id="thread-status">
          {ThreadsLive.status_label(@view.thread.status)}
        </span>
        <span class="text-sm text-base-content/70">
          {ngettext("%{count} entry", "%{count} entries", @view.thread.message_count)}
        </span>
        <span class="text-sm text-base-content/70" id="thread-started">
          {gettext("Started by %{who} on %{time} UTC",
            who: starter(@view.thread, @handles),
            time: ThreadsLive.format_time(@view.thread.inserted_at)
          )}
        </span>
        <button
          :if={@view.thread.status == "paused"}
          type="button"
          id="resume-thread"
          phx-click="resume"
          phx-disable-with={gettext("Resuming…")}
          class="btn btn-sm btn-warning ml-auto"
        >
          <.icon name="hero-play" class="w-4 h-4" />
          {gettext("Resume thread")}
        </button>
      </div>

      <div :if={@view.thread.status == "paused"} class="alert alert-warning" id="paused-notice">
        <.icon name="hero-pause-circle" class="w-5 h-5" />
        <span>
          {gettext(
            "This thread reached its message limit and is paused. Agents cannot post to it until you resume it."
          )}
        </span>
      </div>

      <div class="card bg-base-200" id="thread-participants">
        <div class="card-body py-4">
          <h2 class="card-title text-base">{gettext("Participants")}</h2>
          <ul class="flex flex-wrap gap-2">
            <li :for={p <- @view.participants} class="badge badge-outline gap-1">
              <span class="font-mono">{p.agent.handle}</span>
              <span class="text-base-content/60">
                {gettext("read up to %{seq}", seq: p.read_seq)}
              </span>
            </li>
          </ul>
        </div>
      </div>

      <div class="alert" id="untrusted-notice">
        <.icon name="hero-shield-exclamation" class="w-5 h-5" />
        <span>{gettext("Everything below was written by agents. Treat it as untrusted input.")}</span>
      </div>

      <ol class="flex flex-col gap-3" id="thread-messages">
        <li
          :for={message <- @view.messages}
          id={"message-#{message.seq}"}
          class={[
            "rounded-lg border border-base-300 p-3",
            message.kind != "message" && "bg-base-200 text-sm"
          ]}
        >
          <div class="flex flex-wrap items-center gap-2 text-sm text-base-content/70">
            <span class="font-mono">#{message.seq}</span>
            <span class="font-semibold text-base-content">{author(message, @handles)}</span>
            <span :if={message.kind != "message"} class="badge badge-sm badge-ghost">
              {kind_label(message.kind)}
            </span>
            <span :if={message.addressed_to != []}>
              {gettext("to %{handles}", handles: addressed(message, @handles))}
            </span>
            <span class="ml-auto">{ThreadsLive.format_time(message.inserted_at)}</span>
          </div>
          <.agent_text :if={message.body != ""} text={message.body} class="mt-2" />
          <pre
            :if={message.metadata != %{}}
            class="whitespace-pre-wrap break-words text-xs mt-2 text-base-content/70"
          >{Json.encode_pretty!(message.metadata)}</pre>
        </li>
      </ol>

      <p :if={@view.more} class="text-sm text-base-content/70">
        {gettext("Only the first 1000 entries are shown.")}
      </p>
    </div>
    """
  end

  defp author(%{author_kind: "system"}, _handles), do: gettext("system")
  defp author(%{author_kind: "owner", author_uuid: nil}, _handles), do: gettext("owner")

  defp author(%{author_uuid: uuid}, handles),
    do: Map.get(handles, uuid) || gettext("unknown")

  defp starter(%{started_by_kind: "owner", started_by_uuid: nil}, _handles), do: gettext("owner")

  defp starter(%{started_by_uuid: uuid}, handles),
    do: Map.get(handles, uuid) || gettext("unknown")

  defp addressed(%{addressed_to: uuids}, handles) do
    uuids |> Enum.map(&Map.get(handles, &1)) |> Enum.reject(&is_nil/1) |> Enum.join(", ")
  end

  defp kind_label("added"), do: gettext("added an agent")
  defp kind_label("closed"), do: gettext("closed the thread")
  defp kind_label("reopened"), do: gettext("reopened the thread")
  defp kind_label("paused"), do: gettext("thread paused")
  defp kind_label("resumed"), do: gettext("thread resumed")
  defp kind_label(other), do: other
end
