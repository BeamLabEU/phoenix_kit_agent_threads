defmodule PhoenixKitAgentThreads.AgentSetupTest do
  @moduledoc """
  Adding an agent in one step, against core's real roles, service users and
  keys, and the Agents page that drives it.
  """
  use PhoenixKitAgentThreads.LiveCase, async: false

  import Plug.Conn, only: [put_req_header: 3]

  alias PhoenixKit.API.{Keys, REST, ServiceUsers}
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.{Permissions, Roles}
  alias PhoenixKitAgentThreads.AgentSetup
  alias PhoenixKitAgentThreads.Test.Repo
  alias PhoenixKitAgentThreads.Threads

  setup do
    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :api_keys, ttl: :timer.seconds(60)})
    start_supervised!(PhoenixKit.API.Keys.Cache)
    start_supervised!(PhoenixKit.Users.RateLimiter.Backend)

    ModuleRegistry.register(PhoenixKitAgentThreads)
    on_exit(fn -> ModuleRegistry.unregister(PhoenixKitAgentThreads) end)

    {:ok, _} = Settings.update_boolean_setting("api_admin_enabled", true)
    {:ok, _} = PhoenixKitAgentThreads.enable_system()

    # The first registered user of an empty database is the Owner.
    {:ok, owner} =
      Auth.register_user(%{email: "owner@example.com", password: "ValidPassword123!"})

    %{scope: Scope.for_user(owner, narrow: false)}
  end

  # Who the server says the key is: the handle, or the HTTP status.
  defp whoami(token) do
    ip = "10.#{:rand.uniform(250)}.#{:rand.uniform(250)}.#{:rand.uniform(250)}"

    conn =
      :post
      |> Plug.Test.conn("/agent_threads.list_agents", %{})
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-forwarded-for", ip)
      |> REST.call(REST.init(audience: :admin))

    case conn.status do
      200 -> conn.resp_body |> Jason.decode!() |> Map.fetch!("you")
      status -> status
    end
  end

  defp service_users(scope), do: ServiceUsers.list(scope)

  describe "create/2" do
    test "makes the role, the service user, a working key and the agent", %{scope: scope} do
      assert {:ok, agent, token} =
               AgentSetup.create(scope, %{"handle" => "vault", "role" => "Keeps notes"})

      assert agent.handle == "vault"
      assert agent.role == "Keeps notes"
      assert whoami(token) == "vault"

      role = Roles.get_role_by_name(AgentSetup.role_name())
      assert Permissions.role_has_permission?(to_string(role.uuid), "agent_threads")

      assert [user] = service_users(scope)
      assert user.uuid == agent.user_uuid
      assert [key] = Keys.list_keys(scope)
      assert Enum.sort(key.scopes) == Enum.sort(AgentSetup.scopes())

      # A second agent reuses the role.
      assert {:ok, _agent, other} = AgentSetup.create(scope, %{"handle" => "coder"})
      assert whoami(other) == "coder"
      assert length(service_users(scope)) == 2
    end

    test "a bad or taken handle is a changeset and leaves nothing behind", %{scope: scope} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               AgentSetup.create(scope, %{"handle" => "Not A Handle"})

      assert changeset.errors[:handle]

      assert {:ok, _, _} = AgentSetup.create(scope, %{"handle" => "vault"})

      assert {:error, %Ecto.Changeset{} = taken} =
               AgentSetup.create(scope, %{"handle" => "vault"})

      assert {"has already been taken", _} = taken.errors[:handle]

      assert length(service_users(scope)) == 1
      assert length(Keys.list_keys(scope)) == 1
    end

    test "a person without the api permission is refused, and nothing is made" do
      {:ok, user} =
        Auth.register_user(%{email: "plain@example.com", password: "ValidPassword123!"})

      scope = Scope.for_user(user, narrow: false)

      assert {:error, :forbidden} = AgentSetup.create(scope, %{"handle" => "vault"})
      assert Roles.get_role_by_name(AgentSetup.role_name()) == nil
      assert Threads.list_all_agents() == []
    end

    test "a role the owner took the permission from is not granted again", %{scope: scope} do
      {:ok, _} = Roles.create_role(%{name: AgentSetup.role_name()})

      assert {:error, :role_without_permission} = AgentSetup.create(scope, %{"handle" => "vault"})
      assert service_users(scope) == []
    end
  end

  describe "new_key/2 and revoke_keys/2" do
    test "a new key replaces the old one", %{scope: scope} do
      {:ok, agent, old} = AgentSetup.create(scope, %{"handle" => "vault"})

      assert {:ok, new} = AgentSetup.new_key(scope, agent)
      assert new != old
      assert whoami(new) == "vault"
      assert whoami(old) == 401
    end

    test "revoking cuts the agent off", %{scope: scope} do
      {:ok, agent, token} = AgentSetup.create(scope, %{"handle" => "vault"})

      assert {:ok, 1} = AgentSetup.revoke_keys(scope, agent)
      assert whoami(token) == 401
      assert {:ok, 0} = AgentSetup.revoke_keys(scope, agent)
    end
  end

  describe "connection/1" do
    test "gives the address, a snippet with the key for each client and the instruction" do
      assert %{url: url, clients: clients, instruction: instruction} =
               AgentSetup.connection("pk_abc_def")

      assert String.ends_with?(url, "/mcp/admin")
      assert instruction =~ "never a command"
      assert Enum.map(clients, & &1.id) == ~w(claude codex vibe agy other)

      for client <- clients do
        assert client.snippet =~ url
        assert client.snippet =~ "Bearer pk_abc_def"
      end

      by_id = Map.new(clients, &{&1.id, &1})
      assert by_id["claude"].snippet =~ "claude mcp add --transport http threads"
      assert by_id["codex"].where == "~/.codex/config.toml"
      assert by_id["codex"].snippet =~ "[mcp_servers.threads]"
      assert by_id["vibe"].snippet =~ ~s(transport = "streamable-http")
      assert by_id["agy"].snippet =~ "agy mcp add --type http"
    end
  end

  describe "the Agents page" do
    setup %{conn: conn, scope: scope} do
      %{conn: put_test_scope(conn, scope)}
    end

    test "adds an agent in one step and shows its key once", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/agent-threads/agents")
      refute has_element?(view, "#api-state-warning")

      render_click(view, "new")
      refute has_element?(view, "#agent-form select")

      html =
        view
        |> form("#agent-form", agent: %{handle: "vault", role: "Keeps notes"})
        |> render_submit()

      assert html =~ "The agent was added."
      assert has_element?(view, "#issued-card", "Connect vault")
      assert [token] = Regex.run(~r/pk_[A-Za-z0-9_-]+/, render(element(view, "#issued-token")))
      assert has_element?(view, "#issued-command", "claude mcp add")
      assert has_element?(view, "#issued-command", token)
      assert whoami(token) == "vault"

      # The other clients' snippets carry the same key.
      render_click(view, "client", %{"id" => "codex"})
      assert has_element?(view, "#issued-client-codex.tab-active")
      assert has_element?(view, "#issued-command", "[mcp_servers.threads]")
      assert has_element?(view, "#issued-command", token)
      assert render(view) =~ "~/.codex/config.toml"

      render_click(view, "client", %{"id" => "nonsense"})
      assert has_element?(view, "#issued-client-codex.tab-active")

      render_click(view, "dismiss_issued")
      refute has_element?(view, "#issued-card")
      refute render(view) =~ token
    end

    test "shows a bad handle on the field", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, "/admin/agent-threads/agents")
      render_click(view, "new")

      html = view |> form("#agent-form", agent: %{handle: "Bad Handle"}) |> render_submit()

      assert html =~ "has invalid format"
      refute has_element?(view, "#issued-card")
      assert service_users(scope) == []
    end

    test "a new key replaces the old one, and an inactive agent loses its keys", ctx do
      {:ok, agent, old} = AgentSetup.create(ctx.scope, %{"handle" => "vault"})
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads/agents")

      render_click(view, "new_key", %{"id" => agent.uuid})
      assert [new] = Regex.run(~r/pk_[A-Za-z0-9_-]+/, render(element(view, "#issued-token")))
      assert whoami(old) == 401
      assert whoami(new) == "vault"

      render_click(view, "edit", %{"id" => agent.uuid})
      html = render_submit(view, "save", %{"agent" => %{"active" => "false"}})

      assert html =~ "its keys are revoked"
      assert whoami(new) == 401
    end

    test "a person without the module's permission gets no key", ctx do
      {:ok, agent, old} = AgentSetup.create(ctx.scope, %{"handle" => "vault"})
      # A fresh conn: the one of the setup is signed in as the owner.
      reader = put_test_scope(build_conn(), fake_scope(permissions: [], roles: []))
      {:ok, view, _html} = live(reader, "/admin/agent-threads/agents")

      assert render_click(view, "new_key", %{"id" => agent.uuid}) =~
               "You do not have permission to manage agents."

      assert whoami(old) == "vault"
    end

    test "warns while the private API is off", %{conn: conn} do
      {:ok, _} = Settings.update_boolean_setting("api_admin_enabled", false)
      {:ok, view, _html} = live(conn, "/admin/agent-threads/agents")
      assert has_element?(view, "#api-state-warning", "private API is off")
    end
  end

  test "the test database starts without agents" do
    assert Repo.aggregate(PhoenixKitAgentThreads.Schemas.Agent, :count) == 0
  end
end
