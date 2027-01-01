defmodule Hologram.Compiler.Bytecode.SharedNamesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.SharedNames

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.PauseTargets
  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.JsCode

  # The JS with the short names, and the declarations of the names it uses.
  defp extract_with_declarations(js) do
    {new_js, names} = extract(js)
    {new_js, declarations_js(names)}
  end

  defp assert_unchanged(js), do: assert(extract(js) == {js, MapSet.new()})

  # What the text pass rests on: outside its double-quoted strings, compiled JS has no other kind of
  # quote, and no slash that could start a comment or a regex literal. A division has spaces around
  # its slash.
  defp code_outside_strings(js), do: Regex.replace(~r/"[^"\\]*+(?:\\.[^"\\]*+)*+"/s, js, "")

  describe "extract/1" do
    test "static methods of the runtime classes" do
      js =
        "x0 = Type.tupleGet(x1, 0); Interpreter.raiseMatchError(x0); return Bitstring.concat(x0);"

      assert extract_with_declarations(js) ==
               {"x0 = $Type_tupleGet(x1, 0); $Interpreter_raiseMatchError(x0); return $Bitstring_concat(x0);",
                normalize_newlines("""
                const {concat: $Bitstring_concat} = Bitstring;
                const {raiseMatchError: $Interpreter_raiseMatchError} = Interpreter;
                const {tupleGet: $Type_tupleGet} = Type;\
                """)}
    end

    test "a call in the args of another" do
      assert {"$Type_list([$Type_atom(\"a\"), $Type_list([])])", names} =
               extract(~s/Type.list([Type.atom("a"), Type.list([])])/)

      assert names == MapSet.new([{:method, "Type", "atom"}, {:method, "Type", "list"}])
    end

    test "Number.isSafeInteger" do
      assert extract_with_declarations("Number.isSafeInteger(n) ? n : BigInt(n)") ==
               {"$Number_isSafeInteger(n) ? n : BigInt(n)",
                "const {isSafeInteger: $Number_isSafeInteger} = Number;"}
    end

    test "a static method of HologramBoxedError, but not its other uses" do
      js =
        "HologramBoxedError.deferring = true; error instanceof HologramBoxedError; throw HologramBoxedError.settle(error, previous);"

      assert extract_with_declarations(js) ==
               {"HologramBoxedError.deferring = true; error instanceof HologramBoxedError; throw $HologramBoxedError_settle(error, previous);",
                "const {settle: $HologramBoxedError_settle} = HologramBoxedError;"}
    end

    test "a module reference" do
      js = ~s'#{JsCode.encode_module_ref(:lists, :my_module)}["reverse/2"](x0, x1)'

      assert extract_with_declarations(js) ==
               {~s'$module_Erlang_Lists()["reverse/2"](x0, x1)',
                ~s'const $module_Erlang_Lists = () => globalThis.Erlang_Lists ?? Interpreter.missingModule("lists");'}
    end

    test "references to modules whose names need escapes" do
      # Test-only names.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      for name <- [~S'my"mod\)', "my-mod", "<my mod>", "my\nmod"], module = :"#{name}" do
        class = JsCode.encode_as_class_name(module)
        string = JsCode.encode_as_string(name)
        js = "x0 = #{JsCode.encode_module_ref(module, :my_module)};"

        assert extract_with_declarations(js) ==
                 {"x0 = $module_#{class}();",
                  "const $module_#{class} = () => globalThis.#{class} ?? Interpreter.missingModule(#{string});"}
      end
    end

    test "text in a string that looks like code" do
      assert_unchanged(~s'x0 = "Type.atom(";')
      assert_unchanged(~s'x0 = "Number.isSafeInteger(";')
      assert_unchanged(~S'x0 = "\"Type.atom(";')

      assert_unchanged(
        ~S'x0 = "(globalThis.Erlang_Lists ?? Interpreter.missingModule(\"lists\"))";'
      )
    end

    test "code after a string with escapes" do
      assert {~S'f("\\", $Type_atom("\"Type.atom(\\\""), $Type_list([]))', _names} =
               extract(~S'f("\\", Type.atom("\"Type.atom(\\\""), Type.list([]))')
    end

    test "a very long string" do
      string = ~s'"#{String.duplicate(~S'a\"b\\', 1_000_000)}"'

      assert extract("Type.atom(#{string})") ==
               {"$Type_atom(#{string})", MapSet.new([{:method, "Type", "atom"}])}
    end

    test "characters of more than one byte" do
      assert {~s'$Type_atom("żółć"); $Type_list([])', _names} =
               extract(~s'Type.atom("żółć"); Type.list([])')
    end

    test "other names" do
      assert_unchanged("x.Type.atom(1)")
      assert_unchanged("MyType.atom(1)")
      assert_unchanged("$Type.atom(1)")
      assert_unchanged("Type.atom")
      assert_unchanged("Number.isFinite(n)")
      assert_unchanged("Object.is(a, b)")
      assert_unchanged(~s'Erlang["hd/1"](x0)')
      assert_unchanged(~s'Erlang_Lists["reverse/2"](x0, x1)')
    end

    test "no code" do
      assert_unchanged("")
    end
  end

  describe "declarations_js/1" do
    test "sorts the classes, their methods and the modules" do
      names = [
        {:module, "Erlang_Maps", ~s'"maps"'},
        {:method, "Type", "tuple"},
        {:method, "Type", "atom"},
        {:module, "Elixir_Enum", ~s'"Elixir.Enum"'},
        {:method, "Bitstring", "concat"}
      ]

      assert declarations_js(names) ==
               normalize_newlines("""
               const {concat: $Bitstring_concat} = Bitstring;
               const {atom: $Type_atom, tuple: $Type_tuple} = Type;
               const $module_Elixir_Enum = () => globalThis.Elixir_Enum ?? Interpreter.missingModule("Elixir.Enum");
               const $module_Erlang_Maps = () => globalThis.Erlang_Maps ?? Interpreter.missingModule("maps");\
               """)

      assert declarations_js(Enum.reverse(names)) == declarations_js(names)
    end

    test "no names" do
      assert declarations_js(MapSet.new()) == ""
    end
  end

  test "compiled code has strings only in double quotes, and no comments or regex literals" do
    # Big modules, which have most kinds of instructions between them, the tables of :unicode_util,
    # and strings with quotes, slashes and line breaks.
    modules = [
      :binary,
      :erl_scan,
      :gen_server,
      :io_lib_format,
      :lists,
      :string,
      :unicode,
      :unicode_util,
      :uri_string,
      Calendar.ISO,
      Code.Formatter,
      Inspect.Algebra,
      Regex,
      String.Tokenizer,
      URI
    ]

    for module <- modules do
      beam_file =
        module
        |> :code.which()
        |> File.read!()
        |> BeamFile.read()

      mfas = for function <- beam_file.functions, do: {module, function.name, function.arity}
      lookups = UnicodeTables.lookups(beam_file)

      # A BIF and a table lookup have no pausable version.
      pausable_mfas =
        Enum.reject(mfas, fn {_module, name, arity} ->
          :erlang.is_builtin(module, name, arity) or MapSet.member?(lookups, {name, arity})
        end)

      # The functions that pause by themselves have no plain version.
      pausing_mfas =
        for {{name, arity}, :pauses} <- PauseTargets.list(beam_file), do: {module, name, arity}

      for mfas <- [pausing_mfas, pausable_mfas] do
        code =
          beam_file
          |> Bytecode.compile(Bytecode.families(), pausable_mfas: MapSet.new(mfas))
          |> code_outside_strings()

        assert {module, Regex.run(~r{["'`]|/[^ ]|[^ ]/}, code)} == {module, nil}
        assert {module, code =~ "Type."} == {module, true}
      end
    end
  end
end
