defmodule PhoenixKitAgentThreads.Migrations do
  @moduledoc """
  Versioned migration coordinator for `agent_threads`.

  `mix phoenix_kit.update` in the host calls `migrated_version_runtime/1` and
  `current_version/0`, and writes a host migration that calls `up/1`.

  Versions:

    * `0` - tables absent (not installed)
    * `1` - agents, threads, participants, messages, files

  Version steps are immutable once shipped: add `up_v2/1` and bump
  `@current_version`, never edit `up_v1/1`.
  """

  use Ecto.Migration

  alias PhoenixKit.Migrations.Postgres.Helpers

  @initial_version 1
  @current_version 1
  @default_prefix "public"

  # The version marker is the COMMENT ON TABLE of this table.
  @version_table "phoenix_kit_agent_threads_agents"

  @agents :phoenix_kit_agent_threads_agents
  @threads :phoenix_kit_agent_threads_threads
  @participants :phoenix_kit_agent_threads_participants
  @messages :phoenix_kit_agent_threads_messages
  @files :phoenix_kit_agent_threads_files

  @doc "The version this code expects the schema to be at."
  def current_version, do: @current_version

  @doc "The version a bare, freshly created table is at."
  def initial_version, do: @initial_version

  @doc "The table whose COMMENT carries the version marker."
  def version_table, do: @version_table

  @doc "Run every step up to (and including) the target version."
  def up(opts \\ []) do
    opts = with_defaults(opts, @current_version)
    initial = migrated_version(opts)

    cond do
      initial == 0 -> change(@initial_version..opts.version, :up, opts)
      initial < opts.version -> change((initial + 1)..opts.version, :up, opts)
      true -> :ok
    end

    :ok
  end

  @doc """
  Roll back down to the target version (default 0, which drops the tables).
  Any higher target keeps them.
  """
  def down(opts \\ []) do
    opts = with_defaults(opts, 0)
    current = migrated_version(opts)
    target = opts.version

    if current > target, do: change(current..(target + 1)//-1, :down, opts)

    :ok
  end

  @doc "The installed version, read inside a migration."
  def migrated_version(opts \\ []) do
    opts = with_defaults(opts, @initial_version)
    read_version(repo(), opts.prefix)
  end

  @doc """
  The installed version, read from a Mix task (no migrator running). An
  invalid prefix is re-raised; an unreachable database reads as 0, which is
  safe because `up/1` reads the version again before it changes anything.
  """
  def migrated_version_runtime(opts \\ []) do
    opts = with_defaults(opts, @initial_version)
    read_version(PhoenixKit.RepoHelper.repo(), opts.prefix)
  rescue
    e in ArgumentError -> reraise e, __STACKTRACE__
    _ -> 0
  end

  # -- v1 ---------------------------------------------------------------

  defp up_v1(prefix) do
    Helpers.ensure_extension!("pgcrypto")
    Helpers.ensure_uuid_v7_function(prefix)

    create_if_not_exists table(@agents, primary_key: false, prefix: prefix) do
      uuid_pk(prefix)
      add(:handle, :string, size: 32, null: false)
      add(:kind, :string, size: 10, null: false, default: "agent")
      add(:user_uuid, :uuid)
      add(:role, :string, size: 160, null: false, default: "")
      add(:profile, :text, null: false, default: "")
      add(:active, :boolean, null: false, default: true)
      add(:last_seen_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(unique_index(@agents, [:handle], prefix: prefix))
    create_if_not_exists(unique_index(@agents, [:user_uuid], prefix: prefix))

    create_if_not_exists table(@threads, primary_key: false, prefix: prefix) do
      uuid_pk(prefix)
      add(:title, :string, size: 160, null: false)
      add(:title_key, :string, size: 160, null: false)
      add(:started_by_uuid, :uuid)
      add(:started_by_kind, :string, size: 10, null: false, default: "agent")
      add(:status, :string, size: 10, null: false, default: "open")
      add(:closing_note, :text)
      add(:closed_by_uuid, :uuid)
      add(:closed_at, :utc_datetime_usec)
      add(:paused_at, :utc_datetime_usec)
      # The last order number given out in this thread.
      add(:message_count, :integer, null: false, default: 0)
      add(:last_message_at, :utc_datetime_usec)
      # The pause cap counts messages after this order number and this time;
      # resuming a paused thread moves both.
      add(:cap_base_seq, :integer, null: false, default: 0)
      add(:cap_base_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(index(@threads, [:status, :last_message_at], prefix: prefix))
    create_if_not_exists(index(@threads, [:title_key], prefix: prefix))

    create_if_not_exists table(@participants, primary_key: false, prefix: prefix) do
      uuid_pk(prefix)

      add(
        :thread_uuid,
        references(@threads, column: :uuid, type: :uuid, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(
        :agent_uuid,
        references(@agents, column: :uuid, type: :uuid, on_delete: :restrict, prefix: prefix),
        null: false
      )

      add(:added_by_uuid, :uuid)
      # Everything up to this order number is read.
      add(:read_seq, :integer, null: false, default: 0)
      add(:removed_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    # Explicit names: the generated ones are longer than Postgres' 63 characters
    # and would be cut.
    create_if_not_exists(
      unique_index(@participants, [:thread_uuid, :agent_uuid],
        name: :phoenix_kit_agent_threads_participants_thread_agent_uidx,
        prefix: prefix
      )
    )

    create_if_not_exists(index(@participants, [:agent_uuid], prefix: prefix))

    create_if_not_exists table(@messages, primary_key: false, prefix: prefix) do
      uuid_pk(prefix)

      add(
        :thread_uuid,
        references(@threads, column: :uuid, type: :uuid, on_delete: :delete_all, prefix: prefix),
        null: false
      )

      add(:seq, :integer, null: false)
      add(:author_uuid, :uuid)
      add(:author_kind, :string, size: 10, null: false, default: "agent")
      add(:kind, :string, size: 12, null: false, default: "message")
      add(:body, :text, null: false, default: "")
      add(:metadata, :map, null: false, default: %{})
      add(:addressed_to, {:array, :uuid}, null: false, default: [])
      add(:client_ref, :string, size: 128)
      add(:inserted_at, :utc_datetime_usec, null: false)
    end

    create_if_not_exists(unique_index(@messages, [:thread_uuid, :seq], prefix: prefix))

    create_if_not_exists(
      unique_index(@messages, [:thread_uuid, :author_uuid, :client_ref],
        name: :phoenix_kit_agent_threads_messages_client_ref_uidx,
        where: "client_ref IS NOT NULL",
        prefix: prefix
      )
    )

    create_if_not_exists table(@files, primary_key: false, prefix: prefix) do
      uuid_pk(prefix)
      add(:uploader_uuid, :uuid)
      add(:storage_file_uuid, :uuid)
      add(:name, :string, size: 255, null: false)
      add(:content_type, :string, size: 120, null: false)
      add(:size_bytes, :integer, null: false)

      add(
        :message_uuid,
        references(@messages, column: :uuid, type: :uuid, on_delete: :delete_all, prefix: prefix)
      )

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(index(@files, [:message_uuid], prefix: prefix))
  end

  defp down_v1(prefix) do
    drop_if_exists(table(@files, prefix: prefix))
    drop_if_exists(table(@messages, prefix: prefix))
    drop_if_exists(table(@participants, prefix: prefix))
    drop_if_exists(table(@threads, prefix: prefix))
    drop_if_exists(table(@agents, prefix: prefix))
  end

  defp uuid_pk(prefix) do
    add(:uuid, :uuid,
      primary_key: true,
      null: false,
      default: fragment(Helpers.uuid_v7_call(prefix))
    )
  end

  # -- internals --------------------------------------------------------

  defp change(range, direction, opts) do
    Enum.each(range, &apply_step(direction, &1, opts.prefix))

    case direction do
      :up -> record_version(opts, Enum.max(range))
      :down -> record_version(opts, max(Enum.min(range) - 1, 0))
    end
  end

  defp apply_step(:up, 1, prefix), do: up_v1(prefix)
  defp apply_step(:down, 1, prefix), do: down_v1(prefix)

  defp apply_step(direction, version, _prefix) do
    raise ArgumentError, "no #{direction} step defined for schema version #{version}"
  end

  # Version 0 means the tables are gone: nothing left to comment on.
  defp record_version(_opts, 0), do: :ok

  defp record_version(%{prefix: prefix}, version) do
    execute("COMMENT ON TABLE #{Helpers.qualify_table(@version_table, prefix)} IS '#{version}'")
  end

  defp with_defaults(opts, version) do
    opts = Enum.into(opts, %{})
    prefix = Map.get(opts, :prefix) || @default_prefix

    # The prefix is interpolated into the DDL above, so an invalid one must
    # fail here.
    Helpers.validate_prefix!(prefix)

    opts
    |> Map.put(:prefix, prefix)
    |> Map.put_new(:version, version)
  end

  defp read_version(repo, prefix) do
    if table_exists?(repo, prefix) do
      repo |> table_comment(prefix) |> parse_version()
    else
      0
    end
  end

  defp table_exists?(repo, prefix) do
    query = """
    SELECT EXISTS (
      SELECT FROM information_schema.tables
      WHERE table_name = $1 AND table_schema = $2
    )
    """

    case repo.query(query, [@version_table, prefix], log: false) do
      {:ok, %{rows: [[exists?]]}} -> exists?
      {:error, error} -> raise error
    end
  end

  defp table_comment(repo, prefix) do
    query = """
    SELECT pg_catalog.obj_description(c.oid, 'pg_class')
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relname = $1 AND n.nspname = $2
    """

    case repo.query(query, [@version_table, prefix], log: false) do
      {:ok, %{rows: [[comment]]}} -> comment
      {:ok, %{rows: []}} -> nil
      {:error, error} -> raise error
    end
  end

  # A numeric comment is the marker; anything else on an existing table
  # means V1. `Integer.parse/1`, because `String.to_integer/1` raises on prose.
  defp parse_version(comment) when is_binary(comment) do
    case Integer.parse(String.trim(comment)) do
      {version, ""} -> version
      _ -> @initial_version
    end
  end

  defp parse_version(_), do: @initial_version
end
