defmodule Hologram.Compiler.CompileInputsTest do
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.CompileInputs

  alias Hologram.Commons.SerializationUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @test_dir Path.join([Reflection.tmp_dir(), "tests", "compiler", "compile_inputs"])

  @build_lib_dir Path.join(@test_dir, "build_lib")
  @js_dir Path.join(@test_dir, "js")
  @manifest_path Path.join([@build_lib_dir, "hologram", ".mix", "compile.elixir"])
  @static_dir Path.join(@test_dir, "static")

  @lib_js_dir Path.join([Reflection.root_dir(), "assets", "js"])

  @imported_js_path Path.join(@test_dir, "imported.mjs")
  @manifest_dir Path.dirname(@manifest_path)
  @static_file_path Path.join(@static_dir, "page-Module1-ABC.js")

  @versioned_app :compile_inputs_test_versioned_app

  setup_all do
    clean_dir(@test_dir)
    File.mkdir_p!(@manifest_dir)
    File.mkdir_p!(@static_dir)

    File.cp_r!(@lib_js_dir, @js_dir)

    File.write!(@imported_js_path, "export const a = 1;\n")
    File.write!(@manifest_path, "manifest 1")

    for file_name <- ["page-Module2-DEF.js", "page-Module1-ABC.js"] do
      @static_dir
      |> Path.join(file_name)
      |> File.write!("")
    end

    opts = [
      build_lib_dir: @build_lib_dir,
      js_dir: @js_dir,
      static_dir: @static_dir
    ]

    [opts: opts]
  end

  # A manifest of the given version, with the fields of an Elixir 1.20 one.
  defp build_manifest(version) do
    modules = %{Module1 => {:module, :protocol, 1}, Module2 => {:module, {:impl, Module1}, 1}}
    sources = Map.new(1..50, &{"lib/module_#{&1}.ex", {:source, &1}})

    {version, modules, sources, %{}, [], "cache_key", "/my_app", %{local: []}, 1, 2,
     {%{Module1 => 1}, %{Module2 => Module1}}}
  end

  # The BEAM of an Elixir module with an Erlang name that builds a struct of the given type, with debug
  # info, which code compiled inside the test run carries only when asked for.
  defp compile_struct_builder(module, type) do
    [{^module, binary}] =
      Code.compile_string("""
      defmodule #{inspect(module)} do
        @compile :debug_info

        def build, do: %#{inspect(type)}{}
      end
      """)

    # Compiling loads the module, which the tests find by its BEAM file instead.
    unload(module)

    binary
  end

  # Compiles an entity type with a server-only attribute, replacing an earlier version of the type. The
  # compiler warns about the redefinition.
  defp compile_entity_type(type, token_default) do
    source = """
    defmodule #{inspect(type)} do
      use Hologram.Entity

      attribute :token, :string, default: "#{token_default}", server_only: true
    end
    """

    {[{^type, _binary}], _diagnostics} =
      Code.with_diagnostics(fn -> Code.compile_string(source) end)

    on_exit(fn -> unload(type) end)
  end

  # The digest of the given manifest, a term or the bytes of its file, written to the dir over an earlier
  # one.
  defp digest_manifest(content, dir) when is_binary(content) do
    path = Path.join([dir, "hologram", ".mix", "compile.elixir"])

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, content)
    [{:hologram, digest}] = list_manifest_digests(dir)

    digest
  end

  defp digest_manifest(manifest, dir) do
    manifest
    |> SerializationUtils.serialize()
    |> digest_manifest(dir)
  end

  # What the record holds of the module.
  defp erlang_digest(module) do
    module
    |> CompiledErlang.info(Path.join(@js_dir, "erlang"))
    |> Map.take([:beam_md5, :beam_stamp, :digest, :named_types])
  end

  # Loads @versioned_app with the given version, in place of an earlier one.
  defp load_versioned_app(vsn) do
    :application.unload(@versioned_app)
    :ok = :application.load({:application, @versioned_app, [vsn: vsn]})
  end

  defp unload(module) do
    :code.purge(module)
    :code.delete(module)
  end

  # Writes the BEAM to the dir, over an earlier one, and puts the dir on the code path.
  defp write_beam(binary, module, dir) do
    dir
    |> Path.join("#{module}.beam")
    |> File.write!(binary)

    path = String.to_charlist(dir)
    true = :code.add_patha(path)
    on_exit(fn -> :code.del_path(path) end)
  end

  describe "build/1" do
    test "digests the manifests", %{opts: opts} do
      assert build(opts).manifests == list_manifest_digests(@build_lib_dir)
    end

    test "lists no static file when the static dir is missing", %{opts: opts} do
      missing_static_dir = Path.join(@test_dir, "missing")
      missing_static_dir_opts = Keyword.put(opts, :static_dir, missing_static_dir)

      assert build(missing_static_dir_opts).static_files == []
    end

    test "lists the static files in name order", %{opts: opts} do
      assert build(opts).static_files == ["page-Module1-ABC.js", "page-Module2-DEF.js"]
    end

    test "names the bundle inputs that need no module", %{opts: opts} do
      assert build(opts).bundle_inputs == Compiler.build_bundle_inputs(opts)
    end

    test "names the client config", %{opts: opts} do
      assert build(opts).client_config == Compiler.client_config()
    end

    test "names the given own applications in name order", %{opts: opts} do
      own_apps_opts = Keyword.put(opts, :own_apps, [:my_app_2, :my_app_1])

      assert build(own_apps_opts).own_apps == [:my_app_1, :my_app_2]
    end

    test "names the project's own applications when none are given", %{opts: opts} do
      assert build(opts).own_apps == Enum.sort(Reflection.list_own_apps())
    end
  end

  describe "dump/2 and load/1" do
    # The entries of a version 2 record have no MD5 and no stamp of the BEAM file.
    test "a record of another version is not loaded", %{opts: opts} do
      path = Path.join(@test_dir, "other_version.bin")

      record =
        opts
        |> build()
        |> Map.put(:app_versions, [])
        |> Map.put(:erlang_digests, %{lists: %{digest: "my_digest", named_types: []}})
        |> Map.put(:js_inputs, [])

      File.write!(path, SerializationUtils.serialize({2, record}))

      assert load(path) == nil
    end

    test "no record" do
      assert load(Path.join(@test_dir, "none.bin")) == nil
    end

    test "round trip", %{opts: opts} do
      path = Path.join(@test_dir, "round_trip.bin")

      record =
        opts
        |> build()
        |> Map.put(:app_versions, my_app_1: ~c"1.0.0", my_app_2: "1.0.0")
        |> Map.put(:erlang_digests, %{
          lists: %{
            beam_md5: "my_beam_md5",
            beam_stamp: {1, 2, 3, 4},
            digest: "my_digest",
            named_types: [Module1]
          },
          my_module: %{beam_md5: nil, beam_stamp: nil, digest: {:missing, []}, named_types: []}
        })
        |> Map.put(:js_inputs, [{"/app/assets/js/hooks.mjs", {:digest, 123}}])

      dump(record, path)

      assert load(path) == record
    end
  end

  describe "list_manifest_digests/1" do
    test "digests the manifest of every loaded application that has one" do
      assert list_manifest_digests(@build_lib_dir) == [{:hologram, :erlang.phash2("manifest 1")}]
    end

    test "no manifest" do
      assert list_manifest_digests(Path.join(@test_dir, "missing")) == []
    end

    @tag :tmp_dir
    test "the same digest for a manifest written in another way", %{tmp_dir: tmp_dir} do
      manifest = build_manifest(35)
      compressed = :erlang.term_to_binary(manifest, [:compressed])
      uncompressed = :erlang.term_to_binary(manifest)
      assert uncompressed != compressed

      assert digest_manifest(uncompressed, tmp_dir) == digest_manifest(compressed, tmp_dir)
    end

    @tag :tmp_dir
    test "the same digest for Elixir 1.20 manifests that differ only in the last field", %{
      tmp_dir: tmp_dir
    } do
      manifest = build_manifest(35)
      other_manifest = put_elem(manifest, 10, {%{}, %{}})

      assert digest_manifest(other_manifest, tmp_dir) == digest_manifest(manifest, tmp_dir)
    end

    @tag :tmp_dir
    test "another digest when another field of an Elixir 1.20 manifest differs", %{
      tmp_dir: tmp_dir
    } do
      manifest = build_manifest(35)
      digest = digest_manifest(manifest, tmp_dir)

      for index <- 1..9 do
        other_manifest = put_elem(manifest, index, :other)

        assert digest_manifest(other_manifest, tmp_dir) != digest
      end
    end

    @tag :tmp_dir
    test "another digest when the last field of a manifest of another version differs", %{
      tmp_dir: tmp_dir
    } do
      manifest = build_manifest(36)
      other_manifest = put_elem(manifest, 10, {%{}, %{}})

      assert digest_manifest(other_manifest, tmp_dir) != digest_manifest(manifest, tmp_dir)
    end
  end

  describe "unchanged?/2" do
    setup %{opts: opts} do
      load_versioned_app(1)
      on_exit(fn -> :application.unload(@versioned_app) end)

      js_inputs =
        [@imported_js_path]
        |> Compiler.fingerprint_js_inputs(nil)
        |> Map.to_list()

      erlang_digests =
        Map.new([:compile_inputs_test_nonexistent, :lists], &{&1, erlang_digest(&1)})

      record =
        opts
        |> build()
        |> Map.put(:app_versions, [
          {@versioned_app, 1},
          {:stdlib, Application.spec(:stdlib, :vsn)}
        ])
        |> Map.put(:erlang_digests, erlang_digests)
        |> Map.put(:js_inputs, js_inputs)

      [record: record]
    end

    test "a JavaScript file recorded as fresh", %{opts: opts, record: record} do
      fresh_record = %{record | js_inputs: [{@imported_js_path, :fresh}]}

      refute unchanged?(fresh_record, opts)
    end

    test "a JavaScript file two bundles recorded at different contents", %{
      opts: opts,
      record: record
    } do
      stale_record = %{record | js_inputs: [{@imported_js_path, {:digest, 0}} | record.js_inputs]}

      refute unchanged?(stale_record, opts)
    end

    test "a manifest changed", %{opts: opts, record: record} do
      on_exit(fn -> File.write!(@manifest_path, "manifest 1") end)
      File.write!(@manifest_path, "manifest 2")

      refute unchanged?(record, opts)
    end

    test "a static file vanished", %{opts: opts, record: record} do
      on_exit(fn -> File.write!(@static_file_path, "") end)
      File.rm!(@static_file_path)

      refute unchanged?(record, opts)
    end

    test "an Erlang module changed", %{opts: opts, record: record} do
      refute unchanged?(put_in(record.erlang_digests[:lists].digest, "edited"), opts)
    end

    test "an Erlang module is gone", %{opts: opts, record: record} do
      stale_record =
        put_in(record.erlang_digests[:compile_inputs_test_nonexistent].digest, "my_digest")

      refute unchanged?(stale_record, opts)
    end

    test "an Erlang module that was missing is there", %{opts: opts, record: record} do
      refute unchanged?(put_in(record.erlang_digests[:lists].digest, {:missing, []}), opts)
    end

    @tag :tmp_dir
    test "a default of an entity type a module names changed", %{
      opts: opts,
      record: record,
      tmp_dir: tmp_dir
    } do
      module = :compile_inputs_test_changed_default
      type = __MODULE__.ChangedDefaultType

      compile_entity_type(type, "token-default")

      module
      |> compile_struct_builder(type)
      |> write_beam(module, tmp_dir)

      record = put_in(record.erlang_digests[module], erlang_digest(module))
      assert unchanged?(record, opts)

      compile_entity_type(type, "other-default")
      refute unchanged?(record, opts)
    end

    @tag :tmp_dir
    test "a module's BEAM file lost its debug info", %{
      opts: opts,
      record: record,
      tmp_dir: tmp_dir
    } do
      module = :compile_inputs_test_no_debug_info
      binary = compile_struct_builder(module, URI)
      write_beam(binary, module, tmp_dir)

      record = put_in(record.erlang_digests[module], erlang_digest(module))
      assert unchanged?(record, opts)

      {:ok, {^module, stripped_binary}} = :beam_lib.strip(binary)
      write_beam(stripped_binary, module, tmp_dir)
      refute unchanged?(record, opts)
    end

    test "an application's version changed", %{opts: opts, record: record} do
      load_versioned_app(2)

      refute unchanged?(record, opts)
    end

    test "an application's version changed from an integer to the equal float", %{
      opts: opts,
      record: record
    } do
      load_versioned_app(1.0)

      refute unchanged?(record, opts)
    end

    test "an application is no longer loaded", %{opts: opts, record: record} do
      :ok = :application.unload(@versioned_app)

      refute unchanged?(record, opts)
    end

    test "an imported JavaScript file changed", %{opts: opts, record: record} do
      on_exit(fn -> File.write!(@imported_js_path, "export const a = 1;\n") end)
      File.write!(@imported_js_path, "export const a = 2;\n")

      refute unchanged?(record, opts)
    end

    test "an Erlang module's BEAM file has another stamp but the same content", %{
      opts: opts,
      record: record
    } do
      assert unchanged?(put_in(record.erlang_digests[:lists].beam_stamp, {0, 0, 0, 0}), opts)
    end

    test "nothing changed", %{opts: opts, record: record} do
      assert unchanged?(record, opts)
    end

    test "the PCRE2 version changed", %{opts: opts, record: record} do
      refute unchanged?(put_in(record.bundle_inputs.pcre2, "10.0 2015-01-05"), opts)
    end

    test ":unicode_util changed", %{opts: opts, record: record} do
      refute unchanged?(put_in(record.bundle_inputs.unicode_util, "other"), opts)
    end

    test "the client stack traces setting changed", %{opts: opts, record: record} do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      Application.put_env(:hologram, :client_stacktraces, not Hologram.client_stacktraces?())

      refute unchanged?(record, opts)
    end

    test "the project's own applications changed", %{opts: opts, record: record} do
      refute unchanged?(record, Keyword.put(opts, :own_apps, [:my_app]))
    end
  end
end
