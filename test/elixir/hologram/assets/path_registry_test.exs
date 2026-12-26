defmodule Hologram.Assets.PathRegistryTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Assets.PathRegistry
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Assets.PathRegistry, as: AssetPathRegistry
  alias Hologram.Commons.ETS

  use_module_stub :asset_path_registry

  setup :set_mox_global

  setup do
    setup_asset_path_registry(AssetPathRegistryStub, false)
  end

  # Puts the env var back as it was before the test, set or not.
  defp put_hologram_env(env) do
    previous = System.get_env("HOLOGRAM_ENV")

    on_exit(fn ->
      if previous do
        System.put_env("HOLOGRAM_ENV", previous)
      else
        System.delete_env("HOLOGRAM_ENV")
      end
    end)

    System.put_env("HOLOGRAM_ENV", env)
  end

  # Reads the registry as fast as it can until asked what it saw, so a reload that empties the
  # table even briefly is caught rather than stepped over. What it keeps is the DISTINCT answers:
  # the loop turns over thousands of times while a reload runs, and every one of them says the same
  # thing unless something is wrong - which is the only thing the caller asks about.
  defp watch_lookups(report_to, static_path, answers) do
    receive do
      {:report, ^report_to} -> send(report_to, {:answers, answers})
    after
      0 -> watch_lookups(report_to, static_path, MapSet.put(answers, lookup(static_path)))
    end
  end

  defp write_bundle_file(file_name) do
    AssetPathRegistryStub.bundles_dir()
    |> Path.join(file_name)
    |> File.write!("")
  end

  defp write_cache_manifest(json) do
    write_static_file("cache_manifest.json", json)
  end

  defp write_static_file(relative_path, content) do
    file_path = Path.join(AssetPathRegistryStub.static_dir(), relative_path)

    file_path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(file_path, content)
  end

  test "app_static_dir/0" do
    assert app_static_dir() == AssetPathRegistryStub.static_dir()
  end

  test "get_mapping/0", %{mapping: mapping} do
    AssetPathRegistry.start_link([])
    assert get_mapping() == mapping
  end

  describe "handle_call/3" do
    test "get_mapping", %{mapping: mapping} do
      AssetPathRegistry.start_link([])
      process_name = AssetPathRegistryStub.process_name()

      assert GenServer.call(process_name, :get_mapping) == mapping
    end
  end

  describe "init/1" do
    test "fills the ETS table with the mapping of the static dir", %{mapping: mapping} do
      ets_table_name = AssetPathRegistryStub.ets_table_name()

      assert init(nil) == {:ok, nil}
      assert ets_table_exists?(ets_table_name)
      assert ETS.get_all(ets_table_name) == mapping
    end

    test "picks the plain file over a copy that no longer holds its content in dev and test" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css",
        "old content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
      assert lookup("test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css") == :error
    end

    test "picks a copy that holds the content of the file at its key in dev and test" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "picks the copy that holds the content of the file at its key over a stale one that sorts after it in dev and test" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      write_static_file(
        "test_dir_3/test_file_12-ffffffffffffffffffffffffffffffff.css",
        "old content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "serves each copy under its own name when nothing is at its key in dev and test" do
      write_static_file(
        "test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css",
        "old content"
      )

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == :error

      assert lookup("test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css") ==
               {:ok, "/test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css"}

      assert lookup("test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "picks the plain file over a copy that holds its content at the root of the static dir in dev" do
      put_hologram_env("dev")

      write_static_file("test_file_12.css", "new content")
      write_static_file("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")

      init(nil)

      assert lookup("test_file_12.css") == {:ok, "/test_file_12.css"}
      assert lookup("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") == :error
    end

    test "picks a copy that holds the content of the file at its key in a folder in dev" do
      put_hologram_env("dev")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "picks a copy that holds the content of the file at its key at the root of the static dir in test" do
      write_static_file("test_file_12.css", "new content")
      write_static_file("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")

      init(nil)

      assert lookup("test_file_12.css") ==
               {:ok, "/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "picks a copy of a file with no extension that holds its content in a folder in dev" do
      put_hologram_env("dev")

      write_static_file("test_dir_3/LICENSE", "new content")
      write_static_file("test_dir_3/LICENSE-96c15c2bb2921193bf290df8cd85e2ba", "new content")

      init(nil)

      assert lookup("test_dir_3/LICENSE") ==
               {:ok, "/test_dir_3/LICENSE-96c15c2bb2921193bf290df8cd85e2ba"}
    end

    test "picks the copy the cache manifest names as the latest outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css",
        "old content"
      )

      write_static_file(
        "test_dir_3/test_file_12-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.css",
        "older content"
      )

      write_cache_manifest(~S"""
      {"latest": {"test_dir_3/test_file_12.css": "test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}}
      """)

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}
    end

    test "picks the copy the cache manifest names as the latest at the root of the static dir outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_file_12.css", "new content")
      write_static_file("test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css", "old content")
      write_static_file("test_file_12-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.css", "older content")

      write_cache_manifest(~S"""
      {"latest": {"test_file_12.css": "test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}}
      """)

      init(nil)

      assert lookup("test_file_12.css") ==
               {:ok, "/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}

      assert root_copy?("test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css")
      refute root_copy?("test_file_12-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.css")
    end

    test "picks the copy the cache manifest names as the latest when nothing is at its key outside dev and test" do
      put_hologram_env("prod")

      write_static_file(
        "test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css",
        "old content"
      )

      write_cache_manifest(~S"""
      {"latest": {"test_dir_3/test_file_12.css": "test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}}
      """)

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}
    end

    test "picks the copy of a file with no extension outside dev and test" do
      put_hologram_env("prod")

      write_static_file("LICENSE", "new content")
      write_static_file("LICENSE-96c15c2bb2921193bf290df8cd85e2ba", "new content")

      write_cache_manifest(~S"""
      {"latest": {"LICENSE": "LICENSE-96c15c2bb2921193bf290df8cd85e2ba"}}
      """)

      init(nil)

      assert lookup("LICENSE") == {:ok, "/LICENSE-96c15c2bb2921193bf290df8cd85e2ba"}
      assert lookup("LICENSE-96c15c2bb2921193bf290df8cd85e2ba") == :error
    end

    test "picks the plain file when the cache manifest names no copy for it outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      write_cache_manifest(~S({"latest": {}}))

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
      assert lookup("test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") == :error
    end

    test "picks the plain file when there is no cache manifest outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
    end

    test "picks the plain file when the cache manifest isn't valid JSON outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      write_cache_manifest("{")

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
    end

    test "picks the plain file when the cache manifest has no latest map outside dev and test" do
      put_hologram_env("prod")

      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      write_cache_manifest(~S({"version": 1}))

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
    end

    test "serves each copy under its own name when the cache manifest names none and nothing is at its key outside dev and test" do
      put_hologram_env("prod")

      write_static_file(
        "test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css",
        "old content"
      )

      write_cache_manifest(~S({"latest": {}}))

      init(nil)

      assert lookup("test_dir_3/test_file_12.css") == :error

      assert lookup("test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css") ==
               {:ok, "/test_dir_3/test_file_12-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.css"}
    end

    # The hologram dir in the app's static dir is where the bundles went before they moved to the
    # bundles dir, which every build env shared, so its files can be another env's.
    test "leaves out the files of the hologram dir in the app's static dir", %{mapping: mapping} do
      write_static_file("hologram/runtime-ZZZZZZZZ.js", "")
      write_static_file("hologram/runtime-ZZZZZZZZ-d41d8cd98f00b204e9800998ecf8427e.js", "")
      write_static_file("hologram/test_file_9.css", "")

      init(nil)

      assert lookup("hologram/runtime.js") == {:ok, "/hologram/runtime-AAAAAAAA.js"}
      assert ETS.get_all(AssetPathRegistryStub.ets_table_name()) == mapping
    end

    test "leaves out the gzip copy of the runtime bundle", %{mapping: mapping} do
      write_bundle_file("runtime-AAAAAAAA.js.gz")

      init(nil)

      assert ETS.get_all(AssetPathRegistryStub.ets_table_name()) == mapping
    end

    test "maps a file of the bundles dir with no hash in its name under its own name" do
      write_bundle_file("test_file_9.css")

      init(nil)

      assert lookup("hologram/test_file_9.css") == {:ok, "/hologram/test_file_9.css"}
    end

    test "maps a bundle as in dev and test outside them" do
      put_hologram_env("prod")

      init(nil)

      assert lookup("hologram/runtime.js") == {:ok, "/hologram/runtime-AAAAAAAA.js"}
    end
  end

  describe "lookup/2" do
    setup do
      AssetPathRegistry.start_link([])
      :ok
    end

    test "asset exists, has digest suffix" do
      assert lookup("test_dir_1/test_dir_2/test_file_1.css") ==
               {:ok, "/test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css"}
    end

    test "asset exists, has esbuild content hash suffix, in bundles dir" do
      assert lookup("hologram/runtime.js") == {:ok, "/hologram/runtime-AAAAAAAA.js"}
    end

    test "asset exists, has esbuild content hash-like suffix, outside the bundles dir" do
      assert lookup("test_dir_3/test_file_11-DOWNLOAD.css") ==
               {:ok, "/test_dir_3/test_file_11-DOWNLOAD.css"}

      assert lookup("test_dir_3/test_file_11.css") == :error
    end

    test "asset exists, doesn't have digest suffix" do
      assert lookup("test_dir_3/test_file_10.css") ==
               {:ok, "/test_dir_3/test_file_10.css"}
    end

    test "asset doesn't exist" do
      assert lookup("invalid_file.css") == :error
    end

    test "chunk bundle named by esbuild" do
      assert lookup("hologram/chunk.js") == :error
      assert lookup("hologram/chunk-DDDDDDDD.js") == :error
    end

    test "page bundle named by esbuild" do
      assert lookup("hologram/page-Elixir.MyPage1.js") == :error
      assert lookup("hologram/page-Elixir.MyPage1-BBBBBBBB.js") == :error
    end
  end

  test "register/2" do
    AssetPathRegistry.start_link([])
    AssetPathRegistry.register("my_static_path", "/my_asset_path")

    assert lookup("my_static_path") == {:ok, "/my_asset_path"}
  end

  describe "reload/0" do
    setup do
      AssetPathRegistry.start_link([])
      :ok
    end

    test "replaces a stale value of a bundle", %{mapping: mapping} do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, "hologram/runtime.js", "/stale")

      reload()

      assert ETS.get_all(ets_table_name) == mapping
    end

    test "picks up a new runtime bundle" do
      bundles_dir = AssetPathRegistryStub.bundles_dir()
      File.rm!(bundles_dir <> "/runtime-AAAAAAAA.js")
      write_bundle_file("runtime-EEEEEEEE.js")

      reload()

      assert lookup("hologram/runtime.js") == {:ok, "/hologram/runtime-EEEEEEEE.js"}
    end

    test "leaves a key that isn't a static path alone" do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, :dummy_key, :dummy_value)

      reload()

      assert ETS.get(ets_table_name, :dummy_key) == {:ok, :dummy_value}
    end

    test "leaves out the files of the hologram dir in the app's static dir", %{mapping: mapping} do
      write_static_file("hologram/runtime-ZZZZZZZZ.js", "")

      reload()

      assert ETS.get_all(AssetPathRegistryStub.ets_table_name()) == mapping
    end

    test "leaves the entries of the app's assets alone" do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, "test_dir_3/test_file_10.css", "/kept")
      write_static_file("test_dir_3/test_file_12.css", "new content")

      reload()

      assert lookup("test_dir_3/test_file_10.css") == {:ok, "/kept"}
      assert lookup("test_dir_3/test_file_12.css") == :error
    end

    test "removes a bundle key the bundles dir no longer holds", %{mapping: mapping} do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, "hologram/stale.js", "/hologram/stale-EEEEEEEE.js")

      reload()

      assert ETS.get_all(ets_table_name) == mapping
    end

    # A reload that empties the bundle entries first leaves every bundle unresolvable for as long as
    # the walk of the bundles dir takes - so a page rendered in that window would be served links to
    # bundles the registry says do not exist.
    test "never answers with nothing for a bundle it holds", %{mapping: mapping} do
      static_path = "hologram/runtime.js"
      asset_path = mapping[static_path]

      test_pid = self()
      reader = spawn_link(fn -> watch_lookups(test_pid, static_path, MapSet.new()) end)

      Enum.each(1..50, fn _round -> reload() end)

      send(reader, {:report, self()})
      assert_receive {:answers, answers}

      assert answers == MapSet.new([{:ok, asset_path}])
    end
  end

  describe "root_copy?/1" do
    setup do
      write_static_file("test_file_12.css", "new content")
      write_static_file("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")
      write_static_file("test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css", "old content")
      write_static_file("test_file_13-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")

      AssetPathRegistry.start_link([])

      :ok
    end

    test "copy the key of a root file maps to" do
      assert root_copy?("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css")
    end

    test "copy of a root file with no extension" do
      write_static_file("LICENSE", "new content")
      write_static_file("LICENSE-96c15c2bb2921193bf290df8cd85e2ba", "new content")
      AssetPathRegistry.update([""])

      assert root_copy?("LICENSE-96c15c2bb2921193bf290df8cd85e2ba")
    end

    test "copy in a folder" do
      file_path = "test_dir_1/test_dir_2/test_file_1-d41d8cd98f00b204e9800998ecf8427e.css"

      assert lookup("test_dir_1/test_dir_2/test_file_1.css") == {:ok, "/" <> file_path}
      refute root_copy?(file_path)
    end

    test "plain root file" do
      refute root_copy?("test_file_12.css")
    end

    test "copy that no longer holds the content of the file at its key" do
      refute root_copy?("test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css")
    end

    test "copy with nothing at its key" do
      file_name = "test_file_13-96c15c2bb2921193bf290df8cd85e2ba.css"

      assert lookup(file_name) == {:ok, "/" <> file_name}
      refute root_copy?(file_name)
    end

    test "name that isn't in the static dir" do
      refute root_copy?("test_file_14-96c15c2bb2921193bf290df8cd85e2ba.css")
    end
  end

  describe "update/1" do
    setup do
      AssetPathRegistry.start_link([])
      :ok
    end

    test "drops a copy that no longer holds the content of the changed file at its key" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      update(["test_dir_3/test_file_12.css"])

      write_static_file("test_dir_3/test_file_12.css", "old content")
      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
    end

    test "picks up a new copy that holds the content of the file at its key" do
      write_static_file("test_dir_3/test_file_12.css", "new content")
      update(["test_dir_3/test_file_12.css"])

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      update(["test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"])

      assert lookup("test_dir_3/test_file_12.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "keeps the plain file at the root of the static dir when a copy that holds its content appears in dev" do
      put_hologram_env("dev")

      write_static_file("test_file_12.css", "new content")
      update(["test_file_12.css"])

      write_static_file("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css", "new content")
      update(["test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"])

      assert lookup("test_file_12.css") == {:ok, "/test_file_12.css"}
      assert lookup("test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") == :error
    end

    test "adds a new file" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
    end

    test "removes the key of a deleted file" do
      File.rm!(AssetPathRegistryStub.static_dir() <> "/test_dir_3/test_file_10.css")

      update(["test_dir_3/test_file_10.css"])

      assert lookup("test_dir_3/test_file_10.css") == :error
    end

    test "serves each copy under its own name once the file at its key is deleted" do
      write_static_file("test_dir_3/test_file_12.css", "new content")

      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      update(["test_dir_3/test_file_12.css"])

      File.rm!(AssetPathRegistryStub.static_dir() <> "/test_dir_3/test_file_12.css")
      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_12.css") == :error

      assert lookup("test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") ==
               {:ok, "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"}
    end

    test "removes the key of a copy served under its own name once it is deleted" do
      write_static_file(
        "test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css",
        "new content"
      )

      update(["test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"])

      File.rm!(
        AssetPathRegistryStub.static_dir() <>
          "/test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"
      )

      update(["test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css"])

      assert lookup("test_dir_3/test_file_12-96c15c2bb2921193bf290df8cd85e2ba.css") == :error
    end

    test "drops the copies served under their own names once a file is at their key again" do
      write_static_file(
        "test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css",
        "old content"
      )

      update(["test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css"])

      write_static_file("test_dir_3/test_file_12.css", "new content")
      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_12.css") == {:ok, "/test_dir_3/test_file_12.css"}
      assert lookup("test_dir_3/test_file_12-0f5f13cf0b14c88bd431ef163b63d68d.css") == :error
    end

    test "removes the keys of the files in a deleted dir", %{mapping: mapping} do
      File.rm_rf!(AssetPathRegistryStub.static_dir() <> "/test_dir_3")

      update(["test_dir_3"])

      test_dir_3_keys =
        mapping
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "test_dir_3/"))

      assert ETS.get_all(AssetPathRegistryStub.ets_table_name()) ==
               Map.drop(mapping, test_dir_3_keys)
    end

    test "rebuilds every entry outside the bundles for the static dir itself" do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, "test_dir_3/test_file_10.css", "/stale")
      ETS.put(ets_table_name, "hologram/runtime.js", "/kept")
      write_static_file("test_dir_4/test_file_12.css", "new content")

      update([""])

      assert lookup("test_dir_3/test_file_10.css") == {:ok, "/test_dir_3/test_file_10.css"}
      assert lookup("test_dir_4/test_file_12.css") == {:ok, "/test_dir_4/test_file_12.css"}
      assert lookup("hologram/runtime.js") == {:ok, "/kept"}
    end

    test "leaves out a link to nothing" do
      File.ln_s!(
        "missing.css",
        AssetPathRegistryStub.static_dir() <> "/test_dir_3/test_file_12.css"
      )

      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_12.css") == :error
    end

    test "adds the files of a new dir" do
      write_static_file("test_dir_4/test_file_12.css", "new content")

      update(["test_dir_4"])

      assert lookup("test_dir_4/test_file_12.css") == {:ok, "/test_dir_4/test_file_12.css"}
    end

    test "leaves the entries of unchanged files alone" do
      ets_table_name = AssetPathRegistryStub.ets_table_name()
      ETS.put(ets_table_name, "test_dir_3/test_file_10.css", "/kept")
      write_static_file("test_dir_3/test_file_12.css", "new content")

      update(["test_dir_3/test_file_12.css"])

      assert lookup("test_dir_3/test_file_10.css") == {:ok, "/kept"}
    end
  end

  test "start_link/1" do
    assert {:ok, pid} = AssetPathRegistry.start_link([])
    assert is_pid(pid)
    assert process_name_registered?(AssetPathRegistryStub.process_name())
    assert ets_table_exists?(AssetPathRegistryStub.ets_table_name())
  end
end
