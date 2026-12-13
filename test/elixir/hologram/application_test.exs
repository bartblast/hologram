defmodule Hologram.ApplicationTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Application
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Reflection
  alias Hologram.Sync.FinalSeq

  use_module_stub :asset_manifest_cache
  use_module_stub :asset_path_registry
  use_module_stub :chunk_registry
  use_module_stub :page_digest_registry
  use_module_stub :page_module_resolver
  use_module_stub :sync_page_types
  use_module_stub :query_cache

  setup :set_mox_global

  setup do
    original_hologram_start_flag = System.get_env("HOLOGRAM_START")

    setup_asset_path_registry(AssetPathRegistryStub, false)
    setup_asset_manifest_cache(AssetManifestCacheStub, false)

    setup_chunk_registry(ChunkRegistryStub, false)

    setup_page_digest_registry(PageDigestRegistryStub, false)

    setup_page_module_resolver(PageModuleResolverStub, false)

    setup_sync_page_types(SyncPageTypesStub, false)

    setup_query_cache(QueryCacheStub, false)

    # The supervisor-started cache reads its dump from its own process - an empty one keeps this
    # test off both the database and every component's queries.
    dump_query_cache(QueryCacheStub)

    on_exit(fn ->
      if original_hologram_start_flag do
        System.put_env("HOLOGRAM_START", original_hologram_start_flag)
      else
        System.delete_env("HOLOGRAM_START")
      end
    end)
  end

  describe "start/2" do
    test "starts full supervisor when HOLOGRAM_START is set" do
      System.put_env("HOLOGRAM_START", "1")

      assert {:ok, pid} = start(:my_app, :temporary)
      assert is_pid(pid)

      children = Supervisor.which_children(pid)
      child_modules = Enum.map(children, fn {module, _pid, _type, _modules} -> module end)

      # The entity fixture modules activate the database unit (test env declares entities).
      # Inside it, the database child yields to the suite-wide gateway instance (database
      # singleton semantics), so nothing here disturbs concurrent database tests.
      assert Hologram.DB.Supervisor in child_modules

      # Beside the database unit rather than inside it, so a restart storm there keeps the marks.
      assert Hologram.Auth.SpawnMark in child_modules

      assert Hologram.Assets.ChunkRegistry in child_modules
      assert Hologram.Assets.PageDigestRegistry in child_modules
      assert Hologram.Assets.PathRegistry in child_modules
      assert Hologram.Assets.ManifestCache in child_modules
      assert Hologram.Realtime.SubscriptionRegistry in child_modules
      assert Hologram.Router.PageModuleResolver in child_modules
      assert Hologram.Sync.PageTypes in child_modules

      # Stop the app tree deterministically - link teardown is asynchronous and would race
      # the gateway restart and the other test's supervisor start.
      :ok = Supervisor.stop(pid)
    end

    # In dev the database runs schema reconciliation at boot, so this test needs the suite's
    # database gateway running, which the database unit then yields to.
    @tag :database
    test "starts the dev supervisor without live reload when no Mix project is loaded" do
      original_hologram_env = System.get_env("HOLOGRAM_ENV")

      # The dev app's dispatcher publishes a final seq and the digest of the sync tokens for the
      # default instance, which the app's stop leaves behind for the tests after this one. The cell
      # is put back whole, so the run it names and the count it was vouched at stay too.
      published_before = :persistent_term.get({FinalSeq, :published}, nil)

      on_exit(fn ->
        if original_hologram_env do
          System.put_env("HOLOGRAM_ENV", original_hologram_env)
        else
          System.delete_env("HOLOGRAM_ENV")
        end

        if published_before do
          :persistent_term.put({FinalSeq, :published}, published_before)
        else
          :persistent_term.erase({FinalSeq, :published})
        end
      end)

      # A release built as dev, run the way its error message advises.
      System.put_env("HOLOGRAM_ENV", "dev")
      System.put_env("HOLOGRAM_START", "1")

      # Without a Mix project, Hologram finds the app it serves among the loaded apps that depend
      # on it, the way a release does.
      app_spec =
        {:application, :hologram_application_test_app,
         [description: ~c"", vsn: ~c"0.0.0", modules: [], applications: [:hologram]]}

      :ok = :application.load(app_spec)

      # A failed start would exit this process before the project goes back on the stack.
      Process.flag(:trap_exit, true)
      project = Mix.Project.pop()

      result =
        try do
          start(:my_app, :temporary)
        after
          Mix.ProjectStack.push(project.name, project.config, project.file)
          :application.unload(:hologram_application_test_app)
          Process.flag(:trap_exit, false)
        end

      assert {:ok, pid} = result

      children = Supervisor.which_children(pid)
      child_modules = Enum.map(children, fn {module, _pid, _type, _modules} -> module end)

      assert Hologram.Router.PageModuleResolver in child_modules
      refute Hologram.LiveReload in child_modules
      refute Hologram.LiveReload.TaskSupervisor in child_modules

      :ok = Supervisor.stop(pid)
    end

    test "drops the handle of a tracer an earlier start ran when it runs none" do
      System.delete_env("HOLOGRAM_START")

      session_key = {Hologram.Auth.SpawnMark, :trace_session}
      session = :persistent_term.get(session_key)
      tracer = Process.whereis(Hologram.Auth.SpawnMark)

      # The way a stopped app leaves it: no tracer runs, and the handle of the one it ran is there.
      Process.unregister(Hologram.Auth.SpawnMark)

      on_exit(fn ->
        Process.register(tracer, Hologram.Auth.SpawnMark)
        :persistent_term.put(session_key, session)
      end)

      stopped_tracer = spawn(fn -> Process.sleep(:infinity) end)
      :persistent_term.put(session_key, :trace.session_create(__MODULE__, stopped_tracer, []))
      Process.exit(stopped_tracer, :kill)

      assert {:ok, pid} = start(:my_app, :temporary)
      assert :persistent_term.get(session_key, nil) == nil

      :ok = Supervisor.stop(pid)
    end

    test "starts empty supervisor when HOLOGRAM_START is not set" do
      System.delete_env("HOLOGRAM_START")

      assert {:ok, pid} = start(:my_app, :temporary)
      assert is_pid(pid)

      children = Supervisor.which_children(pid)
      assert children == []

      # Stop the app tree deterministically - link teardown is asynchronous and would race
      # the other test's supervisor start.
      :ok = Supervisor.stop(pid)
    end

    test "fails on a malformed content security policy config" do
      System.put_env("HOLOGRAM_START", "1")

      put_hologram_config(:content_security_policy, img_srcc: [:self])

      assert_error ArgumentError,
                   "config :hologram, :content_security_policy names an unknown directive: :img_srcc",
                   fn -> start(:my_app, :temporary) end
    end

    test "leaves a malformed content security policy config alone when Hologram is disabled" do
      System.delete_env("HOLOGRAM_START")

      put_hologram_config(:content_security_policy, img_srcc: [:self])

      assert {:ok, _pid} = start(:my_app, :temporary)
    end

    test "fails when the compiled write batch limit differs from the server's" do
      System.put_env("HOLOGRAM_START", "1")

      put_app_env(:sync, max_write_batch_size: 1_000_000)
      put_write_batch_limit_record("8000000")

      assert_raise RuntimeError,
                   "The browser's write batch limit was compiled as 8000000 bytes, but the server's is 1000000 bytes. Set max_write_batch_size under the :sync config in config/config.exs, not config/runtime.exs, so that both use the same value.",
                   fn -> start(:my_app, :temporary) end
    end

    test "leaves a differing compiled write batch limit alone when Hologram is disabled" do
      System.delete_env("HOLOGRAM_START")

      put_app_env(:sync, max_write_batch_size: 1_000_000)
      put_write_batch_limit_record("8000000")

      assert {:ok, pid} = start(:my_app, :temporary)

      :ok = Supervisor.stop(pid)
    end
  end

  # Puts the record of the compiled write batch limit where the app's start reads it, and puts back
  # the one a compile left there, if any, after the test.
  defp put_write_batch_limit_record(content) do
    path = Path.join(Reflection.build_dir(), Reflection.max_write_batch_size_file_name())
    previous = File.read(path)

    on_exit(fn ->
      case previous do
        {:ok, previous_content} -> File.write!(path, previous_content)
        {:error, _reason} -> File.rm(path)
      end
    end)

    File.write!(path, content)
  end
end
