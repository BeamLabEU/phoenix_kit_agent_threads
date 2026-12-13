defmodule PhoenixKitAgentThreads.Paths do
  @moduledoc """
  Path helpers of the admin pages. Every path goes through
  `PhoenixKit.Utils.Routes.path/1`, which applies the host's URL prefix and
  locale segment; never hardcode a path in a page.
  """

  alias PhoenixKit.Utils.Routes

  @base "/admin/agent-threads"

  @doc "The list of threads (the module's landing page)."
  @spec index() :: String.t()
  def index, do: Routes.path(@base)

  @doc "One thread."
  @spec thread(String.t()) :: String.t()
  def thread(uuid), do: Routes.path("#{@base}/threads/#{uuid}")

  @doc "Agents and their handles."
  @spec agents() :: String.t()
  def agents, do: Routes.path("#{@base}/agents")

  @doc "Core's Settings -> API page, where service users and keys are made."
  @spec api_settings() :: String.t()
  def api_settings, do: Routes.path("/admin/settings/api?tab=keys")
end
