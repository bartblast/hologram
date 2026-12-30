defmodule Hologram.Compiler.Bytecode.CodeLoadingTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  test "the functions that tell which modules are loaded run like on the BEAM", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(code_loading_test_loaded).
    -export([check_old_code/1, is_listed/1, is_preloaded/1, module_loaded/1]).
    check_old_code(Module) -> erlang:check_old_code(Module).
    is_listed(Module) -> length([M || M <- erlang:loaded(), M =:= Module]).
    is_preloaded(Module) -> length([M || M <- erlang:pre_loaded(), M =:= Module]).
    module_loaded(Module) -> erlang:module_loaded(Module).
    """

    modules = [:code_loading_test_loaded, :code_loading_test_missing, :erlang, :lists]

    calls =
      for function <- [:check_old_code, :is_listed, :is_preloaded, :module_loaded],
          module <- modules,
          do: {function, [module]}

    error_calls =
      for function <- [:check_old_code, :module_loaded],
          term <- [1, "lists", [:lists]],
          do: {function, [term]}

    # Set by the code table's script in a build.
    pre_loaded_names = Enum.map(:erlang.pre_loaded(), &Atom.to_string/1)
    setup_js = "ERTS.codeTable.preLoadedNames = #{Jason.encode!(pre_loaded_names)};"

    assert_runs_like_beam(source, calls ++ error_calls, tmp_dir, setup_js: setup_js)
  end

  test ":erlang.delete_module/1 runs like on the BEAM", %{tmp_dir: tmp_dir} do
    source = """
    -module(code_loading_test_delete).
    -export([delete/1]).
    delete(Module) -> erlang:delete_module(Module).
    """

    deleted =
      compile_erlang("""
      -module(code_loading_test_deleted).
      -export([value/0]).
      value() -> 1.
      """)

    on_exit(fn ->
      :code.purge(:code_loading_test_deleted)
      :code.delete(:code_loading_test_deleted)
      :code.purge(:code_loading_test_deleted)
    end)

    calls = [
      delete: [:code_loading_test_deleted],
      delete: [:code_loading_test_missing],
      delete: [1],
      delete: ["lists"]
    ]

    assert_runs_like_beam(source, calls, tmp_dir, other_modules: [deleted])
  end
end
