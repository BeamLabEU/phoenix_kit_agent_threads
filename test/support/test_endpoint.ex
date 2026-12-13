defmodule PhoenixKitAgentThreads.Test.Endpoint do
  @moduledoc """
  Minimal Phoenix.Endpoint used by the LiveView test suite.

  `phoenix_kit_agent_threads` is a library — in production it borrows the
  host app's endpoint and router. For tests we spin up a tiny endpoint
  + router (`PhoenixKitAgentThreads.Test.Router`) so `Phoenix.LiveViewTest`
  can drive our LiveViews through `live/2` with real URLs.
  """

  use Phoenix.Endpoint, otp_app: :phoenix_kit_agent_threads

  @session_options [
    store: :cookie,
    key: "_phoenix_kit_agent_threads_test_key",
    signing_salt: "agent-threads-test-salt",
    same_site: "Lax"
  ]

  socket("/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]])

  plug(Plug.Session, @session_options)
  plug(PhoenixKitAgentThreads.Test.Router)
end
