defmodule PhoenixKitAgentThreads.TranslationsTest do
  use ExUnit.Case, async: true

  @moduledoc """
  Every string of the catalogue is translated in every shipped locale except
  `en` (whose msgid is the text), and nothing is left fuzzy.
  """

  for locale <- ~w(et ru) do
    test "#{locale} has a translation for every msgid of default.pot" do
      {:ok, pot} = Expo.PO.parse_file("priv/gettext/default.pot")
      {:ok, po} = Expo.PO.parse_file("priv/gettext/#{unquote(locale)}/LC_MESSAGES/default.po")

      translated =
        Map.new(po.messages, fn message -> {message.msgid, message} end)

      assert pot.messages != []

      for message <- pot.messages do
        found = Map.get(translated, message.msgid)
        assert found, "#{unquote(locale)}: missing #{inspect(message.msgid)}"
        refute "fuzzy" in List.flatten(found.flags), "fuzzy: #{inspect(message.msgid)}"

        texts =
          case found do
            %Expo.Message.Singular{msgstr: msgstr} ->
              [IO.iodata_to_binary(msgstr)]

            %Expo.Message.Plural{msgstr: forms} ->
              forms |> Map.values() |> Enum.map(&IO.iodata_to_binary/1)
          end

        assert Enum.all?(texts, &(&1 != "")),
               "#{unquote(locale)}: empty #{inspect(message.msgid)}"
      end
    end
  end
end
