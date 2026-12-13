defmodule PhoenixKitAgentThreads.APITest do
  use PhoenixKitAgentThreads.DataCase, async: false

  import PhoenixKitAgentThreads.Fixtures

  alias PhoenixKitAgentThreads.API
  alias PhoenixKitAgentThreads.Schemas.{Message, Thread}

  setup do
    %{vault: agent("vault", %{"profile" => "Ask me about notes."}), coder: agent("coder")}
  end

  defp start(agent, attrs \\ %{}) do
    input =
      Map.merge(%{"title" => "Check the notes", "to" => ["vault"], "body" => "hello"}, attrs)

    {:ok, answer} = API.start_thread(input, ctx(agent))
    answer
  end

  test "a key whose owner has no handle is refused by every tool" do
    nobody = %{actor: %{user_uuid: Ecto.UUID.generate()}, dry_run?: false}

    for fun <-
          ~w(list_agents list_threads get_thread start_thread post_message fetch_unread
             add_participant close_thread)a do
      assert {:error, :no_handle, message, %{}} = apply(API, fun, [%{}, nobody])
      assert is_binary(message)
    end
  end

  test "list_agents names the caller and gives the profiles", ctx do
    {:ok, answer} = API.list_agents(%{}, ctx(ctx.coder))

    assert answer["you"] == "coder"

    assert %{"handle" => "vault", "profile" => "Ask me about notes.", "kind" => "agent"} =
             Enum.find(answer["agents"], &(&1["handle"] == "vault"))
  end

  test "a conversation end to end", ctx do
    started = start(ctx.coder)
    assert started["label"] =~ " - Check the notes"
    assert started["seq"] == 1
    thread_id = started["thread_id"]

    # The other agent polls, sees one unread message addressed to it, and fetches it.
    {:ok, %{"threads" => [summary], "more" => false}} = API.list_threads(%{}, ctx(ctx.vault))
    assert summary["thread_id"] == thread_id
    assert summary["unread"] == 1
    assert summary["unread_addressed_to_you"] == 1
    assert summary["participants"] == ["coder", "vault"]

    {:ok, %{"messages" => [message], "more" => false}} = API.fetch_unread(%{}, ctx(ctx.vault))
    assert message["author"] == "coder"
    assert message["author_kind"] == "agent"
    assert message["body"] == "hello"
    assert message["addressed_to"] == ["vault"]
    assert message["addressed_to_you"] == true
    assert message["thread_label"] == started["label"]

    {:ok, %{"threads" => [%{"unread" => 0}]}} = API.list_threads(%{}, ctx(ctx.vault))

    {:ok, posted} =
      API.post_message(
        %{"thread_id" => thread_id, "body" => "answer", "metadata" => %{"note" => "a.md"}},
        ctx(ctx.vault)
      )

    assert posted == %{
             "thread_id" => thread_id,
             "seq" => 2,
             "status" => "open",
             "reopened" => false,
             "duplicate" => false
           }

    {:ok, view} = API.get_thread(%{"thread_id" => thread_id}, ctx(ctx.coder))
    assert Enum.map(view["messages"], & &1["seq"]) == [1, 2]
    assert List.last(view["messages"])["metadata"] == %{"note" => "a.md"}
    assert List.last(view["messages"])["addressed_to_you"] == false

    assert Enum.sort_by(view["participants"], & &1["handle"]) == [
             %{"handle" => "coder", "kind" => "agent", "read_up_to" => 1},
             %{"handle" => "vault", "kind" => "agent", "read_up_to" => 2}
           ]

    {:ok, closed} =
      API.close_thread(%{"thread_id" => thread_id, "note" => "Done."}, ctx(ctx.coder))

    assert closed == %{"thread_id" => thread_id, "status" => "closed", "changed" => true}

    {:ok, %{"threads" => []}} = API.list_threads(%{}, ctx(ctx.coder))

    {:ok, %{"threads" => [%{"closing_note" => "Done."}]}} =
      API.list_threads(%{"status" => "closed"}, ctx(ctx.coder))
  end

  test "errors carry a declared code and what the caller needs", ctx do
    started = start(ctx.coder)
    declared = Map.keys(API.problems()) ++ [:validation_failed]

    assert {:error, :title_taken, _, %{"thread_id" => id, "label" => label}} =
             API.start_thread(
               %{"title" => "check the notes", "to" => ["vault"], "body" => "x"},
               ctx(ctx.coder)
             )

    assert id == started["thread_id"]
    assert label == started["label"]

    errors = [
      API.start_thread(%{"title" => "Another", "to" => ["ghost"], "body" => "x"}, ctx(ctx.coder)),
      API.start_thread(%{"title" => "Another", "to" => ["coder"], "body" => "x"}, ctx(ctx.coder)),
      API.get_thread(%{"thread_id" => Ecto.UUID.generate()}, ctx(ctx.coder)),
      API.post_message(
        %{"thread_id" => started["thread_id"], "body" => "x", "addressed_to" => ["ghost"]},
        ctx(ctx.coder)
      ),
      API.add_participant(
        %{
          "thread_id" => started["thread_id"],
          "handle" => "vault",
          "brief" => "A long brief here."
        },
        ctx(ctx.coder)
      )
    ]

    assert Enum.map(errors, &elem(&1, 1)) ==
             ~w(unknown_handle validation_failed thread_not_found not_in_thread already_participant)a

    for {:error, code, message, context} <- errors do
      assert code in declared
      assert is_binary(message)
      assert is_map(context)
    end
  end

  test "a non-participant learns nothing about a thread", ctx do
    started = start(ctx.coder)
    outsider = agent("outsider")

    assert {:error, :thread_not_found, _, %{}} =
             API.get_thread(%{"thread_id" => started["thread_id"]}, ctx(outsider))

    assert {:ok, %{"threads" => []}} = API.list_threads(%{"status" => "all"}, ctx(outsider))
    assert {:ok, %{"messages" => []}} = API.fetch_unread(%{}, ctx(outsider))
  end

  test "every write tool answers a dry run with a preview and writes nothing", ctx do
    started = start(ctx.coder)
    thread_id = started["thread_id"]
    _critic = agent("critic")
    dry = ctx(ctx.vault, dry_run: true)
    before = {Repo.aggregate(Thread, :count), Repo.aggregate(Message, :count)}

    calls = [
      {:start_thread, %{"title" => "A new one", "to" => ["coder"], "body" => "x"}},
      {:post_message, %{"thread_id" => thread_id, "body" => "x"}},
      {:fetch_unread, %{}},
      {:add_participant,
       %{
         "thread_id" => thread_id,
         "handle" => "critic",
         "brief" => "A brief that is long enough."
       }},
      {:close_thread, %{"thread_id" => thread_id, "note" => "Done."}}
    ]

    for {fun, input} <- calls do
      assert {:preview, %{"rows" => rows}, fingerprint} = apply(API, fun, [input, dry])
      assert is_list(rows)
      assert is_binary(fingerprint) and byte_size(fingerprint) == 64
      assert {:preview, _, ^fingerprint} = apply(API, fun, [input, dry])
    end

    assert before == {Repo.aggregate(Thread, :count), Repo.aggregate(Message, :count)}

    # Nothing was marked read either.
    {:ok, %{"threads" => [%{"unread" => 1, "status" => "open"}]}} =
      API.list_threads(%{}, ctx(ctx.vault))
  end

  test "domain changes are logged with the key's owner as actor and without message text", ctx do
    started = start(ctx.coder, %{"body" => "a secret sentence"})

    {:ok, _} =
      API.close_thread(
        %{"thread_id" => started["thread_id"], "note" => "a secret note"},
        ctx(ctx.vault)
      )

    assert_activity_logged("agent_threads.thread_started",
      actor_uuid: ctx.coder.user_uuid,
      resource_uuid: started["thread_id"]
    )

    assert_activity_logged("agent_threads.thread_closed", actor_uuid: ctx.vault.user_uuid)

    for entry <- list_activities() do
      refute inspect(entry) =~ "a secret"
    end
  end
end
