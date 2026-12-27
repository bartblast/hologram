defmodule HologramNoUserTests.Helpers do
  import ExUnit.Assertions

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.Router
  alias HologramNoUserTests.Entities.Album
  alias HologramNoUserTests.Entities.Milestone
  alias HologramNoUserTests.Entities.Project
  alias HologramNoUserTests.Entities.Report
  alias HologramNoUserTests.Entities.Track
  alias HologramNoUserTestsWeb.Endpoint
  alias Wallaby.Browser
  alias Wallaby.Element
  alias Wallaby.HTTPClient

  @max_wait_time Application.compile_env(:wallaby, :max_wait_time, 3_000)

  @place_script "return globalThis.Hologram.durability.cursor();"

  @doc """
  Asserts the browser holds no place to resume its stream from, and returns the `session` - no fill
  has landed in its local database.
  """
  @spec assert_no_place(Wallaby.Session.t()) :: Wallaby.Session.t()
  def assert_no_place(session) do
    assert script_result(session, @place_script) == nil

    session
  end

  @doc """
  Asserts the browser still holds the page load a marker was set on, and returns the `session` - a
  reload would take the marker with it, so a passing assertion after one would say nothing.
  """
  @spec assert_same_page_load(Wallaby.Session.t()) :: Wallaby.Session.t()
  def assert_same_page_load(session) do
    assert script_result(session, "return globalThis.__thisPageLoad;") == "held"

    session
  end

  @doc """
  Asserts the HTML the server renders for the page has the given texts, a keyword list of element
  ids and the whole text of each one's `code` element.

  The page is fetched without a browser, so no client code has touched the HTML.
  """
  @spec assert_server_render(module, keyword(String.t())) :: :ok
  def assert_server_render(page_module, texts) do
    url = Endpoint.url() <> Router.Helpers.page_path(page_module)

    {:ok, {{_version, 200, _reason}, _headers, body}} =
      :httpc.request(:get, {String.to_charlist(url), []}, [], body_format: :binary)

    Enum.each(texts, fn {id, text} ->
      assert body =~ ~s(<strong id="#{id}"><code>#{text}</code></strong>)
    end)
  end

  @doc """
  Blocks until the text of the element the query finds matches the regex, then returns the
  `parent`. Raises if it doesn't within Wallaby's `:max_wait_time`.
  """
  @spec assert_text(Browser.parent(), Wallaby.Query.t(), Regex.t()) :: Browser.parent()
  def assert_text(parent, query, regex) do
    element = Browser.find(parent, query)

    result =
      Browser.retry(fn ->
        text = Element.text(element)
        if text =~ regex, do: {:ok, text}, else: {:error, text}
      end)

    case result do
      {:ok, _text} ->
        parent

      {:error, text} ->
        raise Wallaby.ExpectationNotMetError,
              "Expected text matching #{inspect(regex)}, but got #{inspect(text)}"
    end
  end

  @doc """
  Blocks until `drop_sync_frames_on_load/1` has dropped the frame ending the fill of the document
  shown, then returns the `session`. Raises if it doesn't within `@max_wait_time`.

  Past it, a browser that holds no place is one the fill was kept from, not one still waiting for it.
  """
  @spec await_dropped_fill(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_dropped_fill(session) do
    await_script_result(
      session,
      "return globalThis.__droppedFill;",
      "Timed out waiting for a fill to be dropped"
    )
  end

  @doc """
  Blocks until this browser's local database holds a whole fill, then returns the `session`.

  The place the client greets a stream with is held once a fill has declared the local database
  complete, so polling for it is how a test waits for a whole fill to have landed. Raises if no
  place is held after `@max_wait_time`.
  """
  @spec await_local_fill(Wallaby.Session.t()) :: Wallaby.Session.t()
  def await_local_fill(session) do
    await_script_result(
      session,
      @place_script,
      "Timed out waiting for the local database to fill, the client holds no place"
    )
  end

  @doc """
  Drops, for every document this tab loads from now on, every frame its stream brings rows in, and
  returns the `session`.

  What it buys a test: a browser whose local database stays empty, so every row it reads is its
  page's.
  """
  @spec drop_sync_frames_on_load(Wallaby.Session.t()) :: Wallaby.Session.t()
  def drop_sync_frames_on_load(session) do
    script = """
    globalThis.EventSource = class extends globalThis.EventSource {
      addEventListener(type, listener, ...rest) {
        if (type === "synced") {
          // A fill sends a marker for each entity type too, only the last one covers them all.
          super.addEventListener(type, (event) => {
            if (JSON.parse(event.data).scope === "all") {
              globalThis.__droppedFill = true;
            }
          });
        } else if (type !== "sync_deltas") {
          super.addEventListener(type, listener, ...rest);
        }
      }
    };
    """

    # Only a new document's own scripts run before what it loads, so this goes through the browser's
    # DevTools rather than the page.
    {:ok, _response} =
      HTTPClient.request(:post, session.session_url <> "/goog/cdp/execute", %{
        cmd: "Page.addScriptToEvaluateOnNewDocument",
        params: %{source: script}
      })

    session
  end

  @doc """
  Marks the current page load in the browser, so a later check can tell the DOM changed without
  the page being fetched again.
  """
  @spec mark_this_page_load(Wallaby.Session.t()) :: Wallaby.Session.t()
  def mark_this_page_load(session) do
    Browser.execute_script(session, "globalThis.__thisPageLoad = 'held';")
  end

  @doc """
  Truncates every entity table of the app.

  A row an earlier test left in any of them would be listed on the next test's page.
  """
  @spec truncate_every_entity_table() :: :ok
  def truncate_every_entity_table do
    tables =
      Enum.map_join(
        [Album, Milestone, Project, Report, Track],
        ", ",
        &~s("hologram_data"."#{DB.table_name(&1)}")
      )

    {:ok, _result} = Connection.query("TRUNCATE #{tables}", [])

    :ok
  end

  defp await_script_result(session, script, timeout_message, start_time \\ current_time()) do
    cond do
      script_result(session, script) ->
        session

      current_time() - start_time > @max_wait_time ->
        raise Wallaby.ExpectationNotMetError, timeout_message

      true ->
        :timer.sleep(50)
        await_script_result(session, script, timeout_message, start_time)
    end
  end

  defp current_time do
    :erlang.monotonic_time(:millisecond)
  end

  defp script_result(session, script) do
    {:ok, value} = session.driver.execute_script(session, script)
    value
  end
end
