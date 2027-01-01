defmodule Mix.Tasks.Compile.Hologram.SharedPageCodeTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [defined_in_minified?: 5]
  import Mix.Tasks.Compile.Hologram

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.Cache
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.Tracer
  alias Hologram.Reflection
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.LayoutFixture
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.BigHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Describer
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.JSHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.OwnHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Page1
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Page2
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Page3

  @test_dir Path.join([
              Reflection.tmp_dir(),
              "tests",
              "mix",
              "tasks",
              "compile.hologram",
              "shared_page_code"
            ])

  @build_dir Path.join(@test_dir, "build")
  @build_lib_dir Path.join(@test_dir, "build_lib")
  @snapshot_build_dir Path.join(@test_dir, "snapshot_build")
  @snapshot_static_dir Path.join(@test_dir, "snapshot_static")
  @static_dir Path.join(@test_dir, "static")
  @tmp_dir Path.join(@test_dir, "tmp")

  @manifest_path Path.join([@build_lib_dir, "hologram", ".mix", "compile.elixir"])

  @pages [Page1, Page2, Page3]

  # The dependencies that are build tools, test tools or servers, whose modules no page reaches.
  @ignored_apps [
    :bandit,
    :credo,
    :db_connection,
    :dialyxir,
    :doctor,
    :ex_check,
    :ex_unit,
    :httpoison,
    :mix_audit,
    :phoenix,
    :plug,
    :postgrex,
    :sobelow,
    :tesla,
    :thousand_island,
    :wallaby,
    :web_driver_client,
    :websock_adapter
  ]

  # The compiles leave out every fixture but the ones the tests use, which keeps them cheap. A protocol
  # implementation's name holds its protocol's and its type's, so it can name two fixtures.
  @ignored_fixtures [:hologram]
                    |> Reflection.list_candidate_modules()
                    |> Enum.filter(fn module ->
                      [_before | named_fixtures] =
                        module
                        |> inspect()
                        |> String.split("Hologram.Test.Fixtures.")

                      not Enum.all?(
                        named_fixtures,
                        &String.starts_with?(&1 <> ".", [
                          "LayoutFixture.",
                          "Mix.Tasks.Compile.SharedPageCode."
                        ])
                      )
                    end)

  @ignored_modules @ignored_apps
                   |> Reflection.list_candidate_modules()
                   |> Enum.concat(@ignored_fixtures)
                   |> MapSet.new()

  defp build_failing_opts(opts) do
    Keyword.put(opts, :esbuild_bin_path, Path.join(@test_dir, "missing_esbuild"))
  end

  # The digests of the chunks the page's chunk registry entry names.
  defp chunk_digests(page_module), do: chunk_registry_value({:page, page_module})

  defp chunk_js(digest) do
    digest
    |> chunk_path()
    |> File.read!()
  end

  defp chunk_path(digest), do: Path.join(@static_dir, "chunk-#{digest}.js")

  defp chunk_registry_value(key) do
    chunk_registry_plt = PLT.start()

    dump_path = Path.join(@build_dir, Reflection.chunk_registry_plt_dump_file_name())
    PLT.load(chunk_registry_plt, dump_path)

    value = PLT.get!(chunk_registry_plt, key)
    PLT.stop(chunk_registry_plt)

    value
  end

  # How many times the given function is defined by the given scripts, each of which defines it once
  # at most.
  defp count_definitions(scripts, {module, function, arity}) do
    Enum.count(scripts, fn js ->
      Enum.any?(
        [
          "defineErlangFunction",
          "defineErlangFunctionCopy",
          "defineManuallyPortedFunction",
          "definePausableFunction"
        ],
        &defined_in_minified?(js, &1, module, function, arity)
      )
    end)
  end

  defp defines?(js, mfa), do: count_definitions([js], mfa) == 1

  # Compiles the big helper again with one of its texts changed, as an edit and a save do. The beam
  # and its code are put back when the test exits.
  defp edit_big_helper do
    source_path = to_string(BigHelper.module_info(:compile)[:source])
    %{path: beam_path} = remove_beam(BigHelper)

    code =
      source_path
      |> File.read!()
      |> String.replace("no text", "edited text")

    # Code compiled inside the test run carries no debug info unless asked for.
    debug_info? = Code.get_compiler_option(:debug_info)
    Code.put_compiler_option(:debug_info, true)

    try do
      [{BigHelper, new_bytecode}] = Code.compile_string(code, source_path)
      File.write!(beam_path, new_bytecode)
    after
      Code.put_compiler_option(:debug_info, debug_info?)
    end

    reload_beam(BigHelper)
    report_compiled(BigHelper)
  end

  # The digest of the one chunk with the function of the big helper.
  defp find_big_helper_digest do
    [digest] = Enum.filter(list_static_chunk_digests(), &holds_big_helper?(chunk_js(&1)))

    digest
  end

  defp find_big_helper_js, do: chunk_js(find_big_helper_digest())

  # Whether the chunk with the given digest is in the static dir.
  defp chunk_exists?(digest) do
    digest
    |> chunk_path()
    |> File.exists?()
  end

  defp holds_big_helper?(js), do: defines?(js, {BigHelper, :text, 1})

  # The scripts that bring the page its own functions: its bundle and the files with the code it
  # shares.
  defp list_page_scripts(page_module) do
    shared_scripts =
      Enum.map(page_state(page_module).shared_bundle_infos, fn {_key, bundle_info} ->
        File.read!(bundle_info.static_bundle_path)
      end)

    [page_js(page_module) | shared_scripts]
  end

  defp list_static_chunk_digests do
    @static_dir
    |> Path.join("chunk-????????.js")
    |> Path.wildcard()
    |> Enum.map(fn path ->
      path
      |> Path.basename(".js")
      |> String.replace_prefix("chunk-", "")
    end)
  end

  defp list_static_files do
    @static_dir
    |> File.ls!()
    |> Enum.sort()
  end

  defp page_js(page_module) do
    File.read!(page_state(page_module).bundle_info.static_bundle_path)
  end

  defp page_state(page_module), do: PLT.get!(Cache.get().pages_plt, page_module)

  defp reload_beam(module) do
    :code.purge(module)
    :code.delete(module)
    :code.purge(module)
    {:module, ^module} = :code.load_file(module)
  end

  # Deletes the module's beam and its code, as when its source file goes, and returns the beam's path
  # and bytes. They are put back when the test exits.
  defp remove_beam(module) do
    beam_path = :code.which(module)
    bytecode = File.read!(beam_path)
    %File.Stat{mtime: mtime} = File.stat!(beam_path, time: :posix)

    on_exit(fn ->
      File.write!(beam_path, bytecode)
      File.touch!(beam_path, mtime)
      reload_beam(module)
    end)

    File.rm!(beam_path)
    :code.delete(module)
    :code.purge(module)

    %{bytecode: bytecode, path: beam_path}
  end

  # What the compiler tracer records when the module is compiled: the bytes its beam holds.
  defp report_compiled(module) do
    Tracer.trace({:on_module, File.read!(:code.which(module)), :none}, %Macro.Env{module: module})
  end

  defp restore_snapshot do
    clean_dir(@build_dir)
    File.cp_r!(@snapshot_build_dir, @build_dir)

    clean_dir(@static_dir)
    File.cp_r!(@snapshot_static_dir, @static_dir)
  end

  # Runs a compile and returns what each batch reported as built.
  defp run_recording_built(opts) do
    test_pid = self()
    ref = make_ref()

    run(Keyword.put(opts, :bundles_built, &send(test_pid, {ref, &1})))

    receive_built(ref, [])
  end

  defp receive_built(ref, batches) do
    receive do
      {^ref, built} -> receive_built(ref, [built | batches])
    after
      0 -> Enum.reverse(batches)
    end
  end

  setup_all do
    original_hologram_start_flag = System.get_env("HOLOGRAM_START")
    System.put_env("HOLOGRAM_START", "1")
    Application.put_env(:hologram, :share_page_code, true)

    on_exit(fn ->
      Cache.reset()
      Application.delete_env(:hologram, :share_page_code)

      # The compiles leave a data model without the ignored fixtures behind.
      reset_model_caches()
      Lens.reset_cache()

      if original_hologram_start_flag do
        System.put_env("HOLOGRAM_START", original_hologram_start_flag)
      else
        System.delete_env("HOLOGRAM_START")
      end
    end)

    Cache.reset()

    clean_dir(@test_dir)
    File.mkdir!(@build_dir)

    @manifest_path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(@manifest_path, "manifest 1")

    opts = [
      build_dir: @build_dir,
      build_lib_dir: @build_lib_dir,
      component_modules: [LayoutFixture],
      esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
      ignored_modules: @ignored_modules,
      js_dir: Path.join([Reflection.root_dir(), "assets", "js"]),
      legacy_bundles_dir: Path.join([@test_dir, "app_static", "hologram"]),
      page_modules: @pages,
      static_dir: @static_dir,
      tmp_dir: @tmp_dir
    ]

    # One finished compile, which every test starts from.
    run(opts)

    # With it in place a run returns :noop before compiling, and every test here is about a run that
    # compiles.
    @build_dir
    |> Path.join(Reflection.compile_inputs_dump_file_name())
    |> File.rm!()

    clean_dir(@snapshot_build_dir)
    File.cp_r!(@build_dir, @snapshot_build_dir)
    clean_dir(@snapshot_static_dir)
    File.cp_r!(@static_dir, @snapshot_static_dir)

    [opts: opts]
  end

  setup %{opts: opts} do
    Application.put_env(:hologram, :share_page_code, true)
    clean_dir(@tmp_dir)
    restore_snapshot()
    Cache.reset()

    # Loads what the finished compile left, and builds nothing.
    run(opts)

    :ok
  end

  describe "what the files hold" do
    test "a function that two pages share is in one chunk and in no page bundle" do
      digest = find_big_helper_digest()

      refute Enum.any?(@pages, &holds_big_helper?(page_js(&1)))

      assert digest in chunk_digests(Page1)
      assert digest in chunk_digests(Page2)
      refute digest in chunk_digests(Page3)
    end

    test "a function that only one page reaches is in the page's bundle" do
      assert defines?(page_js(Page3), {OwnHelper, :text, 0})
      refute Enum.any?(list_static_chunk_digests(), &(chunk_js(&1) =~ "own helper"))
    end

    test "the functions of protocols and of modules with JS imports stay in the page bundles" do
      for mfa <- [{Describer, :describe, 1}, {JSHelper, :text, 0}] do
        assert defines?(page_js(Page1), mfa)
        assert defines?(page_js(Page2), mfa)
        refute Enum.any?(list_static_chunk_digests(), &defines?(chunk_js(&1), mfa))
      end
    end

    test "a page's protocol dispatcher names the implementations that a shared file holds" do
      for impl <- [Describer.Atom, Describer.Integer] do
        mfa = {impl, :describe, 1}

        assert [digest] =
                 Enum.filter(list_static_chunk_digests(), &defines?(chunk_js(&1), mfa))

        for page_module <- [Page1, Page2] do
          js = page_js(page_module)

          refute defines?(js, mfa)
          assert js =~ ~s'"#{impl}"'
          assert digest in chunk_digests(page_module)
        end
      end
    end

    test "a page's registry entry names the files that hold its functions, and no other shared file" do
      shared_digests_by_page =
        Map.new(@pages, fn page_module ->
          digests =
            Enum.map(page_state(page_module).shared_bundle_infos, fn {_key, bundle_info} ->
              bundle_info.digest
            end)

          {page_module, MapSet.new(digests)}
        end)

      all_shared_digests =
        Enum.reduce(shared_digests_by_page, MapSet.new(), fn {_page_module, digests}, acc ->
          MapSet.union(acc, digests)
        end)

      assert MapSet.size(all_shared_digests) > 0

      for page_module <- @pages do
        named_shared_digests =
          page_module
          |> chunk_digests()
          |> MapSet.new()
          |> MapSet.intersection(all_shared_digests)

        assert named_shared_digests == shared_digests_by_page[page_module]
      end
    end

    test "the build digest in the chunk registry covers the shared files" do
      build_digest =
        @static_dir
        |> Path.join("{chunk,data-model,page,runtime}-*.js")
        |> Path.wildcard()
        |> Enum.map(&%{static_bundle_path: &1})
        |> Compiler.build_digest()

      assert find_big_helper_digest()
             |> chunk_path()
             |> File.exists?()

      assert chunk_registry_value(:build_digest) == build_digest
    end

    test "each function that a page's bundle holds without sharing is in the page's bundle or in one shared file it names",
         %{opts: opts} do
      # Builds the pages again, since only the VM that built a page keeps the list of its functions.
      Cache.put_pending_pages(@pages)
      run(opts)

      scripts_by_page = Map.new(@pages, &{&1, list_page_scripts(&1)})

      Application.put_env(:hologram, :share_page_code, false)
      run(opts)

      for page_module <- @pages do
        unshared_js = page_js(page_module)

        mfas =
          Cache.get().page_mfas_plt
          |> PLT.get!(page_module)
          |> Enum.filter(&defines?(unshared_js, &1))

        assert length(mfas) > 10

        assert Enum.reject(mfas, &(count_definitions(scripts_by_page[page_module], &1) == 1)) ==
                 []
      end
    end
  end

  describe "incremental builds" do
    test "a compile with no edit builds and reports nothing", %{opts: opts} do
      old_files = list_static_files()

      assert run_recording_built(opts) == []
      assert list_static_files() == old_files

      # The first compile in a new VM.
      Cache.reset()

      assert run_recording_built(opts) == []
      assert list_static_files() == old_files
    end

    test "an edit of a shared function rebuilds its file and removes the old one", %{opts: opts} do
      old_digest = find_big_helper_digest()
      old_path = chunk_path(old_digest)
      old_paths = [old_path, old_path <> ".map", Compiler.gzip_path(old_path)]
      assert Enum.all?(old_paths, &File.exists?/1)

      edit_big_helper()
      assert [[:chunks | built_pages]] = run_recording_built(opts)

      assert Enum.sort(built_pages) == @pages
      refute Enum.any?(old_paths, &File.exists?/1)

      new_digest = find_big_helper_digest()

      assert chunk_js(new_digest) =~ "edited text"
      assert new_digest in chunk_digests(Page1)
      assert new_digest in chunk_digests(Page2)
      refute old_digest in chunk_digests(Page1)
    end

    test "a page that goes takes the file only it shared along, and one that comes brings it back",
         %{opts: opts} do
      digest = find_big_helper_digest()

      %{bytecode: bytecode, path: beam_path} = remove_beam(Page2)

      assert [built] = run_recording_built(Keyword.put(opts, :page_modules, [Page1, Page3]))

      assert :chunks in built
      assert List.last(built) == Page2
      refute chunk_exists?(digest)
      assert holds_big_helper?(page_js(Page1))
      refute digest in chunk_digests(Page1)

      File.write!(beam_path, bytecode)
      reload_beam(Page2)
      report_compiled(Page2)

      assert [new_built] = run_recording_built(opts)

      assert :chunks in new_built
      assert Page2 in new_built
      assert find_big_helper_digest() == digest
      refute holds_big_helper?(page_js(Page1))
      assert digest in chunk_digests(Page1)
      assert digest in chunk_digests(Page2)
    end

    test "a missing shared file is built again", %{opts: opts} do
      digest = find_big_helper_digest()

      digest
      |> chunk_path()
      |> File.rm!()

      assert [[:chunks | _pages]] = run_recording_built(opts)
      assert find_big_helper_digest() == digest
    end

    test "stopping builds no shared file and serves the old ones, and the next compile builds them",
         %{opts: opts} do
      old_files = list_static_files()
      digest = find_big_helper_digest()

      edit_big_helper()

      stopping_opts = Keyword.put(opts, :next_batch, fn _remaining_pages, _links -> :stop end)

      assert run_recording_built(stopping_opts) == []
      assert list_static_files() == old_files
      assert digest in chunk_digests(Page1)
      assert digest in chunk_digests(Page2)
      assert Cache.get().pending_pages == MapSet.new(@pages)

      assert [[:chunks | _pages]] = run_recording_built(opts)
      refute chunk_exists?(digest)
      assert find_big_helper_js() =~ "edited text"
      assert Cache.get().pending_pages == MapSet.new()
    end

    test "a batch that asks for one page builds them all, the asked one first", %{opts: opts} do
      edit_big_helper()

      next_batch = fn _remaining_pages, _links -> [Page2] end

      assert opts
             |> Keyword.put(:next_batch, next_batch)
             |> run_recording_built() == [[:chunks, Page2, Page1, Page3]]
    end

    test "a compile that fails while bundling leaves the shared files to the next one", %{
      opts: opts
    } do
      digest = find_big_helper_digest()
      edit_big_helper()

      assert_raise RuntimeError, ~r/executable not found/, fn ->
        opts
        |> build_failing_opts()
        |> run()
      end

      assert chunk_exists?(digest)

      assert [[:chunks | built_pages]] = run_recording_built(opts)

      assert Enum.sort(built_pages) == @pages
      refute chunk_exists?(digest)
      assert find_big_helper_js() =~ "edited text"
    end

    test "with sharing turned off, the pages hold their own functions and no shared file is left",
         %{opts: opts} do
      old_files = list_static_files()
      digest = find_big_helper_digest()

      Application.put_env(:hologram, :share_page_code, false)
      run(opts)

      assert holds_big_helper?(page_js(Page1))
      assert holds_big_helper?(page_js(Page2))
      refute chunk_exists?(digest)
      refute Enum.any?(list_static_chunk_digests(), &holds_big_helper?(chunk_js(&1)))
      assert Enum.all?(@pages, &(page_state(&1).shared_bundle_infos == %{}))

      Application.put_env(:hologram, :share_page_code, true)
      run(opts)

      assert list_static_files() == old_files
    end
  end
end
