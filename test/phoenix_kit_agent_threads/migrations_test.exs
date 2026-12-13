defmodule PhoenixKitAgentThreads.MigrationsTest do
  use PhoenixKitAgentThreads.DataCase, async: false

  alias PhoenixKitAgentThreads.Migrations

  test "the installed version is read from the marker on the version table" do
    assert Migrations.migrated_version_runtime() == Migrations.current_version()
    assert Migrations.version_table() == "phoenix_kit_agent_threads_agents"
  end

  test "a comment that is not a number reads as the first version, and no table as 0" do
    Repo.query!("COMMENT ON TABLE phoenix_kit_agent_threads_agents IS 'some prose'")
    assert Migrations.migrated_version_runtime() == Migrations.initial_version()

    assert Migrations.migrated_version_runtime(prefix: "no_such_schema") == 0
  end

  test "an invalid prefix raises instead of reading as not installed" do
    assert_raise ArgumentError, fn ->
      Migrations.migrated_version_runtime(prefix: "bad;prefix")
    end
  end

  test "every table of the module is there with the module's prefix" do
    %{rows: rows} =
      Repo.query!("""
      SELECT table_name FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name LIKE 'phoenix_kit_agent_threads_%'
      ORDER BY table_name
      """)

    assert List.flatten(rows) ==
             ~w(phoenix_kit_agent_threads_agents phoenix_kit_agent_threads_files
                phoenix_kit_agent_threads_messages phoenix_kit_agent_threads_participants
                phoenix_kit_agent_threads_threads)
  end
end
