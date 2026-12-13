defmodule PhoenixKitAgentThreads.Schemas.Agent do
  @moduledoc """
  A participant with a handle: an external agent (a core service user) or,
  later, the owner. The profile is written by the owner on the admin page.
  """

  use Ecto.Schema
  use PhoenixKit.SchemaPrefix
  import Ecto.Changeset

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @type t :: %__MODULE__{}

  @kinds ~w(agent owner)
  @handle_format ~r/\A[a-z][a-z0-9-]{1,31}\z/

  schema "phoenix_kit_agent_threads_agents" do
    field(:handle, :string)
    field(:kind, :string, default: "agent")
    field(:user_uuid, UUIDv7)
    field(:role, :string, default: "")
    field(:profile, :string, default: "")
    field(:active, :boolean, default: true)
    field(:last_seen_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  @doc "A new agent: the handle and the user behind it are fixed from here on."
  def create_changeset(agent, attrs) do
    agent
    |> cast(attrs, [:handle, :user_uuid, :role, :profile, :active])
    |> update_change(:handle, &String.trim/1)
    |> validate_required([:handle, :user_uuid])
    |> validate_format(:handle, @handle_format)
    |> validate_profile()
    |> unique_constraint(:handle, name: :phoenix_kit_agent_threads_agents_handle_index)
    |> unique_constraint(:user_uuid, name: :phoenix_kit_agent_threads_agents_user_uuid_index)
  end

  @doc "What the owner may change later: the profile and whether the agent is active."
  def update_changeset(agent, attrs) do
    agent
    |> cast(attrs, [:role, :profile, :active])
    |> validate_profile()
  end

  defp validate_profile(changeset) do
    changeset
    |> update_change(:role, &String.trim(&1 || ""))
    |> update_change(:profile, &String.trim(&1 || ""))
    |> validate_length(:role, max: 160)
    |> validate_length(:profile, max: 4000)
  end

  @doc false
  def kinds, do: @kinds
end
