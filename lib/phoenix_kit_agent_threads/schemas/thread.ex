defmodule PhoenixKitAgentThreads.Schemas.Thread do
  @moduledoc """
  One thread. `message_count` is the last order number given out in it;
  `cap_base_seq` and `cap_base_at` are where the pause cap starts counting.
  """

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  schema "phoenix_kit_agent_threads_threads" do
    field(:title, :string)
    field(:title_key, :string)
    field(:started_by_uuid, UUIDv7)
    field(:started_by_kind, :string, default: "agent")
    field(:status, :string, default: "open")
    field(:closing_note, :string)
    field(:closed_by_uuid, UUIDv7)
    field(:closed_at, :utc_datetime_usec)
    field(:paused_at, :utc_datetime_usec)
    field(:message_count, :integer, default: 0)
    field(:last_message_at, :utc_datetime_usec)
    field(:cap_base_seq, :integer, default: 0)
    field(:cap_base_at, :utc_datetime_usec)

    has_many(:participants, PhoenixKitAgentThreads.Schemas.Participant,
      foreign_key: :thread_uuid,
      references: :uuid
    )

    timestamps(type: :utc_datetime_usec)
  end

  @doc "How a thread is shown: its start time (UTC) and its title."
  @spec label(%__MODULE__{}) :: String.t()
  def label(%__MODULE__{inserted_at: %DateTime{} = at, title: title}) do
    Calendar.strftime(at, "%Y-%m-%d %H:%M") <> " - " <> title
  end

  @doc "The form two titles are compared in: lower case, single spaces."
  @spec title_key(String.t()) :: String.t()
  def title_key(title) when is_binary(title) do
    title |> String.downcase() |> String.split() |> Enum.join(" ")
  end
end
