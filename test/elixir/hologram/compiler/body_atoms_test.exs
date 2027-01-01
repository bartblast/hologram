defmodule Hologram.Compiler.BodyAtomsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.BodyAtoms

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.SharedNames
  alias Hologram.Compiler.JsCode
  alias Hologram.Test.BytecodeRunner

  @ports_dir Path.expand("../../../../assets/js/erlang", __DIR__)

  # The atoms of a compiled function with the given instructions. They are the same with the short
  # names a bundle uses.
  defp list_for_body(instructions, opts \\ []) do
    function = %{
      name: :f,
      arity: 1,
      entry: 2,
      fail: 1,
      location: nil,
      body: instructions ++ [{:label, 3}, :return]
    }

    beam_file = %BeamFile{module: :m, exports: MapSet.new([{:f, 1}]), functions: [function]}

    list_compiled(beam_file, opts)
  end

  defp list_for_source(source, opts \\ []) do
    source
    |> BytecodeRunner.compile_erlang()
    |> BeamFile.read()
    |> Map.update!(:functions, fn functions ->
      Enum.reject(functions, &(&1.name == :module_info))
    end)
    |> list_compiled(opts)
  end

  defp list_compiled(beam_file, opts) do
    js = Bytecode.compile(beam_file, BytecodeRunner.families(), opts)
    names = list(js)

    {extracted_js, shared_names} = SharedNames.extract(js)
    assert list(SharedNames.declarations_js(shared_names) <> "\n" <> extracted_js) == names

    names
  end

  describe "list/1 with compiled code" do
    test "atoms of clause heads" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(archived) -> 1;
             f(draft) -> 2;
             f(_) -> 3.
             """) == ["archived", "draft"]
    end

    test "a clause head that matches two atoms" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(nonode@nohost) -> 1;
             f(draft) -> 2;
             f(_) -> 3.
             """) == ["draft", "hologram_client", "nonode@nohost"]
    end

    test "integers of clause heads" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(11) -> 1;
             f(12) -> 2;
             f(_) -> 3.
             """) == []
    end

    test "the tag of a tuple" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f({archived, X}) -> X.
             """) == ["archived"]
    end

    test "atoms in the constants are left out, also when a body names them" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(archived) -> {done, archived};
             f(draft) -> 2;
             f(_) -> 3.
             """) == ["draft"]
    end

    test "the name of the module and the names of its functions are left out" do
      assert list_for_source("""
             -module(m).
             -export([f/1, g/1]).
             f(m) -> 1;
             f(f) -> 2;
             f(h) -> 3;
             f(X) -> h(X).
             g(X) -> m:f(X).
             h(X) -> {X}.
             """) == []
    end

    test "names in pausable functions" do
      assert list_for_source(
               """
               -module(m).
               -export([f/1]).
               f(archived) -> 1;
               f(f) -> 2;
               f(X) -> aaa:g(X).
               """,
               pausable_mfas: MapSet.new([{:m, :f, 1}])
             ) == ["aaa", "archived", "g"]
    end

    test "names in waiting copies" do
      assert list_for_source(
               """
               -module(m).
               -export([f/1]).
               f(archived) -> 1;
               f(draft) -> 2;
               f(X) -> {aaa:g(X)}.
               """,
               copy_mfas: MapSet.new([{:m, :f, 1}])
             ) == ["aaa", "archived", "draft", "g"]
    end

    test "the module and function of a remote call" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> {aaa:g(X), 'Elixir.Bbb.Ccc':h(X)}.
             """) == ["Elixir.Bbb.Ccc", "aaa", "g", "h"]
    end

    test "a built-in function" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> atom_to_list(X).
             """) == ["atom_to_list"]
    end

    test "a function name with a slash or a quote" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> {aaa:'b/c'(X), aaa:'d"e'(X)}.
             """) == ["aaa", "b/c", "d\"e"]
    end

    test "a server-only function" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> 'Elixir.Hologram.DB':sql(X).
             """) == ["sql"]
    end

    test "a function without JS that a fun is made of" do
      source = """
      -module(m).
      -export([f/1]).
      f(X) -> fun(Y) -> {X, Y} end.
      """

      skip = MapSet.new([{:"-f/1-fun-0-", 2}])

      assert list_for_source(source, skip: skip) == ["-f/1-fun-0-"]

      assert list_for_source(source, skip: skip, copy_mfas: MapSet.new([{:m, :f, 1}])) ==
               ["-f/1-fun-0-"]
    end

    test "a native record check" do
      assert list_for_body([
               {:test, :is_record, {:f, 3}, {:x, 0}, {:atom, :aaa}, {:atom, :point}}
             ]) == ["aaa", "point"]
    end

    test "a native record field read" do
      for label <- [0, 3] do
        assert list_for_body([
                 {:test, :get_record_field, {:f, label}, {:x, 0}, {:literal, {:aaa, :point}},
                  {:atom, :left}, {:x, 0}}
               ]) == ["aaa", "left", "point"]
      end
    end

    test "a read of several native record fields" do
      assert list_for_body([
               {:get_record_elements, {:f, 3}, {:x, 0},
                {:list, [{:atom, :left}, {:x, 1}, {:atom, :top}, {:x, 0}]}}
             ]) == ["left", "top"]
    end

    test "a native record create" do
      fields = {:list, [{:atom, :left}, {:x, 0}, {:atom, :top}, {:integer, 2}]}

      assert list_for_body([
               {:put_record, {:f, 0}, {:literal, {:aaa, :point}}, nil, {:x, 0}, fields}
             ]) == ["aaa", "left", "point", "top"]

      assert list_for_body([{:put_record, {:f, 0}, {:atom, :point}, nil, {:x, 0}, fields}]) ==
               ["left", "point", "top"]
    end

    test "a native record update" do
      fields = {:list, [{:atom, :left}, {:x, 0}]}

      assert list_for_body([{:put_record, {:f, 0}, {:atom, :point}, {:x, 0}, {:x, 0}, fields}]) ==
               ["left"]
    end

    test "the types of binary segments are left out" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> <<X:16/float, X/binary>>.
             """) == []
    end

    test "strings are left out" do
      assert list_for_source("""
             -module(m).
             -export([f/1]).
             f(X) -> {X, <<"case \\"aaa\\": Type.atom(\\"bbb\\")">>}.
             """) == []

      assert list(~s/Type.bitstring("a Type.atom("); Type.atom("aaa")/) == ["aaa"]
    end
  end

  describe "list/1 with code compiled from Elixir" do
    test "names in functions" do
      module = random_module()

      [{^module, binary}] =
        Code.compile_string("""
        defmodule #{inspect(module)} do
          @compile [:debug_info, no_warn_undefined: Aaa.Ccc]

          def f(:archived), do: {1, Aaa.Bbb}
          def f(x), do: g(x) + Aaa.Ccc.h(x)

          def k, do: &Aaa.Ccc.l/1

          defp g(x), do: Hologram.DB.sql(x)
        end
        """)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      names =
        binary
        |> BeamFile.read()
        |> list_compiled([])

      for name <- ["h", "sql"], do: assert(name in names)

      # The module's constants make these as the JS loads.
      for name <- ["archived", "Elixir.Aaa.Bbb", "l"], do: refute(name in names)

      for name <- ["f", "g", "k", Atom.to_string(module)], do: refute(name in names)
    end

    test "the key of a waiting version" do
      js = JsCode.encode_waiting_remote_call("Elixir_Aaa", {Aaa, :f, 1}, "x", MapSet.new())

      assert js =~ "@async"
      assert list(js) == ["f"]
    end

    test "a waiting version looked up when the code runs" do
      class_js = JsCode.encode_module_ref(:aaa, :m)
      js = JsCode.encode_waiting_remote_call(class_js, {:aaa, :f, 1}, "x", MapSet.new())

      assert js =~ "Interpreter.waitingFunction("
      assert list(js) == ["aaa", "f"]

      {extracted_js, _names} = SharedNames.extract(js)
      assert list(extracted_js) == ["f"]
    end

    test "Type.alias" do
      assert list(~s/Type.alias("Aaa.Bbb")/) == ["Elixir.Aaa.Bbb"]
    end
  end

  describe "list/1 with escapes" do
    test "gives the text of the atom" do
      for text <- [
            "",
            "quote\"",
            "back\\slash",
            "back\\n",
            "line\nbreak",
            "return\r",
            "nul\0",
            "tag<",
            "\u0301combining first",
            "żółć",
            "日本"
          ] do
        assert list("Type.atom(#{JsCode.encode_as_string(text)})") == [text]
        assert list("$Type_atom(#{JsCode.encode_as_string(text)})") == [text]

        key_js = JsCode.encode_as_string(text <> "/1")
        assert list("Erlang[#{key_js}](x0)") == [text]
      end
    end
  end

  describe "list/1 with hand-written ports" do
    test "every word that looks like an atom" do
      js = """
      Interpreter.defineErlangFunction("aaa", "f", 1, (term) => {
          const validNames = ["monotonic", "positive"];
          let reason = "badarg";

          switch (term.type) {
            case "integer":
              return Type.atom("int");
          }

          if (term.value === "yes" || term.value !== "ok?") {
            raiseBadarg("notalive");
          }

          return Type.atom(reason);
        });

      Interpreter.defineAsyncErlangFunction("aaa", "g", 1, async (term) => {
          Interpreter.raiseBifError(["badkey", term], "aaa", "g", [term]);
        });
      """

      assert list(js) == [
               "badarg",
               "badkey",
               "int",
               "integer",
               "monotonic",
               "notalive",
               "ok?",
               "positive",
               "yes"
             ]
    end

    test "no strings that don't look like atoms" do
      js = """
      Interpreter.defineErlangFunction("aaa", "f", 1, (term) => {
          return Type.bitstring(term ? "Not an atom" : "1.5" + "" + "map/2");
        });
      """

      assert list(js) == []
    end

    test "no words of the functions around the ports" do
      js = """
      Interpreter.defineErlangFunction("aaa", "f", 1, (term) => {
          return "in_port";
        });

      Interpreter.defineManuallyPortedFunction("Bbb", "k/0", "public", () => {
          return "not_in_port";
        });
      """

      assert list(js) == ["in_port"]
    end

    test "a lone quote in a comment doesn't hide the words after its line" do
      js = """
      Interpreter.defineErlangFunction("aaa", "f", 1, (term) => {
          // A lone " here.
          return Type.atom(term ? "yes" : "no");
        });
      """

      assert list(js) == ["no", "yes"]
    end

    test "a port of the runtime" do
      js = JsCode.encode_erlang_function(:erts_internal, :port_info, 1, @ports_dir)

      assert list(js) == ["badarg", "undefined"]
    end
  end

  test "list/1 gives each name once, in order" do
    assert list(~s/Type.atom("b"); Type.atom("a"); Type.atom("b")/) == ["a", "b"]
  end

  test "the names of manually ported Elixir functions are made as the JS loads" do
    js = ~s"""
    PortedFunctions.entries = [
      ["Hologram.JS", "call/3", "public", PortedElixirHologramJS["call/3"], PortedElixirHologramJS["call@async/3"]],
      ["String.Unicode", "case_context/1", "private", PortedElixirStringUnicode["case_context/1"]],
    ];
    """

    assert list(js) == []
    assert list_all(js) == ["call", "case_context"]
  end

  test "list_all/1 gives the names in function bodies and the ones made as the JS loads" do
    js = """
    const m = "my_module";
    const c0 = Type.atom("my_constant");
    $Interpreter_defineErlangFunction(m, "my_fun", 0, () => Type.atom("my_atom"));
    """

    assert list(js) == ["my_atom"]
    assert list_all(js) == ["my_atom", "my_constant", "my_fun", "my_module"]
  end

  describe "list_literals/1" do
    test "gives the literal atoms and aliases, each once, in order" do
      js = ~s/f(Type.atom("b"), Type.alias("Aaa.Bbb")); g(Type.atom("a"), Type.atom("b"));/

      assert list_literals(js) == ["Elixir.Aaa.Bbb", "a", "b"]
    end

    test "gives the module names passed to the helpers that make aliases" do
      for helper <- [
            "Type.struct",
            "Type.errorStruct",
            "Interpreter.raiseError",
            "Interpreter.raiseFunctionClauseError",
            "$.#exceptionStruct"
          ] do
        assert list_literals(~s/#{helper}("Aaa.Bbb", "Ccc", ["Ddd"]);/) == ["Elixir.Aaa.Bbb"]
        assert list_literals(~s/#{helper}(\n  "Aaa.Bbb",\n  "Ccc",\n);/) == ["Elixir.Aaa.Bbb"]
        assert list_literals(~s/#{helper}(name, "Ccc");/) == []
      end
    end

    test "gives the module names in struct checks" do
      for term <- [
            "term",
            "error.value",
            "f(a, g(b))",
            ~s/f("Ccc", ")")/,
            ~s/{a: ["Ccc", b]}/
          ] do
        assert list_literals(~s/Type.isStruct(#{term}, "Aaa.Bbb") && f("Ddd")/) ==
                 ["Elixir.Aaa.Bbb"]

        assert list_literals(~s/Type.isStruct(\n  #{term},\n  "Aaa.Bbb",\n)/) ==
                 ["Elixir.Aaa.Bbb"]

        assert list_literals("Type.isStruct(#{term})") == []
        assert list_literals(~s/Type.isStruct(#{term}, name) && f(a, "Ddd")/) == []
      end
    end

    test "gives the module name of a struct check inside another one" do
      js = ~s/Type.isStruct(f(Type.isStruct(a, "Aaa")), "Bbb")/

      assert list_literals(js) == ["Elixir.Aaa", "Elixir.Bbb"]
    end

    test "leaves out the other strings, and the names made when the code runs" do
      js = ~s/Type.bitstring("a"); Type.atom(name); throw new Error("b");/

      assert list_literals(js) == []
    end
  end
end
