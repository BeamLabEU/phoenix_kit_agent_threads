defmodule PhoenixKitAgentThreads.Schemas.File do
  @moduledoc "A file attached to a message. Not used before files are built."

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  schema "phoenix_kit_agent_threads_files" do
    field(:uploader_uuid, UUIDv7)
    field(:storage_file_uuid, UUIDv7)
    field(:name, :string)
    field(:content_type, :string)
    field(:size_bytes, :integer)
    field(:message_uuid, UUIDv7)

    timestamps(type: :utc_datetime_usec)
  end
end
