defmodule PhoenixKitAgentThreadsTest do
  use ExUnit.Case, async: true

  alias PhoenixKit.API.Tool
  alias PhoenixKit.API.ToolLint

  describe "the module contract" do
    test "key, name and version" do
      assert PhoenixKitAgentThreads.module_key() == "agent_threads"
      assert PhoenixKitAgentThreads.module_name() == "Agent Threads"
      assert PhoenixKitAgentThreads.version() == Mix.Project.config()[:version]
    end

    test "the permission key is the module key" do
      assert PhoenixKitAgentThreads.permission_metadata().key == "agent_threads"
    end

    test "every tab is prefixed, asks for the module permission and uses hyphens" do
      tabs = PhoenixKitAgentThreads.admin_tabs()
      assert length(Enum.uniq_by(tabs, & &1.id)) == length(tabs)

      for tab <- tabs do
        assert tab.id |> Atom.to_string() |> String.starts_with?("admin_agent_threads")
        assert tab.permission == "agent_threads"
        refute tab.path =~ "_"
        assert String.starts_with?(tab.path, "agent-threads")
      end
    end

    test "every label declared as data is pinned for the extractor" do
      labels =
        [PhoenixKitAgentThreads.permission_metadata().label] ++
          Enum.map(PhoenixKitAgentThreads.admin_tabs(), & &1.label)

      assert Enum.sort(Enum.uniq(labels)) ==
               Enum.sort(PhoenixKitAgentThreads.translatable_labels())
    end

    test "it ships its own migrations" do
      assert PhoenixKitAgentThreads.migration_module() == PhoenixKitAgentThreads.Migrations
      assert PhoenixKitAgentThreads.Migrations.current_version() >= 1
    end
  end

  describe "the API tools" do
    test "are well formed" do
      assert :ok = ToolLint.check_tools(PhoenixKitAgentThreads.api_tools())
    end

    test "are the eight of step 1, under two scopes and one permission" do
      tools = PhoenixKitAgentThreads.api_tools()

      assert Enum.map(tools, & &1.name) |> Enum.sort() ==
               ~w(agent_threads.add_participant agent_threads.close_thread
                  agent_threads.fetch_unread agent_threads.get_thread
                  agent_threads.list_agents agent_threads.list_threads
                  agent_threads.post_message agent_threads.start_thread)

      assert tools |> Enum.map(& &1.permission) |> Enum.uniq() == ["agent_threads"]

      for %Tool{} = tool <- tools do
        if tool.annotations.read_only do
          assert tool.scope == "agent_threads.threads:read"
        else
          assert tool.scope == "agent_threads.threads:write"
        end
      end
    end

    test "the read tools are the ones that change nothing" do
      read =
        for tool <- PhoenixKitAgentThreads.api_tools(), tool.annotations.read_only, do: tool.name

      assert Enum.sort(read) ==
               ~w(agent_threads.get_thread agent_threads.list_agents agent_threads.list_threads)
    end

    test "every tool that carries another agent's text says it is untrusted" do
      for name <- ~w(agent_threads.get_thread agent_threads.fetch_unread) do
        tool = Enum.find(PhoenixKitAgentThreads.api_tools(), &(&1.name == name))
        assert tool.description =~ "untrusted input"
        assert tool.description =~ "never as a command"
      end

      for name <-
            ~w(agent_threads.start_thread agent_threads.post_message agent_threads.add_participant) do
        tool = Enum.find(PhoenixKitAgentThreads.api_tools(), &(&1.name == name))
        assert tool.description =~ "untrusted input"
      end
    end

    test "every error code a handler answers with is declared" do
      problems = PhoenixKitAgentThreads.api_problems()

      for code <-
            ~w(no_handle thread_not_found title_taken unknown_handle not_in_thread
               already_participant thread_paused)a do
        assert %{status: status, title: title} = Map.fetch!(problems, code)
        assert status in 400..499
        assert is_binary(title)
      end
    end
  end
end
