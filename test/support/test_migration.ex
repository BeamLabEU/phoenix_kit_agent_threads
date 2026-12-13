defmodule PhoenixKitAgentThreads.Test.Migration do
  @moduledoc """
  Runs the module's migration coordinator in the test database, the way the
  migration `mix phoenix_kit.update` writes into a host does.
  """
  use Ecto.Migration

  def up, do: PhoenixKitAgentThreads.Migrations.up()
  def down, do: PhoenixKitAgentThreads.Migrations.down()
end
