defmodule Hologram.LiveReload do
  @moduledoc false

  use GenServer

  require Logger

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Assets.ManifestCache
  alias Hologram.Assets.PageDigestRegistry
  alias Hologram.Assets.PathRegistry
  alias Hologram.DB
  alias Hologram.DB.QueryCache
  alias Hologram.Entity.Model
  alias Hologram.LiveReload.Diagnostic
  alias Hologram.Migrator.Dev
  alias Hologram.Policy
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Reflection
  alias Hologram.Router.PageModuleResolver
  alias Hologram.Sync.PageTypes

  @doc """
  Reloads the application after a change of the given file (nil when a request for a pending page
  starts the pass), using the given endpoint. The options go to the Hologram compile task:
  `:next_batch` and `:bundles_built` (see `Mix.Tasks.Compile.Hologram`). Returns `:ok` when the
  code compiled, and the error as lines of toned segments (see `Hologram.LiveReload.Diagnostic`)
  when the compile of the app's code or the Hologram compile refused it.
  """
  @callback reload(String.t() | nil, any, keyword) :: :ok | {:error, [[Diagnostic.segment()]]}

  # How long a request for a pending page waits for its bundle, in milliseconds. Past it the page is
  # served with the bundle it had, and the reload event heals the tab once the page is built.
  @await_page_timeout 60_000

  # How long a tab may be seen without an SSE connection before it counts as closed, in
  # milliseconds. A tab is without one between its page's render and the stream's attach, which
  # SubscriptionRegistry.attach_wait_ms/0 bounds, and while it reconnects, each attempt up to the
  # client's 5 s backoff ceiling. Six attach windows cover the first and a few of the second.
  @connection_grace_ms 6 * SubscriptionRegistry.attach_wait_ms()

  # in milliseconds
  @debounce_delay 1_000

  # How long asset changes are gathered before the tabs are told, in milliseconds. A tool that
  # rebuilds the app's assets writes several files at once, and they make one change.
  @asset_debounce_delay 100

  # The asset types whose change in the app's priv/static dir the tabs are told about, the ones
  # Phoenix's default live reload patterns list.
  @asset_extensions ~w(.css .js .png .jpeg .jpg .gif .svg)

  # The compilers of the app's code, in the order Hologram puts them in an endpoint's
  # :reloadable_compilers: the Erlang ones, which Phoenix doesn't list there by default, with the
  # grammar generators before :erlang, which compiles the modules they generate, then the ones
  # Phoenix lists.
  @code_compilers [:leex, :yecc, :erlang, :elixir, :app]

  # The file events that tell a dir was created, removed or renamed, as the watcher's backends name
  # them on each OS.
  @dir_change_events ~w(created deleted moved_from moved_to removed renamed)a

  # Erlang modules and headers, and the yecc and leex grammars Erlang modules are generated from.
  # An .erl file is told from one generated from a grammar first (see generated_erlang_module?/1).
  @erlang_extensions ~w(.hrl .yrl .xrl)

  # The priv/static subdirs whose files are not the app's assets: the dir Hologram's bundles went to
  # before they moved to Hologram's build dir, which the first compile after the move removes, and
  # files users upload, as in Phoenix's default live reload patterns.
  @ignored_static_subdirs ~w(hologram uploads)

  # The names of the bundles' files, by kind: a bundle's hash is the 8 chars of esbuild's content hash.
  @bundle_file_name_regex ~r"\A(?:(runtime|data-model|chunk)|page-(.+))-([A-Z2-7]{8})\.js\z"

  # How long a request for a deleted bundle waits for the registries to let go of it, and how often it
  # looks, in milliseconds.
  @replaced_bundle_timeout 5_000
  @replaced_bundle_poll_interval 50

  @doc """
  Starts live reload process, registered under its module name.

  ## Options

    * `:watch?` - whether to watch the source files and the app's static dir (default: `true`).
      Tests start the process without watching anything.
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl GenServer
  def init(opts) do
    if Keyword.get(opts, :watch?, true) do
      {:ok, pid} =
        :os.type()
        |> watcher_opts()
        |> FileSystem.start_link()

      FileSystem.subscribe(pid)
    end

    {:ok, initial_state(Reflection.phoenix_endpoint()), {:continue, :read_cursor_digest}}
  end

  # The cursor digest a pass compares with is read as live reload starts, not first at a save: a
  # request through Phoenix's code reloader can compile the saved rules before the save's event
  # arrives, and a digest read then would already be of them, hiding the change (see
  # check_cursor_digest/1). A read that fails leaves it to the first save. Read after init/1
  # returns, so the supervisor's start doesn't wait on it.
  @impl GenServer
  def handle_continue(:read_cursor_digest, state) do
    {:noreply, %{state | cursor_digest: read_cursor_digest()}}
  end

  @impl GenServer
  def handle_call(:asset_versions, _from, state) do
    {:reply, {state.css_version, state.reload_version, state.page_version}, state}
  end

  # Kept until the pass releases the model or ends with it held and none to follow (see
  # await_model/0). Kept rather than waited for here: the pass calls this process for each batch, so
  # a callback that blocked until the release would wait for itself.
  def handle_call(:await_model, from, state) do
    if Model.current_hold() != nil and (state.pass != nil or state.timer_ref != nil) do
      {:noreply, %{state | model_waiters: [from | state.model_waiters]}}
    else
      {:reply, :ok, state}
    end
  end

  def handle_call({:await_page, page_module}, from, state) do
    if MapSet.member?(state.pending, page_module) do
      # Kept in request order, which is the order they are built in. A handful of pages at most.
      priority =
        if page_module in state.priority,
          do: state.priority,
          # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
          else: state.priority ++ [page_module]

      waiters = Map.update(state.waiters, page_module, [from], &[from | &1])
      new_state = %{state | priority: priority, waiters: waiters}

      # With no pass running, the page is pending because the last one failed before building it:
      # a new pass builds it, first. Its compile finds nothing to recompile but the pages left
      # pending.
      if new_state.pass do
        {:noreply, new_state}
      else
        {:noreply, start_pass(nil, new_state)}
      end
    else
      {:reply, :ok, state}
    end
  end

  # A page that no longer exists comes among the built ones, and gets all that a rebuilt one does: the
  # tabs that show it reload, and a request waiting for it is let go.
  def handle_call({:bundles_built, built}, _from, state) do
    pages = built -- [:chunks, :data_model, :runtime]

    # The first batch of a pass is where the registries learn what the compile wrote: the pages and
    # routes of the module info dump, the static files, among them a new runtime bundle, a new data
    # model bundle and new chunk bundles, the chunks each struct type and each exception callback
    # needs and each page preloads, the page digests, the page types and the query cache. Later
    # batches change the page digests and the chunks their pages preload only.
    state =
      if state.pass.registries_reloaded? do
        ChunkRegistry.reload()
        PageDigestRegistry.reload()

        state
      else
        reload_runtime()

        # The runtime now reads all the compile derived from the data model: the policy caches and
        # the database schema of its data model step, then the query cache with the derived field
        # definitions, and the page types. Before the tabs are told to reload, so that they
        # reload into a released model, unless a save since holds it again.
        state
        |> maybe_release_model()
        |> check_cursor_digest()
      end

    # A rebuilt runtime bundle no longer matches the page bundles any tab holds, so every tab
    # reloads, the ones on pages this pass has not built yet included: they ask for their page,
    # which is then built next. Rebuilt chunks reload every tab too: a tab that loaded a chunk
    # holds its old code, and no page bundle carries the implementation that changed, so only a
    # reload brings the new code in. The chunks with code that pages share count as chunks here too.
    # Removed ones do as well, since any tab may hold such a chunk, and the workers it starts later
    # can't load the deleted file. So does a rewritten data model bundle: every tab holds the data
    # model it loaded with, which no longer is the server's. So does a moved cursor digest (see
    # check_cursor_digest/1).
    cursor_digest_moved? = state.pass.cursor_digest_moved? and not state.pass.registries_reloaded?
    shared_bundle_built? = Enum.any?([:chunks, :data_model, :runtime], &(&1 in built))

    if cursor_digest_moved? or shared_bundle_built? do
      broadcast_reload(:all)
    else
      broadcast_reload(pages)
    end

    # A tab whose stream is not attached yet misses the broadcast, so the changed bundles count as a
    # reload version, which its stream is sent the reload for (see replay_asset_change/2). A moved
    # cursor digest alone doesn't count (see check_cursor_digest/1).
    reload_version =
      if shared_bundle_built?, do: state.reload_version + 1, else: state.reload_version

    # The rebuilt and removed pages count as a page version the same way: a tab that rendered one of
    # them before is then sent the reload for that page.
    page_version = if pages == [], do: state.page_version, else: state.page_version + 1

    built_page_versions =
      Map.merge(state.built_page_versions, Map.new(pages, &{&1, page_version}))

    {released_waiters, waiters} = Map.split(state.waiters, pages)
    reply_to_waiters(released_waiters)

    new_state = %{
      state
      | built_page_versions: built_page_versions,
        page_version: page_version,
        pass: %{state.pass | registries_reloaded?: true},
        pending: MapSet.difference(state.pending, MapSet.new(pages)),
        priority: state.priority -- pages,
        reload_version: reload_version,
        waiters: waiters
    }

    {:reply, :ok, new_state}
  end

  def handle_call({:next_batch, remaining, links}, _from, state) do
    new_state = %{prune_tabs(state) | pending: remaining}

    # A save that arrived during the pass ends it here: its compile takes up what this one leaves
    # pending, with the pages its own edit reaches.
    if state.superseded_by do
      {:reply, :stop, new_state}
    else
      open_page_modules =
        MapSet.new(new_state.open_pages, fn {_instance_id, {page_module, _missing_since}} ->
          page_module
        end)

      batch =
        plan_batch(
          remaining,
          links,
          state.priority,
          open_page_modules,
          System.schedulers_online()
        )

      {:reply, batch, new_state}
    end
  end

  def handle_call(:open_pages, _from, state) do
    new_state = prune_tabs(state)

    reply =
      Map.new(new_state.open_pages, fn {instance_id, {page_module, _missing_since}} ->
        {instance_id, page_module}
      end)

    {:reply, reply, new_state}
  end

  @impl GenServer
  def handle_cast({:document_rendered, instance_id, versions}, state) do
    document_versions = Map.put(state.document_versions, instance_id, versions)

    {:noreply, %{state | document_versions: document_versions}}
  end

  def handle_cast({:page_rendered, instance_id, page_module, page_versions}, state) do
    open_pages = Map.put(state.open_pages, instance_id, {page_module, nil})

    # The pages the tab rendered earlier stay, since it can show one of them again without a render,
    # such as one it goes back to.
    open_page_versions =
      Map.update(
        state.open_page_versions,
        instance_id,
        page_versions,
        &Map.merge(&1, page_versions)
      )

    {:noreply, %{state | open_page_versions: open_page_versions, open_pages: open_pages}}
  end

  # A tab whose document rendered before the last change to the app's assets, or to the bundles every
  # tab loads, may hold them in an older version: the change can land while it loads or while its
  # stream reconnects, when the tab has no stream to be told. A reload brings changed CSS in too, so
  # a tab that missed one is sent only the reload.
  #
  # A tab is also sent the reload for the pages it rendered that were rebuilt or removed since, and
  # for those an error page was shown in place of. All of them, not only the last one: the tab can
  # show an earlier one, which it went back to, when the last one was only loaded ahead or left before
  # it showed. The tab reloads only when it shows, or is loading, one of them, as with the broadcast,
  # so a CSS change it missed is sent too.
  #
  # A tab live reload knows nothing of, rendered before the process started or forgotten since,
  # counts as having missed every CSS change, since a needless swap is harmless, and no reload,
  # since a needless one loses the tab's state. What it missed before can't be known. From its first
  # stream on, a reload of every tab it misses is replayed like for any tab, but a rebuild or
  # removal of a page only once it renders that page again, since until then its pages aren't known
  # either.
  #
  # Nothing else is recorded once sent: the stream can close before it writes the message. A tab
  # told twice swaps its stylesheets twice, or reloads once, since a reload renders a new document.
  def handle_cast({:replay_asset_change, pid, instance_id}, state) do
    unknown_tab_versions = {0, state.reload_version}

    {css_version, reload_version} =
      Map.get(state.document_versions, instance_id, unknown_tab_versions)

    if reload_version < state.reload_version do
      send(pid, {:reload, :all})
    else
      if css_version < state.css_version, do: send(pid, :css_changed)

      missed_pages = missed_page_rebuilds(state, instance_id)
      if missed_pages != [], do: send(pid, {:reload, missed_pages})
    end

    document_versions = Map.put_new(state.document_versions, instance_id, unknown_tab_versions)

    # The tab's stream is attaching, so the time it was last seen without one no longer counts (see
    # prune_open_pages/1).
    open_pages =
      Map.replace_lazy(state.open_pages, instance_id, fn {page_module, _missing_since} ->
        {page_module, nil}
      end)

    {:noreply, %{state | document_versions: document_versions, open_pages: open_pages}}
  end

  # Only once no pass is coming or running: a pass reports on the database it reloaded, and one
  # coming reloads it again. A compilation error stays, since the database doesn't fix the code.
  def handle_cast(:database_status_changed, state) do
    idle? = state.pass == nil and state.timer_ref == nil

    if idle? and not match?({:compilation_error, _lines}, state.outcome) do
      outcome = database_outcome()
      Phoenix.PubSub.broadcast(Hologram.PubSub, "hologram_live_reload", outcome)
      {:noreply, %{state | outcome: outcome}}
    else
      {:noreply, state}
    end
  end

  # Before any pass reported, the dev database can be behind already, as the boot found it: a tab
  # left open across a restart of the dev server is told so too. Nothing while a pass is coming or
  # running, which reports on the code and database it reloads, not even the last pass's outcome.
  def handle_cast({:replay_outcome, pid}, state) do
    idle? = state.pass == nil and state.timer_ref == nil

    cond do
      not idle? -> :ok
      state.outcome -> send(pid, state.outcome)
      Dev.stored_status() != :in_step -> send(pid, :database_mismatch)
      true -> :ok
    end

    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:file_event, _pid, :stop}, state) do
    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:file_event, _pid, {file_path, events}}, state) do
    case classify_file_event(file_path, events) do
      {:code, target_file_path} ->
        # Held from the save itself, not from the pass it starts: Phoenix's code reloader loads the
        # new code on the first request after the save, which can come before the pass. The pass
        # that follows releases it (see maybe_release_model/1). The cursor digest the pass compares
        # with is read first, while the model still matches the loaded code (see
        # check_cursor_digest/1).
        state =
          if state.cursor_digest, do: state, else: %{state | cursor_digest: read_cursor_digest()}

        :ok = Model.hold()

        if state.timer_ref, do: Process.cancel_timer(state.timer_ref)

        state =
          if Path.extname(target_file_path) == ".erl" do
            %{
              state
              | saved_erlang_sources: MapSet.put(state.saved_erlang_sources, target_file_path)
            }
          else
            state
          end

        # File change events are debounced to avoid multiple recompilations
        # when the same file is modified multiple times in quick succession.
        timer_ref =
          Process.send_after(self(), {:debounced_reload, target_file_path}, @debounce_delay)

        {:noreply, %{state | timer_ref: timer_ref}}

      {:static, static_path, kind} ->
        # Started once per batch of changes and not pushed back, so that a tool writing assets
        # continuously still gets its changes shown.
        asset_timer_ref =
          state.asset_timer_ref ||
            Process.send_after(self(), :debounced_asset_change, @asset_debounce_delay)

        {:noreply,
         %{
           state
           | asset_change: merge_asset_change(state.asset_change, kind),
             asset_timer_ref: asset_timer_ref,
             changed_static_paths: MapSet.put(state.changed_static_paths, static_path)
         }}

      :ignore ->
        # Ignore irrelevant files (backup files, temp files, etc.)
        {:noreply, state}
    end
  end

  # The asset path registry learns the changed static files first, and the manifest of the pages
  # rendered from then on with it, so that a tab told of the change finds them. Only CSS changed:
  # the tabs swap their stylesheets in place. Another asset the tabs load changed: every tab
  # reloads, which brings changed CSS in too. Only files the tabs aren't told about changed, such
  # as fonts or the cache manifest: the tabs are left alone. Independent of a live reload pass,
  # which rebuilds Hologram's bundles, not the app's assets.
  @impl GenServer
  def handle_info(:debounced_asset_change, state) do
    state.changed_static_paths
    |> MapSet.to_list()
    |> PathRegistry.update()

    ManifestCache.reload()

    new_state =
      case state.asset_change do
        :css ->
          Phoenix.PubSub.broadcast(Hologram.PubSub, "hologram_live_reload", :css_changed)
          %{state | css_version: state.css_version + 1}

        :other ->
          broadcast_reload(:all)
          %{state | reload_version: state.reload_version + 1}

        nil ->
          state
      end

    {:noreply,
     %{new_state | asset_change: nil, asset_timer_ref: nil, changed_static_paths: MapSet.new()}}
  end

  @impl GenServer
  def handle_info({:debounced_reload, target_file_path}, state) do
    new_state = %{state | timer_ref: nil}

    if new_state.pass do
      {:noreply, %{new_state | superseded_by: target_file_path}}
    else
      {:noreply, start_pass(target_file_path, new_state)}
    end
  end

  @impl GenServer
  def handle_info({ref, result}, %{pass: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    # A pass that compiled having reported no bundle releases here: its registries were reloaded at the
    # end of reload/3. A pass that failed before its first batch leaves the hold in place.
    state =
      if result == :ok do
        state
        |> maybe_release_model()
        |> check_cursor_digest()
        |> reload_all_on_cursor_digest_move()
      else
        state
      end

    # A superseded pass reports nothing: the pass its save starts reports on the newer code, so the
    # tabs never show the outcome of code a newer save has replaced.
    new_state =
      if state.superseded_by == nil do
        outcome = to_outcome(result)
        Phoenix.PubSub.broadcast(Hologram.PubSub, "hologram_live_reload", outcome)
        %{state | outcome: outcome}
      else
        state
      end

    {:noreply, finish_pass(new_state)}
  end

  # A pass that crashed reports nothing on the code to the tabs: what failed is live reload, not the
  # code. A compile refusing the code is not a crash (see reload/3). But its database reload can have
  # stored a status that isn't in step before the crash, which pauses the tabs' batched requests (see
  # Hologram.Migrator.DevNotice), so the tabs are told then, for the notice that explains the pause -
  # unless a pass follows, which reports on the database it reloads: one a save during the pass
  # started, or one a save's debounce still holds back.
  @impl GenServer
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{pass: %{ref: ref}} = state) do
    Logger.error("Hologram: live reload pass failed: " <> Exception.format_exit(reason))

    if state.superseded_by == nil and state.timer_ref == nil and Dev.stored_status() != :in_step do
      Phoenix.PubSub.broadcast(Hologram.PubSub, "hologram_live_reload", :database_mismatch)
    end

    {:noreply, finish_pass(state)}
  end

  @doc """
  Returns the current CSS version, reload version and page version, which tell what a page rendered
  from now on loads (see `document_rendered/2` and `page_rendered/4`). A batch of bundles being taken
  in is waited for, so a render that follows reads the registries it reloaded. Returns nil when live
  reload is not running, goes away or doesn't answer within a minute.
  """
  @spec asset_versions() :: {pos_integer, non_neg_integer, non_neg_integer} | nil
  def asset_versions do
    case GenServer.whereis(__MODULE__) do
      nil ->
        nil

      pid ->
        try do
          case GenServer.call(pid, :asset_versions, @await_page_timeout) do
            {css_version, reload_version, page_version} = versions
            when is_integer(css_version) and is_integer(reload_version) and
                   is_integer(page_version) ->
              versions

            _other ->
              nil
          end
        catch
          :exit, _reason -> nil
        end
    end
  end

  @doc """
  Waits while the data model is under a hold (see `Hologram.Entity.Model.hold/0`) and a live reload
  pass is coming or running, until the pass releases it, or ends with it held and none to follow.
  Returns at once when the model is under no hold, when no pass is coming or running, and when live
  reload is not running. Model reads refuse under a hold rather than wait, since a read inside a
  transaction can hold locks the database reload needs.

  Returns after a minute, or when the live reload process goes away, with the hold as it is.
  """
  @spec await_model() :: :ok
  def await_model do
    case GenServer.whereis(__MODULE__) do
      nil ->
        :ok

      pid ->
        try do
          GenServer.call(pid, :await_model, @await_page_timeout)
        catch
          :exit, _reason -> :ok
        end
    end
  end

  @doc """
  Waits until a live reload has built the given page's bundle, when it is pending, and has it built
  next. Returns at once for a page that is not pending, and when live reload is not running. The
  controller calls it before rendering a page in dev, so that a page the call graph could not tell
  the scheduler about (a path computed at runtime, a redirect) is still served with its current
  bundle.

  A request that waits longer than a minute, or whose live reload process goes away, gets the
  page's bundle as it is.
  """
  @spec await_page(module) :: :ok
  def await_page(page_module) do
    case GenServer.whereis(__MODULE__) do
      nil ->
        :ok

      pid ->
        try do
          GenServer.call(pid, {:await_page, page_module}, @await_page_timeout)
        catch
          :exit, _reason -> :ok
        end
    end
  end

  @doc """
  Returns the asset debounce delay in milliseconds.
  """
  @spec asset_debounce_delay :: pos_integer
  def asset_debounce_delay, do: @asset_debounce_delay

  @doc """
  Returns the debounce delay in milliseconds.
  """
  @spec debounce_delay :: pos_integer
  def debounce_delay, do: @debounce_delay

  # Public for tests, which drive the callbacks with a state of their own.
  @doc false
  @spec initial_state(any) :: map
  def initial_state(endpoint) do
    %{
      # What changed in the app's assets since the asset timer started: :css when only CSS did,
      # :other when another asset the tabs load did too, nil when neither did or no timer runs.
      asset_change: nil,
      asset_timer_ref: nil,
      # The page version each page was last rebuilt or removed at, by page module.
      built_page_versions: %{},
      # The static files and dirs changed since the asset timer started, by their paths relative to
      # the static dir.
      changed_static_paths: MapSet.new(),
      # The digest returning clients' cursors name the rules by (see
      # Hologram.Policy.cursor_digest/0), as the last read of it found, nil before any read
      # succeeded (see check_cursor_digest/1).
      cursor_digest: nil,
      # Counts the CSS changes the tabs were told about, from 1, so that a tab rendered before this
      # process started, whose CSS it can't vouch for, counts as older (see replay_asset_change/2).
      css_version: 1,
      # The CSS version and the reload version read before each tab's document rendered, by instance
      # id, or for a tab live reload knew nothing of, the ones it counts as having when its stream
      # first asked for a replay (see replay_asset_change/2 and prune_tabs/1).
      document_versions: %{},
      endpoint: endpoint,
      # The requests waiting on the data model while a pass is coming or running (see await_model/0).
      model_waiters: [],
      # The page version read before the last render of each page a tab rendered, by instance id and by
      # page. A page an error page was shown in place of counts as rendered. A page whose version
      # couldn't be read isn't added (see replay_asset_change/2 and prune_tabs/1).
      open_page_versions: %{},
      # What each tab showed at its last render, by instance id, with when it was first seen without
      # an SSE connection (nil while it holds one).
      open_pages: %{},
      # The outcome the last pass, or a change of the dev database's status, reported, as broadcast:
      # nil before any did, while a pass runs and after one crashed.
      outcome: nil,
      # Counts the batches that rebuilt or removed pages.
      page_version: 0,
      # The live reload pass running, if any, with the hold the data model was under as it started,
      # and whether it compared the cursor digest and found it moved (see check_cursor_digest/1).
      pass: nil,
      # The pages the running or the last pass has not built.
      pending: MapSet.new(),
      # Pages asked for while pending, built first.
      priority: [],
      # Counts the changes that reload every tab: to the app's assets other than CSS, and to the
      # bundles every tab may hold, the runtime, the data model and the chunks.
      reload_version: 0,
      # The .erl files saved since the last pass started, whose BEAM files the next pass dates back
      # first (see expire_erlang_beams/1).
      saved_erlang_sources: MapSet.new(),
      # A save that arrived during the pass, which starts the next one.
      superseded_by: nil,
      timer_ref: nil,
      # The requests waiting for a page's bundle, by page module.
      waiters: %{}
    }
  end

  @doc """
  Records that the tab with the given instance id rendered its document, and so loads the app's
  assets and Hologram's bundles at least as new as the given versions, which `asset_versions/0`
  returned before the render (see `replay_asset_change/2`). Does nothing when the versions are nil,
  and when live reload is not running.
  """
  @spec document_rendered(String.t(), {pos_integer, non_neg_integer, non_neg_integer} | nil) ::
          :ok
  def document_rendered(_instance_id, nil), do: :ok

  def document_rendered(instance_id, {css_version, reload_version, _page_version}) do
    GenServer.cast(
      __MODULE__,
      {:document_rendered, instance_id, {css_version, reload_version}}
    )
  end

  @doc """
  Returns the page each open tab shows, by instance id: what each tab showed at its last render.
  A tab counts as open while it holds an SSE connection, and for a while without one: a page renders
  before its stream attaches, and a stream reconnects. A tab without one for longer is forgotten.
  """
  @spec open_pages() :: %{String.t() => module}
  def open_pages do
    GenServer.call(__MODULE__, :open_pages)
  end

  @doc """
  Records that the tab with the given instance id shows the given page, which a live reload then
  builds first. The versions are the ones `asset_versions/0` returned before the render, by which the
  tab is told of a rebuild or removal of the page it missed, also after it rendered other pages (see
  `replay_asset_change/2`). With nil the page is recorded without a version: a rebuild or removal of
  it is replayed only by a version recorded for it earlier. For an error page, the requested page is
  the one it is shown in place of, whose rebuild or removal the tab is told of too. Does nothing when
  live reload is not running.
  """
  @spec page_rendered(
          String.t(),
          module,
          {pos_integer, non_neg_integer, non_neg_integer} | nil,
          module | nil
        ) :: :ok
  def page_rendered(instance_id, page_module, versions, requested_page \\ nil) do
    page_versions =
      case versions do
        {_css_version, _reload_version, page_version} ->
          for page <- [page_module, requested_page],
              page != nil,
              into: %{},
              do: {page, page_version}

        nil ->
          %{}
      end

    GenServer.cast(__MODULE__, {:page_rendered, instance_id, page_module, page_versions})
  end

  @doc """
  Returns the pages to build next, from the pages still to build (`remaining`), in tiers:

    1. the priority pages, the ones requested while pending, in the order they were requested,
    2. else the pages open in tabs, all of them, since those are what the developer is looking at,
    3. else up to `batch_size` of the pages the open ones link to, which the developer may click next,
    4. else up to `batch_size` of the rest.

  The tiers only change the order: every page is built, and pages within tiers 2 to 4 are taken
  sorted, so that the order is the same for the same input. `links` maps each page to the pages it
  links to; an open page that is not left to build still contributes its links. Never empty while
  `remaining` is not.
  """
  @spec plan_batch(
          MapSet.t(module),
          %{module => MapSet.t(module)},
          [module],
          MapSet.t(module),
          pos_integer
        ) :: [module]
  def plan_batch(remaining, links, priority, open_pages, batch_size) do
    priority_pages =
      priority
      |> Enum.filter(&MapSet.member?(remaining, &1))
      |> Enum.uniq()

    open_remaining_pages = MapSet.intersection(open_pages, remaining)

    cond do
      priority_pages != [] ->
        priority_pages

      MapSet.size(open_remaining_pages) > 0 ->
        Enum.sort(open_remaining_pages)

      true ->
        linked_pages =
          open_pages
          |> Enum.flat_map(&Map.get(links, &1, []))
          |> MapSet.new()
          |> MapSet.intersection(remaining)

        tier = if MapSet.size(linked_pages) > 0, do: linked_pages, else: remaining

        tier
        |> Enum.sort()
        |> Enum.take(batch_size)
    end
  end

  @doc """
  Reloads the application after a file change by recompiling the app's code (see `reload_code/1`)
  and then running the Hologram compile with the given options, `:next_batch` and
  `:bundles_built`, through which the scheduler orders the pages and reloads the tabs batch by
  batch (see `handle_call/3`). The compile validates the data model and has the dev database apply
  the finalized migrations it hasn't (see `reload_database/2`) before it builds anything, then has
  it build the indexes the queries it derived need (see `reload_indexes/0`). The runtime registries
  are reloaded once more at the end, for a compile that reported no bundle. Clients only ever reload
  into a database brought along, since that happens before the first batch is built and its tabs
  told to reload.

  Returns `:ok` when the code compiled, and `{:error, lines}` when the compile of the app's code
  or the Hologram compile refused it, the lines being what the overlay shows (see
  `Hologram.LiveReload.Diagnostic`). The Hologram compile's error is logged here, once: Phoenix
  prints the output of the compile of the app's code itself.
  """
  @spec reload(String.t() | nil, any, keyword) :: :ok | {:error, [[Diagnostic.segment()]]}
  def reload(_file_path, endpoint, opts) do
    # The query cache is not reloaded with the database: it reads what the Hologram compile dumps,
    # so it reloads with the runtime registries, and a compile that refused a query fails before
    # any registry is reloaded, leaving the previous dump in place.
    with :ok <- reload_code(endpoint),
         :ok <-
           recompile_hologram(
             [data_model_ready: &reload_database/2, index_needs_ready: &reload_indexes/0] ++ opts
           ) do
      reload_runtime()
      :ok
    end
  end

  @doc """
  Recompiles the app's changed Elixir and Erlang code and loads it, through the code reloader of the
  given Phoenix endpoint. The endpoint's `:reloadable_compilers` get the Erlang compilers they lack
  first (see `with_erlang_compilers/1`), and Phoenix's own compile on each request runs them too
  from then on.

  Returns `:ok` when the code compiled, and `{:error, lines}` when a compiler refused it, the lines
  being what the overlay shows (see `Hologram.LiveReload.Diagnostic`).
  """
  @spec reload_code(module) :: :ok | {:error, [[Diagnostic.segment()]]}
  def reload_code(endpoint) do
    ensure_erlang_compilers(endpoint)

    case Phoenix.CodeReloader.reload(endpoint) do
      :ok -> :ok
      {:error, output} -> {:error, Diagnostic.to_lines(output)}
    end

    # TODO: this will be used in Hologram standalone version
    # Code.put_compiler_option(:ignore_module_conflict, true)
    # Kernel.ParallelCompiler.compile_to_path([file_path], Mix.Project.compile_path())
    # Code.put_compiler_option(:ignore_module_conflict, false)
    #
    # TODO: compiling here rather than through Phoenix would hand back the
    # compiler's diagnostics as structs, which Phoenix flattens to a string
    # before returning them. Broadcasting those instead of text would leave
    # Hologram.LiveReload.Diagnostic with nothing to read by shape - severity,
    # location and the stacktrace would all arrive as data. What the overlay
    # would take on in exchange is drawing the source excerpt itself, since
    # Elixir prints that rather than returning it.
  end

  @doc """
  Dates the BEAM file of each given Erlang source file's module a second before the source file,
  unless it's older already, so that the next compile recompiles the module. Mix's Erlang compiler
  recompiles a module only when its source file is newer than its BEAM file, in whole seconds, so
  it skips a source file saved in the second its BEAM file was written. The module is named after
  the file. A module that has no BEAM file, and a source file that no longer exists, are left
  alone.

  Headers and grammars keep Mix's rule: a header doesn't name the modules that include it, and a
  grammar's generated module is dated by the generator, which writes it only when the grammar is
  newer.
  """
  @spec expire_erlang_beams(Enumerable.t()) :: :ok
  def expire_erlang_beams(source_paths) do
    Enum.each(source_paths, &expire_erlang_beam/1)
  end

  @doc """
  Re-derives the database mapping from the given entity type and global role modules, and has the
  dev database apply the finalized migrations it hasn't and its status computed again (see
  `Hologram.DB.reload/2`). An exit, as when the database is
  gone, is raised as a `Hologram.CompileError` with the exit's stacktrace, so that the pass reports
  it like any other failure of the Hologram compile (see `reload/3`).
  """
  @spec reload_database(list(module), list(module)) :: :ok
  def reload_database(entity_types, role_modules) do
    DB.reload(entity_types, role_modules)
  catch
    :exit, reason ->
      message = "database reload failed: " <> Exception.format_exit(reason)
      reraise Hologram.CompileError, [message: message], __STACKTRACE__
  end

  @doc """
  Converges the indexes of the index plan the compile's dump now gives, when it differs from the one
  the database was last converged to (see `Hologram.DB.reload_indexes/0`): a compile
  changing only queries changes the plan without touching the model. An exit is raised as a
  `Hologram.CompileError`, like `reload_database/2`'s.
  """
  @spec reload_indexes() :: :ok
  def reload_indexes do
    DB.reload_indexes()
  catch
    :exit, reason ->
      message = "database reload failed: " <> Exception.format_exit(reason)
      reraise Hologram.CompileError, [message: message], __STACKTRACE__
  end

  @doc """
  Tells the tabs what the dev database's stored status (see
  `Hologram.Migrator.Dev.stored_status/0`) now says, after a generator run the dev server made
  changed it: `:compiled` when it's in step and `:database_mismatch` when it isn't, broadcast and
  kept as the outcome to replay, as a pass that compiled is. Tells nothing while a pass is coming
  or running, which reports on the database it reloads, nor over a compilation error, which the
  database doesn't fix. Returns at once, and does nothing when live reload is not running.
  """
  @spec database_status_changed() :: :ok
  def database_status_changed do
    GenServer.cast(__MODULE__, :database_status_changed)
  end

  @doc """
  Returns true if the given file name, that of a file missing from the bundles dir, is a bundle's a
  live reload replaced: a page, chunk, runtime or data model bundle's which the registries don't name.
  Returns false for one they name, since a document rendered now would ask for it again, and for any
  other file name, a source map's included.

  A live reload can delete a bundle before the registries learn that it is gone, so while they name the
  file, it is waited for, up to the given timeout in milliseconds. It runs out when they aren't told, as
  when the pass fails in between, or when a compile outside the dev server deleted the bundle.
  """
  @spec replaced_bundle?(String.t(), non_neg_integer) :: boolean
  def replaced_bundle?(file_name, timeout \\ @replaced_bundle_timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    case Regex.run(@bundle_file_name_regex, file_name, capture: :all_but_first) do
      ["chunk", "", digest] ->
        await_unnamed_bundle(fn -> ChunkRegistry.chunk?(digest) end, deadline)

      ["", module_name, digest] ->
        replaced_page_bundle?(module_name, digest, deadline)

      [kind, "", _digest] ->
        static_path = "hologram/#{kind}.js"
        entry = {:ok, "/hologram/#{file_name}"}

        await_unnamed_bundle(fn -> PathRegistry.lookup(static_path) == entry end, deadline)

      nil ->
        false
    end
  end

  @doc """
  Sends the given process the changes the tab with the given instance id missed, as the messages they
  were broadcast as. Since its document rendered: `{:reload, :all}` when an asset other than CSS changed
  or the runtime, the data model or the chunks changed, else `:css_changed` when CSS changed. Unless
  every tab reloads, also `{:reload, pages}` with the pages rebuilt or removed since the tab last
  rendered them, or last rendered an error page in place of them. A tab live reload knows nothing of,
  rendered before the process started or forgotten since, is sent `:css_changed` and no reload. A
  `{:reload, :all}` it misses later is replayed, and a `{:reload, pages}` only for the pages it renders
  from then on. Sends nothing when live reload is not running.
  """
  @spec replay_asset_change(pid, String.t()) :: :ok
  def replay_asset_change(pid, instance_id) do
    GenServer.cast(__MODULE__, {:replay_asset_change, pid, instance_id})
  end

  @doc """
  Sends the given process the outcome the last live reload pass reported, the message it was
  broadcast as. Before any pass reported, sends `:database_mismatch` when the dev database isn't in
  step (see `Hologram.Migrator.Dev.stored_status/0`), and nothing otherwise. Sends nothing while a
  pass is coming or runs, and when live reload is not running. The outcome comes from the process
  that broadcasts the outcomes, so it arrives in order with them.
  """
  @spec replay_outcome(pid) :: :ok
  def replay_outcome(pid) do
    GenServer.cast(__MODULE__, {:replay_outcome, pid})
  end

  @doc """
  Returns the source directories that are watched for file changes. The app's static dir is
  watched too (see `watched_static_dir/0`).

  In a single-app project the directories are the project's own
  `:elixirc_paths`, `:erlc_paths` and `:erlc_include_path`, joined to the
  project's directory. The Erlang ones are left out when they don't exist:
  Mix gives both options a default, and most apps have no such directory.

  In an umbrella project they are the union of every child app's
  directories, joined to that child app's directory - so changes in any
  child app trigger a reload.
  """
  @spec watched_dirs :: [String.t()]
  def watched_dirs do
    dirs =
      case Mix.Project.apps_paths() do
        nil ->
          active_project_source_dirs()

        apps_paths ->
          # Paths returned by Mix.Project.apps_paths/0 are relative to the umbrella
          # root, which is the cwd while the umbrella project is active.
          Enum.flat_map(apps_paths, fn {app, app_path} ->
            Mix.Project.in_project(app, Path.expand(app_path), fn _module ->
              active_project_source_dirs()
            end)
          end)
      end

    # An app can keep its Erlang headers next to its modules, in one dir listed in both options.
    Enum.uniq(dirs)
  end

  @doc """
  Returns file watcher options based on the operating system type.

  For macOS (Darwin), additional options are added for optimal performance:
  - `latency: 0` for immediate file change detection
  - `no_defer: true` to avoid deferring events

  For other operating systems, only the directories to watch are specified.
  """
  @spec watcher_opts({atom, atom}) :: keyword
  def watcher_opts({:unix, :darwin}) do
    [dirs: all_watched_dirs(), latency: 0, no_defer: true]
  end

  def watcher_opts(_os_type) do
    [dirs: all_watched_dirs()]
  end

  @doc """
  Returns the app's static dir, whose assets live reload watches besides the source files: the
  `priv/static` dir in the app's source dir. Not the one in the app's build dir
  (`_build/<env>/lib/<app>/priv/static`), which is a symbolic link to it.
  """
  @spec watched_static_dir :: String.t()
  def watched_static_dir do
    Path.join(Reflection.otp_app_dir(), "priv/static")
  end

  @doc """
  Returns the given list of an endpoint's `:reloadable_compilers` with the compilers of Erlang code
  it lacks: `:leex`, `:yecc` and `:erlang`. Phoenix runs the compilers in the order of this list, so
  each goes right before the first listed one that Mix runs after it, or to the end when there is
  none. Phoenix skips those the project itself doesn't use.

  ## Examples

      iex> with_erlang_compilers([:gettext, :elixir, :app])
      [:gettext, :leex, :yecc, :erlang, :elixir, :app]
  """
  @spec with_erlang_compilers([atom]) :: [atom]
  def with_erlang_compilers(compilers) do
    compilers
    |> put_code_compiler(:erlang)
    |> put_code_compiler(:yecc)
    |> put_code_compiler(:leex)
  end

  # The Erlang dirs are only those that exist, since a missing dir fails the watcher's backend.
  defp active_project_source_dirs do
    # Mix keeps cwd at the active project's root.
    project_dir = File.cwd!()
    config = Mix.Project.config()

    elixir_dirs = Enum.map(config[:elixirc_paths], &Path.expand(&1, project_dir))

    erlang_dirs =
      [config[:erlc_include_path] | config[:erlc_paths]]
      |> Enum.map(&Path.expand(&1, project_dir))
      |> Enum.filter(&File.dir?/1)

    elixir_dirs ++ erlang_dirs
  end

  # The BEAM file of the module named after the given Erlang source file, the one it was loaded from
  # or else the one in the code path, or nil. Not only a loaded module's: Mix's Erlang compiler
  # unloads the module it compiles, and nothing loads it again until the server calls it. A name
  # that's no atom is left alone: compiling a module in this VM, which writes the BEAM file a save
  # can share a second with, makes its name an atom.
  defp beam_path(source_path) do
    module =
      source_path
      |> Path.basename(".erl")
      |> String.to_existing_atom()

    case :code.which(module) do
      path when is_list(path) and path != [] -> List.to_string(path)
      _not_found -> nil
    end
  rescue
    ArgumentError -> nil
  end

  # Returns true once the given function, which tells whether a registry names the bundle, returns
  # false, or false when it still returns true at the deadline. Polled, since the registries tell no one
  # when they reload.
  defp await_unnamed_bundle(named?, deadline) do
    cond do
      not named?.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(@replaced_bundle_poll_interval)
        await_unnamed_bundle(named?, deadline)
    end
  end

  # The tabs' SSE streams forward it, and each tab reloads when its page is among the pages, or
  # when they are :all.
  defp broadcast_reload(pages) do
    Phoenix.PubSub.broadcast(Hologram.PubSub, "hologram_live_reload", {:reload, pages})
  end

  # Compares the cursor digest with the one last read, once per pass, after the pass released the
  # model, and records it. A tab whose session survives the pass's hold keeps stamping its cursor
  # with the digest it synced under, and a change to the rules that rewrites no bundle, as a change
  # to a value only the server compares, would leave it holding verdicts of the old rules. A moved
  # digest reloads every tab (see the callers), and each tab's cursor then has it resynced fully.
  # Not counted as a reload version: a tab that missed it reconnects with the same cursor.
  #
  # A model with no entity types has no rules to name, and a read that fails, as with no secret key
  # base, leaves the digest last read in place and reloads nothing.
  defp check_cursor_digest(state) do
    if state.pass.cursor_digest_checked? or Model.current_hold() != nil do
      state
    else
      cursor_digest = read_cursor_digest() || state.cursor_digest
      moved? = state.cursor_digest != nil and cursor_digest != state.cursor_digest

      %{
        state
        | cursor_digest: cursor_digest,
          pass: %{state.pass | cursor_digest_checked?: true, cursor_digest_moved?: moved?}
      }
    end
  end

  # Written to the running endpoint, where Phoenix's code reloader reads the list on each reload, and
  # not to the app env before it starts: an endpoint can be given its config in the supervisor, and a
  # module reading the endpoint's env with Application.compile_env would refuse the next boot over
  # the changed value. Phoenix.Config is private to Phoenix, but permanent/3 is the same from Phoenix
  # 1.7.0 to 1.8.18, and the list it writes outlives a config change that doesn't set it.
  defp ensure_erlang_compilers(endpoint) do
    compilers = endpoint.config(:reloadable_compilers)
    new_compilers = with_erlang_compilers(compilers)

    if new_compilers != compilers do
      Phoenix.Config.permanent(endpoint, :reloadable_compilers, new_compilers)
    end
  end

  # The dates are read with File.stat/2, not Mix.Utils.last_modified/1, which resets a date in the
  # future to now. The BEAM file's date is written with File.write_stat/3, which neither raises,
  # so that a BEAM file it can't change leaves this process running, nor creates a BEAM file a
  # compile removed meanwhile, which would be left empty.
  defp expire_erlang_beam(source_path) do
    with beam_path when beam_path != nil <- beam_path(source_path),
         {:ok, %{type: :regular, mtime: source_mtime}} <- File.stat(source_path, time: :posix),
         {:ok, %{mtime: beam_mtime} = beam_stat} when beam_mtime >= source_mtime <-
           File.stat(beam_path, time: :posix) do
      File.write_stat(beam_path, %{beam_stat | mtime: source_mtime - 1}, time: :posix)
    end
  end

  # The name comes from a request, so it makes no new atom.
  defp existing_module(module_name) do
    {:ok, String.to_existing_atom("Elixir." <> module_name)}
  rescue
    ArgumentError -> :error
  end

  # A pass ended, whether it finished or failed: the pages requested during it are no longer
  # pulled forward, and a save that arrived during it starts the next pass. A request still waiting
  # is answered: its page is served with the bundle it had, and the reload event heals the tab once
  # the page is built.
  defp finish_pass(state) do
    reply_to_waiters(state.waiters)

    new_state = %{state | pass: nil, priority: [], waiters: %{}}

    # The requests waiting on the model are answered once no pass follows: the model is then
    # released, or held by code the last pass refused or never got through, which a request waiting
    # longer won't change.
    case new_state.superseded_by do
      nil when new_state.timer_ref == nil -> reply_to_model_waiters(new_state)
      nil -> new_state
      file_path -> start_pass(file_path, %{new_state | superseded_by: nil})
    end
  end

  defp impl do
    Application.get_env(:hologram, :live_reload_impl, __MODULE__)
  end

  # Releases the data model from the hold the pass started under, once the runtime reads all that
  # the pass's compile derived from the model, and answers the requests waiting on it. A hold put
  # since, by a save during the pass, is about code this pass may not have compiled, so it stays for
  # the pass that save starts, and so do the requests. Hold and release both happen in this process,
  # so nothing can put a hold between the comparison and the release.
  defp maybe_release_model(state) do
    if Model.current_hold() == state.pass.hold, do: Model.release()

    if Model.current_hold() == nil, do: reply_to_model_waiters(state), else: state
  end

  # The pages the tab rendered that were rebuilt or removed since it last did, sorted.
  defp missed_page_rebuilds(state, instance_id) do
    state.open_page_versions
    |> Map.get(instance_id, %{})
    |> Enum.filter(fn {page_module, page_version} ->
      page_version < Map.get(state.built_page_versions, page_module, 0)
    end)
    |> Enum.map(fn {page_module, _page_version} -> page_module end)
    |> Enum.sort()
  end

  # Forgets the tabs closed since (see prune_open_pages/1): their pages, with the versions they rendered
  # at, and their documents.
  #
  # Only the documents of tabs open_pages drops go: a tab first seen through its stream (see
  # replay_asset_change/2) rendered no page this process saw, so its document stays. Those are the
  # tabs open when the process started, a handful, gone with the process.
  defp prune_tabs(state) do
    open_pages = prune_open_pages(state.open_pages)
    closed_tabs = Map.keys(state.open_pages) -- Map.keys(open_pages)

    %{
      state
      | document_versions: Map.drop(state.document_versions, closed_tabs),
        open_page_versions: Map.drop(state.open_page_versions, closed_tabs),
        open_pages: open_pages
    }
  end

  # A tab seen without an SSE connection for longer than the grace period is closed, and its page is
  # no longer built first. A tab seen with one again is not missing any more.
  defp prune_open_pages(open_pages) do
    now = System.monotonic_time(:millisecond)

    Enum.reduce(open_pages, %{}, fn {instance_id, {page_module, missing_since}}, acc ->
      cond do
        SubscriptionRegistry.bindings_of(instance_id) != nil ->
          Map.put(acc, instance_id, {page_module, nil})

        missing_since == nil ->
          Map.put(acc, instance_id, {page_module, now})

        now - missing_since < @connection_grace_ms ->
          Map.put(acc, instance_id, {page_module, missing_since})

        true ->
          acc
      end
    end)
  end

  # The Hologram compile refusing the code is an outcome of the pass, not a crash of it: rescued
  # here, where the exception and its stacktrace are, logged once as the text a crash prints, and
  # returned as the lines the overlay shows. Exceptions only: an exit, as when the scheduler is gone
  # (see start_pass/2), is not an outcome to report.
  defp recompile_hologram(opts) do
    # credo:disable-for-next-line Credo.Check.Design.AliasUsage
    Mix.Tasks.Compile.Hologram.run([force?: true] ++ opts)
    :ok
  rescue
    error ->
      # Trimmed, since the logger ends the entry with a newline of its own.
      message =
        :error
        |> Exception.format(error, __STACKTRACE__)
        |> String.trim_trailing()

      Logger.error(message)

      {:error, Diagnostic.exception_to_lines(error, __STACKTRACE__)}
  end

  # A pass that reported no bundle tells the tabs here when the cursor digest moved. One that
  # reported some told them with its first batch.
  defp reload_all_on_cursor_digest_move(state) do
    if state.pass.cursor_digest_moved? and not state.pass.registries_reloaded? do
      broadcast_reload(:all)
    end

    state
  end

  defp put_code_compiler(compilers, compiler) do
    if compiler in compilers do
      compilers
    else
      [^compiler | later_compilers] = Enum.drop_while(@code_compilers, &(&1 != compiler))
      index = Enum.find_index(compilers, &(&1 in later_compilers)) || length(compilers)

      List.insert_at(compilers, index, compiler)
    end
  end

  # The digest returning clients' cursors name the rules by, nil when the model has no entity types
  # or the digest can't be read: under a hold, with no secret key base or with a model the runtime
  # can't load.
  defp read_cursor_digest do
    if Model.entity_types() != [], do: Policy.cursor_digest()
  rescue
    _error -> nil
  end

  defp reload_runtime do
    PageModuleResolver.reload()
    PathRegistry.reload()
    ManifestCache.reload()
    ChunkRegistry.reload()
    PageDigestRegistry.reload()
    PageTypes.reload()
    QueryCache.reload()
  end

  # A module name that is no atom yet is no page's. A page the registry doesn't know, such as one that
  # was removed, has no bundle any more.
  defp replaced_page_bundle?(module_name, digest, deadline) do
    case existing_module(module_name) do
      {:ok, page_module} ->
        named? = fn -> PageDigestRegistry.fetch(page_module) == {:ok, digest} end
        await_unnamed_bundle(named?, deadline)

      :error ->
        false
    end
  end

  defp reply_to_model_waiters(state) do
    Enum.each(state.model_waiters, &GenServer.reply(&1, :ok))

    %{state | model_waiters: []}
  end

  defp reply_to_waiters(waiters) do
    Enum.each(waiters, fn {_page_module, froms} ->
      Enum.each(froms, &GenServer.reply(&1, :ok))
    end)
  end

  # Determines what a file event is about: source code, with the file a live reload pass recompiles,
  # a file or dir of the app's static dir, with its path relative to the dir and whether the tabs
  # are told about it as CSS, as another asset or not at all, or nothing live reload acts on.
  defp classify_file_event(file_path, events) do
    case Path.extname(file_path) do
      ".erl" ->
        if generated_erlang_module?(file_path), do: :ignore, else: {:code, file_path}

      extension when extension == ".ex" or extension in @erlang_extensions ->
        {:code, file_path}

      ".holo" ->
        ex_file = Path.rootname(file_path) <> ".ex"

        if File.exists?(ex_file) do
          {:code, ex_file}
        else
          :ignore
        end

      extension ->
        classify_static_event(file_path, extension, events)
    end
  end

  # Matched by the path's segments, not by the watched static dir as a prefix: the watcher can
  # report the path with a symbolic link on the way resolved. Phoenix's live reload matches its
  # patterns anywhere in the path for the same reason. What counts is what follows the last
  # priv/static in the path, since the project's own path can hold one too.
  defp classify_static_event(file_path, extension, events) do
    case static_subpath(file_path) do
      nil -> :ignore
      [] -> {:static, "", dir_change_kind(events)}
      subpath -> {:static, Path.join(subpath), static_change_kind(extension, events)}
    end
  end

  # A dir created, removed or renamed can change the URLs of the assets in it, so the tabs reload.
  # A dir that is only modified is one whose files changed, as the watcher on Windows reports along
  # with each file, and the files' own events tell the tabs about them.
  defp dir_change_kind(events) do
    if Enum.any?(events, &(&1 in @dir_change_events)), do: :other
  end

  # Whether a yecc or leex grammar generates the module. The grammar's own event starts the pass that
  # generates it, so the module's events aren't acted on: a pass over a broken grammar creates the
  # module's file and deletes it again, and each would start the next failing pass, for as long as the
  # grammar stays broken. Mix puts the module in the source dir the grammar was found in, which can be
  # any number of levels above the grammar. The search starts in the dir, rather than taking it as
  # part of the pattern, so brackets and braces in its path, such as in an umbrella app's dir name,
  # aren't read as a pattern. A project that generates the module some other way, without the
  # grammar's compiler, gets no pass when the module changes, only when another code file does.
  defp generated_erlang_module?(file_path) do
    module_name = Path.basename(file_path, ".erl")

    dir =
      file_path
      |> Path.dirname()
      |> String.to_charlist()

    ~c"**/*.{xrl,yrl}"
    |> :filelib.wildcard(dir)
    |> Enum.any?(&grammar_of_module?(&1, module_name))
  end

  defp grammar_of_module?(grammar_path, module_name) do
    grammar_name =
      grammar_path
      |> List.to_string()
      |> Path.basename()
      |> Path.rootname()

    grammar_name == module_name
  end

  # The segments that follow the last "priv", "static" pair, or nil when there is none.
  defp last_static_subpath(["priv", "static" | rest], _subpath) do
    last_static_subpath(rest, rest)
  end

  defp last_static_subpath([_segment | rest], subpath), do: last_static_subpath(rest, subpath)

  defp last_static_subpath([], subpath), do: subpath

  defp merge_asset_change(:other, _kind), do: :other
  defp merge_asset_change(asset_change, nil), do: asset_change
  defp merge_asset_change(_asset_change, kind), do: kind

  # A path with no extension is most likely a dir.
  defp static_change_kind(".css", _events), do: :css

  defp static_change_kind("", events), do: dir_change_kind(events)

  defp static_change_kind(extension, _events) when extension in @asset_extensions, do: :other

  defp static_change_kind(_extension, _events), do: nil

  # The segments of the path that follow the last priv/static, none for the static dir itself, or nil
  # when there is no priv/static in the path or the segments lead into a subdir whose files aren't
  # the app's assets, or name that subdir.
  defp static_subpath(file_path) do
    case last_static_subpath(Path.split(file_path), nil) do
      [subdir | _rest] = subpath -> if subdir not in @ignored_static_subdirs, do: subpath
      no_subpath -> no_subpath
    end
  end

  # A Phoenix project has a priv/static dir. The check keeps a project without one, or a dir deleted
  # meanwhile, from failing the watcher's backend.
  defp all_watched_dirs do
    static_dir = watched_static_dir()

    if File.dir?(static_dir) do
      [static_dir | watched_dirs()]
    else
      watched_dirs()
    end
  end

  # The pass runs in a task, unlinked, so that a failure in it is logged rather than taking this
  # process down, and so that this process stays free to answer the compile's calls: the compile
  # asks it for each batch and reports each one built.
  #
  # The callbacks address this process, not the registered name: a pass outliving a crash of this
  # process must not report to its replacement, which never started it. A call to the gone process
  # exits the pass instead, and the compile's lock is released on the way out.
  defp start_pass(file_path, state) do
    endpoint = state.endpoint
    scheduler = self()

    opts = [
      bundles_built: &GenServer.call(scheduler, {:bundles_built, &1}, :infinity),
      next_batch: &GenServer.call(scheduler, {:next_batch, &1, &2}, :infinity)
    ]

    # Read before the task starts, so that it is the hold of the code the pass compiles.
    hold = Model.current_hold()

    expire_erlang_beams(state.saved_erlang_sources)

    task =
      Task.Supervisor.async_nolink(Hologram.LiveReload.TaskSupervisor, fn ->
        impl().reload(file_path, endpoint, opts)
      end)

    # The outcome is forgotten while the pass runs: the code it was about has changed, and a tab
    # reloaded or opened meanwhile must not be shown an error a newer save may have fixed. A stream
    # attached by the time the pass ends gets its outcome broadcast.
    pass = %{
      cursor_digest_checked?: false,
      cursor_digest_moved?: false,
      hold: hold,
      ref: task.ref,
      registries_reloaded?: false
    }

    %{state | outcome: nil, pass: pass, saved_erlang_sources: MapSet.new()}
  end

  # The outcome of code that compiled: :database_mismatch while the dev database isn't in step with
  # it (see Hologram.Migrator.Dev.stored_status/0), which has the tabs show the dev database
  # notice (see Hologram.Migrator.DevNotice), and :compiled once it is. Outside dev nothing stores
  # a status, which reads as in step.
  defp database_outcome do
    if Dev.stored_status() == :in_step, do: :compiled, else: :database_mismatch
  end

  # The message a pass's outcome is broadcast as. The tabs' SSE streams forward it: a tab takes its
  # compilation error down once a pass compiled, and shows the error when a pass did not.
  defp to_outcome(:ok), do: database_outcome()
  defp to_outcome({:error, lines}), do: {:compilation_error, lines}
end
