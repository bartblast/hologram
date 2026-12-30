defmodule Hologram.Compiler.JsCodeTest do
  # Changes the :client_stacktraces setting, which clause_head_encoder_test.exs changes too.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Compiler.JsCode

  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])
  @fixtures_compiler_dir Path.join(@fixtures_dir, "compiler")

  defmodule StructFixture do
    @moduledoc false

    defstruct [:b, :c, a: 1]
  end

  defmodule FixtureError do
    @moduledoc false

    defexception [:message, :detail]
  end

  defmodule HandWrittenStructFixture do
    @moduledoc false

    @spec __struct__() :: map
    def __struct__, do: %{__struct__: __MODULE__, a: 1}
  end

  defmodule :js_code_test_struct_fixture do
    @moduledoc false

    defstruct [:a]
  end

  defmodule :"Elixir.:js_code_test_struct_fixture" do
    @moduledoc false

    defstruct [:b]
  end

  defmodule QuotedFieldFixture do
    @moduledoc false

    defstruct [:"a\"b\\c</script>"]
  end

  defp random_text(max_length) do
    for _index <- 1..:rand.uniform(max_length), into: <<>> do
      code =
        case :rand.uniform(6) do
          # the chars that have to be escaped
          1 -> Enum.random([0, ?\n, ?\r, ?", ?<, ?\\])
          # printable ASCII
          2 -> 0x20 + :rand.uniform(0x5F) - 1
          # the rest of the control chars
          3 -> :rand.uniform(0x20) - 1
          # the C1 range, two bytes behind the same lead byte
          4 -> 0x80 + :rand.uniform(0x20) - 1
          # chars an earlier escaping treated specially, and one above the BMP
          5 -> Enum.random([0x2028, 0x2029, 0xFFFD, 0xFFFE, 0xFFFF, 0x1F600])
          # anything else in the BMP
          6 -> :rand.uniform(0xD7FF)
        end

      <<code::utf8>>
    end
  end

  # The escaping rules, written out as a plain walk. Deliberately not the implementation's
  # shape - this is what the implementation is checked against.
  defp reference_escape(str) do
    str
    |> reference_escape_parts()
    |> IO.iodata_to_binary()
  end

  defp reference_escape_parts(<<0, rest::binary>>), do: ["\\u{0}" | reference_escape_parts(rest)]
  defp reference_escape_parts("\n" <> rest), do: ["\\n" | reference_escape_parts(rest)]
  defp reference_escape_parts("\r" <> rest), do: ["\\r" | reference_escape_parts(rest)]
  defp reference_escape_parts("\"" <> rest), do: ["\\\"" | reference_escape_parts(rest)]
  defp reference_escape_parts("<" <> rest), do: ["\\u{3C}" | reference_escape_parts(rest)]
  defp reference_escape_parts("\\" <> rest), do: ["\\\\" | reference_escape_parts(rest)]

  defp reference_escape_parts(<<char::utf8, rest::binary>>) do
    [<<char::utf8>> | reference_escape_parts(rest)]
  end

  defp reference_escape_parts(""), do: []

  describe "encode_as_class_name/1" do
    test "Elixir module alias without camel case segments" do
      assert encode_as_class_name(Aaa.Bbb.Ccc) == "Elixir_Aaa_Bbb_Ccc"
    end

    test "Elixir module alias with camel case segments" do
      assert encode_as_class_name(AaaBbb.CccDdd) == "Elixir_AaaBbb_CccDdd"
    end

    test ":erlang alias" do
      assert encode_as_class_name(:erlang) == "Erlang"
    end

    test "single-segment Erlang module alias" do
      assert encode_as_class_name(:aaa) == "Erlang_Aaa"
    end

    test "multiple-segment Erlang module alias" do
      assert encode_as_class_name(:aaa_bbb) == "Erlang_Aaa_Bbb"
    end

    test "Erlang module alias with a segment starting with a digit" do
      assert encode_as_class_name(:aaa1_2bb) == "Erlang_Aaa1_2bb"
    end

    test "name with a char that isn't valid in a JS identifier" do
      assert encode_as_class_name(:"my-mod") == "Erlang$my$2d$mod"
    end

    test "Erlang names with an underscore and with a dot" do
      assert encode_as_class_name(:a_b) == "Erlang_A_B"
      assert encode_as_class_name(:"a.b") == "Erlang$a$2e$b"
    end

    test "Elixir names with an underscore and with a dot" do
      assert encode_as_class_name(Aaa.Bbb_Ccc) == "Elixir$Aaa$2e$Bbb_Ccc"
      assert encode_as_class_name(Aaa.Bbb.Ccc) == "Elixir_Aaa_Bbb_Ccc"
    end

    test "Erlang name with an uppercase letter" do
      assert encode_as_class_name(:Aaa) == "Erlang$Aaa"
    end

    test "Erlang names with an empty segment between underscores" do
      assert encode_as_class_name(:a__b) == "Erlang$a__b"
      assert encode_as_class_name(:_a) == "Erlang$_a"
      assert encode_as_class_name(:a_) == "Erlang$a_"
    end

    test "Erlang name shaped like an Elixir name" do
      assert encode_as_class_name(:Elixir_Aaa) == "Erlang$Elixir_Aaa"
    end

    test "Elixir name with a lowercase segment" do
      assert encode_as_class_name(:"Elixir.aaa") == "Elixir$aaa"
    end

    test "non-ASCII names" do
      assert encode_as_class_name(:ßx) == "Erlang$$df$x"
      assert encode_as_class_name(:"ǆx") == "Erlang$$1c6$x"
    end

    test "name with a code point outside the Basic Multilingual Plane" do
      assert encode_as_class_name(:"a😀") == "Erlang$a$1f600$"
    end

    test "name with a trailing newline" do
      assert encode_as_class_name(:"aaa\n") == "Erlang$aaa$a$"
    end

    test "empty name" do
      assert encode_as_class_name(:"") == "Erlang$"
    end
  end

  describe "encode_as_string/2" do
    test "wraps the text in double quotes by default" do
      assert encode_as_string("abc") == ~s/"abc"/
    end

    test "leaves out the quotes when wrap is false" do
      assert encode_as_string(~S|a"b|, false) == ~S|a\"b|
    end

    test "atom" do
      assert encode_as_string(:abc) == ~s/"abc"/
      assert encode_as_string(:abc, false) == "abc"
    end

    test "nil" do
      assert encode_as_string(nil) == ~s/"nil"/
      assert encode_as_string(nil, false) == "nil"
    end

    test "escapes what a script element cannot carry raw" do
      assert encode_as_string(~S|a"b\c</script>| <> "\n\r" <> <<0>>) ==
               ~S|"a\"b\\c\u{3C}/script>\n\r\u{0}"|
    end

    test "printable ASCII char" do
      assert encode_as_string("a") == ~s/"a"/
    end

    test "printable Unicode char" do
      assert encode_as_string("全") == ~s/"全"/
    end

    test "multiple printable chars" do
      assert encode_as_string("abc全息图") == ~s/"abc全息图"/
    end

    test "backslash char" do
      assert encode_as_string("\\") == ~s/"\\\\"/
    end

    test "double quote char" do
      assert encode_as_string("\"") == ~s/"\\\""/
    end

    test "line feed char" do
      assert encode_as_string("\n") == ~s/"\\n"/
    end

    test "carriage return char" do
      assert encode_as_string("\r") == ~s/"\\r"/
    end

    test "null char" do
      assert encode_as_string(<<0>>) == ~s/"\\u{0}"/
    end

    test "less-than char" do
      assert encode_as_string("<") == ~s/"\\u{3C}"/
    end

    test "closing script tag" do
      # An unescaped "<" would end the script element the encoded term is printed into,
      # cutting the page's inline script short and spilling the rest onto the page.
      assert encode_as_string("</script>") == ~s|"\\u{3C}/script>"|
    end

    test "greater-than char travels as itself" do
      assert encode_as_string(">") == ~s/">"/
    end

    test "beep char travels as itself" do
      assert encode_as_string("\a") == ~s/"\a"/
    end

    test "backspace char travels as itself" do
      assert encode_as_string("\b") == ~s/"\b"/
    end

    test "form feed char travels as itself" do
      assert encode_as_string("\f") == ~s/"\f"/
    end

    test "horizontal tab char travels as itself" do
      assert encode_as_string("\t") == ~s/"\t"/
    end

    test "vertical tab char travels as itself" do
      assert encode_as_string("\v") == ~s/"\v"/
    end

    test "escape char travels as itself" do
      assert encode_as_string("\e") == ~s/"\e"/
    end

    test "delete char travels as itself" do
      assert encode_as_string(<<127>>) == ~s/"\d"/
    end

    test "line separator char travels as itself" do
      assert encode_as_string(<<0x2028::utf8>>) == ~s/"\u2028"/
    end

    test "paragraph separator char travels as itself" do
      assert encode_as_string(<<0x2029::utf8>>) == ~s/"\u2029"/
    end

    test "C1 control char travels as itself" do
      assert encode_as_string(<<0x85::utf8>>) == ~s/"\u0085"/
    end

    test "multiple C1 control chars travel as themselves" do
      assert encode_as_string(<<0x85::utf8, 0x86::utf8, 0x87::utf8>>) == ~s/"\u0085\u0086\u0087"/
    end

    test "last char before the printable Unicode range travels as itself" do
      assert encode_as_string(<<0x9F::utf8>>) == ~s/"\u009F"/
    end

    test "first printable char after the C1 range" do
      assert encode_as_string(<<0xA0::utf8>>) == ~s/"\u00A0"/
    end

    test "last printable char before the noncharacters" do
      assert encode_as_string(<<0xFFFD::utf8>>) == ~s/"\uFFFD"/
    end

    test "noncharacter U+FFFE travels as itself" do
      assert encode_as_string(<<0xFFFE::utf8>>) == ~s/"\uFFFE"/
    end

    test "noncharacter U+FFFF travels as itself" do
      assert encode_as_string(<<0xFFFF::utf8>>) == ~s/"\uFFFF"/
    end

    test "printable char above the BMP" do
      assert encode_as_string(<<0x1F600::utf8>>) == ~s/"\u{1F600}"/
    end

    test "multiple chars that travel as themselves and chars that do not" do
      assert encode_as_string("abc\n全息图\t" <> <<0x85::utf8>>) == ~s/"abc\\n全息图\t\u0085"/
    end

    test "long string" do
      # 25 KB, mixing plain chars with escapes so the result is assembled from many parts
      str = String.duplicate("ab\"c\n", 5_000)

      expected = ~s/"/ <> String.duplicate(~S|ab\"c\n|, 5_000) <> ~s/"/

      assert encode_as_string(str) == expected
    end
  end

  describe "encode_as_string/2 (property)" do
    # Text escaping is a native scan over the chars that have to be escaped. Nothing else in the
    # suite would notice it drifting from the rule it implements, so it is checked here against the
    # rule written out directly.

    test "text escapes the same as walking it char by char" do
      # Seeded so a failure reproduces.
      :rand.seed(:exsss, {1, 2, 3})

      for _index <- 1..2_000 do
        value = random_text(40)

        assert encode_as_string(value) ==
                 ~s/"/ <> reference_escape(value) <> ~s/"/,
               "failed for #{inspect(value, binaries: :as_binaries)}"
      end
    end
  end

  describe "encode_async_erlang_function/4" do
    test "when function has an async version" do
      result =
        encode_async_erlang_function(:erlang_fixture, :with_async, 1, @fixtures_compiler_dir)

      expected =
        normalize_newlines("""
        Interpreter.defineAsyncErlangFunction("erlang_fixture", "with_async", 1, async (fun) => {
            return await fun(1);
          });\
        """)

      assert result == expected
    end

    test "when function has no async version" do
      assert_raise ArgumentError,
                   "no async version of :erlang_fixture.no_comments/1 in #{@fixtures_compiler_dir}",
                   fn ->
                     encode_async_erlang_function(
                       :erlang_fixture,
                       :no_comments,
                       1,
                       @fixtures_compiler_dir
                     )
                   end
    end

    test "escapes the function name" do
      result = encode_async_erlang_function(:erlang_fixture, :"a<b", 1, @fixtures_compiler_dir)

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineAsyncErlangFunction("erlang_fixture", "a\u{3C}b", 1, '
             )
    end
  end

  describe "encode_erlang_function/5" do
    test "when function is implemented" do
      result = encode_erlang_function(:erlang, :+, 2, @erlang_js_dir)

      expected =
        normalize_newlines("""
        Interpreter.defineErlangFunction("erlang", "+", 2, (left, right) => {
            if (Type.isInteger(left) && Type.isInteger(right)) {
              const result = Type.integerAdd(left, right);

              // The result is past the BEAM's integer size limit
              if (result === null) {
                Interpreter.raiseBifError("system_limit", "erlang", "+", [left, right]);
              }

              return result;
            }

            if (!Type.isNumber(left) || !Type.isNumber(right)) {
              Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
            }

            // At least one of the numbers is a float, so the result is a float
            const [, leftValue, rightValue] = Type.maybeNormalizeNumberTerms(
              left,
              right,
            );

            const result =
              Type.floatToNumber(leftValue) + Type.floatToNumber(rightValue);

            // A non-finite operand always gives a non-finite result here.
            if (!Number.isFinite(result)) {
              Interpreter.raiseBifError("badarith", "erlang", "+", [left, right]);
            }

            return Type.float(result);
          });\
        """)

      assert result == expected
    end

    test "when function is a port that waits for a promise" do
      result = encode_erlang_function(:erlang, :+, 2, @erlang_js_dir, [{:erlang, :+, 2}])

      assert String.starts_with?(
               result,
               ~s/Interpreter.defineWaitingPort("erlang", "+", 2, (left, right) => {/
             )
    end

    test "when function is in the given ports, with another arity" do
      result = encode_erlang_function(:erlang, :+, 2, @erlang_js_dir, [{:erlang, :+, 1}])

      assert String.starts_with?(result, "Interpreter.defineErlangFunction(")
    end

    test "when function is not implemented" do
      result = encode_erlang_function(:erlang, :not_implemented, 2, @erlang_js_dir)

      assert result ==
               ~s/Interpreter.defineNotImplementedErlangFunction("erlang", "not_implemented", 2);/
    end

    test "escapes the module name" do
      result = encode_erlang_function(:"aaa\"bbb\\ccc", :not_implemented, 2, @erlang_js_dir)

      assert result ==
               ~S'Interpreter.defineNotImplementedErlangFunction("aaa\"bbb\\ccc", "not_implemented", 2);'
    end

    test "escapes the function name when the function is implemented" do
      result = encode_erlang_function(:erlang, :<, 2, @erlang_js_dir)

      assert String.starts_with?(
               result,
               ~S'Interpreter.defineErlangFunction("erlang", "\u{3C}", 2, '
             )
    end

    test "escapes the function name when the function is not implemented" do
      result = encode_erlang_function(:erlang, :"a\"b\\c\nd", 2, @erlang_js_dir)

      assert result ==
               ~S'Interpreter.defineNotImplementedErlangFunction("erlang", "a\"b\\c\nd", 2);'
    end
  end

  describe "encode_module_metadata_registration/2" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      :ok
    end

    test "registers the metadata of each module the bundle defines" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Hologram.Reflection], nil) ==
               ~s/ERTS.registerModuleMetadata({"Hologram.Reflection": {app: "hologram"}});/
    end

    test "registers nothing when client stacktraces are disabled" do
      Application.put_env(:hologram, :client_stacktraces, false)

      assert encode_module_metadata_registration([Hologram.Reflection], nil) == ""
    end

    test "registers nothing for a module of no application" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Aaa.Bbb], nil) == ""
    end

    test "renders a module from the map without asking the VM" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{Aaa.Bbb => %{app: :my_app}}

      assert encode_module_metadata_registration([Aaa.Bbb], module_metadata) ==
               ~s/ERTS.registerModuleMetadata({"Aaa.Bbb": {app: "my_app"}});/
    end

    test "asks the VM about a module absent from the map" do
      Application.put_env(:hologram, :client_stacktraces, true)

      assert encode_module_metadata_registration([Hologram.Reflection], %{}) ==
               encode_module_metadata_registration([Hologram.Reflection], nil)
    end

    test "leaves out a module whose application the map does not know" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{Aaa.Bbb => %{app: nil}, Ccc.Ddd => %{app: :my_app}}

      assert encode_module_metadata_registration([Aaa.Bbb, Ccc.Ddd], module_metadata) ==
               ~s/ERTS.registerModuleMetadata({"Ccc.Ddd": {app: "my_app"}});/
    end

    test "escapes the module name" do
      Application.put_env(:hologram, :client_stacktraces, true)

      module_metadata = %{:"Elixir.Aaa\"Bbb\\Ccc" => %{app: :my_app}}

      assert encode_module_metadata_registration([:"Elixir.Aaa\"Bbb\\Ccc"], module_metadata) ==
               ~S'ERTS.registerModuleMetadata({"Aaa\"Bbb\\Ccc": {app: "my_app"}});'
    end

    test "registers nothing when client stacktraces are disabled, whatever the map holds" do
      Application.put_env(:hologram, :client_stacktraces, false)

      module_metadata = %{Aaa.Bbb => %{app: :my_app}}

      assert encode_module_metadata_registration([Aaa.Bbb], module_metadata) == ""
    end
  end

  describe "encode_struct_fields_registration/1" do
    setup do
      on_exit(fn -> Application.delete_env(:hologram, :client_stacktraces) end)
      :ok
    end

    test "registers the field names in the order of defstruct" do
      assert encode_struct_fields_registration([StructFixture]) ==
               ~s/ERTS.registerStructFields({"Hologram.Compiler.JsCodeTest.StructFixture": ["b", "c", "a"]});/
    end

    test "registers the __exception__ field of an exception" do
      assert encode_struct_fields_registration([FixtureError]) ==
               ~s/ERTS.registerStructFields({"Hologram.Compiler.JsCodeTest.FixtureError": ["__exception__", "message", "detail"]});/
    end

    test "sorts the modules" do
      assert encode_struct_fields_registration([Range, MapSet]) ==
               ~s/ERTS.registerStructFields({"MapSet": ["map"], "Range": ["first", "last", "step"]});/
    end

    test "leaves out a module with no struct" do
      assert encode_struct_fields_registration([Enum, Range]) ==
               encode_struct_fields_registration([Range])
    end

    test "registers nothing for a module with a hand-written __struct__/0" do
      assert encode_struct_fields_registration([HandWrittenStructFixture]) == ""
    end

    test "registers nothing for an Erlang module or one that doesn't exist" do
      assert encode_struct_fields_registration([:lists, Aaa.Bbb]) == ""
    end

    test "keys a struct type named without the Elixir prefix by its name after a colon" do
      assert encode_struct_fields_registration([:js_code_test_struct_fixture]) ==
               ~s/ERTS.registerStructFields({":js_code_test_struct_fixture": ["a"]});/
    end

    test "keys a struct type whose name has a colon after the Elixir prefix by its full name" do
      assert encode_struct_fields_registration([:"Elixir.:js_code_test_struct_fixture"]) ==
               ~s/ERTS.registerStructFields({":Elixir.:js_code_test_struct_fixture": ["b"]});/
    end

    test "registers nothing without modules" do
      assert encode_struct_fields_registration([]) == ""
    end

    test "escapes the field names" do
      assert encode_struct_fields_registration([QuotedFieldFixture]) ==
               ~S'ERTS.registerStructFields({"Hologram.Compiler.JsCodeTest.QuotedFieldFixture": ["a\"b\\c\u{3C}/script>"]});'
    end

    test "registers the field names whether client stacktraces are on or off" do
      Application.put_env(:hologram, :client_stacktraces, true)
      with_stacktraces = encode_struct_fields_registration([Range])

      Application.put_env(:hologram, :client_stacktraces, false)

      assert encode_struct_fields_registration([Range]) == with_stacktraces
      assert with_stacktraces != ""
    end
  end

  describe "encode_waiting_remote_call/4" do
    test "awaits a function in the async set the plain way" do
      async_mfas = MapSet.new([{Aaa.Bbb, :my_fun, 1}])

      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :my_fun, 1}, "x", async_mfas) ==
               ~s'(await Ref["my_fun/1"](x))'
    end

    test "awaits an Erlang function in the async set the plain way" do
      async_mfas = MapSet.new([{:aaa_bbb, :my_fun, 1}])

      assert encode_waiting_remote_call("Ref", {:aaa_bbb, :my_fun, 1}, "x", async_mfas) ==
               ~s'(await Ref["my_fun/1"](x))'
    end

    test "awaits the waiting version of an Elixir function" do
      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :my_fun, 2}, "x, y", MapSet.new()) ==
               ~s'(await Ref["my_fun@async/2"](x, y))'
    end

    test "awaits the waiting version of an Erlang function with an async port" do
      assert encode_waiting_remote_call("Ref", {:erlang, :apply, 2}, "x, y", MapSet.new()) ==
               ~s'(await Ref["apply@async/2"](x, y))'
    end

    test "awaits an Erlang function outside the :erlang module through what the interpreter finds" do
      assert encode_waiting_remote_call("Ref", {:lists, :reverse, 1}, "x", MapSet.new()) ==
               ~s'(await Interpreter.waitingFunction(Ref, "reverse", 1)(x))'
    end

    test "calls a manually ported Elixir function without a waiting version the plain way" do
      assert encode_waiting_remote_call("Ref", {Kernel, :inspect, 1}, "x", MapSet.new()) ==
               ~s'Ref["inspect/1"](x)'
    end

    test "awaits the waiting version of a manually ported Elixir function that has one" do
      assert encode_waiting_remote_call("Ref", {String, :replace, 3}, "x, y, z", MapSet.new()) ==
               ~s'(await Ref["replace@async/3"](x, y, z))'
    end

    test "calls an :erlang function without an async port the plain way" do
      assert encode_waiting_remote_call("Erlang", {:erlang, :+, 2}, "x, y", MapSet.new()) ==
               ~s'Erlang["+/2"](x, y)'
    end

    test "escapes the function name" do
      assert encode_waiting_remote_call("Ref", {:aaa_bbb, :"a\"b", 0}, "", MapSet.new()) ==
               ~S'(await Interpreter.waitingFunction(Ref, "a\"b", 0)())'

      assert encode_waiting_remote_call("Ref", {Aaa.Bbb, :"a\"b", 0}, "", MapSet.new()) ==
               ~S'(await Ref["a\"b@async/0"]())'
    end
  end
end
