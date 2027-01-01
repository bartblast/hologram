defmodule HologramFeatureTests.CodeLoadingTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.Compiler.BodyAtoms
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.SharedNames
  alias Hologram.Compiler.JsCode
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias HologramFeatureTests.CodeLoading.Page1
  alias HologramFeatureTests.CodeLoading.Page2

  @replaced {{:module, HologramFeatureTests.CodeLoadingFixture}, 2, {:file, ~c"replacement.beam"},
             false}

  # The digests of the code loader's script and of the code table's.
  defp code_script_digests do
    # Fails for a build without the scripts, instead of having the pages without them pass.
    [loader_digest] = ChunkRegistry.lookup_type(:code_loader)
    [table_digest] = ChunkRegistry.lookup_type(:code_table)

    [loader_digest, table_digest]
  end

  # How many of the code scripts the browser fetched for this document.
  defp fetched_code_scripts_script do
    paths = Enum.map(code_script_digests(), &RouterHelpers.chunk_bundle_path/1)

    """
    const paths = #{Jason.encode!(paths)};
    const entries = performance.getEntriesByType("resource");
    const fetchedPaths = new Set(entries.map((entry) => new URL(entry.name).pathname));

    return paths.filter((path) => fetchedPaths.has(path)).length;
    """
  end

  # The client can't turn a BEAM file into its code yet, so the server compiles the replacement and
  # the code loader of the page is given the result, by a script that announces itself like a chunk.
  # TODO: remove it in #3297, which compiles the file on the client.
  defp provide_compiled_replacement(session) do
    beam_file = BeamFile.read(Page1.compile_replacement())

    {js, names} =
      beam_file
      |> Bytecode.compile(Bytecode.families(),
        drops_frames?: true,
        pausable_mfas: MapSet.new(beam_file.functions, &{beam_file.module, &1.name, &1.arity}),
        stacktraces?: Hologram.client_stacktraces?()
      )
      |> SharedNames.extract()

    module_js = SharedNames.declarations_js(names) <> "\n" <> js

    atoms_js =
      module_js
      |> BodyAtoms.list()
      |> Enum.map_join(", ", &JsCode.encode_as_string/1)

    script = """
    globalThis.Hologram.pendingScripts.push({
      digest: "compiled-replacement",
      define: ({Bitstring, ERTS, Type, Utils}) => {
        ERTS.codeLoader.compileModule = () => ({
          onLoad: null,
          define: (Interpreter) => {
            Type.registerAtoms([#{atoms_js}]);
            #{module_js}
          },
        });
      },
    });

    document.dispatchEvent(new CustomEvent("hologram:scriptLoaded"));
    """

    execute_script(session, script)
  end

  feature "tells which modules are loaded", %{session: session} do
    expected = [{true, {:file, []}}, {true, {:file, :preloaded}}, {false, false}]

    session
    |> visit(Page1)
    |> click(button("Read loaded modules"))
    |> assert_text(css("#result"), inspect(expected))
  end

  feature "a deleted module of the page stays loaded", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Delete page module"))
    |> assert_text(css("#result"), inspect({true, true, false, true, 1}))
  end

  feature "a module of the page is replaced, and comes back when its replacement is deleted", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> provide_compiled_replacement()
    |> click(button("Load BEAM file"))
    |> assert_text(css("#result"), inspect(@replaced))
    |> click(button("Delete replacement"))
    |> assert_text(css("#result"), inspect({true, 1, {:file, []}, true, false, false}))
  end

  feature "a gzipped BEAM file replaces a module like a plain one", %{session: session} do
    session
    |> visit(Page1)
    |> provide_compiled_replacement()
    |> click(button("Load gzipped file"))
    |> assert_text(css("#result"), inspect(@replaced))
  end

  feature "a replaced module stays replaced on a page whose script defines it too", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> mark_this_page_load()
    |> provide_compiled_replacement()
    |> click(button("Load BEAM file"))
    |> assert_text(css("#result"), inspect(@replaced))
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> click(button("Read version"))
    |> assert_text(css("#result"), "2")
    |> click(link("Page 1 link"))
    |> assert_page(Page1)
    |> click(button("Delete replacement"))
    |> assert_text(css("#result"), inspect({true, 1, {:file, []}, true, false, false}))
    |> assert_same_page_load()
  end

  feature "loading a BEAM file raises an error that says it isn't ported yet", %{
    session: session
  } do
    # The console entry cuts the message right after this.
    message = "Function :erts_internal.prepare_loading/2 is not"

    assert_js_error(session, message, fn ->
      session
      |> visit(Page1)
      |> click(button("Load BEAM file"))
    end)
  end

  feature "loading a damaged BEAM file gives an error and keeps the module", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Load damaged file"))
    |> assert_text(css("#result"), inspect({{:error, :badfile}, 1, {:file, []}, false}))
  end

  describe "scripts" do
    test "only the document of a page that loads code names them" do
      page_1_digests = document_chunk_digests(Page1)
      page_2_digests = document_chunk_digests(Page2)

      for digest <- code_script_digests() do
        assert digest in page_1_digests
        refute digest in page_2_digests
      end
    end

    feature "are fetched when a page without them leads to one that loads code", %{
      session: session
    } do
      session
      |> visit(Page2)
      |> mark_this_page_load()
      |> assert_script_result(fetched_code_scripts_script(), 0)
      |> click(link("Page 1 link"))
      |> assert_page(Page1)
      |> assert_script_result(fetched_code_scripts_script(), 2)
      |> provide_compiled_replacement()
      |> click(button("Load BEAM file"))
      |> assert_text(css("#result"), inspect(@replaced))
      |> assert_same_page_load()
    end
  end
end
