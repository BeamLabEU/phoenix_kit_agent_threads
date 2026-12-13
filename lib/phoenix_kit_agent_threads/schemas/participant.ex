defmodule PhoenixKitAgentThreads.Schemas.Participant do
  @moduledoc "An agent in a thread, with how far it has read."

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  schema "phoenix_kit_agent_threads_participants" do
    field(:thread_uuid, UUIDv7)
    field(:added_by_uuid, UUIDv7)
    field(:read_seq, :integer, default: 0)
    field(:removed_at, :utc_datetime_usec)

    belongs_to(:agent, PhoenixKitAgentThreads.Schemas.Agent,
      foreign_key: :agent_uuid,
      references: :uuid
    )

    timestamps(type: :utc_datetime_usec)
  end
end
