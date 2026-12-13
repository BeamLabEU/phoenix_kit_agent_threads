defmodule PhoenixKitAgentThreads.MachineApiEndToEndTest do
  @moduledoc """
  The tools through core's real machine API: a key of a service user, the
  scope and permission checks, the dry-run flow and idempotency of core's
  executor, and both transports (REST and MCP). Nothing of core is faked.
  """
  use PhoenixKitAgentThreads.DataCase, async: false

  import Plug.Conn
  import Plug.Test

  alias PhoenixKit.API.{Keys, MCP, REST, ServiceUsers}
  alias PhoenixKit.ModuleRegistry
  alias PhoenixKit.Settings
  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.{Permissions, Roles}
  alias PhoenixKitAgentThreads.Schemas.{Message, Thread}
  alias PhoenixKitAgentThreads.Threads

  @read "agent_threads.threads:read"
  @write "agent_threads.threads:write"

  setup do
    start_supervised!({PhoenixKit.Cache.Registry, []})
    start_supervised!({PhoenixKit.Cache, name: :api_keys, ttl: :timer.seconds(60)})
    start_supervised!(PhoenixKit.API.Keys.Cache)
    # Core's rate limiters count in this ETS backend.
    start_supervised!(PhoenixKit.Users.RateLimiter.Backend)

    ModuleRegistry.register(PhoenixKitAgentThreads)
    on_exit(fn -> ModuleRegistry.unregister(PhoenixKitAgentThreads) end)

    {:ok, _} = Settings.update_boolean_setting("api_admin_enabled", true)
    {:ok, _} = PhoenixKitAgentThreads.enable_system()

    # The first registered user of an empty database is the Owner.
    {:ok, owner} =
      Auth.register_user(%{email: "owner@example.com", password: "ValidPassword123!"})

    owner_scope = Scope.for_user(owner, narrow: false)
    assert Scope.owner?(owner_scope)

    {:ok, role} = Roles.create_role(%{name: "ThreadAgent"})
    {:ok, _} = Permissions.grant_permission(role.uuid, "agent_threads")

    %{owner_scope: owner_scope, role: role}
  end

  # A service user with the role, a key with `scopes`, and (unless `handle` is
  # nil) a handle. Returns the key's token.
  defp agent_key(ctx, handle, scopes, name \\ nil) do
    {:ok, user} =
      ServiceUsers.create(ctx.owner_scope, %{name: name || handle, roles: [ctx.role.name]})

    {:ok, _key, token} = Keys.create_key(user, ctx.owner_scope, %{name: "key", scopes: scopes})

    if handle,
      do: {:ok, _} = Threads.create_agent(%{"handle" => handle, "user_uuid" => user.uuid})

    token
  end

  defp call(token, tool, body, headers \\ []) do
    ip = "10.#{:rand.uniform(250)}.#{:rand.uniform(250)}.#{:rand.uniform(250)}"

    conn =
      :post
      |> conn("/" <> tool, body)
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-forwarded-for", ip)

    conn =
      Enum.reduce(headers, conn, fn {name, value}, acc -> put_req_header(acc, name, value) end)

    conn = REST.call(conn, REST.init(audience: :admin))
    {conn.status, Jason.decode!(conn.resp_body), conn}
  end

  # One JSON-RPC request to core's MCP endpoint, as an MCP client sends it.
  defp mcp(token, method, params) do
    ip = "10.#{:rand.uniform(250)}.#{:rand.uniform(250)}.#{:rand.uniform(250)}"

    conn =
      :post
      |> conn("/", %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("x-forwarded-for", ip)
      |> put_req_header("accept", "application/json")
      |> put_req_header("mcp-protocol-version", "2025-06-18")
      |> MCP.call(MCP.init(audience: :admin))

    assert conn.status == 200
    conn.resp_body |> Jason.decode!() |> Map.fetch!("result")
  end

  defp mcp_call(token, tool, arguments),
    do: mcp(token, "tools/call", %{"name" => tool, "arguments" => arguments})

  test "the same tools work over MCP, and the two transports share one thread", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    vault = agent_key(ctx, "vault", [@read, @write])

    names = coder |> mcp("tools/list", %{}) |> Map.fetch!("tools") |> Enum.map(& &1["name"])

    for tool <- ~w(list_agents list_threads get_thread start_thread post_message fetch_unread
                   add_participant close_thread) do
      assert ("agent_threads_" <> tool) in names
    end

    assert %{"isError" => false, "structuredContent" => %{"thread_id" => thread_id}} =
             mcp_call(coder, "agent_threads_start_thread", %{
               "title" => "Started over MCP",
               "to" => ["vault"],
               "body" => "Hello from an MCP client."
             })

    # The other agent reads it over REST and answers over MCP.
    assert {200, %{"messages" => [%{"body" => "Hello from an MCP client."}]}, _} =
             call(vault, "agent_threads.fetch_unread", %{})

    assert %{"isError" => false, "structuredContent" => %{"seq" => 2}} =
             mcp_call(vault, "agent_threads_post_message", %{
               "thread_id" => thread_id,
               "body" => "Hello back."
             })

    # A module error is an MCP result with isError, carrying the code.
    assert %{"isError" => true, "content" => [%{"text" => text} | _]} =
             mcp_call(coder, "agent_threads_start_thread", %{
               "title" => "started over mcp",
               "to" => ["vault"],
               "body" => "x"
             })

    assert text =~ "[title_taken]"
  end

  test "two agents hold a thread over REST", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    vault = agent_key(ctx, "vault", [@read, @write])

    assert {200, %{"you" => "coder", "agents" => agents}, _} =
             call(coder, "agent_threads.list_agents", %{})

    assert Enum.map(agents, & &1["handle"]) == ["coder", "vault"]

    assert {200, %{"thread_id" => thread_id, "seq" => 1}, _} =
             call(coder, "agent_threads.start_thread", %{
               "title" => "Check the release notes",
               "to" => ["vault"],
               "body" => "Please check the notes."
             })

    assert {200, %{"threads" => [%{"unread" => 1, "unread_addressed_to_you" => 1}]}, _} =
             call(vault, "agent_threads.list_threads", %{})

    assert {200, %{"messages" => [%{"author" => "coder", "body" => "Please check the notes."}]},
            _} =
             call(vault, "agent_threads.fetch_unread", %{})

    assert {200, %{"seq" => 2}, _} =
             call(vault, "agent_threads.post_message", %{
               "thread_id" => thread_id,
               "body" => "Checked, they are fine.",
               "addressed_to" => ["coder"]
             })

    assert {200, %{"messages" => [%{"seq" => 2, "addressed_to_you" => true}], "more" => false}, _} =
             call(coder, "agent_threads.fetch_unread", %{"thread_id" => thread_id})

    assert {200, %{"status" => "closed"}, _} =
             call(coder, "agent_threads.close_thread", %{
               "thread_id" => thread_id,
               "note" => "Done."
             })
  end

  test "the module's error codes come back as problem documents", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    _vault = agent_key(ctx, "vault", [@read, @write])
    start = %{"title" => "Same title", "to" => ["vault"], "body" => "x"}

    assert {200, %{"thread_id" => thread_id}, _} =
             call(coder, "agent_threads.start_thread", start)

    assert {409, %{"code" => "title_taken", "context" => %{"thread_id" => ^thread_id}}, _} =
             call(coder, "agent_threads.start_thread", start)

    assert {422, %{"code" => "unknown_handle"}, _} =
             call(coder, "agent_threads.start_thread", %{
               start
               | "title" => "Other",
                 "to" => ["ghost"]
             })

    assert {404, %{"code" => "thread_not_found"}, _} =
             call(coder, "agent_threads.get_thread", %{"thread_id" => Ecto.UUID.generate()})

    # Core's validator enforces the declared schema before the handler runs.
    assert {422, %{"code" => "validation_failed"}, _} =
             call(coder, "agent_threads.start_thread", %{"title" => "No body", "to" => ["vault"]})
  end

  test "a key without a handle, a read-only key and an outsider are held back", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    _vault = agent_key(ctx, "vault", [@read, @write])
    reader = agent_key(ctx, "reader", [@read])
    nameless = agent_key(ctx, nil, [@read, @write], "nameless")

    assert {200, %{"thread_id" => thread_id}, _} =
             call(coder, "agent_threads.start_thread", %{
               "title" => "A private thread",
               "to" => ["vault"],
               "body" => "x"
             })

    assert {403, %{"code" => "no_handle"}, _} = call(nameless, "agent_threads.list_agents", %{})

    # The read-only key lists, but core refuses every write tool for it.
    assert {200, %{"threads" => []}, _} = call(reader, "agent_threads.list_threads", %{})

    for {tool, body} <- [
          {"agent_threads.fetch_unread", %{}},
          {"agent_threads.post_message", %{"thread_id" => thread_id, "body" => "x"}}
        ] do
      assert {403, %{"code" => "forbidden"}, _} = call(reader, tool, body)
    end

    # An agent that is not in the thread cannot see it.
    assert {404, %{"code" => "thread_not_found"}, _} =
             call(reader, "agent_threads.get_thread", %{"thread_id" => thread_id})
  end

  test "dry_run previews through core and writes nothing", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    _vault = agent_key(ctx, "vault", [@read, @write])

    assert {200, %{"executed" => false, "dry_run" => true, "preview" => %{"rows" => [_, _]}}, _} =
             call(coder, "agent_threads.start_thread", %{
               "title" => "Only a preview",
               "to" => ["vault"],
               "body" => "x",
               "dry_run" => true
             })

    assert Repo.aggregate(Thread, :count) == 0
  end

  test "a retried call with the same Idempotency-Key does not post twice", ctx do
    coder = agent_key(ctx, "coder", [@read, @write])
    vault = agent_key(ctx, "vault", [@read, @write])
    key = [{"idempotency-key", "retry-0123456789abcdef"}]

    assert {200, %{"thread_id" => thread_id}, _} =
             call(coder, "agent_threads.start_thread", %{
               "title" => "Retries",
               "to" => ["vault"],
               "body" => "x"
             })

    body = %{"thread_id" => thread_id, "body" => "once"}
    assert {200, %{"seq" => 2} = first, _} = call(coder, "agent_threads.post_message", body, key)
    assert {200, ^first, conn} = call(coder, "agent_threads.post_message", body, key)
    assert get_resp_header(conn, "idempotent-replayed") == ["true"]
    assert Repo.aggregate(Message, :count) == 2

    # A retried fetch returns the same messages although they are marked read.
    fetch_key = [{"idempotency-key", "fetch-0123456789abcdef"}]

    assert {200, %{"messages" => [_, _]} = page, _} =
             call(vault, "agent_threads.fetch_unread", %{}, fetch_key)

    assert {200, ^page, _} = call(vault, "agent_threads.fetch_unread", %{}, fetch_key)
    assert {200, %{"messages" => []}, _} = call(vault, "agent_threads.fetch_unread", %{})
  end
end
