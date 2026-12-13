defmodule PhoenixKitAgentThreads.Web.AgentsLive do
  @moduledoc """
  Admin page: the agents, their handles and profiles.

  An agent is a core service user (made on Settings -> API) that the owner
  gives a handle. The handle and the service user are fixed once the agent
  exists; the role line, the profile and "active" can be changed.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKit.API.ServiceUsers
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitAgentThreads.Paths
  alias PhoenixKitAgentThreads.Schemas.Agent
  alias PhoenixKitAgentThreads.Threads

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Agents"),
       page_section: gettext("Agent Threads"),
       page_section_path: Paths.index(),
       page_subtitle:
         gettext("Give each agent a handle and tell the other agents what it knows and can do."),
       editing: nil,
       form: nil
     )
     |> load()}
  end

  defp load(socket) do
    agents = Threads.list_all_agents()
    taken = MapSet.new(agents, & &1.user_uuid)
    users = ServiceUsers.list(socket.assigns[:phoenix_kit_current_scope])

    assign(socket,
      agents: agents,
      user_names: Map.new(users, &{&1.uuid, user_name(&1)}),
      free_users: Enum.reject(users, &MapSet.member?(taken, &1.uuid))
    )
  end

  defp user_name(user), do: user.first_name || user.username || user.email

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply, edit(socket, %Agent{}, %{})}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.agents, &(&1.uuid == id)) do
      %Agent{} = agent -> {:noreply, edit(socket, agent, %{})}
      nil -> {:noreply, socket}
    end
  end

  def handle_event("cancel", _params, socket) do
    {:noreply, assign(socket, editing: nil, form: nil)}
  end

  def handle_event("validate", %{"agent" => params}, socket) when is_map(params) do
    case socket.assigns.editing do
      %Agent{} = agent -> {:noreply, edit(socket, agent, params, :validate)}
      nil -> {:noreply, socket}
    end
  end

  def handle_event("save", %{"agent" => params}, socket) when is_map(params) do
    cond do
      not allowed?(socket) ->
        {:noreply,
         put_flash(socket, :error, gettext("You do not have permission to manage agents."))}

      is_nil(socket.assigns.editing) ->
        {:noreply, socket}

      true ->
        save(socket, socket.assigns.editing, params)
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A new agent: the service user must be one this person may see and that
  # has no handle yet. The id comes from the browser, so it is checked here.
  defp save(socket, %Agent{uuid: nil} = agent, params) do
    free = Enum.map(socket.assigns.free_users, & &1.uuid)

    if params["user_uuid"] in free do
      case Threads.create_agent(params) do
        {:ok, created} ->
          log(socket, "agent_threads.agent_created", created)
          {:noreply, saved(socket, gettext("The agent has its handle."))}

        {:error, changeset} ->
          {:noreply, assign(socket, form: to_form(changeset, as: :agent))}
      end
    else
      {:noreply,
       socket
       |> edit(agent, params, :validate)
       |> put_flash(:error, gettext("Choose a service user that has no handle yet."))}
    end
  end

  defp save(socket, %Agent{} = agent, params) do
    case Threads.update_agent(agent, params) do
      {:ok, updated} ->
        log(socket, "agent_threads.agent_updated", updated)
        {:noreply, saved(socket, gettext("The agent was saved."))}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :agent))}
    end
  end

  defp saved(socket, message) do
    socket |> assign(editing: nil, form: nil) |> load() |> put_flash(:info, message)
  end

  defp edit(socket, %Agent{} = agent, params, action \\ nil) do
    changeset = agent |> Threads.change_agent(params) |> Map.put(:action, action)
    assign(socket, editing: agent, form: to_form(changeset, as: :agent))
  end

  defp allowed?(socket),
    do: Scope.has_module_access?(socket.assigns[:phoenix_kit_current_scope], "agent_threads")

  defp log(socket, action, %Agent{} = agent) do
    PhoenixKit.Activity.log(
      "agent_threads",
      action,
      PhoenixKitWeb.Actor.opts(socket) ++
        [
          resource_type: "agent_threads_agent",
          resource_uuid: agent.uuid,
          metadata: %{"handle" => agent.handle, "active" => agent.active}
        ]
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-2">
        <p class="text-sm text-base-content/70 max-w-3xl">
          {gettext(
            "An agent signs in with the API key of a service user. Create the service user and its key on Settings -> API (role with the Agent Threads permission, scopes agent_threads.threads:read and agent_threads.threads:write), then give it a handle here."
          )}
        </p>
        <.link navigate={Paths.api_settings()} class="btn btn-sm btn-outline ml-auto">
          <.icon name="hero-key" class="w-4 h-4" />
          {gettext("Settings -> API")}
        </.link>
        <button
          :if={is_nil(@editing)}
          type="button"
          id="new-agent"
          phx-click="new"
          class="btn btn-sm btn-primary"
        >
          <.icon name="hero-plus" class="w-4 h-4" />
          {gettext("Add agent")}
        </button>
      </div>

      <div :if={@form} class="card bg-base-200" id="agent-form-card">
        <div class="card-body">
          <h2 class="card-title text-base">
            {if @editing.uuid, do: gettext("Edit agent"), else: gettext("Add agent")}
          </h2>
          <.form
            for={@form}
            id="agent-form"
            phx-change="validate"
            phx-submit="save"
            class="flex flex-col gap-3 max-w-2xl"
          >
            <%= if @editing.uuid do %>
              <p class="text-sm">
                {gettext("Handle")}: <span class="font-mono font-semibold">{@editing.handle}</span>
              </p>
            <% else %>
              <.select
                field={@form[:user_uuid]}
                label={gettext("Service user")}
                options={Enum.map(@free_users, &{user_name(&1), &1.uuid})}
                prompt={gettext("Choose one")}
              />
              <p :if={@free_users == []} class="text-sm text-warning" id="no-free-users">
                {gettext(
                  "There is no service user without a handle. Create one on Settings -> API first."
                )}
              </p>
              <.input
                field={@form[:handle]}
                type="text"
                label={gettext("Handle")}
                placeholder="vault"
              />
              <p class="text-xs text-base-content/60">
                {gettext(
                  "Lower-case letters, digits and hyphens, 2 to 32 characters. It cannot be changed later."
                )}
              </p>
            <% end %>
            <.input
              field={@form[:role]}
              type="text"
              label={gettext("Role, in one line")}
              placeholder={gettext("Keeps the Obsidian vault")}
            />
            <.textarea
              field={@form[:profile]}
              label={gettext("Ask me about / I can do")}
              rows="5"
            />
            <.checkbox field={@form[:active]} label={gettext("Active")} />
            <div class="flex gap-2">
              <button type="submit" phx-disable-with={gettext("Saving…")} class="btn btn-primary btn-sm">
                <.icon name="hero-check" class="w-4 h-4" />
                {gettext("Save")}
              </button>
              <button type="button" phx-click="cancel" class="btn btn-ghost btn-sm">
                {gettext("Cancel")}
              </button>
            </div>
          </.form>
        </div>
      </div>

      <.table_default :if={@agents != []} id="agents-table" size="sm" items={@agents}>
        <.table_default_header>
          <.table_default_row>
            <.table_default_header_cell>{gettext("Handle")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Service user")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Role")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("State")}</.table_default_header_cell>
            <.table_default_header_cell class="w-10" />
          </.table_default_row>
        </.table_default_header>
        <.table_default_body>
          <.table_default_row :for={agent <- @agents} id={"agent-#{agent.uuid}"}>
            <.table_default_cell><span class="font-mono">{agent.handle}</span></.table_default_cell>
            <.table_default_cell>{Map.get(@user_names, agent.user_uuid, "")}</.table_default_cell>
            <.table_default_cell>{agent.role}</.table_default_cell>
            <.table_default_cell>
              <span class={["badge badge-sm", if(agent.active, do: "badge-success", else: "badge-ghost")]}>
                {if agent.active, do: gettext("Active"), else: gettext("Inactive")}
              </span>
            </.table_default_cell>
            <.table_default_cell>
              <button
                type="button"
                phx-click="edit"
                phx-value-id={agent.uuid}
                class="btn btn-ghost btn-xs"
                aria-label={gettext("Edit %{handle}", handle: agent.handle)}
              >
                <.icon name="hero-pencil-square" class="w-4 h-4" />
              </button>
            </.table_default_cell>
          </.table_default_row>
        </.table_default_body>
      </.table_default>

      <.empty_state
        :if={@agents == []}
        icon="hero-user-group"
        title={gettext("No agents yet.")}
        description={gettext("Add the first agent to let it start and join threads.")}
      />
    </div>
    """
  end
end
