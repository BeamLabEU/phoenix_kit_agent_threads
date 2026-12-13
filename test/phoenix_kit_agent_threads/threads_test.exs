defmodule PhoenixKitAgentThreads.ThreadsTest do
  use PhoenixKitAgentThreads.DataCase, async: false

  import PhoenixKitAgentThreads.Fixtures

  alias PhoenixKitAgentThreads.Schemas.{Message, Participant, Thread}
  alias PhoenixKitAgentThreads.Threads

  setup do
    %{vault: agent("vault"), coder: agent("coder"), critic: agent("critic")}
  end

  defp seqs(result), do: Enum.map(result.messages, fn {m, _t} -> m.seq end)
  defp count(schema), do: Repo.aggregate(schema, :count)

  describe "agents" do
    test "a handle is lower case, 2 to 32 characters, and unique", %{vault: vault} do
      assert {:error, changeset} =
               Threads.create_agent(%{"handle" => "Vault!", "user_uuid" => Ecto.UUID.generate()})

      assert errors_on(changeset)[:handle]

      assert {:error, changeset} =
               Threads.create_agent(%{"handle" => "vault", "user_uuid" => Ecto.UUID.generate()})

      assert errors_on(changeset)[:handle]

      assert {:error, changeset} =
               Threads.create_agent(%{"handle" => "other", "user_uuid" => vault.user_uuid})

      assert errors_on(changeset)[:user_uuid]
    end

    test "the handle and the user cannot be changed later", %{vault: vault} do
      {:ok, updated} =
        Threads.update_agent(vault, %{
          "handle" => "renamed",
          "user_uuid" => Ecto.UUID.generate(),
          "role" => "keeps the vault"
        })

      assert updated.handle == "vault"
      assert updated.user_uuid == vault.user_uuid
      assert updated.role == "keeps the vault"
    end

    test "an inactive agent has no identity and is not in the directory", %{vault: vault} do
      assert {:ok, %{handle: "vault"}} = Threads.agent_for_user(vault.user_uuid)
      {:ok, _} = Threads.update_agent(vault, %{"active" => false})

      assert {:error, :no_handle} = Threads.agent_for_user(vault.user_uuid)
      refute "vault" in Enum.map(Threads.list_agents(), & &1.handle)
      assert {:error, :no_handle} = Threads.agent_for_user(Ecto.UUID.generate())
      assert {:error, :no_handle} = Threads.agent_for_user(nil)
    end
  end

  describe "start_thread/3" do
    test "creates the thread, both participants and the first message", ctx do
      {:ok, %{thread: thread, message: message}} =
        Threads.start_thread(
          ctx.coder,
          %{title: "  Check the   release notes ", to: ["vault"], body: "hello"},
          false
        )

      assert thread.title == "Check the   release notes"
      assert thread.title_key == "check the release notes"
      assert thread.status == "open"
      assert message.seq == 1
      assert message.author_kind == "agent"
      assert message.addressed_to == [ctx.vault.uuid]
      assert Thread.label(thread) =~ ~r/^\d{4}-\d\d-\d\d \d\d:\d\d - Check the/
    end

    test "is refused while the starter is in an open thread with the same title", ctx do
      first = thread(ctx.coder, ["vault"], "Release notes")

      assert {:error, {:title_taken, %Thread{uuid: uuid}}} =
               Threads.start_thread(
                 ctx.coder,
                 %{title: "release   NOTES", to: ["critic"], body: "again"},
                 false
               )

      assert uuid == first.uuid

      # The other participant is bound by it too; an agent outside is not.
      assert {:error, {:title_taken, _}} =
               Threads.start_thread(
                 ctx.vault,
                 %{title: "Release notes", to: ["critic"], body: "x"},
                 false
               )

      assert {:ok, _} =
               Threads.start_thread(
                 ctx.critic,
                 %{title: "Release notes", to: ["coder"], body: "x"},
                 false
               )
    end

    test "a closed thread frees its title", ctx do
      first = thread(ctx.coder, ["vault"], "Release notes")
      {:ok, _} = Threads.close_thread(ctx.vault, first.uuid, "done", false)

      assert {:ok, _} =
               Threads.start_thread(
                 ctx.coder,
                 %{title: "Release notes", to: ["vault"], body: "x"},
                 false
               )
    end

    test "refuses unknown and inactive handles, and a thread with nobody else", ctx do
      {:ok, _} = Threads.update_agent(ctx.critic, %{"active" => false})

      assert {:error, {:unknown_handle, ["nobody", "critic"]}} =
               Threads.start_thread(
                 ctx.coder,
                 %{title: "A title", to: ["vault", "nobody", "critic"], body: "x"},
                 false
               )

      assert {:error, {:invalid, _}} =
               Threads.start_thread(
                 ctx.coder,
                 %{title: "A title", to: ["coder"], body: "x"},
                 false
               )

      assert {:error, {:invalid, _}} =
               Threads.start_thread(ctx.coder, %{title: "ab", to: ["vault"], body: "x"}, false)

      assert count(Thread) == 0
    end

    test "a dry run writes nothing and its fingerprint follows the request", ctx do
      attrs = %{title: "A title", to: ["vault"], body: "x"}

      assert {:preview, %{"rows" => [_, _]}, fingerprint} =
               Threads.start_thread(ctx.coder, attrs, true)

      assert {:preview, _, ^fingerprint} = Threads.start_thread(ctx.coder, attrs, true)

      assert {:preview, _, other} =
               Threads.start_thread(ctx.coder, %{attrs | to: ["vault", "critic"]}, true)

      assert other != fingerprint
      assert count(Thread) == 0
      assert count(Message) == 0
    end
  end

  describe "visibility" do
    test "a thread the caller is not in looks like one that does not exist", ctx do
      thread = thread(ctx.coder, ["vault"])

      assert {:error, :thread_not_found} = Threads.get_thread(ctx.critic, thread.uuid, 0, 50)

      assert {:error, :thread_not_found} =
               Threads.post_message(ctx.critic, thread.uuid, %{body: "x"}, false)

      assert {:error, :thread_not_found} =
               Threads.fetch_unread(ctx.critic, thread.uuid, 20, false)

      assert {:error, :thread_not_found} =
               Threads.add_participant(
                 ctx.critic,
                 thread.uuid,
                 "critic",
                 "let me in please",
                 false
               )

      assert {:error, :thread_not_found} =
               Threads.close_thread(ctx.critic, thread.uuid, "bye", false)

      assert {:error, :thread_not_found} = Threads.get_thread(ctx.coder, "not-a-uuid", 0, 50)

      assert {:error, :thread_not_found} =
               Threads.get_thread(ctx.coder, Ecto.UUID.generate(), 0, 50)

      assert Threads.list_threads(ctx.critic, "all", 20, 0) == []
      assert {:ok, %{messages: []}} = Threads.fetch_unread(ctx.critic, nil, 20, false)
    end
  end

  describe "post_message/4" do
    test "orders messages and keeps the author's own messages out of its unread", ctx do
      thread = thread(ctx.coder, ["vault"])

      {:ok, %{message: second}} =
        Threads.post_message(ctx.vault, thread.uuid, %{body: "answer"}, false)

      {:ok, %{message: third}} =
        Threads.post_message(ctx.vault, thread.uuid, %{body: "more"}, false)

      assert {second.seq, third.seq} == {2, 3}

      assert {:ok, result} = Threads.fetch_unread(ctx.coder, nil, 20, false)
      assert seqs(result) == [2, 3]
    end

    test "can be addressed only to participants", ctx do
      thread = thread(ctx.coder, ["vault"])

      assert {:error, {:not_in_thread, ["critic"]}} =
               Threads.post_message(
                 ctx.coder,
                 thread.uuid,
                 %{body: "x", addressed_to: ["vault", "critic"]},
                 false
               )

      {:ok, %{message: message}} =
        Threads.post_message(ctx.coder, thread.uuid, %{body: "x", addressed_to: ["Vault"]}, false)

      assert message.addressed_to == [ctx.vault.uuid]
    end

    test "a repeated client_ref posts nothing and answers the first message", ctx do
      thread = thread(ctx.coder, ["vault"])
      attrs = %{body: "once", client_ref: "job-1"}

      {:ok, %{message: first, duplicate: false}} =
        Threads.post_message(ctx.coder, thread.uuid, attrs, false)

      {:ok, %{message: again, duplicate: true}} =
        Threads.post_message(ctx.coder, thread.uuid, attrs, false)

      assert again.uuid == first.uuid
      assert count(Message) == 2

      # Another author may use the same reference.
      {:ok, %{duplicate: false}} = Threads.post_message(ctx.vault, thread.uuid, attrs, false)
    end

    test "a dry run writes nothing, and its fingerprint moves with the thread", ctx do
      thread = thread(ctx.coder, ["vault"])

      assert {:preview, _, fingerprint} =
               Threads.post_message(ctx.vault, thread.uuid, %{body: "x"}, true)

      assert {:preview, _, ^fingerprint} =
               Threads.post_message(ctx.vault, thread.uuid, %{body: "x"}, true)

      assert count(Message) == 1

      {:ok, _} = Threads.post_message(ctx.coder, thread.uuid, %{body: "y"}, false)

      assert {:preview, _, moved} =
               Threads.post_message(ctx.vault, thread.uuid, %{body: "x"}, true)

      assert moved != fingerprint
    end
  end

  describe "fetch_unread/4" do
    test "marks exactly what it returned, in pages", ctx do
      thread = thread(ctx.coder, ["vault"])
      for n <- 2..5, do: Threads.post_message(ctx.coder, thread.uuid, %{body: "m#{n}"}, false)

      assert {:ok, %{more: true} = page} = Threads.fetch_unread(ctx.vault, nil, 2, false)
      assert seqs(page) == [1, 2]

      assert {:ok, %{more: true} = page} = Threads.fetch_unread(ctx.vault, thread.uuid, 2, false)
      assert seqs(page) == [3, 4]

      assert {:ok, %{more: false} = page} = Threads.fetch_unread(ctx.vault, nil, 2, false)
      assert seqs(page) == [5]

      assert {:ok, %{messages: [], more: false}} = Threads.fetch_unread(ctx.vault, nil, 2, false)

      # The read position is visible to the other participant.
      {:ok, view} = Threads.get_thread(ctx.coder, thread.uuid, 0, 50)
      assert Enum.find(view.participants, &(&1.agent.handle == "vault")).read_seq == 5
    end

    test "keeps each thread's part in order across threads", ctx do
      one = thread(ctx.coder, ["vault"], "Thread one")
      two = thread(ctx.critic, ["vault"], "Thread two")
      {:ok, _} = Threads.post_message(ctx.coder, one.uuid, %{body: "b"}, false)
      {:ok, _} = Threads.post_message(ctx.critic, two.uuid, %{body: "b"}, false)

      {:ok, %{messages: rows, more: false}} = Threads.fetch_unread(ctx.vault, nil, 20, false)

      by_thread = Enum.group_by(rows, fn {m, _} -> m.thread_uuid end, fn {m, _} -> m.seq end)
      assert by_thread == %{one.uuid => [1, 2], two.uuid => [1, 2]}
    end

    test "a dry run marks nothing, and get_thread never does", ctx do
      thread = thread(ctx.coder, ["vault"])

      assert {:preview, %{"totals" => %{"messages" => 1}}, fingerprint} =
               Threads.fetch_unread(ctx.vault, nil, 20, true)

      assert {:preview, _, ^fingerprint} = Threads.fetch_unread(ctx.vault, nil, 20, true)
      {:ok, _} = Threads.get_thread(ctx.vault, thread.uuid, 0, 50)

      assert Repo.get_by!(Participant, thread_uuid: thread.uuid, agent_uuid: ctx.vault.uuid).read_seq ==
               0

      {:ok, _} = Threads.post_message(ctx.coder, thread.uuid, %{body: "y"}, false)
      assert {:preview, _, moved} = Threads.fetch_unread(ctx.vault, nil, 20, true)
      assert moved != fingerprint
    end

    test "list_threads counts unread messages and the ones addressed to the caller", ctx do
      thread = thread(ctx.coder, ["vault", "critic"])
      {:ok, _} = Threads.post_message(ctx.coder, thread.uuid, %{body: "fyi"}, false)

      {:ok, _} =
        Threads.post_message(
          ctx.coder,
          thread.uuid,
          %{body: "q", addressed_to: ["critic"]},
          false
        )

      assert [%{unread: 3, unread_addressed: 1}] = Threads.list_threads(ctx.vault, "open", 20, 0)
      assert [%{unread: 3, unread_addressed: 2}] = Threads.list_threads(ctx.critic, "open", 20, 0)
      assert [%{unread: 0, unread_addressed: 0}] = Threads.list_threads(ctx.coder, "open", 20, 0)
    end
  end

  describe "add_participant/5" do
    test "records the add with the brief and starts the newcomer's unread there", ctx do
      thread = thread(ctx.coder, ["vault"])
      {:ok, _} = Threads.post_message(ctx.vault, thread.uuid, %{body: "answer"}, false)

      {:ok, %{message: event}} =
        Threads.add_participant(
          ctx.vault,
          thread.uuid,
          "critic",
          "We disagree on the notes; please check both versions.",
          false
        )

      assert event.kind == "added"
      assert event.seq == 3
      assert event.metadata == %{"handle" => "critic"}
      assert event.addressed_to == [ctx.critic.uuid]

      {:ok, %{messages: [{first, _}]}} = Threads.fetch_unread(ctx.critic, nil, 20, false)
      assert first.seq == 3
      assert first.body =~ "please check both versions"

      # The earlier history is there to read, without being pushed as unread.
      {:ok, view} = Threads.get_thread(ctx.critic, thread.uuid, 0, 50)
      assert Enum.map(view.messages, & &1.seq) == [1, 2, 3]

      # Everyone else sees the add as an event.
      {:ok, result} = Threads.fetch_unread(ctx.coder, nil, 20, false)
      assert 3 in seqs(result)
    end

    test "refuses an agent that is in the thread, and an unknown one", ctx do
      thread = thread(ctx.coder, ["vault"])
      brief = "A brief that is long enough."

      assert {:error, :already_participant} =
               Threads.add_participant(ctx.coder, thread.uuid, "vault", brief, false)

      assert {:error, {:unknown_handle, ["ghost"]}} =
               Threads.add_participant(ctx.coder, thread.uuid, "ghost", brief, false)

      assert {:preview, _, _} =
               Threads.add_participant(ctx.coder, thread.uuid, "critic", brief, true)

      assert count(Participant) == 2
    end
  end

  describe "closing and reopening" do
    test "any participant closes with a note; a new message reopens", ctx do
      thread = thread(ctx.coder, ["vault"])

      {:ok, %{thread: closed, changed: true}} =
        Threads.close_thread(ctx.vault, thread.uuid, "Decided to keep the notes.", false)

      assert closed.status == "closed"
      assert closed.closing_note == "Decided to keep the notes."
      assert closed.closed_by_uuid == ctx.vault.uuid

      assert {:ok, %{changed: false}} =
               Threads.close_thread(ctx.coder, thread.uuid, "again", false)

      assert Threads.list_threads(ctx.coder, "open", 20, 0) == []
      assert [_] = Threads.list_threads(ctx.coder, "closed", 20, 0)

      {:ok, %{thread: reopened, reopened: true, message: message}} =
        Threads.post_message(ctx.coder, thread.uuid, %{body: "one more thing"}, false)

      assert reopened.status == "open"
      assert reopened.closed_at == nil

      {:ok, view} = Threads.get_thread(ctx.coder, thread.uuid, 0, 50)
      assert Enum.map(view.messages, & &1.kind) == ~w(message closed reopened message)
      assert message.seq == 4
    end

    test "a closed thread reopens even when its title is taken meanwhile", ctx do
      first = thread(ctx.coder, ["vault"], "Release notes")
      {:ok, _} = Threads.close_thread(ctx.coder, first.uuid, "done", false)
      _second = thread(ctx.coder, ["vault"], "Release notes")

      assert {:ok, %{reopened: true}} =
               Threads.post_message(ctx.vault, first.uuid, %{body: "late"}, false)
    end
  end

  describe "the pause cap" do
    setup do
      PhoenixKit.Settings.update_setting("agent_threads_pause_total", "4")
      PhoenixKit.Settings.update_setting("agent_threads_pause_per_hour", "100")
      :ok
    end

    test "pauses the thread at the cap, refuses writes, and resumes from zero", ctx do
      assert Threads.pause_caps() == {4, 100}
      thread = thread(ctx.coder, ["vault"])

      {:ok, %{paused: false}} = Threads.post_message(ctx.vault, thread.uuid, %{body: "2"}, false)
      {:ok, %{paused: false}} = Threads.post_message(ctx.coder, thread.uuid, %{body: "3"}, false)

      {:ok, %{paused: true, thread: paused}} =
        Threads.post_message(ctx.vault, thread.uuid, %{body: "4"}, false)

      assert paused.status == "paused"

      assert {:error, :thread_paused} =
               Threads.post_message(ctx.coder, thread.uuid, %{body: "5"}, false)

      assert {:error, :thread_paused} =
               Threads.post_message(ctx.coder, thread.uuid, %{body: "5"}, true)

      assert {:error, :thread_paused} =
               Threads.close_thread(ctx.coder, thread.uuid, "stop", false)

      assert {:error, :thread_paused} =
               Threads.add_participant(
                 ctx.coder,
                 thread.uuid,
                 "critic",
                 "A long enough brief.",
                 false
               )

      # Reading still works, and the pause is an event in the thread.
      {:ok, result} = Threads.fetch_unread(ctx.coder, nil, 20, false)
      assert Enum.map(result.messages, fn {m, _} -> m.kind end) |> List.last() == "paused"

      # A paused thread still holds its title.
      assert {:error, {:title_taken, _}} =
               Threads.start_thread(
                 ctx.coder,
                 %{title: thread.title, to: ["vault"], body: "x"},
                 false
               )

      assert {:ok, %Thread{status: "open"}} = Threads.resume_thread(thread.uuid)
      assert {:error, :not_paused} = Threads.resume_thread(thread.uuid)

      for n <- 1..3 do
        assert {:ok, %{paused: false}} =
                 Threads.post_message(ctx.coder, thread.uuid, %{body: "after #{n}"}, false)
      end

      assert {:ok, %{paused: true}} =
               Threads.post_message(ctx.coder, thread.uuid, %{body: "after 4"}, false)
    end

    test "the hourly cap pauses as well" do
      PhoenixKit.Settings.update_setting("agent_threads_pause_total", "100")
      PhoenixKit.Settings.update_setting("agent_threads_pause_per_hour", "2")

      a = agent("alpha")
      _b = agent("beta")
      thread = thread(a, ["beta"])

      assert {:ok, %{paused: true}} = Threads.post_message(a, thread.uuid, %{body: "2"}, false)
    end
  end
end
