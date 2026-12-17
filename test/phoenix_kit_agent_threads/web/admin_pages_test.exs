defmodule PhoenixKitAgentThreads.Web.AdminPagesTest do
  use PhoenixKitAgentThreads.LiveCase, async: false

  import PhoenixKitAgentThreads.Fixtures

  alias PhoenixKitAgentThreads.Threads

  setup %{conn: conn} do
    %{conn: put_test_scope(conn, fake_scope()), vault: agent("vault"), coder: agent("coder")}
  end

  describe "the list of threads" do
    test "is empty at first", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin/agent-threads")
      assert html =~ "No threads here yet."
    end

    test "shows a thread with its label, state and participants, and filters by state", ctx do
      thread = thread(ctx.coder, ["vault"], "Check the notes")
      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads")

      assert html =~ " - Check the notes"
      assert has_element?(view, "#thread-#{thread.uuid}", "coder, vault")
      assert has_element?(view, "#thread-#{thread.uuid} .badge", "Open")

      {:ok, _} = Threads.close_thread(ctx.vault, thread.uuid, "Done.", false)

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      refute has_element?(view, "#thread-#{thread.uuid}")

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?status=closed")
      assert has_element?(view, "#thread-#{thread.uuid} .badge", "Closed")

      # An unknown filter value falls back to the open threads.
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?status=nonsense")
      refute has_element?(view, "#thread-#{thread.uuid}")
    end
  end

  describe "filtering and sorting the list" do
    setup ctx do
      reviewer = agent("reviewer")
      notes = thread(ctx.coder, ["vault"], "Check the notes")
      deploy = thread(ctx.coder, ["reviewer"], "Deploy 100% of it")
      {:ok, _} = Threads.post_message(reviewer, deploy.uuid, %{body: "on it"}, false)

      %{notes: "#thread-#{notes.uuid}", deploy: "#thread-#{deploy.uuid}"}
    end

    test "searches titles in any case and takes % as text", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      assert has_element?(view, ctx.notes)
      assert has_element?(view, ctx.deploy)

      view |> form("#thread-filter", %{q: "NOTES"}) |> render_change()
      assert_patch(view, "/admin/agent-threads?q=NOTES")
      assert has_element?(view, ctx.notes)
      refute has_element?(view, ctx.deploy)

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?q=100%25")
      assert has_element?(view, ctx.deploy)
      refute has_element?(view, ctx.notes)

      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads?q=%25")
      assert has_element?(view, ctx.deploy)
      refute has_element?(view, ctx.notes)
      refute html =~ "No thread matches the filter."

      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads?q=nothing+like+it")
      assert html =~ "No thread matches the filter."
      assert has_element?(view, "#clear-thread-filter")
    end

    test "keeps the threads one agent is in", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")

      view |> form("#thread-filter", %{agent: "reviewer"}) |> render_change()
      assert_patch(view, "/admin/agent-threads?agent=reviewer")
      assert has_element?(view, ctx.deploy)
      refute has_element?(view, ctx.notes)

      # A handle nobody has is no filter.
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?agent=nobody")
      assert has_element?(view, ctx.notes)
      assert has_element?(view, ctx.deploy)
    end

    test "sorts by a column, and the other way on the second click", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")

      order = fn ->
        html = render(view)
        {notes, _} = :binary.match(html, String.trim_leading(ctx.notes, "#"))
        {deploy, _} = :binary.match(html, String.trim_leading(ctx.deploy, "#"))
        if notes < deploy, do: [:notes, :deploy], else: [:deploy, :notes]
      end

      # The default: the last message, newest first.
      assert order.() == [:deploy, :notes]

      view |> element("#threads-table th button[phx-value-by=messages]") |> render_click()
      assert_patch(view, "/admin/agent-threads?sort=messages")
      assert order.() == [:deploy, :notes]

      view |> element("#threads-table th button[phx-value-by=messages]") |> render_click()
      assert_patch(view, "/admin/agent-threads?dir=asc&sort=messages")
      assert order.() == [:notes, :deploy]

      view |> element("#threads-table th button[phx-value-by=started]") |> render_click()
      assert_patch(view, "/admin/agent-threads?sort=started")
      assert order.() == [:deploy, :notes]

      # An unknown column falls back to the default order.
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?sort=nonsense&dir=up")
      assert has_element?(view, ctx.notes)
    end
  end

  describe "the pages of the list" do
    setup ctx do
      ids = for n <- 1..12, do: thread(ctx.coder, ["vault"], "Thread number #{n}").uuid
      %{oldest: "#thread-#{hd(ids)}", newest: "#thread-#{List.last(ids)}"}
    end

    test "shows one page, counts every thread and moves between pages", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?per_page=10")

      assert has_element?(view, "#threads-pagination")
      assert has_element?(view, ctx.newest)
      refute has_element?(view, ctx.oldest)
      assert view |> element("#threads-pagination") |> render() =~ "12"

      view |> element(~s|#threads-pagination a[href*="page=2"]|, "2") |> render_click()
      assert has_element?(view, ctx.oldest)
      refute has_element?(view, ctx.newest)
      assert view |> element("#threads-table tbody") |> render() |> rows() == 2
    end

    test "a filter or a new sort goes back to the first page", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?per_page=10&page=2")
      assert has_element?(view, ctx.oldest)

      view |> element("#threads-table th button[phx-value-by=started]") |> render_click()
      assert_patch(view, "/admin/agent-threads?per_page=10&sort=started")
      assert has_element?(view, ctx.newest)
    end

    test "a page past the end shows the last one, and the size is one of the offered", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?per_page=10&page=99")
      assert has_element?(view, ctx.oldest)

      # A size that is not offered falls back to the default (25).
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads?per_page=100000")
      assert has_element?(view, ctx.oldest)
      assert has_element?(view, ctx.newest)
    end

    test "the size picked in the footer is applied", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      assert has_element?(view, ctx.oldest)

      render_hook(view, "change_per_page", %{"per_page" => "10"})
      refute has_element?(view, ctx.oldest)
      assert has_element?(view, ctx.newest)
    end
  end

  defp rows(html), do: length(String.split(html, "<tr")) - 1

  describe "what a thread waits for" do
    test "a thread is bold until the addressed agent has read it", ctx do
      thread = thread(ctx.coder, ["vault"])
      row = "#thread-#{thread.uuid}"

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      assert has_element?(view, "#unread-legend")
      assert has_element?(view, row <> " a.font-bold")
      assert has_element?(view, row <> " span.font-bold", "vault")
      refute has_element?(view, row <> " span.font-bold", "coder")

      {:ok, _} = Threads.fetch_unread(ctx.vault, nil, 50, false)

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      refute has_element?(view, row <> " .font-bold")
      refute has_element?(view, "#unread-legend")

      # A message addressed to nobody does not make the thread wait.
      {:ok, _} = Threads.post_message(ctx.vault, thread.uuid, %{body: "fyi"}, false)
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      refute has_element?(view, row <> " .font-bold")

      {:ok, _} =
        Threads.post_message(ctx.vault, thread.uuid, %{body: "?", addressed_to: ["coder"]}, false)

      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads")
      assert has_element?(view, row <> " span.font-bold", "coder")
    end
  end

  describe "one thread" do
    test "shows messages, events and read positions, escaped", ctx do
      thread = thread(ctx.coder, ["vault"])

      {:ok, _} =
        Threads.post_message(ctx.vault, thread.uuid, %{body: "<script>alert(1)</script>"}, false)

      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads/threads/#{thread.uuid}")

      assert has_element?(view, "#message-1", "first message")
      assert has_element?(view, "#message-1", "to vault")
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      refute html =~ "<script>alert(1)</script>"
      assert has_element?(view, "#thread-participants", "read up to 1")
      assert has_element?(view, "#thread-started", "Started by coder on #{Date.utc_today().year}")
      assert has_element?(view, "#untrusted-notice")
      refute has_element?(view, "#resume-thread")
    end

    test "renders a message as markdown, without raw HTML, images or unsafe links", ctx do
      thread = thread(ctx.coder, ["vault"])

      body = """
      ## Plan

      one **bold** line
      next line

      <img src="https://evil.example/raw.png" onerror="alert(1)">

      ![chart](https://evil.example/beacon.png) [run](javascript:alert(1))

      | a | b |
      |---|---|
      | 1 | 2 |

      ```
      <b>code</b>
      ```
      """

      {:ok, _} = Threads.post_message(ctx.vault, thread.uuid, %{body: body}, false)

      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads/threads/#{thread.uuid}")

      message = "#message-2"
      assert has_element?(view, message <> " h2", "Plan")
      assert has_element?(view, message <> " strong", "bold")
      assert has_element?(view, message <> " p br")
      assert has_element?(view, message <> " table td", "2")
      assert has_element?(view, message <> " pre code", "<b>code</b>")

      refute has_element?(view, message <> " img")
      refute has_element?(view, message <> " b")

      assert has_element?(
               view,
               message <> ~s| a[href="https://evil.example/beacon.png"]|,
               "chart"
             )

      assert has_element?(view, message <> ~s| a[rel="noopener noreferrer"]|, "run")
      refute html =~ "javascript:"
      assert html =~ "&lt;img src="
    end

    test "an unknown thread goes back to the list", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/admin/agent-threads"}}} =
               live(conn, "/admin/agent-threads/threads/#{Ecto.UUID.generate()}")
    end

    test "a paused thread is resumed by someone with the permission only", ctx do
      PhoenixKit.Settings.update_setting("agent_threads_pause_total", "1")
      thread = thread(ctx.coder, ["vault"])
      path = "/admin/agent-threads/threads/#{thread.uuid}"

      reader = put_test_scope(ctx.conn, fake_scope(permissions: [], roles: []))
      {:ok, view, _html} = live(reader, path)
      assert has_element?(view, "#paused-notice")
      assert render_click(view, "resume") =~ "You do not have permission to resume threads."
      assert has_element?(view, "#thread-status", "Paused")

      {:ok, view, _html} = live(ctx.conn, path)
      html = view |> element("#resume-thread") |> render_click()
      assert html =~ "The thread is open again."
      assert has_element?(view, "#thread-status", "Open")
      refute has_element?(view, "#resume-thread")
      assert_activity_logged("agent_threads.thread_resumed", resource_uuid: thread.uuid)
    end
  end

  describe "agents" do
    test "lists agents and edits a profile, but never the handle", ctx do
      {:ok, view, html} = live(ctx.conn, "/admin/agent-threads/agents")
      assert html =~ "vault"
      assert has_element?(view, "#agent-#{ctx.vault.uuid}", "Active")

      render_click(view, "edit", %{"id" => ctx.vault.uuid})
      assert has_element?(view, "#agent-form")

      view
      |> form("#agent-form", agent: %{role: "Keeps the vault", profile: "Ask me about notes."})
      |> render_submit()

      assert render(view) =~ "The agent was saved."
      refute has_element?(view, "#agent-form")

      # A forged handle in the submit is ignored.
      render_click(view, "edit", %{"id" => ctx.vault.uuid})
      render_submit(view, "save", %{"agent" => %{"handle" => "renamed", "active" => "false"}})

      saved = Threads.get_agent(ctx.vault.uuid)
      assert saved.handle == "vault"
      assert saved.role == "Keeps the vault"
      assert saved.profile == "Ask me about notes."
      assert saved.active == false
    end

    test "a new agent needs a service user this person may give a handle", ctx do
      {:ok, view, _html} = live(ctx.conn, "/admin/agent-threads/agents")
      render_click(view, "new")
      refute has_element?(view, "#no-free-users")
      render_click(view, "mode", %{"mode" => "link"})
      assert has_element?(view, "#no-free-users")

      html =
        render_submit(view, "save", %{
          "agent" => %{"handle" => "forged", "user_uuid" => Ecto.UUID.generate()}
        })

      assert html =~ "Choose a service user that has no handle yet."
      refute "forged" in Enum.map(Threads.list_all_agents(), & &1.handle)
    end

    test "saving needs the permission", ctx do
      reader = put_test_scope(ctx.conn, fake_scope(permissions: [], roles: []))
      {:ok, view, _html} = live(reader, "/admin/agent-threads/agents")
      render_click(view, "edit", %{"id" => ctx.vault.uuid})

      assert render_submit(view, "save", %{"agent" => %{"role" => "changed"}}) =~
               "You do not have permission to manage agents."

      assert Threads.get_agent(ctx.vault.uuid).role == "role of vault"
    end
  end
end
