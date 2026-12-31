# Note: These tests focus on the GenServer message handling logic and do not
# test the actual Mix.Tasks.Compile.Hologram integration, as it requires the full
# Hologram/Phoenix application infrastructure. The reload_code/1 tests run the actual
# Phoenix.CodeReloader on a temporary Mix project.
# Some tests suppress Logger output to avoid expected error messages from
# Phoenix.CodeReloader when testing with nil endpoints.

defmodule Hologram.LiveReloadTest do
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.ManifestCache, as: AssetManifestCache
  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS
  alias Hologram.Entity.Model
  alias Hologram.LiveReload
  alias Hologram.Migrator.Dev
  alias Hologram.Policy
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Test.Fixtures.Entity.Module1, as: Entity1

  defmodule Endpoint do
    use Phoenix.Endpoint, otp_app: :hologram
  end

  use_module_stub :asset_manifest_cache
  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry
  use_module_stub :page_module_resolver
  use_module_stub :query_cache
  use_module_stub :sync_page_types

  @asset_debounce_delay LiveReload.asset_debounce_delay()
  @debounce_delay LiveReload.debounce_delay()
  @static_dir "/app/priv/static"
  @file_path Path.join([@fixtures_dir, "live_reload", "module_1.ex"])

  @cursor_digest "0123456789abcdef0123456789abcdef"
  @moved_cursor_digest "fedcba9876543210fedcba9876543210"

  # Scheduling slack on top of the debounce delay. The timer cannot fire early,
  # but a loaded runner can deliver late - costs nothing on a healthy run, since
  # assert_receive returns as soon as the message arrives.
  @timer_slack 1_000

  defp asset_event(file_path, state, events \\ [:modified]) do
    LiveReload.handle_info({:file_event, self(), {file_path, events}}, state)
  end

  # Has the started live reload process see a CSS change, and waits for the tabs to be told.
  defp change_css(pid) do
    send(pid, {:file_event, self(), {"#{@static_dir}/assets/app.css", [:modified]}})
    assert_receive :css_changed, @asset_debounce_delay + 500
  end

  # Has the started live reload process see a change to an asset other than CSS, and waits for the
  # tabs to be told.
  defp change_js(pid) do
    send(pid, {:file_event, self(), {"#{@static_dir}/assets/app.js", [:modified]}})
    assert_receive {:reload, :all}, @asset_debounce_delay + 500
  end

  # Has the started live reload process run a pass that builds the given bundles in one batch, and
  # waits for the tabs to be told. The function runs in the pass before the batch.
  defp build_bundles(pid, built, before_batch \\ fn -> :ok end, reloaded \\ :all) do
    expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
      before_batch.()
      Keyword.fetch!(opts, :bundles_built).(built)
      :ok
    end)

    send(pid, {:debounced_reload, @file_path})

    assert_receive {:reload, ^reloaded}
    assert_receive :compiled
  end

  # Has the started live reload process run a pass that rebuilds the given pages alone in one batch,
  # and waits for the tabs to be told.
  defp build_pages(pid, pages), do: build_bundles(pid, pages, fn -> :ok end, pages)

  defp create_dir(project_dir, name) do
    project_dir
    |> Path.join(name)
    |> File.mkdir!()
  end

  # Makes a dir for a temporary project, removed when the test ends.
  defp create_project_dir do
    project_dir =
      Path.join([
        System.tmp_dir!(),
        "hologram_live_reload_test",
        to_string(System.unique_integer([:positive]))
      ])

    File.mkdir_p!(project_dir)
    on_exit(fn -> File.rm_rf!(project_dir) end)

    project_dir
  end

  # Runs reload_code/1 in the given temporary project. The captured output is Phoenix's warning that the
  # project has no Mix listener.
  defp reload_project_code(%{app: app, project_dir: project_dir}) do
    Mix.Project.in_project(app, project_dir, fn _module ->
      {result, _output} =
        with_io(:stderr, fn ->
          LiveReload.reload_code(Endpoint)
        end)

      result
    end)
  end

  # Notes the tab's document as one rendered now.
  defp render_document(instance_id) do
    LiveReload.document_rendered(instance_id, LiveReload.asset_versions())
  end

  # Notes the tab's page as one rendered now by an in-app navigation, which keeps the tab's document.
  defp render_later_page(instance_id, page_module) do
    LiveReload.page_rendered(instance_id, page_module, LiveReload.asset_versions())
  end

  # Notes the tab's page and its document as ones rendered now.
  defp render_first_page(instance_id, page_module) do
    render_later_page(instance_id, page_module)
    render_document(instance_id)
  end

  defp static_dir_and_watched_dirs(project_dir) do
    File.cd!(project_dir, fn ->
      {LiveReload.watched_static_dir(), LiveReload.watcher_opts({:unix, :linux})[:dirs]}
    end)
  end

  # Writes the source with a modification time the given number of seconds from now. Mix recompiles a
  # source newer than its BEAM file and compares whole seconds, so an edit is dated ahead.
  defp write_source(file_path, content, seconds_from_now) do
    File.write!(file_path, content)
    File.touch!(file_path, System.os_time(:second) + seconds_from_now)
  end

  setup do
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    # A source file event puts the data model under a hold, which is node-wide.
    on_exit(&Model.release/0)

    :ok
  end

  test "asset_debounce_delay/0" do
    result = LiveReload.asset_debounce_delay()

    assert is_integer(result)
    assert result > 0
  end

  test "debounce_delay/0" do
    result = LiveReload.debounce_delay()

    assert is_integer(result)
    assert result > 0
  end

  describe "handle_info/2, file events" do
    setup do
      [state: LiveReload.initial_state(nil)]
    end

    test "ignores :stop file events", %{state: state} do
      result = LiveReload.handle_info({:file_event, self(), :stop}, state)
      assert result == {:noreply, state}
    end

    test "starts debounce timer for .ex file changes", %{state: state} do
      result = LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state)

      assert {:noreply, new_state} = result
      assert is_reference(new_state.timer_ref)
    end

    test "puts the data model under a hold for .ex file changes", %{state: state} do
      Model.release()

      LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state)

      assert Model.held?() == true
    end

    test "starts debounce timer for .holo file changes", %{state: state} do
      holo_file = Path.join([@fixtures_dir, "live_reload", "module_1.holo"])
      result = LiveReload.handle_info({:file_event, self(), {holo_file, [:modified]}}, state)

      assert {:noreply, new_state} = result
      assert is_reference(new_state.timer_ref)
    end

    test "processes :renamed events for .ex files", %{state: state} do
      result = LiveReload.handle_info({:file_event, self(), {@file_path, [:renamed]}}, state)

      assert {:noreply, new_state} = result
      assert is_reference(new_state.timer_ref)
    end

    test "processes :renamed events for .holo files", %{state: state} do
      holo_file = Path.join([@fixtures_dir, "live_reload", "module_1.holo"])
      result = LiveReload.handle_info({:file_event, self(), {holo_file, [:renamed]}}, state)

      assert {:noreply, new_state} = result
      assert is_reference(new_state.timer_ref)
    end

    test "starts debounce timer for Erlang file changes", %{state: state} do
      for extension <- [".erl", ".hrl", ".yrl", ".xrl"] do
        file_path = "/app/src/my_source#{extension}"
        result = LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)

        assert {:noreply, new_state} = result
        assert is_reference(new_state.timer_ref)
        assert_receive {:debounced_reload, ^file_path}, @debounce_delay + @timer_slack
      end
    end

    test "puts the data model under a hold for Erlang file changes", %{state: state} do
      for extension <- [".erl", ".hrl", ".yrl", ".xrl"] do
        Model.release()
        file_path = "/app/src/my_source#{extension}"

        LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)

        assert Model.held?() == true
      end
    end

    test "records a saved .erl file for the next pass", %{state: state} do
      file_path = "/app/src/my_source.erl"

      assert {:noreply, new_state} =
               LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)

      assert new_state.saved_erlang_sources == MapSet.new([file_path])
    end

    test "records no saved header or grammar", %{state: state} do
      for extension <- [".hrl", ".yrl", ".xrl"] do
        file_path = "/app/src/my_source#{extension}"

        assert {:noreply, new_state} =
                 LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)

        assert new_state.saved_erlang_sources == MapSet.new()
      end
    end

    test "ignores an Erlang module generated from a grammar", %{state: state} do
      project_dir = create_project_dir()
      create_dir(project_dir, "src")
      create_dir(project_dir, "src/grammars")

      for {grammar, module} <- [
            {"src/my_parser.yrl", "src/my_parser.erl"},
            {"src/grammars/my_lexer.xrl", "src/my_lexer.erl"}
          ] do
        project_dir
        |> Path.join(grammar)
        |> File.write!("")

        # A broken grammar has its module's file deleted.
        for event <- [:created, :modified, :removed] do
          file_event = {:file_event, self(), {Path.join(project_dir, module), [event]}}

          assert LiveReload.handle_info(file_event, state) == {:noreply, state}
        end
      end
    end

    test "ignores an Erlang module generated from a grammar in an app with brackets in its path",
         %{state: state} do
      app_dir = Path.join(create_project_dir(), "my_app[1]{2}")
      File.mkdir!(app_dir)
      create_dir(app_dir, "src")

      app_dir
      |> Path.join("src/my_parser.yrl")
      |> File.write!("")

      file_event = {:file_event, self(), {Path.join(app_dir, "src/my_parser.erl"), [:created]}}

      assert LiveReload.handle_info(file_event, state) == {:noreply, state}
    end

    test "starts debounce timer for an Erlang module next to another module's grammar", %{
      state: state
    } do
      project_dir = create_project_dir()
      create_dir(project_dir, "src")

      project_dir
      |> Path.join("src/my_parser.yrl")
      |> File.write!("")

      file_path = Path.join(project_dir, "src/my_module.erl")
      result = LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)

      assert {:noreply, new_state} = result
      assert is_reference(new_state.timer_ref)
    end

    test "ignores irrelevant file types", %{state: state} do
      irrelevant_files = [
        Path.join([@fixtures_dir, "live_reload", "file.css"]),
        Path.join([@fixtures_dir, "live_reload", "file.json"]),
        Path.join([@fixtures_dir, "live_reload", "file.md"]),
        Path.join([@fixtures_dir, "live_reload", "file.txt"]),
        Path.join([@fixtures_dir, "live_reload", "backup.holo~"]),
        Path.join([@fixtures_dir, "live_reload", ".#temp.holo"])
      ]

      for file_path <- irrelevant_files do
        result = LiveReload.handle_info({:file_event, self(), {file_path, [:modified]}}, state)
        assert result == {:noreply, state}
      end
    end

    test "leaves the data model alone for an asset change", %{state: state} do
      Model.release()

      LiveReload.handle_info(
        {:file_event, self(), {"#{@static_dir}/assets/app.css", [:modified]}},
        state
      )

      assert Model.held?() == false
    end

    test "leaves the data model alone for irrelevant file types", %{state: state} do
      Model.release()
      css_file = Path.join([@fixtures_dir, "live_reload", "file.css"])

      LiveReload.handle_info({:file_event, self(), {css_file, [:modified]}}, state)

      assert Model.held?() == false
    end

    test "cancels existing timer and starts new one", %{state: state} do
      timer_ref = Process.send_after(self(), :dummy, 5_000)
      state_with_timer = %{state | timer_ref: timer_ref}

      result =
        LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state_with_timer)

      assert {:noreply, new_state} = result
      assert new_state.timer_ref != timer_ref
      assert is_reference(new_state.timer_ref)
    end

    test "debounce timer sends debounced_reload message with target file after delay", %{
      state: state
    } do
      LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state)

      # For .ex files, the target file is the same as the original file
      assert_receive {:debounced_reload, @file_path}, @debounce_delay + @timer_slack
    end

    test "debounce timer sends debounced_reload message with .ex target for .holo files", %{
      state: state
    } do
      holo_file = Path.join([@fixtures_dir, "live_reload", "module_1.holo"])
      ex_file = Path.join([@fixtures_dir, "live_reload", "module_1.ex"])

      LiveReload.handle_info({:file_event, self(), {holo_file, [:modified]}}, state)

      # For .holo files, the target file should be the corresponding .ex file
      assert_receive {:debounced_reload, ^ex_file}, @debounce_delay + @timer_slack
    end

    test "multiple file events are debounced", %{state: state_0} do
      # First event
      {:noreply, state_1} =
        LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state_0)

      timer_ref_1 = state_1.timer_ref

      # Second event should cancel the first timer
      {:noreply, state_2} =
        LiveReload.handle_info({:file_event, self(), {@file_path, [:modified]}}, state_1)

      timer_ref_2 = state_2.timer_ref

      assert timer_ref_2 != timer_ref_1
      assert is_reference(timer_ref_2)

      # Should receive only one debounced message
      assert_receive {:debounced_reload, @file_path}, @debounce_delay + @timer_slack
      refute_receive {:debounced_reload, @file_path}, 100
    end
  end

  describe "handle_info/2, asset file events" do
    setup do
      [state: LiveReload.initial_state(nil)]
    end

    test "a CSS file in priv/static starts the asset timer", %{state: state} do
      assert {:noreply, new_state} = asset_event("#{@static_dir}/assets/app.css", state)

      assert new_state.asset_change == :css
      assert is_reference(new_state.asset_timer_ref)
      assert new_state.changed_static_paths == MapSet.new(["assets/app.css"])
      assert new_state.timer_ref == nil
    end

    test "a CSS file right in priv/static counts too", %{state: state} do
      assert {:noreply, new_state} = asset_event("#{@static_dir}/app.css", state)

      assert new_state.asset_change == :css
      assert new_state.changed_static_paths == MapSet.new(["app.css"])
    end

    test "other asset types in priv/static start the asset timer", %{state: state} do
      for extension <- ~w(js png jpeg jpg gif svg) do
        assert {:noreply, new_state} =
                 asset_event("#{@static_dir}/assets/file.#{extension}", state)

        assert new_state.asset_change == :other
        assert is_reference(new_state.asset_timer_ref)
        assert new_state.changed_static_paths == MapSet.new(["assets/file.#{extension}"])
      end
    end

    test "ignores Hologram's bundles", %{state: state} do
      assert asset_event("#{@static_dir}/hologram/page-ABCDEFGH.js", state) == {:noreply, state}
    end

    test "ignores uploads", %{state: state} do
      assert asset_event("#{@static_dir}/uploads/photo.png", state) == {:noreply, state}
    end

    test "other files in priv/static start the asset timer with no change the tabs are told about",
         %{state: state} do
      for file_name <- ~w(app.js.map robots.txt cache_manifest.json app.css.gz font.woff2) do
        assert {:noreply, new_state} = asset_event("#{@static_dir}/assets/#{file_name}", state)

        assert new_state.asset_change == nil
        assert is_reference(new_state.asset_timer_ref)
        assert new_state.changed_static_paths == MapSet.new(["assets/#{file_name}"])
      end
    end

    test "a path with no extension in priv/static, such as a dir, created, removed or renamed starts the asset timer, reloading every tab",
         %{state: state} do
      for static_path <- ~w(assets/fonts assets/LICENSE),
          events <- [[:created], [:removed], [:renamed], [:deleted], [:moved_from], [:moved_to]] do
        assert {:noreply, new_state} =
                 asset_event("#{@static_dir}/#{static_path}", state, events)

        assert new_state.asset_change == :other
        assert is_reference(new_state.asset_timer_ref)
        assert new_state.changed_static_paths == MapSet.new([static_path])
      end
    end

    test "a path with no extension in priv/static, such as a dir, only modified starts the asset timer with no change the tabs are told about",
         %{state: state} do
      assert {:noreply, new_state} = asset_event("#{@static_dir}/assets", state, [:modified])

      assert new_state.asset_change == nil
      assert is_reference(new_state.asset_timer_ref)
      assert new_state.changed_static_paths == MapSet.new(["assets"])
    end

    test "priv/static itself created, removed or renamed starts the asset timer, reloading every tab",
         %{state: state} do
      assert {:noreply, new_state} = asset_event(@static_dir, state, [:created])

      assert new_state.asset_change == :other
      assert is_reference(new_state.asset_timer_ref)
      assert new_state.changed_static_paths == MapSet.new([""])
    end

    test "priv/static itself only modified starts the asset timer with no change the tabs are told about",
         %{state: state} do
      assert {:noreply, new_state} = asset_event(@static_dir, state, [:modified])

      assert new_state.asset_change == nil
      assert is_reference(new_state.asset_timer_ref)
      assert new_state.changed_static_paths == MapSet.new([""])
    end

    test "ignores the hologram and uploads dirs themselves", %{state: state} do
      assert asset_event("#{@static_dir}/hologram", state) == {:noreply, state}
      assert asset_event("#{@static_dir}/uploads", state) == {:noreply, state}
    end

    test "a file the tabs aren't told about leaves a CSS change as it is", %{state: state_0} do
      {:noreply, state_1} = asset_event("#{@static_dir}/assets/app.css", state_0)
      {:noreply, state_2} = asset_event("#{@static_dir}/assets/font.woff2", state_1)

      assert state_2.asset_change == :css
      assert state_2.changed_static_paths == MapSet.new(["assets/app.css", "assets/font.woff2"])
    end

    test "ignores asset types outside priv/static", %{state: state} do
      assert asset_event("/app/assets/css/app.css", state) == {:noreply, state}
      assert asset_event("/app/lib/app/static/app.js", state) == {:noreply, state}
    end

    test "goes by the last priv/static in the path", %{state: state} do
      project_dir = "/srv/priv/static/app"

      assert asset_event("#{project_dir}/priv/static/hologram/page-ABCDEFGH.js", state) ==
               {:noreply, state}

      assert {:noreply, %{asset_change: :css}} =
               asset_event("#{project_dir}/priv/static/assets/app.css", state)
    end

    test "leaves a pending code reload alone", %{state: state} do
      timer_ref = Process.send_after(self(), {:debounced_reload, @file_path}, @debounce_delay)
      state = %{state | timer_ref: timer_ref}

      assert {:noreply, new_state} = asset_event("#{@static_dir}/assets/app.css", state)

      assert new_state.timer_ref == timer_ref
      assert_receive {:debounced_reload, @file_path}, @debounce_delay + 100
    end

    test "a source file starts the code timer, not the asset timer", %{state: state} do
      assert {:noreply, new_state} = asset_event(@file_path, state)

      assert is_reference(new_state.timer_ref)
      assert new_state.asset_timer_ref == nil
      assert new_state.asset_change == nil
    end

    test "changes in quick succession make one", %{state: state_0} do
      {:noreply, state_1} = asset_event("#{@static_dir}/assets/app.css", state_0)
      {:noreply, state_2} = asset_event("#{@static_dir}/assets/admin.css", state_1)

      assert state_2.asset_timer_ref == state_1.asset_timer_ref
      assert state_2.asset_change == :css

      assert_receive :debounced_asset_change, @asset_debounce_delay + 100
      refute_receive :debounced_asset_change, 100
    end

    test "a change other than CSS outweighs a CSS one", %{state: state_0} do
      {:noreply, state_1} = asset_event("#{@static_dir}/assets/app.css", state_0)
      {:noreply, state_2} = asset_event("#{@static_dir}/assets/app.js", state_1)
      {:noreply, state_3} = asset_event("#{@static_dir}/assets/app.css", state_2)

      assert state_3.asset_change == :other
    end
  end

  describe "handle_info/2, :debounced_asset_change" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      setup_asset_manifest_cache(AssetManifestCacheStub)

      Phoenix.PubSub.subscribe(Hologram.PubSub, "hologram_live_reload")

      [state: LiveReload.initial_state(nil)]
    end

    test "updates the asset path registry and the asset manifest with the changed files",
         %{state: state} do
      file_path = Path.join(AssetPathRegistryStub.static_dir(), "assets/new.css")

      file_path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(file_path, "")

      state = %{
        state
        | asset_change: :css,
          asset_timer_ref: make_ref(),
          changed_static_paths: MapSet.new(["assets/new.css"])
      }

      assert {:noreply, %{changed_static_paths: changed_static_paths}} =
               LiveReload.handle_info(:debounced_asset_change, state)

      assert changed_static_paths == MapSet.new()
      assert AssetPathRegistry.lookup("assets/new.css") == {:ok, "/assets/new.css"}
      manifest = Jason.decode!(AssetManifestCache.get_manifest_json())
      assert manifest["assets/new.css"] == "/assets/new.css"

      assert_receive :css_changed
    end

    test "a change to files the tabs aren't told about updates the asset path registry and leaves the tabs alone",
         %{state: state} do
      file_path = Path.join(AssetPathRegistryStub.static_dir(), "assets/font.woff2")

      file_path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(file_path, "")

      state = %{
        state
        | asset_timer_ref: make_ref(),
          changed_static_paths: MapSet.new(["assets/font.woff2"])
      }

      assert LiveReload.handle_info(:debounced_asset_change, state) ==
               {:noreply, %{state | asset_timer_ref: nil, changed_static_paths: MapSet.new()}}

      assert AssetPathRegistry.lookup("assets/font.woff2") == {:ok, "/assets/font.woff2"}

      refute_receive :css_changed
      refute_receive {:reload, _pages}
    end

    test "a CSS change tells the tabs to swap their stylesheets", %{state: state} do
      state = %{state | asset_change: :css, asset_timer_ref: make_ref()}

      assert LiveReload.handle_info(:debounced_asset_change, state) ==
               {:noreply, %{state | asset_change: nil, asset_timer_ref: nil, css_version: 2}}

      assert_receive :css_changed
      refute_receive {:reload, _pages}
    end

    test "any other change reloads every tab", %{state: state} do
      state = %{state | asset_change: :other, asset_timer_ref: make_ref()}

      assert LiveReload.handle_info(:debounced_asset_change, state) ==
               {:noreply, %{state | asset_change: nil, asset_timer_ref: nil, reload_version: 1}}

      assert_receive {:reload, :all}
      refute_receive :css_changed
    end

    test "is independent of a live reload pass and a pending code reload", %{state: state} do
      state = %{
        state
        | asset_change: :css,
          asset_timer_ref: make_ref(),
          outcome: :compiled,
          pass: %{hold: nil, ref: make_ref(), registries_reloaded?: false},
          timer_ref: make_ref()
      }

      assert LiveReload.handle_info(:debounced_asset_change, state) ==
               {:noreply, %{state | asset_change: nil, asset_timer_ref: nil, css_version: 2}}

      assert_receive :css_changed
    end

    test "a change after it starts a new batch", %{state: state_0} do
      {:noreply, state_1} = asset_event("#{@static_dir}/assets/app.js", state_0)

      assert_receive :debounced_asset_change, @asset_debounce_delay + 100
      {:noreply, state_2} = LiveReload.handle_info(:debounced_asset_change, state_1)
      assert_receive {:reload, :all}

      {:noreply, state_3} = asset_event("#{@static_dir}/assets/app.css", state_2)

      assert state_3.asset_change == :css
      assert is_reference(state_3.asset_timer_ref)
      assert state_3.asset_timer_ref != state_1.asset_timer_ref
    end
  end

  describe "open_pages/0" do
    setup do
      wait_for_process_cleanup(SubscriptionRegistry)
      start_supervised!(SubscriptionRegistry)

      wait_for_process_cleanup(LiveReload)
      start_supervised!({LiveReload, watch?: false})

      :ok
    end

    test "lists the page each tab with an SSE connection shows" do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())

      LiveReload.page_rendered("instance-1", Module1, nil)

      assert LiveReload.open_pages() == %{"instance-1" => Module1}
    end

    test "a tab's later render replaces the page it showed" do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())

      LiveReload.page_rendered("instance-1", Module1, nil)
      LiveReload.page_rendered("instance-1", Module2, nil)

      assert LiveReload.open_pages() == %{"instance-1" => Module2}
    end

    test "keeps a tab whose SSE connection has not attached yet" do
      LiveReload.page_rendered("instance-1", Module1, nil)

      assert LiveReload.open_pages() == %{"instance-1" => Module1}
      assert {Module1, missing_since} = :sys.get_state(LiveReload).open_pages["instance-1"]
      assert is_integer(missing_since)
    end

    test "forgets a tab seen without an SSE connection for longer than the grace period" do
      LiveReload.page_rendered("instance-1", Module1, nil)

      long_ago = System.monotonic_time(:millisecond) - 60_000

      :sys.replace_state(LiveReload, fn state ->
        %{state | open_pages: %{"instance-1" => {Module1, long_ago}}}
      end)

      assert LiveReload.open_pages() == %{}
      assert :sys.get_state(LiveReload).open_pages == %{}
    end

    test "forgets the document and the page version of a tab it forgets" do
      render_first_page("instance-1", Module1)
      render_first_page("instance-2", Module2)

      long_ago = System.monotonic_time(:millisecond) - 60_000

      :sys.replace_state(LiveReload, fn state ->
        put_in(state.open_pages["instance-1"], {Module1, long_ago})
      end)

      LiveReload.open_pages()

      state = :sys.get_state(LiveReload)

      assert state.document_versions == %{"instance-2" => {1, 0}}
      assert state.open_page_versions == %{"instance-2" => %{Module2 => 0}}
    end

    test "keeps the document of a tab first seen through its stream" do
      LiveReload.replay_asset_change(self(), "instance-1")

      LiveReload.open_pages()

      assert :sys.get_state(LiveReload).document_versions == %{"instance-1" => {0, 0}}
    end

    test "a live reload batch forgets the document of a tab it forgets" do
      long_ago = System.monotonic_time(:millisecond) - 60_000

      state = %{
        LiveReload.initial_state(nil)
        | document_versions: %{"instance-1" => {1, 0}},
          open_pages: %{"instance-1" => {Module1, long_ago}}
      }

      assert {:reply, [], new_state} =
               LiveReload.handle_call({:next_batch, MapSet.new(), %{}}, self(), state)

      assert new_state.document_versions == %{}
    end

    test "keeps a tab whose stream attached since it was seen without an SSE connection" do
      LiveReload.page_rendered("instance-1", Module1, nil)

      long_ago = System.monotonic_time(:millisecond) - 60_000

      :sys.replace_state(LiveReload, fn state ->
        %{state | open_pages: %{"instance-1" => {Module1, long_ago}}}
      end)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert LiveReload.open_pages() == %{"instance-1" => Module1}
    end

    test "a tab seen with its SSE connection again is no longer missing" do
      LiveReload.page_rendered("instance-1", Module1, nil)
      LiveReload.open_pages()

      :ok = SubscriptionRegistry.register_connection("instance-1", self())

      assert LiveReload.open_pages() == %{"instance-1" => Module1}
      assert :sys.get_state(LiveReload).open_pages == %{"instance-1" => {Module1, nil}}
    end
  end

  describe "asset_versions/0" do
    test "returns the CSS version, the reload version and the page version" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      :sys.replace_state(pid, &%{&1 | css_version: 3, page_version: 4, reload_version: 2})

      assert LiveReload.asset_versions() == {3, 2, 4}
    end

    test "returns nil when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.asset_versions() == nil
    end
  end

  describe "reload_code/1" do
    setup do
      app = random_atom()
      module = random_atom()
      project_dir = create_project_dir()

      create_dir(project_dir, "src")

      # Protocols aren't consolidated, since the test's VM would go on running the project's
      # consolidated protocols, from a dir removed when the test ends.
      project_dir
      |> Path.join("mix.exs")
      |> File.write!("""
      defmodule #{inspect(random_module())} do
        use Mix.Project

        def project, do: [app: :#{app}, consolidate_protocols: false, version: "0.0.0"]
      end
      """)

      # The header is in the source dir, not an include dir, which Mix links into the build dir and
      # can't link again on Windows.
      header_path = Path.join(project_dir, "src/my_header.hrl")
      write_source(header_path, "-define(HEADER_VALUE, header_1).\n", -60)

      source = fn value ->
        """
        -module(#{module}).
        -export([run/0]).
        -include("my_header.hrl").
        run() -> {#{value}, ?HEADER_VALUE}.
        """
      end

      source_path = Path.join(project_dir, "src/#{module}.erl")
      write_source(source_path, source.("source_1"), -60)

      code_path = :code.get_path()

      on_exit(fn ->
        :code.set_path(code_path)
        :code.purge(module)
        :code.delete(module)
        Application.unload(app)
      end)

      Application.put_env(:hologram, Endpoint, code_reloader: true, server: false)
      on_exit(fn -> Application.delete_env(:hologram, Endpoint) end)

      start_supervised!(Endpoint)

      project = %{app: app, project_dir: project_dir}
      assert reload_project_code(project) == :ok
      assert module.run() == {:source_1, :header_1}

      [
        header_path: header_path,
        module: module,
        project: project,
        source: source,
        source_path: source_path
      ]
    end

    test "runs the new code of a changed Erlang module", %{
      module: module,
      project: project,
      source: source,
      source_path: source_path
    } do
      write_source(source_path, source.("source_2"), 60)

      assert reload_project_code(project) == :ok
      assert module.run() == {:source_2, :header_1}
    end

    test "recompiles an Erlang module whose header changed", %{
      header_path: header_path,
      module: module,
      project: project
    } do
      write_source(header_path, "-define(HEADER_VALUE, header_2).\n", 60)

      assert reload_project_code(project) == :ok
      assert module.run() == {:source_1, :header_2}
    end

    test "returns the error of a broken Erlang module until it's fixed", %{
      module: module,
      project: project,
      source: source,
      source_path: source_path
    } do
      write_source(source_path, source.("foo("), 60)

      assert {:error, lines} = reload_project_code(project)

      text = Enum.map_join(lines, "\n", fn line -> Enum.map_join(line, & &1.text) end)
      assert text =~ "syntax error before"

      # The module stays broken in a pass that another file started.
      assert {:error, _lines} = reload_project_code(project)

      write_source(source_path, source.("source_2"), 60)

      assert reload_project_code(project) == :ok
      assert module.run() == {:source_2, :header_1}
    end

    test "recompiles an Erlang module saved in the second its BEAM file was written once the BEAM file is dated back",
         %{module: module, project: project, source: source, source_path: source_path} do
      beam_mtime =
        module
        |> :code.which()
        |> List.to_string()
        |> Mix.Utils.last_modified()

      File.write!(source_path, source.("source_2"))
      File.touch!(source_path, beam_mtime)

      # Mix skips a source no newer than its BEAM file.
      assert reload_project_code(project) == :ok
      assert module.run() == {:source_1, :header_1}

      # Mix's Erlang compiler leaves the module it compiled unloaded.
      :code.purge(module)
      :code.delete(module)

      LiveReload.expire_erlang_beams([source_path])

      assert reload_project_code(project) == :ok
      assert module.run() == {:source_2, :header_1}
    end

    test "leaves the date of a BEAM file older than its source file", %{
      module: module,
      source_path: source_path
    } do
      beam_path =
        module
        |> :code.which()
        |> List.to_string()

      beam_mtime = System.os_time(:second) - 30
      File.touch!(beam_path, beam_mtime)
      File.touch!(source_path, beam_mtime + 10)

      LiveReload.expire_erlang_beams([source_path])

      assert Mix.Utils.last_modified(beam_path) == beam_mtime
    end

    test "adds the Erlang compilers to the endpoint's reloadable compilers" do
      compilers = Endpoint.config(:reloadable_compilers)

      assert Enum.filter(compilers, &(&1 in [:leex, :yecc, :erlang, :elixir, :app])) ==
               [:leex, :yecc, :erlang, :elixir, :app]
    end
  end

  describe "document_rendered/2" do
    test "does nothing when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.document_rendered("instance-1", {1, 0, 0}) == :ok
    end

    test "records the given CSS version and reload version" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      LiveReload.document_rendered("instance-1", {3, 2, 4})

      assert :sys.get_state(pid).document_versions == %{"instance-1" => {3, 2}}
    end

    test "records nothing when the versions are nil" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      assert LiveReload.document_rendered("instance-1", nil) == :ok
      assert :sys.get_state(pid).document_versions == %{}
    end
  end

  describe "replaced_bundle?/2" do
    setup :set_mox_global

    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      setup_chunk_registry(ChunkRegistryStub)
      setup_page_digest_registry(PageDigestRegistryStub)

      AssetPathRegistry.register("hologram/data-model.js", "/hologram/data-model-AAAAAAAA.js")
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-AAAAAAAA.js")
      ETS.put(PageDigestRegistryStub.ets_table_name(), __MODULE__, "AAAAAAAA")

      :ok
    end

    test "chunk the registry doesn't name" do
      assert LiveReload.replaced_bundle?("chunk-ZZZZZZZZ.js", 0)
    end

    test "chunk the registry names" do
      refute LiveReload.replaced_bundle?("chunk-BBBBBBBB.js", 0)
    end

    # The registry lets go of a chunk the app no longer has when the pass that drops it reloads it.
    test "chunk the registry lets go of during the wait" do
      task = Task.async(fn -> LiveReload.replaced_bundle?("chunk-BBBBBBBB.js", 5_000) end)

      refute Task.yield(task, 100)
      ETS.delete(ChunkRegistryStub.ets_table_name(), {:type, Date})

      assert Task.await(task)
    end

    test "data model the registry doesn't name" do
      assert LiveReload.replaced_bundle?("data-model-ZZZZZZZZ.js", 0)
    end

    test "data model the registry still names after the wait" do
      refute LiveReload.replaced_bundle?("data-model-AAAAAAAA.js", 0)
    end

    test "data model of a build that has none any more" do
      ETS.delete(AssetPathRegistryStub.ets_table_name(), "hologram/data-model.js")

      assert LiveReload.replaced_bundle?("data-model-AAAAAAAA.js", 0)
    end

    test "page with another digest" do
      assert LiveReload.replaced_bundle?("page-Hologram.LiveReloadTest-ZZZZZZZZ.js", 0)
    end

    test "page with the digest the registry names" do
      refute LiveReload.replaced_bundle?("page-Hologram.LiveReloadTest-AAAAAAAA.js", 0)
    end

    test "page the registry doesn't know" do
      assert LiveReload.replaced_bundle?("page-Hologram.LiveReload-ZZZZZZZZ.js", 0)
    end

    test "page the registry lets go of during the wait" do
      file_name = "page-Hologram.LiveReloadTest-AAAAAAAA.js"
      task = Task.async(fn -> LiveReload.replaced_bundle?(file_name, 5_000) end)

      refute Task.yield(task, 100)
      ETS.delete(PageDigestRegistryStub.ets_table_name(), __MODULE__)

      assert Task.await(task)
    end

    test "page whose module name is no existing atom" do
      module_name = "Unknown#{System.unique_integer([:positive])}"

      refute LiveReload.replaced_bundle?("page-#{module_name}-ZZZZZZZZ.js", 0)

      assert_raise ArgumentError, fn -> String.to_existing_atom("Elixir." <> module_name) end
    end

    test "runtime the registry doesn't name" do
      assert LiveReload.replaced_bundle?("runtime-ZZZZZZZZ.js", 0)
    end

    test "runtime the registry still names after the wait" do
      refute LiveReload.replaced_bundle?("runtime-AAAAAAAA.js", 0)
    end

    test "runtime the registry lets go of during the wait" do
      task = Task.async(fn -> LiveReload.replaced_bundle?("runtime-AAAAAAAA.js", 5_000) end)

      refute Task.yield(task, 100)
      AssetPathRegistry.register("hologram/runtime.js", "/hologram/runtime-BBBBBBBB.js")

      assert Task.await(task)
    end

    test "source map" do
      refute LiveReload.replaced_bundle?("runtime-ZZZZZZZZ.js.map", 0)
    end

    test "other file names" do
      refute LiveReload.replaced_bundle?("other-ZZZZZZZZ.js", 0)
      refute LiveReload.replaced_bundle?("runtime.js", 0)
      refute LiveReload.replaced_bundle?("runtime-ZZZZZZZZ.js\n", 0)
    end
  end

  describe "replay_asset_change/2" do
    test "does nothing when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.replay_asset_change(self(), "instance-1") == :ok
    end
  end

  describe "asset change replay" do
    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      setup_asset_manifest_cache(AssetManifestCacheStub)

      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      Phoenix.PubSub.subscribe(Hologram.PubSub, "hologram_live_reload")

      [pid: pid]
    end

    test "a stream of a tab whose document rendered before a CSS change is sent it", %{pid: pid} do
      render_document("instance-1")
      change_css(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive :css_changed
    end

    test "a stream of a tab whose document rendered after it is not", %{pid: pid} do
      change_css(pid)
      render_document("instance-1")

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive :css_changed, 100
    end

    test "a stream of a tab rendered with no change since is not" do
      render_document("instance-1")

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive :css_changed, 100
    end

    test "a stream of a tab it knows nothing of is sent it, even with no change" do
      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive :css_changed
    end

    test "a change is sent again to the tab's next stream", %{pid: pid} do
      render_document("instance-1")
      change_css(pid)

      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive :css_changed

      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive :css_changed
    end

    test "a stream of a tab whose document rendered before a change other than CSS is sent a reload",
         %{pid: pid} do
      render_document("instance-1")
      change_js(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a reload is sent again to the tab's next stream", %{pid: pid} do
      render_document("instance-1")
      change_js(pid)

      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive {:reload, :all}

      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document read its versions before a change, and was noted after it, is sent a reload",
         %{pid: pid} do
      versions = LiveReload.asset_versions()
      change_js(pid)
      LiveReload.document_rendered("instance-1", versions)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered after it is sent no reload", %{pid: pid} do
      change_js(pid)
      render_document("instance-1")

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, :all}, 100
    end

    test "a stream of a tab it knows nothing of is sent no reload", %{pid: pid} do
      change_js(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive :css_changed
      refute_receive {:reload, :all}, 100
    end

    test "a tab it knows nothing of is sent the CSS change again by its next stream" do
      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive :css_changed

      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive :css_changed
    end

    test "a tab it knows nothing of is sent a reload it misses after its first stream", %{
      pid: pid
    } do
      LiveReload.replay_asset_change(self(), "instance-1")
      assert_receive :css_changed

      change_js(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered before a CSS change and another change is sent only a reload",
         %{pid: pid} do
      render_document("instance-1")
      change_css(pid)
      change_js(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
      refute_receive :css_changed, 100
    end

    test "a stream of a tab whose document rendered between a change other than CSS and a CSS change is sent only the CSS change",
         %{pid: pid} do
      change_js(pid)
      render_document("instance-1")
      change_css(pid)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive :css_changed
      refute_receive {:reload, :all}, 100
    end
  end

  describe "page_rendered/4" do
    test "does nothing when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.page_rendered("instance-1", Module1, {1, 0, 0}) == :ok
    end

    test "records the page and the given page version" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      LiveReload.page_rendered("instance-1", Module1, {3, 2, 4})

      state = :sys.get_state(pid)

      assert state.open_pages == %{"instance-1" => {Module1, nil}}
      assert state.open_page_versions == %{"instance-1" => %{Module1 => 4}}
    end

    test "records the given page version for the requested page too" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      LiveReload.page_rendered("instance-1", Module1, {3, 2, 4}, Module2)

      state = :sys.get_state(pid)

      assert state.open_pages == %{"instance-1" => {Module1, nil}}
      assert state.open_page_versions == %{"instance-1" => %{Module1 => 4, Module2 => 4}}
    end

    test "keeps the versions of the pages the tab rendered earlier, and replaces the page's own" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      LiveReload.page_rendered("instance-1", Module1, {3, 2, 4})
      LiveReload.page_rendered("instance-1", Module2, {3, 2, 5})
      LiveReload.page_rendered("instance-1", Module1, {3, 2, 6})

      state = :sys.get_state(pid)

      assert state.open_pages == %{"instance-1" => {Module1, nil}}
      assert state.open_page_versions == %{"instance-1" => %{Module1 => 6, Module2 => 5}}
    end

    test "records the page when the versions are nil" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      LiveReload.page_rendered("instance-1", Module1, nil)

      state = :sys.get_state(pid)

      assert state.open_pages == %{"instance-1" => {Module1, nil}}
      assert state.open_page_versions == %{"instance-1" => %{}}
    end
  end

  describe "plan_batch/5" do
    # Page1 links to Page6 and Page7, Page4 to Page5: linked pages that do not sort first, so the
    # linked tier and the rest give different batches.
    @links %{
      Page1 => MapSet.new([Page6, Page7]),
      Page4 => MapSet.new([Page5])
    }

    @all_pages MapSet.new([Page1, Page2, Page3, Page4, Page5, Page6, Page7])

    test "the priority pages first, in the order requested" do
      open_pages = MapSet.new([Page1])

      assert LiveReload.plan_batch(@all_pages, @links, [Page6, Page5, Page6], open_pages, 2) ==
               [Page6, Page5]
    end

    test "a priority page no longer left to build is skipped" do
      remaining = MapSet.new([Page1, Page2])

      assert LiveReload.plan_batch(remaining, @links, [Page6], MapSet.new(), 2) == [Page1, Page2]
    end

    test "then every open page, whatever the batch size" do
      open_pages = MapSet.new([Page4, Page1, Page6])

      assert LiveReload.plan_batch(@all_pages, @links, [], open_pages, 1) ==
               [Page1, Page4, Page6]
    end

    test "then the pages the open ones link to, up to the batch size" do
      remaining = MapSet.new([Page2, Page3, Page5, Page6, Page7])
      open_pages = MapSet.new([Page1, Page4])

      assert LiveReload.plan_batch(remaining, @links, [], open_pages, 2) == [Page5, Page6]
    end

    test "a linked page no longer left to build is skipped" do
      remaining = MapSet.new([Page2, Page7])
      open_pages = MapSet.new([Page1])

      assert LiveReload.plan_batch(remaining, @links, [], open_pages, 2) == [Page7]
    end

    test "then the rest, up to the batch size, sorted" do
      remaining = MapSet.new([Page7, Page6, Page3])

      assert LiveReload.plan_batch(remaining, @links, [], MapSet.new([Page4]), 2) ==
               [Page3, Page6]
    end

    test "with no tab open, the rest" do
      remaining = MapSet.new([Page2, Page1])

      assert LiveReload.plan_batch(remaining, @links, [], MapSet.new(), 5) == [Page1, Page2]
    end
  end

  describe "database_status_changed/0" do
    test "does nothing when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.database_status_changed() == :ok
    end
  end

  describe "handle_cast/2, :database_status_changed" do
    setup do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      Phoenix.PubSub.subscribe(Hologram.PubSub, "hologram_live_reload")

      [state: LiveReload.initial_state(nil)]
    end

    test "tells the tabs it compiled when the dev database is in step", %{state: state} do
      :persistent_term.put({Dev, :status}, :in_step)

      assert {:noreply, new_state} = LiveReload.handle_cast(:database_status_changed, state)

      assert new_state == %{state | outcome: :compiled}
      assert_received :compiled
    end

    test "tells the tabs of the mismatch when the dev database isn't in step", %{state: state} do
      :persistent_term.put({Dev, :status}, :mismatch)

      assert {:noreply, new_state} = LiveReload.handle_cast(:database_status_changed, state)

      assert new_state == %{state | outcome: :database_mismatch}
      assert_received :database_mismatch
      refute_received :compiled
    end

    test "leaves a compilation error", %{state: state} do
      :persistent_term.put({Dev, :status}, :in_step)
      state = %{state | outcome: {:compilation_error, [[]]}}

      assert LiveReload.handle_cast(:database_status_changed, state) == {:noreply, state}
      refute_received :compiled
    end

    test "leaves a compilation error when the dev database isn't in step", %{state: state} do
      :persistent_term.put({Dev, :status}, :mismatch)
      state = %{state | outcome: {:compilation_error, [[]]}}

      assert LiveReload.handle_cast(:database_status_changed, state) == {:noreply, state}
      refute_received :database_mismatch
    end

    test "tells nothing while a pass runs", %{state: state} do
      :persistent_term.put({Dev, :status}, :in_step)
      state = %{state | pass: %{ref: make_ref()}}

      assert LiveReload.handle_cast(:database_status_changed, state) == {:noreply, state}
      refute_received :compiled
    end

    test "tells nothing while a pass is coming", %{state: state} do
      :persistent_term.put({Dev, :status}, :in_step)
      state = %{state | timer_ref: make_ref()}

      assert LiveReload.handle_cast(:database_status_changed, state) == {:noreply, state}
      refute_received :compiled
    end
  end

  describe "handle_cast/2, :replay_outcome" do
    setup do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      [state: LiveReload.initial_state(nil)]
    end

    test "sends the outcome the last pass reported", %{state: state} do
      state = %{state | outcome: :compiled}

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      assert_received :compiled
    end

    # As after a restart of the dev server that found the dev database behind at boot.
    test "sends the mismatch before any pass reported when the dev database isn't in step", %{
      state: state
    } do
      :persistent_term.put({Dev, :status}, :mismatch)

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      assert_received :database_mismatch
    end

    test "sends a compilation error it holds when the dev database isn't in step", %{
      state: state
    } do
      :persistent_term.put({Dev, :status}, :mismatch)
      state = %{state | outcome: {:compilation_error, [[]]}}

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      assert_received {:compilation_error, [[]]}
      refute_received :database_mismatch
    end

    test "sends nothing before any pass reported when the dev database is in step", %{
      state: state
    } do
      :persistent_term.put({Dev, :status}, :in_step)

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      refute_received _message
    end

    test "sends nothing while a pass runs", %{state: state} do
      :persistent_term.put({Dev, :status}, :mismatch)
      state = %{state | pass: %{ref: make_ref()}}

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      refute_received _message
    end

    test "sends nothing while a pass is coming", %{state: state} do
      :persistent_term.put({Dev, :status}, :mismatch)
      state = %{state | timer_ref: make_ref()}

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      refute_received _message
    end

    # The last pass's outcome can be stale by the time the coming pass reports, as a mismatch the
    # database was brought in step from since.
    test "sends no outcome the last pass reported while a pass is coming", %{state: state} do
      :persistent_term.put({Dev, :status}, :in_step)
      state = %{state | outcome: :database_mismatch, timer_ref: make_ref()}

      assert LiveReload.handle_cast({:replay_outcome, self()}, state) == {:noreply, state}
      refute_received _message
    end
  end

  describe "replay_outcome/1" do
    test "does nothing when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.replay_outcome(self()) == :ok
    end
  end

  describe "start_link/1" do
    test "registers the process under its module name" do
      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      assert Process.whereis(LiveReload) == pid
    end
  end

  describe "watched_dirs/0" do
    test "single-app project" do
      result = LiveReload.watched_dirs()

      # Should return a list of string paths
      assert is_list(result)
      assert Enum.all?(result, &is_binary/1)

      # All paths should be absolute
      assert Enum.all?(result, fn path -> Path.type(path) == :absolute end)

      # Should contain the lib directory (standard in elixirc_paths)
      lib_path = Path.join([File.cwd!(), "lib"])
      assert lib_path in result
    end

    test "umbrella project" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      app_a_dir = Path.join(umbrella_dir, "apps/app_a")
      app_b_dir = Path.join(umbrella_dir, "apps/app_b")

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, fn _module ->
          LiveReload.watched_dirs()
        end)

      # app_a doesn't set :elixirc_paths, so Mix's ["lib"] default applies
      assert Path.join(app_a_dir, "lib") in result

      assert Path.join(app_b_dir, "lib") in result
      assert Path.join(app_b_dir, "support") in result
    end

    test "Erlang dirs of umbrella apps, only those that exist" do
      umbrella_dir = Path.join(@fixtures_dir, "umbrella")
      app_a_dir = Path.join(umbrella_dir, "apps/app_a")
      app_b_dir = Path.join(umbrella_dir, "apps/app_b")

      result =
        Mix.Project.in_project(:umbrella_fixture, umbrella_dir, fn _module ->
          LiveReload.watched_dirs()
        end)

      assert Path.join(app_b_dir, "src") in result

      refute Path.join(app_a_dir, "src") in result
      refute Path.join(app_a_dir, "include") in result
      refute Path.join(app_b_dir, "include") in result
    end
  end

  describe "watched_dirs/0, Erlang dirs of a single-app project" do
    setup do
      project_dir = create_project_dir()

      # The result relative to the project's dir. The dir itself is read from within it, since the
      # temporary dir can be behind a symbolic link.
      watched_dirs = fn config ->
        Mix.Project.in_project(random_atom(), project_dir, config, fn _module ->
          Enum.map(LiveReload.watched_dirs(), &Path.relative_to(&1, File.cwd!()))
        end)
      end

      [project_dir: project_dir, watched_dirs: watched_dirs]
    end

    test "default dirs that exist", %{project_dir: project_dir, watched_dirs: watched_dirs} do
      create_dir(project_dir, "include")
      create_dir(project_dir, "src")

      result = watched_dirs.([])

      assert Enum.sort(result) == ["include", "lib", "src"]
    end

    test "default dirs that don't exist", %{watched_dirs: watched_dirs} do
      assert watched_dirs.([]) == ["lib"]
    end

    test "custom dirs", %{project_dir: project_dir, watched_dirs: watched_dirs} do
      for dir <- ["erl_1", "erl_2", "headers", "include", "src"] do
        create_dir(project_dir, dir)
      end

      result = watched_dirs.(erlc_include_path: "headers", erlc_paths: ["erl_1", "erl_2"])

      assert Enum.sort(result) == ["erl_1", "erl_2", "headers", "lib"]
    end

    test "dir listed in more than one option", %{
      project_dir: project_dir,
      watched_dirs: watched_dirs
    } do
      create_dir(project_dir, "src")

      result =
        watched_dirs.(
          elixirc_paths: ["lib", "src"],
          erlc_include_path: "src",
          erlc_paths: ["src"]
        )

      assert result == ["lib", "src"]
    end
  end

  describe "watcher_opts/1" do
    test "with macOS" do
      result = LiveReload.watcher_opts({:unix, :darwin})

      assert is_list(result)

      assert Keyword.has_key?(result, :dirs)
      assert is_list(Keyword.get(result, :dirs))

      assert Keyword.has_key?(result, :latency)
      assert Keyword.get(result, :latency) == 0

      assert Keyword.has_key?(result, :no_defer)
      assert Keyword.get(result, :no_defer) == true
    end

    test "with other OS" do
      result = LiveReload.watcher_opts({:unix, :linux})

      assert is_list(result)

      assert Keyword.has_key?(result, :dirs)
      assert is_list(Keyword.get(result, :dirs))

      # Should not have macOS-specific options
      refute Keyword.has_key?(result, :latency)
      refute Keyword.has_key?(result, :no_defer)
    end
  end

  describe "watched_static_dir/0" do
    test "the priv/static dir in the project's dir" do
      assert LiveReload.watched_static_dir() == Path.join(File.cwd!(), "priv/static")
    end
  end

  describe "watcher_opts/1, the static dir" do
    setup do
      [project_dir: create_project_dir()]
    end

    test "watched when it exists", %{project_dir: project_dir} do
      project_dir
      |> Path.join("priv/static")
      |> File.mkdir_p!()

      {static_dir, dirs} = static_dir_and_watched_dirs(project_dir)

      assert static_dir in dirs
    end

    test "left out when it doesn't exist", %{project_dir: project_dir} do
      {static_dir, dirs} = static_dir_and_watched_dirs(project_dir)

      refute static_dir in dirs
    end
  end

  describe "with_erlang_compilers/1" do
    test "Phoenix's default list" do
      assert LiveReload.with_erlang_compilers([:phoenix_live_view, :gettext, :elixir, :app]) ==
               [:phoenix_live_view, :gettext, :leex, :yecc, :erlang, :elixir, :app]
    end

    test "list with one of the Erlang compilers" do
      assert LiveReload.with_erlang_compilers([:yecc, :elixir, :app]) ==
               [:leex, :yecc, :erlang, :elixir, :app]
    end

    test "list with the app's own compiler before :elixir" do
      assert LiveReload.with_erlang_compilers([:my_gen, :elixir, :app]) ==
               [:my_gen, :leex, :yecc, :erlang, :elixir, :app]
    end

    test "list without :elixir" do
      assert LiveReload.with_erlang_compilers([:gettext, :app]) ==
               [:gettext, :leex, :yecc, :erlang, :app]
    end

    test "list with no compiler of the app's code" do
      assert LiveReload.with_erlang_compilers([:gettext]) == [:gettext, :leex, :yecc, :erlang]
    end

    test "leaves a list with all of the Erlang compilers in its own order" do
      compilers = [:elixir, :erlang, :yecc, :leex, :app]

      assert LiveReload.with_erlang_compilers(compilers) == compilers
    end
  end

  describe "await_model/0" do
    test "returns at once when live reload is not running" do
      wait_for_process_cleanup(LiveReload)
      Model.hold()

      assert LiveReload.await_model() == :ok
    end
  end

  describe "await_page/1" do
    test "returns at once when live reload is not running" do
      wait_for_process_cleanup(LiveReload)

      assert LiveReload.await_page(Page1) == :ok
    end
  end

  describe "handle_call/3, :await_model" do
    setup do
      [from: {self(), make_ref()}, state: LiveReload.initial_state(nil)]
    end

    test "answers at once when the data model is under no hold", %{from: from, state: state} do
      Model.release()

      assert LiveReload.handle_call(:await_model, from, state) == {:reply, :ok, state}
    end

    # The model stays held until a save starts a pass, so waiting longer changes nothing.
    test "answers at once when the data model is held and no pass is coming or running", %{
      from: from,
      state: state
    } do
      Model.hold()

      assert LiveReload.handle_call(:await_model, from, state) == {:reply, :ok, state}
    end

    test "keeps the request while a pass runs", %{from: from, state: state} do
      Model.hold()

      state = %{
        state
        | pass: %{hold: Model.current_hold(), ref: make_ref(), registries_reloaded?: false}
      }

      assert LiveReload.handle_call(:await_model, from, state) ==
               {:noreply, %{state | model_waiters: [from]}}
    end

    test "keeps the request while a save waits for its pass", %{from: from, state: state} do
      Model.hold()
      state = %{state | timer_ref: make_ref()}

      assert LiveReload.handle_call(:await_model, from, state) ==
               {:noreply, %{state | model_waiters: [from]}}
    end
  end

  describe "live reload pass" do
    setup :set_mox_global

    setup do
      setup_asset_path_registry(AssetPathRegistryStub)
      setup_asset_manifest_cache(AssetManifestCacheStub)
      setup_chunk_registry(ChunkRegistryStub)
      setup_page_digest_registry(PageDigestRegistryStub)
      setup_page_module_resolver(PageModuleResolverStub)
      setup_query_cache(QueryCacheStub, false)
      setup_sync_page_types(SyncPageTypesStub)

      # A model with an entity type, and its cursor digest stood in, since the suite's model is only
      # hashed with the derived fields a compile resolves. A pass compares the digest once it
      # releases the model.
      on_exit(fn ->
        Model.reset_caches()
        Policy.reset_model_facts_cache()
      end)

      Model.put_facts([Entity1], [], nil)
      :persistent_term.put({Policy, :cursor_digest}, @cursor_digest)

      wait_for_process_cleanup(SubscriptionRegistry)
      start_supervised!(SubscriptionRegistry)

      start_supervised!({Task.Supervisor, name: LiveReload.TaskSupervisor})

      wait_for_process_cleanup(LiveReload)
      pid = start_supervised!({LiveReload, watch?: false})

      Phoenix.PubSub.subscribe(Hologram.PubSub, "hologram_live_reload")

      [pid: pid]
    end

    test "a debounced reload runs a pass with the file and the endpoint", %{pid: pid} do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn file_path, endpoint, opts ->
        send(test_pid, {:reloaded, file_path, endpoint, Keyword.keys(opts)})
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reloaded, @file_path, nil, option_keys}
      assert Enum.sort(option_keys) == [:bundles_built, :next_batch]

      wait_until(fn -> :sys.get_state(pid).pass == nil end)
    end

    test "a pass dates back the BEAM files of the .erl files saved since the last pass first", %{
      pid: pid
    } do
      module = random_atom()
      dir = create_project_dir()
      source_path = Path.join(dir, "#{module}.erl")
      File.write!(source_path, "-module(#{module}).\n")

      {:ok, ^module} = :compile.file(~c"#{source_path}", outdir: ~c"#{dir}")

      beam_path = Path.join(dir, "#{module}.beam")
      {:module, ^module} = :code.load_abs(~c"#{Path.join(dir, to_string(module))}")

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      mtime = System.os_time(:second)
      File.touch!(source_path, mtime)
      File.touch!(beam_path, mtime)

      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        send(test_pid, {:beam_mtime, Mix.Utils.last_modified(beam_path)})
        :ok
      end)

      :sys.replace_state(pid, &%{&1 | saved_erlang_sources: MapSet.new([source_path])})
      send(pid, {:debounced_reload, source_path})

      assert_receive {:beam_mtime, beam_mtime}
      assert beam_mtime == mtime - 1

      wait_until(fn -> :sys.get_state(pid).pass == nil end)
      assert :sys.get_state(pid).saved_erlang_sources == MapSet.new()
    end

    test "the first batch releases the data model from the hold the pass started under", %{
      pid: pid
    } do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        bundles_built.([Page1])
        send(test_pid, {:hold_after_first_batch, Model.current_hold()})

        :ok
      end)

      Model.hold()
      send(pid, {:debounced_reload, @file_path})

      assert_receive {:hold_after_first_batch, nil}
    end

    # A save during the pass holds the model for code this pass may not have compiled.
    test "the first batch leaves a hold put during the pass", %{pid: pid} do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        Model.hold()
        hold = Model.current_hold()

        bundles_built.([Page1])
        send(test_pid, {:hold_after_first_batch, hold, Model.current_hold()})

        :ok
      end)

      Model.hold()
      send(pid, {:debounced_reload, @file_path})

      assert_receive {:hold_after_first_batch, hold, hold}
      assert_receive :compiled
      assert Model.current_hold() == hold
    end

    test "a pass that compiled having built nothing releases the data model from its hold", %{
      pid: pid
    } do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> :ok end)

      Model.hold()
      send(pid, {:debounced_reload, @file_path})

      assert_receive :compiled
      assert Model.current_hold() == nil
    end

    test "a pass that a compile refused leaves the data model under its hold", %{pid: pid} do
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> {:error, lines} end)

      Model.hold()
      hold = Model.current_hold()
      send(pid, {:debounced_reload, @file_path})

      assert_receive {:compilation_error, ^lines}
      assert Model.current_hold() == hold
    end

    test "a pass started under no hold leaves a hold put during it", %{pid: pid} do
      Model.release()
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        Model.hold()
        send(test_pid, {:hold, Model.current_hold()})

        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:hold, hold}
      assert_receive :compiled
      assert Model.current_hold() == hold
    end

    test "a request waiting on the data model is answered when the first batch releases it", %{
      pid: pid
    } do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        send(test_pid, {:pass_started, self()})

        receive do
          :continue -> :ok
        end

        bundles_built.([Page1])
        send(test_pid, :first_batch_built)

        receive do
          :continue -> :ok
        end

        :ok
      end)

      Model.hold()
      send(pid, {:debounced_reload, @file_path})
      assert_receive {:pass_started, task_pid}

      request = Task.async(&LiveReload.await_model/0)
      wait_until(fn -> :sys.get_state(pid).model_waiters != [] end)

      send(task_pid, :continue)
      assert_receive :first_batch_built

      assert Task.await(request) == :ok
      assert Model.current_hold() == nil

      send(task_pid, :continue)
      assert_receive :compiled
    end

    test "a request waiting on the data model is answered when the pass ends held, with none to follow",
         %{pid: pid} do
      test_pid = self()
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        send(test_pid, {:pass_started, self()})

        receive do
          :continue -> :ok
        end

        {:error, lines}
      end)

      Model.hold()
      hold = Model.current_hold()
      send(pid, {:debounced_reload, @file_path})
      assert_receive {:pass_started, task_pid}

      request = Task.async(&LiveReload.await_model/0)
      wait_until(fn -> :sys.get_state(pid).model_waiters != [] end)

      send(task_pid, :continue)

      assert Task.await(request) == :ok
      assert Model.current_hold() == hold
    end

    test "a request waiting on the data model waits through a pass a save superseded", %{
      pid: pid
    } do
      test_pid = self()
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts ->
          send(test_pid, {:first_started, self()})

          receive do
            :continue -> :ok
          end

          {:error, lines}

        "second.ex", _endpoint, opts ->
          bundles_built = Keyword.fetch!(opts, :bundles_built)

          send(test_pid, {:second_started, self()})

          receive do
            :continue -> :ok
          end

          bundles_built.([Page1])
          :ok
      end)

      Model.hold()
      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:first_started, first_task_pid}

      request = Task.async(&LiveReload.await_model/0)
      wait_until(fn -> :sys.get_state(pid).model_waiters != [] end)

      # A save holds the model again, for the pass it starts.
      Model.hold()
      send(pid, {:debounced_reload, "second.ex"})
      send(first_task_pid, :continue)
      assert_receive {:second_started, second_task_pid}

      request_pid = request.pid
      assert [{^request_pid, _tag}] = :sys.get_state(pid).model_waiters

      send(second_task_pid, :continue)

      assert Task.await(request) == :ok
      assert Model.current_hold() == nil
    end

    test "a request waiting on the data model waits through a pass that ends before a save's pass",
         %{pid: pid} do
      test_pid = self()
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts ->
          send(test_pid, {:first_started, self()})

          receive do
            :continue -> :ok
          end

          {:error, lines}

        "second.ex", _endpoint, opts ->
          bundles_built = Keyword.fetch!(opts, :bundles_built)
          bundles_built.([Page1])

          :ok
      end)

      Model.hold()
      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:first_started, first_task_pid}

      request = Task.async(&LiveReload.await_model/0)
      wait_until(fn -> :sys.get_state(pid).model_waiters != [] end)

      # A save whose debounce timer is still running when the pass ends.
      Model.hold()
      :sys.replace_state(pid, &%{&1 | timer_ref: make_ref()})

      send(first_task_pid, :continue)
      assert_receive {:compilation_error, ^lines}
      wait_until(fn -> :sys.get_state(pid).pass == nil end)

      request_pid = request.pid
      assert [{^request_pid, _tag}] = :sys.get_state(pid).model_waiters

      send(pid, {:debounced_reload, "second.ex"})

      assert Task.await(request) == :ok
      assert Model.current_hold() == nil
    end

    test "a pass that compiled reports it", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> :ok end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive :compiled
    end

    test "a pass that a compile refused reports the error", %{pid: pid} do
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> {:error, lines} end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:compilation_error, ^lines}
    end

    test "a stream attaching after a pass reported is sent the outcome", %{pid: pid} do
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> {:error, lines} end)

      send(pid, {:debounced_reload, @file_path})
      assert_receive {:compilation_error, ^lines}

      LiveReload.replay_outcome(self())

      assert_receive {:compilation_error, ^lines}
    end

    test "a stream attaching after a pass compiled past an error is sent that it compiled", %{
      pid: pid
    } do
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts -> {:error, lines}
        "second.ex", _endpoint, _opts -> :ok
      end)

      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:compilation_error, ^lines}

      send(pid, {:debounced_reload, "second.ex"})
      assert_receive :compiled

      LiveReload.replay_outcome(self())

      assert_receive :compiled
      refute_received {:compilation_error, _lines}
    end

    # The pass stores the dev database's status as it reloads the database.
    test "a pass that compiled while the dev database isn't in step reports the mismatch", %{
      pid: pid
    } do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Dev, :status}, :mismatch)
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive :database_mismatch
      refute_received :compiled
    end

    test "a stream attaching after a pass reported the mismatch is sent the mismatch", %{
      pid: pid
    } do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Dev, :status}, :out_of_step)
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})
      assert_receive :database_mismatch

      LiveReload.replay_outcome(self())

      assert_receive :database_mismatch
    end

    test "a stream attaching before any pass reported is sent nothing", %{pid: pid} do
      LiveReload.replay_outcome(self())

      # Handled once the state can be read back, so anything sent is in the mailbox by then.
      :sys.get_state(pid)

      refute_received :compiled
      refute_received {:compilation_error, _lines}
    end

    test "a pass that crashes after storing a mismatch broadcasts the mismatch", %{pid: pid} do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Dev, :status}, :mismatch)
        raise "boom"
      end)

      capture_log(fn ->
        send(pid, {:debounced_reload, @file_path})
        wait_until(fn -> :sys.get_state(pid).pass == nil end)
      end)

      assert_received :database_mismatch
      refute_received :compiled
    end

    test "a superseded pass that crashes after storing a mismatch broadcasts nothing", %{
      pid: pid
    } do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      test_pid = self()

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts ->
          :persistent_term.put({Dev, :status}, :mismatch)
          send(test_pid, {:first_started, self()})

          receive do
            :continue -> raise "boom"
          end

        "second.ex", _endpoint, _opts ->
          :persistent_term.put({Dev, :status}, :in_step)
          :ok
      end)

      capture_log(fn ->
        send(pid, {:debounced_reload, "first.ex"})
        assert_receive {:first_started, task_pid}

        send(pid, {:debounced_reload, "second.ex"})
        :sys.get_state(pid)
        send(task_pid, :continue)

        assert_receive :compiled
      end)

      refute_received :database_mismatch
    end

    # The pass the save's debounce holds back reports on the database it reloads.
    test "a pass that crashes after storing a mismatch while a save's debounce runs broadcasts nothing",
         %{pid: pid} do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Dev, :status}, :mismatch)
        send(test_pid, {:started, self()})

        receive do
          :continue -> raise "boom"
        end
      end)

      capture_log(fn ->
        send(pid, {:debounced_reload, @file_path})
        assert_receive {:started, task_pid}

        # As a save during the pass leaves it: a debounce timer running, no pass superseding yet.
        :sys.replace_state(pid, &%{&1 | timer_ref: make_ref()})
        send(task_pid, :continue)

        wait_until(fn -> :sys.get_state(pid).pass == nil end)
      end)

      refute_received :database_mismatch
    end

    # A crashed pass forgot the outcome before it.
    test "a stream attaching after a pass crashed is sent the mismatch", %{pid: pid} do
      on_exit(fn -> :persistent_term.erase({Dev, :status}) end)

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Dev, :status}, :mismatch)
        raise "boom"
      end)

      capture_log(fn ->
        send(pid, {:debounced_reload, @file_path})
        wait_until(fn -> :sys.get_state(pid).pass == nil end)
      end)

      assert_received :database_mismatch

      LiveReload.replay_outcome(self())

      assert_receive :database_mismatch
    end

    test "a stream attaching while a pass runs is sent nothing", %{pid: pid} do
      test_pid = self()
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts ->
          {:error, lines}

        "second.ex", _endpoint, _opts ->
          send(test_pid, {:second_started, self()})

          receive do
            :continue -> :ok
          end

          :ok
      end)

      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:compilation_error, ^lines}

      send(pid, {:debounced_reload, "second.ex"})
      assert_receive {:second_started, task_pid}

      LiveReload.replay_outcome(self())

      # Handled once the state can be read back, so anything sent is in the mailbox by then.
      :sys.get_state(pid)

      refute_received {:compilation_error, _lines}

      send(task_pid, :continue)
      assert_receive :compiled
    end

    test "asks for the pages open in tabs first", %{pid: pid} do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      LiveReload.page_rendered("instance-1", Page2, nil)

      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        next_batch = Keyword.fetch!(opts, :next_batch)
        remaining = MapSet.new([Page1, Page2, Page3])
        batch = next_batch.(remaining, %{})
        send(test_pid, {:batch, batch})
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:batch, [Page2]}
    end

    test "reloads the tabs on the pages a batch built, and no longer counts them pending", %{
      pid: pid
    } do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        next_batch = Keyword.fetch!(opts, :next_batch)
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        remaining = MapSet.new([Page1, Page2, Page3])
        next_batch.(remaining, %{})
        bundles_built.([Page1, Page2])
        send(test_pid, :built)
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reload, [Page1, Page2]}
      assert_receive :built
      assert :sys.get_state(pid).pending == MapSet.new([Page3])
    end

    test "reloads every tab when the chunk bundles were rebuilt", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)
        bundles_built.([:chunks, Page1])
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reload, :all}
    end

    test "reloads every tab when the chunk bundles were rebuilt alone", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)
        bundles_built.([:chunks])
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reload, :all}
    end

    test "reloads every tab when the runtime bundle was rebuilt", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)
        bundles_built.([:runtime, Page1])
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reload, :all}
    end

    test "reloads every tab when the data model bundle was rewritten alone", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)
        bundles_built.([:data_model])
        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered before a batch with the runtime is sent a reload",
         %{
           pid: pid
         } do
      render_document("instance-1")
      build_bundles(pid, [:runtime])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered before a batch with the chunks is sent a reload",
         %{
           pid: pid
         } do
      render_document("instance-1")
      build_bundles(pid, [:chunks])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered before a batch with the data model is sent a reload",
         %{
           pid: pid
         } do
      render_document("instance-1")
      build_bundles(pid, [:data_model])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
    end

    test "a stream of a tab whose document rendered after a batch with the runtime is sent no reload",
         %{pid: pid} do
      build_bundles(pid, [:runtime])
      render_document("instance-1")

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, :all}, 100
    end

    test "a stream of a tab whose document rendered before the cursor digest moved alone is sent no reload",
         %{pid: pid} do
      render_document("instance-1")

      build_bundles(pid, [Page1], fn ->
        :persistent_term.put({Policy, :cursor_digest}, @moved_cursor_digest)
      end)

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, :all}, 100
    end

    test "a stream of a tab whose page rendered before a batch that rebuilt it is sent a reload for it",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      build_pages(pid, [Page1, Page2])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page1]}
    end

    test "a stream of a tab whose page read its versions before a batch that rebuilt it, and was noted after it, is sent a reload for it",
         %{pid: pid} do
      versions = LiveReload.asset_versions()
      build_pages(pid, [Page1])
      LiveReload.page_rendered("instance-1", Page1, versions)
      LiveReload.document_rendered("instance-1", versions)

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page1]}
    end

    test "a stream of a tab that navigated to a page before a batch that rebuilt it is sent a reload for it",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      render_later_page("instance-1", Page2)
      build_pages(pid, [Page2])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page2]}
    end

    test "a stream of a tab that navigated away from a page before a batch that rebuilt it is sent a reload for it",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      render_later_page("instance-1", Page2)
      build_pages(pid, [Page1])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page1]}
    end

    test "a stream of a tab that rendered several pages before batches that rebuilt them is sent one reload for them all",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      render_later_page("instance-1", Page2)
      build_pages(pid, [Page2])
      build_pages(pid, [Page1])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page1, Page2]}
    end

    test "a stream of a tab whose page an earlier batch than the last one rebuilt is sent a reload for it",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      build_pages(pid, [Page1])
      build_pages(pid, [Page2])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page1]}
    end

    test "a stream of a tab shown an error page before a batch that rebuilt the page it asked for is sent a reload for that page",
         %{pid: pid} do
      LiveReload.page_rendered("instance-1", Page1, LiveReload.asset_versions(), Page2)
      build_pages(pid, [Page2])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, [Page2]}
    end

    test "a stream of a tab whose page rendered after a batch that rebuilt it is sent no reload",
         %{
           pid: pid
         } do
      build_pages(pid, [Page1])
      render_first_page("instance-1", Page1)

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, _pages}, 100
    end

    test "a stream of a tab whose page rendered before a batch that rebuilt another page is sent no reload",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      build_pages(pid, [Page2])

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, _pages}, 100
    end

    test "a stream of a tab that navigated to a page after a batch that rebuilt it is sent no reload",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      build_pages(pid, [Page2])
      render_later_page("instance-1", Page2)

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, _pages}, 100
    end

    test "a stream of a tab whose page rendered with no versions is sent no reload for it", %{
      pid: pid
    } do
      LiveReload.page_rendered("instance-1", Page1, nil)
      build_pages(pid, [Page1])

      LiveReload.replay_asset_change(self(), "instance-1")

      refute_receive {:reload, _pages}, 100
    end

    test "a stream of a tab that missed a reload of every tab and a rebuild of its page is sent only the first",
         %{pid: pid} do
      render_first_page("instance-1", Page1)
      build_bundles(pid, [:runtime, Page1])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive {:reload, :all}
      refute_receive {:reload, _pages}, 100
    end

    test "a stream of a tab that missed a CSS change and a rebuild of its page is sent both", %{
      pid: pid
    } do
      render_first_page("instance-1", Page1)
      change_css(pid)
      build_pages(pid, [Page1])

      LiveReload.replay_asset_change(self(), "instance-1")

      assert_receive :css_changed
      assert_receive {:reload, [Page1]}
    end

    test "a pass that built no bundle reloads every tab when the cursor digest moved", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        :persistent_term.put({Policy, :cursor_digest}, @moved_cursor_digest)
        :ok
      end)

      send(pid, {:file_event, self(), {@file_path, [:modified]}})

      assert_receive {:reload, :all}, @debounce_delay + @timer_slack
      assert_receive :compiled
      assert :sys.get_state(pid).cursor_digest == @moved_cursor_digest
    end

    test "reads the cursor digest as it starts", %{pid: pid} do
      assert :sys.get_state(pid).cursor_digest == @cursor_digest
    end

    # A request through Phoenix's code reloader can compile the saved rules before the save's event
    # arrives.
    test "a pass reloads every tab when the cursor digest moved before the save's event", %{
      pid: pid
    } do
      :sys.get_state(pid)
      :persistent_term.put({Policy, :cursor_digest}, @moved_cursor_digest)

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> :ok end)

      send(pid, {:file_event, self(), {@file_path, [:modified]}})

      assert_receive {:reload, :all}, @debounce_delay + @timer_slack
      assert_receive :compiled
      assert :sys.get_state(pid).cursor_digest == @moved_cursor_digest
    end

    test "a pass that built no bundle reloads nothing when the cursor digest stayed", %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts -> :ok end)

      send(pid, {:file_event, self(), {@file_path, [:modified]}})

      assert_receive :compiled, @debounce_delay + @timer_slack
      refute_received {:reload, _pages}
      assert :sys.get_state(pid).cursor_digest == @cursor_digest
    end

    test "the first batch reloads every tab when the cursor digest moved, later batches their pages",
         %{pid: pid} do
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        :persistent_term.put({Policy, :cursor_digest}, @moved_cursor_digest)
        bundles_built.([Page1])
        bundles_built.([Page2])

        :ok
      end)

      send(pid, {:file_event, self(), {@file_path, [:modified]}})

      assert_receive {:reload, :all}, @debounce_delay + @timer_slack
      assert_receive {:reload, [Page2]}
      assert_receive :compiled
      refute_received {:reload, _pages}
    end

    test "a pass reloads nothing when the cursor digest can't be read", %{pid: pid} do
      # A model the digest can't be computed over: the module is no entity type.
      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, _opts ->
        Model.put_facts([String], [], nil)
        :persistent_term.erase({Policy, :cursor_digest})
        :ok
      end)

      :sys.replace_state(pid, &%{&1 | cursor_digest: @cursor_digest})
      send(pid, {:debounced_reload, @file_path})

      assert_receive :compiled
      refute_received {:reload, _pages}
      assert :sys.get_state(pid).cursor_digest == @cursor_digest
    end

    test "reloads the chunk registry with every batch", %{pid: pid} do
      test_pid = self()
      ets_table_name = ChunkRegistryStub.ets_table_name()

      # An entry the dump does not hold is gone once the registry is reloaded from it.
      stale_entry? = fn ->
        ets_table_name
        |> ETS.get_all()
        |> Map.has_key?(:stale_key)
      end

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        ETS.put(ets_table_name, :stale_key, :stale_value)
        bundles_built.([Page1])
        send(test_pid, {:stale_after_first_batch?, stale_entry?.()})

        ETS.put(ets_table_name, :stale_key, :stale_value)
        bundles_built.([Page2])
        send(test_pid, {:stale_after_second_batch?, stale_entry?.()})

        :ok
      end)

      send(pid, {:debounced_reload, @file_path})

      assert_receive {:stale_after_first_batch?, false}
      assert_receive {:stale_after_second_batch?, false}
    end

    test "a save during a pass stops it at its next batch and runs a pass of its own", %{
      pid: pid
    } do
      test_pid = self()

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, opts ->
          send(test_pid, {:first_started, self()})

          receive do
            :continue -> :ok
          end

          next_batch = Keyword.fetch!(opts, :next_batch)
          remaining = MapSet.new([Page1])
          batch = next_batch.(remaining, %{})
          send(test_pid, {:first_batch, batch})
          :ok

        "second.ex", _endpoint, _opts ->
          send(test_pid, :second_started)
          :ok
      end)

      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:first_started, task_pid}

      send(pid, {:debounced_reload, "second.ex"})

      # Handled once the state can be read back, so the save is recorded before the pass goes on.
      :sys.get_state(pid)
      send(task_pid, :continue)

      assert_receive {:first_batch, :stop}
      assert_receive :second_started
    end

    test "a superseded pass reports nothing, the pass that follows does", %{pid: pid} do
      test_pid = self()
      lines = [[%{tone: :banner, text: "** (Hologram.CompileError) boom"}]]

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, opts ->
          send(test_pid, {:first_started, self()})

          receive do
            :continue -> :ok
          end

          next_batch = Keyword.fetch!(opts, :next_batch)
          remaining = MapSet.new([Page1])
          batch = next_batch.(remaining, %{})
          send(test_pid, {:first_batch, batch})

          {:error, lines}

        "second.ex", _endpoint, _opts ->
          :ok
      end)

      send(pid, {:debounced_reload, "first.ex"})
      assert_receive {:first_started, task_pid}

      send(pid, {:debounced_reload, "second.ex"})

      # Handled once the state can be read back, so the save is recorded before the pass goes on.
      :sys.get_state(pid)
      send(task_pid, :continue)

      assert_receive {:first_batch, :stop}

      # The first pass ends before the second starts, so its outcome, had it been broadcast, would
      # be in the mailbox by the time the second one's arrives.
      assert_receive :compiled
      refute_received {:compilation_error, _lines}
    end

    test "a pass that crashes is logged, reports nothing, and the next save runs a pass", %{
      pid: pid
    } do
      test_pid = self()

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, _opts ->
          raise "expected test error"

        "second.ex", _endpoint, _opts ->
          send(test_pid, :second_started)
          :ok
      end)

      log =
        capture_log(fn ->
          send(pid, {:debounced_reload, "first.ex"})
          :sys.get_state(pid)
          wait_until(fn -> :sys.get_state(pid).pass == nil end)
        end)

      assert log =~
               ~r/Hologram: live reload pass failed: an exception was raised:\n\s+\*\* \(RuntimeError\) expected test error/

      refute_received :compiled
      refute_received {:compilation_error, _lines}

      send(pid, {:debounced_reload, "second.ex"})

      assert_receive :second_started
    end

    test "a request for a page that is not pending gets its bundle at once", %{pid: _pid} do
      assert LiveReload.await_page(Page1) == :ok
    end

    test "a request for a pending page waits for its batch, and pulls it to the front", %{
      pid: pid
    } do
      # The open page keeps the first batch to itself, so the other two stay pending.
      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      LiveReload.page_rendered("instance-1", Page1, nil)

      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        next_batch = Keyword.fetch!(opts, :next_batch)
        bundles_built = Keyword.fetch!(opts, :bundles_built)

        first_remaining = MapSet.new([Page1, Page2, Page3])
        first_batch = next_batch.(first_remaining, %{})
        bundles_built.(first_batch)

        send(test_pid, {:waiting, self()})

        receive do
          :continue -> :ok
        end

        second_remaining = MapSet.new([Page2, Page3])
        second_batch = next_batch.(second_remaining, %{})
        send(test_pid, {:second_batch, second_batch})
        bundles_built.(second_batch)

        :ok
      end)

      send(pid, {:debounced_reload, @file_path})
      assert_receive {:waiting, task_pid}

      request = Task.async(fn -> LiveReload.await_page(Page3) end)

      # The request is parked once the scheduler has handled it.
      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, Page3) end)
      assert Task.yield(request, 50) == nil

      send(task_pid, :continue)

      assert_receive {:second_batch, [Page3]}
      assert Task.await(request) == :ok
    end

    test "a request for a page a failed pass left pending starts a pass that builds it", %{
      pid: pid
    } do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      LiveReload.page_rendered("instance-1", Page1, nil)

      test_pid = self()

      expect(LiveReloadMock, :reload, 2, fn
        "first.ex", _endpoint, opts ->
          next_batch = Keyword.fetch!(opts, :next_batch)
          remaining = MapSet.new([Page1, Page2])
          next_batch.(remaining, %{})

          raise "expected test error"

        nil, _endpoint, opts ->
          next_batch = Keyword.fetch!(opts, :next_batch)
          bundles_built = Keyword.fetch!(opts, :bundles_built)

          remaining = MapSet.new([Page1, Page2])
          batch = next_batch.(remaining, %{})
          send(test_pid, {:requested_pass_batch, batch})
          bundles_built.(batch)

          :ok
      end)

      capture_log(fn ->
        send(pid, {:debounced_reload, "first.ex"})
        :sys.get_state(pid)
        wait_until(fn -> :sys.get_state(pid).pass == nil end)
      end)

      assert :sys.get_state(pid).pending == MapSet.new([Page1, Page2])

      assert LiveReload.await_page(Page2) == :ok
      assert_receive {:requested_pass_batch, [Page2]}
    end

    test "a waiting request is answered when the pass ends without its page", %{pid: pid} do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      LiveReload.page_rendered("instance-1", Page1, nil)

      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        next_batch = Keyword.fetch!(opts, :next_batch)
        remaining = MapSet.new([Page1, Page2])
        next_batch.(remaining, %{})

        send(test_pid, {:waiting, self()})

        receive do
          :continue -> :ok
        end

        :ok
      end)

      send(pid, {:debounced_reload, @file_path})
      assert_receive {:waiting, task_pid}

      request = Task.async(fn -> LiveReload.await_page(Page2) end)
      wait_until(fn -> Map.has_key?(:sys.get_state(pid).waiters, Page2) end)

      send(task_pid, :continue)

      assert Task.await(request) == :ok
      assert :sys.get_state(pid).waiters == %{}
    end

    test "a pass that outlives its scheduler does not report to the replacement", %{pid: pid} do
      test_pid = self()

      expect(LiveReloadMock, :reload, fn _file_path, _endpoint, opts ->
        send(test_pid, {:started, self()})

        receive do
          :continue -> :ok
        end

        next_batch = Keyword.fetch!(opts, :next_batch)
        remaining = MapSet.new([Page1])
        reason = catch_exit(next_batch.(remaining, %{}))
        send(test_pid, {:callback_exited, reason})

        :ok
      end)

      send(pid, {:debounced_reload, @file_path})
      assert_receive {:started, task_pid}

      # The scheduler goes away and a replacement takes its name, while the pass runs on.
      stop_supervised!(LiveReload)
      wait_for_process_cleanup(LiveReload)
      replacement_pid = start_supervised!({LiveReload, watch?: false})

      send(task_pid, :continue)

      assert_receive {:callback_exited, {:noproc, _call}}
      assert Process.alive?(replacement_pid)
      assert :sys.get_state(replacement_pid).pending == MapSet.new()
    end
  end
end
