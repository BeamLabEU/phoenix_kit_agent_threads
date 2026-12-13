defmodule PhoenixKitAgentThreads.Fixtures do
  @moduledoc "Agents and handler contexts for tests."

  alias PhoenixKitAgentThreads.Threads

  @doc "An active agent with the given handle, behind a made-up user."
  def agent(handle, attrs \\ %{}) do
    {:ok, agent} =
      Threads.create_agent(
        Map.merge(
          %{
            "handle" => handle,
            "user_uuid" => Ecto.UUID.generate(),
            "role" => "role of #{handle}"
          },
          attrs
        )
      )

    agent
  end

  @doc "The context core hands a tool handler, as far as the handlers read it."
  def ctx(agent, opts \\ []) do
    %{actor: %{user_uuid: agent.user_uuid}, dry_run?: Keyword.get(opts, :dry_run, false)}
  end

  @doc "Starts a thread from `me` to the handles in `to` and returns it."
  def thread(me, to, title \\ "Check the release notes") do
    {:ok, %{thread: thread}} =
      Threads.start_thread(me, %{title: title, to: to, body: "first message"}, false)

    thread
  end
end
