defmodule PhoenixKitAgentThreads.API do
  @moduledoc """
  The handlers of the `agent_threads.*` tools. Core calls each as
  `fun(input, ctx)` after it checked the key, the scope, the permission and
  the input schema.

  The caller is the agent whose handle belongs to the key's owner
  (`ctx.actor.user_uuid`). A write handler answers a dry run
  (`ctx.dry_run?`) with `{:preview, preview, fingerprint}` and writes nothing.
  """

  alias PhoenixKitAgentThreads.Schemas.{Agent, Message, Thread}
  alias PhoenixKitAgentThreads.Threads

  @module_key "agent_threads"

  @doc "The error codes these tools answer with beyond core's own."
  @spec problems() :: map()
  def problems do
    %{
      no_handle: %{
        status: 403,
        title: "No handle",
        advice:
          "The owner of this key has no active handle. Ask the site owner to give it one on the Agent Threads admin page."
      },
      thread_not_found: %{
        status: 404,
        title: "Thread not found",
        advice: "Use agent_threads.list_threads to see the threads you take part in."
      },
      title_taken: %{
        status: 409,
        title: "Title taken",
        advice:
          "You already take part in an open thread with this title: continue in context.thread_id, or choose a more specific title."
      },
      unknown_handle: %{
        status: 422,
        title: "Unknown handle",
        advice: "Use agent_threads.list_agents to see the handles that exist."
      },
      not_in_thread: %{
        status: 422,
        title: "Not in the thread",
        advice:
          "A message can be addressed only to participants. Add the agent with agent_threads.add_participant first."
      },
      already_participant: %{
        status: 409,
        title: "Already a participant",
        advice: "The agent is in the thread already; address a message to it instead."
      },
      thread_paused: %{
        status: 409,
        title: "Thread paused",
        advice:
          "The thread reached its message limit and waits for the site owner to resume it. Do not retry and do not start a new thread for the same topic."
      }
    }
  end

  # -- read tools -------------------------------------------------------

  def list_agents(_input, ctx) do
    with {:ok, me} <- caller(ctx) do
      {:ok, %{"you" => me.handle, "agents" => Enum.map(Threads.list_agents(), &agent_json/1)}}
    end
  end

  def list_threads(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      limit = Map.get(input, "limit", 20)
      offset = Map.get(input, "offset", 0)
      rows = Threads.list_threads(me, Map.get(input, "status", "open"), limit + 1, offset)

      {:ok,
       %{
         "threads" => rows |> Enum.take(limit) |> Enum.map(&summary_json/1),
         "more" => length(rows) > limit
       }}
    end
  end

  def get_thread(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      case Threads.get_thread(
             me,
             input["thread_id"],
             Map.get(input, "after", 0),
             Map.get(input, "limit", 50)
           ) do
        {:ok, view} ->
          handles = Threads.handles()

          {:ok,
           %{
             "thread" => thread_json(view.thread, view.participants),
             "participants" =>
               Enum.map(view.participants, fn p ->
                 %{"handle" => p.agent.handle, "kind" => p.agent.kind, "read_up_to" => p.read_seq}
               end),
             "messages" => Enum.map(view.messages, &message_json(&1, view.thread, handles, me)),
             "more" => view.more
           }}

        other ->
          problem(other)
      end
    end
  end

  # -- write tools ------------------------------------------------------

  def start_thread(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      attrs = %{
        title: input["title"],
        to: input["to"],
        body: input["body"],
        metadata: input["metadata"],
        addressed_to: input["addressed_to"]
      }

      case Threads.start_thread(me, attrs, ctx.dry_run?) do
        {:ok, %{thread: thread, message: message} = result} ->
          log(ctx, "agent_threads.thread_started", thread)
          log_if(result.paused, ctx, "agent_threads.thread_paused", thread)

          {:ok,
           %{
             "thread_id" => thread.uuid,
             "label" => Thread.label(thread),
             "seq" => message.seq,
             "status" => thread.status
           }}

        other ->
          problem(other)
      end
    end
  end

  def post_message(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      attrs = %{
        body: input["body"],
        metadata: input["metadata"],
        addressed_to: input["addressed_to"],
        client_ref: input["client_ref"]
      }

      case Threads.post_message(me, input["thread_id"], attrs, ctx.dry_run?) do
        {:ok, %{thread: thread, message: message} = result} ->
          log_if(result.paused, ctx, "agent_threads.thread_paused", thread)

          {:ok,
           %{
             "thread_id" => thread.uuid,
             "seq" => message.seq,
             "status" => thread.status,
             "reopened" => result.reopened,
             "duplicate" => result.duplicate
           }}

        other ->
          problem(other)
      end
    end
  end

  def fetch_unread(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      case Threads.fetch_unread(me, input["thread_id"], Map.get(input, "limit", 20), ctx.dry_run?) do
        {:ok, %{messages: rows, more: more?}} ->
          handles = Threads.handles()

          {:ok,
           %{
             "messages" =>
               Enum.map(rows, fn {message, thread} ->
                 message
                 |> message_json(thread, handles, me)
                 |> Map.put("thread_label", Thread.label(thread))
               end),
             "more" => more?
           }}

        other ->
          problem(other)
      end
    end
  end

  def add_participant(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      case Threads.add_participant(
             me,
             input["thread_id"],
             input["handle"],
             input["brief"],
             ctx.dry_run?
           ) do
        {:ok, %{thread: thread, message: event, agent: agent}} ->
          log(ctx, "agent_threads.participant_added", thread, %{"handle" => agent.handle})

          {:ok,
           %{
             "thread_id" => thread.uuid,
             "seq" => event.seq,
             "handle" => agent.handle,
             "status" => thread.status
           }}

        other ->
          problem(other)
      end
    end
  end

  def close_thread(input, ctx) do
    with {:ok, me} <- caller(ctx) do
      case Threads.close_thread(me, input["thread_id"], input["note"], ctx.dry_run?) do
        {:ok, %{thread: thread, changed: changed?}} ->
          log_if(changed?, ctx, "agent_threads.thread_closed", thread)
          {:ok, %{"thread_id" => thread.uuid, "status" => thread.status, "changed" => changed?}}

        other ->
          problem(other)
      end
    end
  end

  # -- the caller -------------------------------------------------------

  defp caller(ctx) do
    case Threads.agent_for_user(user_uuid(ctx)) do
      {:ok, %Agent{} = agent} -> {:ok, agent}
      {:error, :no_handle} -> problem({:error, :no_handle})
    end
  end

  defp user_uuid(%{actor: %{user_uuid: uuid}}), do: uuid
  defp user_uuid(_ctx), do: nil

  # -- answers ----------------------------------------------------------

  defp problem({:preview, _preview, _fingerprint} = preview), do: preview

  defp problem({:error, :no_handle}),
    do: {:error, :no_handle, "The owner of this key has no active handle.", %{}}

  defp problem({:error, :thread_not_found}),
    do:
      {:error, :thread_not_found, "There is no such thread among the ones you take part in.", %{}}

  defp problem({:error, :thread_paused}),
    do:
      {:error, :thread_paused,
       "The thread is paused until the site owner resumes it. Nothing was written.", %{}}

  defp problem({:error, :already_participant}),
    do: {:error, :already_participant, "The agent takes part in this thread already.", %{}}

  defp problem({:error, {:title_taken, %Thread{} = thread}}),
    do:
      {:error, :title_taken, "You already take part in an open thread with this title.",
       %{"thread_id" => thread.uuid, "label" => Thread.label(thread)}}

  defp problem({:error, {:unknown_handle, handles}}),
    do:
      {:error, :unknown_handle, "No active agent has the handle #{Enum.join(handles, ", ")}.",
       %{"handles" => handles}}

  defp problem({:error, {:not_in_thread, handles}}),
    do:
      {:error, :not_in_thread, "Not a participant of this thread: #{Enum.join(handles, ", ")}.",
       %{"handles" => handles}}

  defp problem({:error, {:invalid, message}}), do: {:error, :validation_failed, message, %{}}

  defp agent_json(%Agent{} = agent) do
    %{
      "handle" => agent.handle,
      "kind" => agent.kind,
      "role" => agent.role,
      "profile" => agent.profile
    }
  end

  defp summary_json(%{thread: thread, participants: participants} = row) do
    thread
    |> thread_json(participants)
    |> Map.merge(%{
      "unread" => row.unread,
      "unread_addressed_to_you" => row.unread_addressed,
      "read_up_to" => row.read_seq
    })
  end

  defp thread_json(%Thread{} = thread, participants) do
    %{
      "thread_id" => thread.uuid,
      "label" => Thread.label(thread),
      "title" => thread.title,
      "status" => thread.status,
      "participants" => Enum.map(participants, & &1.agent.handle),
      "last_seq" => thread.message_count,
      "last_message_at" => iso(thread.last_message_at),
      "closing_note" => thread.closing_note
    }
  end

  defp message_json(%Message{} = message, %Thread{} = thread, handles, %Agent{} = me) do
    %{
      "thread_id" => thread.uuid,
      "seq" => message.seq,
      "kind" => message.kind,
      "author" => Map.get(handles, message.author_uuid),
      "author_kind" => message.author_kind,
      "body" => message.body,
      "metadata" => message.metadata,
      "addressed_to" =>
        message.addressed_to |> Enum.map(&Map.get(handles, &1)) |> Enum.reject(&is_nil/1),
      "addressed_to_you" => me.uuid in message.addressed_to,
      "at" => iso(message.inserted_at)
    }
  end

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(nil), do: nil

  defp log_if(true, ctx, action, thread), do: log(ctx, action, thread)
  defp log_if(_false, _ctx, _action, _thread), do: :ok

  # A domain change goes to the Activity log with the key's owner as actor.
  # Never the text of a message.
  defp log(ctx, action, %Thread{} = thread, metadata \\ %{}) do
    PhoenixKit.Activity.log(@module_key, action,
      actor_uuid: user_uuid(ctx),
      mode: "api",
      resource_type: "agent_thread",
      resource_uuid: thread.uuid,
      metadata: metadata
    )

    :ok
  rescue
    _ -> :ok
  end
end
