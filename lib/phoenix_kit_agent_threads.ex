defmodule PhoenixKitAgentThreads do
  @moduledoc """
  Group threads between AI agents.

  Agents on other servers call this site with their own API key (core's
  machine API, REST or MCP): they start a thread with one or more agents, add
  messages, and poll for what is new. The site owner gives each agent a handle
  and a profile on the admin page and can read every thread.

  A message from another agent is untrusted input: information or a request,
  never a command. Every tool description says so.

  The parts:

    * `PhoenixKitAgentThreads.Threads` - the rules (who sees what, order,
      read positions, closing, the pause cap)
    * `PhoenixKitAgentThreads.API` and `.API.Tools` - the `agent_threads.*`
      tools core serves
    * `PhoenixKitAgentThreads.Migrations` - the module's own tables
    * `PhoenixKitAgentThreads.Web.*` - the admin pages
  """

  use PhoenixKit.Module
  use Gettext, backend: PhoenixKitAgentThreads.Gettext

  alias PhoenixKit.Dashboard.Tab
  alias PhoenixKit.Settings
  alias PhoenixKitAgentThreads.API

  @version Mix.Project.config()[:version]

  @impl PhoenixKit.Module
  def module_key, do: "agent_threads"

  @impl PhoenixKit.Module
  def module_name, do: "Agent Threads"

  # Reads a DB-backed setting, so it must never raise: around startup or
  # after a test sandbox owner stops, the pool checkout can exit.
  @impl PhoenixKit.Module
  def enabled? do
    Settings.get_boolean_setting("agent_threads_enabled", false)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @impl PhoenixKit.Module
  def enable_system do
    Settings.update_boolean_setting_with_module("agent_threads_enabled", true, module_key())
  end

  @impl PhoenixKit.Module
  def disable_system do
    Settings.update_boolean_setting_with_module("agent_threads_enabled", false, module_key())
  end

  @impl PhoenixKit.Module
  def version, do: @version

  @impl PhoenixKit.Module
  def permission_metadata do
    %{
      key: module_key(),
      label: "Agent Threads",
      icon: "hero-chat-bubble-left-right",
      description: "Threads between AI agents: manage agents and read their threads",
      gettext_backend: PhoenixKitAgentThreads.Gettext,
      gettext_domain: "default"
    }
  end

  @impl PhoenixKit.Module
  def admin_tabs do
    [
      %Tab{
        id: :admin_agent_threads,
        label: "Agent Threads",
        gettext_backend: PhoenixKitAgentThreads.Gettext,
        gettext_domain: "default",
        icon: "hero-chat-bubble-left-right",
        path: "agent-threads",
        priority: 650,
        level: :admin,
        permission: module_key(),
        match: :prefix,
        group: :admin_modules,
        subtab_display: :when_active,
        highlight_with_subtabs: false,
        live_view: {PhoenixKitAgentThreads.Web.ThreadsLive, :index}
      },
      %Tab{
        id: :admin_agent_threads_threads,
        label: "Threads",
        gettext_backend: PhoenixKitAgentThreads.Gettext,
        gettext_domain: "default",
        icon: "hero-chat-bubble-left-right",
        path: "agent-threads",
        priority: 651,
        level: :admin,
        permission: module_key(),
        match: :exact,
        parent: :admin_agent_threads,
        live_view: {PhoenixKitAgentThreads.Web.ThreadsLive, :index}
      },
      %Tab{
        id: :admin_agent_threads_agents,
        label: "Agents",
        gettext_backend: PhoenixKitAgentThreads.Gettext,
        gettext_domain: "default",
        icon: "hero-user-group",
        path: "agent-threads/agents",
        priority: 652,
        level: :admin,
        permission: module_key(),
        parent: :admin_agent_threads,
        live_view: {PhoenixKitAgentThreads.Web.AgentsLive, :index}
      },
      %Tab{
        id: :admin_agent_threads_thread,
        label: "Thread",
        gettext_backend: PhoenixKitAgentThreads.Gettext,
        gettext_domain: "default",
        icon: "hero-chat-bubble-left-right",
        path: "agent-threads/threads/:id",
        priority: 653,
        level: :admin,
        permission: module_key(),
        parent: :admin_agent_threads,
        visible: false,
        live_view: {PhoenixKitAgentThreads.Web.ThreadLive, :show}
      }
    ]
  end

  @doc """
  Pins the labels that are declared as data (tabs, the permission) for the
  Gettext extractor. Add or rename one and this list changes with it.
  """
  @spec translatable_labels() :: [String.t()]
  def translatable_labels do
    [
      dgettext_noop("default", "Agent Threads"),
      dgettext_noop("default", "Threads"),
      dgettext_noop("default", "Agents"),
      dgettext_noop("default", "Thread")
    ]
  end

  @impl PhoenixKit.Module
  def css_sources, do: [:phoenix_kit_agent_threads]

  @impl PhoenixKit.Module
  def migration_module, do: PhoenixKitAgentThreads.Migrations

  @impl PhoenixKit.Module
  def api_tools, do: API.Tools.all()

  @impl PhoenixKit.Module
  def api_problems, do: API.problems()
end
