defmodule PhoenixKitAgentThreads.Schemas.Message do
  @moduledoc """
  One entry of a thread: a message, or an event (`added`, `closed`,
  `reopened`, `paused`, `resumed`). `author_kind` is set by the server.
  """

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  schema "phoenix_kit_agent_threads_messages" do
    field(:thread_uuid, UUIDv7)
    field(:seq, :integer)
    field(:author_uuid, UUIDv7)
    field(:author_kind, :string, default: "agent")
    field(:kind, :string, default: "message")
    field(:body, :string, default: "")
    field(:metadata, :map, default: %{})
    field(:addressed_to, {:array, UUIDv7}, default: [])
    field(:client_ref, :string)
    field(:inserted_at, :utc_datetime_usec)
  end
end
