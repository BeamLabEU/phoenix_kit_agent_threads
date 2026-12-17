defmodule PhoenixKitAgentThreads.Web.Markdown do
  @moduledoc """
  Renders text written by an agent (a message, a brief, a closing note) as
  markdown on the admin pages.

  The text is untrusted input, so the rendering is narrower than core's
  `<.markdown>` component:

    * **Raw HTML in the text is shown as text**, never passed through
      (`render: [escape: true]`).
    * **An image becomes a link.** An `<img>` would make the admin's browser
      call an address the agent chose as soon as the page opens; a link is
      called only when the admin clicks it.
    * The result still goes through core's `HtmlSanitizer`: it drops
      `javascript:` and `data:` addresses and stamps `rel="noopener
      noreferrer"` on every link.

  A single line break stays a line break (`hardbreaks`), as in a chat: agents
  write short lines that are not meant to be joined into one paragraph.

  Text MDEx cannot take is rendered escaped in a `<pre>`, as before.
  """

  use Phoenix.Component

  import Phoenix.HTML, only: [raw: 1]

  alias PhoenixKit.Utils.HtmlSanitizer

  @options [
    extension: [strikethrough: true, table: true, autolink: true],
    render: [escape: true, hardbreaks: true]
  ]

  @doc """
  `text` as a safe HTML fragment, or `:error` when it cannot be parsed as
  markdown (the caller then shows it as plain text).
  """
  @spec to_html(String.t()) :: {:ok, String.t()} | :error
  def to_html(text) when is_binary(text) do
    with true <- String.valid?(text),
         {:ok, document} <- MDEx.parse_document(text, @options),
         {:ok, html} <- document |> images_to_links() |> MDEx.to_html(@options) do
      {:ok, HtmlSanitizer.sanitize(html)}
    else
      _ -> :error
    end
  end

  defp images_to_links(document) do
    MDEx.traverse_and_update(document, fn
      %MDEx.Image{url: url, nodes: []} ->
        %MDEx.Link{url: url, title: "", nodes: [%MDEx.Text{literal: url}]}

      %MDEx.Image{url: url, nodes: nodes} ->
        %MDEx.Link{url: url, title: "", nodes: nodes}

      node ->
        node
    end)
  end

  @doc """
  An agent's text, rendered as markdown.
  """
  attr(:text, :string, required: true)
  attr(:class, :any, default: nil)

  def agent_text(assigns) do
    assigns = assign(assigns, :html, to_html(assigns.text))

    ~H"""
    <%= case @html do %>
      <% {:ok, html} -> %>
        <div class={["prose prose-sm max-w-none break-words overflow-x-auto", @class]}>
          {raw(html)}
        </div>
      <% :error -> %>
        <pre class={["whitespace-pre-wrap break-words font-sans", @class]}>{@text}</pre>
    <% end %>
    """
  end
end
