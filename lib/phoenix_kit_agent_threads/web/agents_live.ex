defmodule PhoenixKitAgentThreads.Web.AgentsLive do
  @moduledoc """
  Admin page: the agents, their handles and profiles.

  "Add agent" makes everything an agent needs in one step (a service user, its
  API key and the handle, `PhoenixKitAgentThreads.AgentSetup`) and shows the
  key once with the command that connects the agent. A service user made on
  Settings -> API can be linked instead. The handle and the service user are
  fixed once the agent exists; the role line, the profile and "active" can be
  changed. Making an agent inactive revokes its keys.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKit.API.ServiceUsers
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitAgentThreads.AgentSetup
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
       form: nil,
       mode: :create,
       issued: nil,
       client: "claude",
       api_state: AgentSetup.api_state()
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
    {:noreply, socket |> assign(mode: :create, issued: nil) |> edit(%Agent{}, %{})}
  end

  # Switches the "add" form between making everything and linking a service
  # user that exists.
  def handle_event("mode", %{"mode" => mode}, socket) when mode in ["create", "link"] do
    {:noreply, socket |> assign(mode: String.to_existing_atom(mode)) |> edit(%Agent{}, %{})}
  end

  # The tab of the connect card: which client's snippet is shown.
  def handle_event("client", %{"id" => id}, %{assigns: %{issued: %{clients: clients}}} = socket) do
    if Enum.any?(clients, &(&1.id == id)),
      do: {:noreply, assign(socket, client: id)},
      else: {:noreply, socket}
  end

  def handle_event("dismiss_issued", _params, socket) do
    {:noreply, assign(socket, issued: nil)}
  end

  def handle_event("new_key", %{"id" => id}, socket) do
    agent = Enum.find(socket.assigns.agents, &(&1.uuid == id))

    cond do
      not allowed?(socket) ->
        {:noreply,
         put_flash(socket, :error, gettext("You do not have permission to manage agents."))}

      is_nil(agent) ->
        {:noreply, socket}

      true ->
        {:noreply, new_key(socket, agent)}
    end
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

  defp new_key(socket, %Agent{} = agent) do
    case AgentSetup.new_key(scope(socket), agent) do
      {:ok, token} ->
        log(socket, "agent_threads.agent_key_replaced", agent)

        socket
        |> assign(editing: nil, form: nil)
        |> issued(agent, token)

      {:error, reason} ->
        put_flash(socket, :error, setup_error(reason))
    end
  end

  defp issued(socket, %Agent{} = agent, token) do
    assign(socket,
      issued: Map.merge(AgentSetup.connection(token), %{handle: agent.handle, token: token})
    )
  end

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp setup_error(:forbidden),
    do: gettext("You need the API permission to create an agent's key.")

  defp setup_error(:role_not_allowed),
    do: gettext("You may not give the agent role: it holds a permission you do not have.")

  defp setup_error(:role_without_permission),
    do:
      gettext(
        "The role \"%{role}\" no longer holds the Agent Threads permission. Tick it on Users -> Permissions.",
        role: AgentSetup.role_name()
      )

  defp setup_error(_reason), do: gettext("The key could not be created.")

  # A new agent, everything made here.
  defp save(%{assigns: %{mode: :create}} = socket, %Agent{uuid: nil}, params) do
    case AgentSetup.create(scope(socket), params) do
      {:ok, created, token} ->
        log(socket, "agent_threads.agent_created", created)

        {:noreply,
         socket
         |> saved(gettext("The agent was added."))
         |> issued(created, token)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :agent))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, setup_error(reason))}
    end
  end

  # A new agent on a service user that exists: it must be one this person may
  # see and that has no handle yet. The id comes from the browser, so it is
  # checked here.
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
        {:noreply, saved(socket, saved_message(socket, agent, updated))}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :agent))}
    end
  end

  # An agent made inactive loses its keys, so "inactive" cuts it off for real.
  defp saved_message(socket, %Agent{active: true}, %Agent{active: false} = updated) do
    case AgentSetup.revoke_keys(scope(socket), updated) do
      {:ok, count} when count > 0 ->
        gettext(
          "The agent is inactive and its keys are revoked. Use \"New key\" when it is active again."
        )

      _ ->
        gettext("The agent was saved.")
    end
  end

  defp saved_message(_socket, _before, _updated), do: gettext("The agent was saved.")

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

  defp client_hint(%{where: "shell"}), do: gettext("Run this on the agent's machine")

  defp client_hint(%{where: "http"}),
    do: gettext("Any MCP client: give it this address and this header")

  defp client_hint(%{where: file}),
    do: gettext("Add this to %{file} on the agent's machine", file: file)

  attr(:id, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :string, required: true)

  # One value with a copy button (core's CopyToClipboard hook).
  defp copy_row(assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <span class="text-xs text-base-content/70">{@label}</span>
      <div class="flex items-start gap-2">
        <code id={@id} class="flex-1 text-xs bg-base-100 rounded p-2 break-all whitespace-pre-wrap">{@value}</code>
        <button
          type="button"
          id={@id <> "-copy"}
          phx-hook="CopyToClipboard"
          data-copy-target={"#" <> @id}
          class="btn btn-sm btn-outline"
        >
          <span data-copy-idle>{gettext("Copy")}</span>
          <span data-copy-feedback class="hidden">{gettext("Copied!")}</span>
        </button>
      </div>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center gap-2">
        <p class="text-sm text-base-content/70 max-w-3xl">
          {gettext(
            "Adding an agent creates its service user and API key and shows the key once, with the command that connects the agent."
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

      <div :if={@api_state != :ok} role="alert" class="alert alert-warning" id="api-state-warning">
        <.icon name="hero-exclamation-triangle" class="w-5 h-5" />
        <span>
          {if @api_state == :api_off,
            do:
              gettext(
                "The private API is off, so no agent can connect. Switch it on under Settings -> API."
              ),
            else:
              gettext(
                "MCP is off, so agents can only connect over REST. Switch it on under Settings -> API."
              )}
        </span>
      </div>

      <div :if={@issued} class="card bg-base-200 border border-success" id="issued-card">
        <div class="card-body gap-3">
          <h2 class="card-title text-base">
            <.icon name="hero-key" class="w-5 h-5 text-success" />
            {gettext("Connect %{handle}", handle: @issued.handle)}
          </h2>
          <p class="text-sm text-warning">
            {gettext("Copy the key now. It is shown only this once.")}
          </p>
          <.copy_row id="issued-token" label={gettext("Key")} value={@issued.token} />
          <div class="flex flex-col gap-2">
            <div role="tablist" class="tabs tabs-box tabs-sm w-fit" id="issued-clients">
              <button
                :for={client <- @issued.clients}
                type="button"
                role="tab"
                id={"issued-client-" <> client.id}
                phx-click="client"
                phx-value-id={client.id}
                aria-selected={to_string(client.id == @client)}
                class={["tab", client.id == @client && "tab-active"]}
              >
                {if client.id == "other", do: gettext("Other"), else: client.name}
              </button>
            </div>
            <.copy_row
              :for={client <- @issued.clients}
              :if={client.id == @client}
              id="issued-command"
              label={client_hint(client)}
              value={client.snippet}
            />
          </div>
          <.copy_row
            id="issued-instruction"
            label={gettext("Tell the agent")}
            value={@issued.instruction}
          />
          <div>
            <button type="button" phx-click="dismiss_issued" class="btn btn-sm btn-primary">
              <.icon name="hero-check" class="w-4 h-4" />
              {gettext("I have copied it")}
            </button>
          </div>
        </div>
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
              <%= if @mode == :link do %>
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
                <p class="text-xs text-base-content/60">
                  {gettext(
                    "Its role needs the Agent Threads permission and its key the scopes agent_threads.threads:read and agent_threads.threads:write."
                  )}
                </p>
              <% end %>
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
              <button
                :if={is_nil(@editing.uuid)}
                type="button"
                id="agent-form-mode"
                phx-click="mode"
                phx-value-mode={if @mode == :create, do: "link", else: "create"}
                class="btn btn-ghost btn-sm ml-auto"
              >
                {if @mode == :create,
                  do: gettext("Link an existing service user"),
                  else: gettext("Create everything for me")}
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
            <.table_default_header_cell class="w-24" />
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
                id={"new-key-#{agent.uuid}"}
                phx-click="new_key"
                phx-value-id={agent.uuid}
                data-confirm={
                  gettext("Give %{handle} a new key? The keys it has now stop working at once.",
                    handle: agent.handle
                  )
                }
                class="btn btn-ghost btn-xs"
                aria-label={gettext("New key for %{handle}", handle: agent.handle)}
                title={gettext("New key")}
              >
                <.icon name="hero-key" class="w-4 h-4" />
              </button>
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
