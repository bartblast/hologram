defmodule Hologram.Compiler.Bytecode.ConstantTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.Constant

  alias Hologram.Compiler.Bytecode.UnsupportedError

  describe "encode/1" do
    test "integer in the safe range" do
      assert encode(-5) == "-5"
      assert encode(9_007_199_254_740_991) == "9007199254740991"
    end

    test "integer past the safe range" do
      assert encode(-9_007_199_254_740_992) == "-9007199254740992n"

      assert encode(123_456_789_012_345_678_901_234_567_890) ==
               "123456789012345678901234567890n"
    end

    test "float" do
      assert encode(1.5e300) == "Type.float(1.5e300)"
      assert encode(5.0) == "Type.float(5.0)"
    end

    test "negative zero float" do
      assert encode(-0.0) == "Type.float(-0.0)"
    end

    test "atom" do
      assert encode(:"a\"b") == ~s/Type.atom("a\\"b")/
    end

    test "text binary" do
      assert encode("a\"b") == ~s/Type.bitstring("a\\"b")/
    end

    test "empty binary" do
      assert encode("") == ~s/Type.bitstring("")/
    end

    test "binary that isn't UTF-8" do
      assert encode(<<0xFF, 0x0A>>) == ~s/Bitstring.fromHex("ff0a", 0)/
    end

    test "bitstring that isn't a whole number of bytes" do
      assert encode(<<1::3>>) == ~s/Bitstring.fromHex("20", 3)/
    end

    test "empty list" do
      assert encode([]) == "Type.list([])"
    end

    test "list" do
      assert encode([1, :a]) == ~s/Type.list([1, Type.atom("a")])/
    end

    test "tuple" do
      assert encode({1, :a}) == ~s/Type.tuple([1, Type.atom("a")])/
    end

    test "improper list" do
      assert encode([1, 2 | :a]) ==
               ~s/Type.improperList([1, 2, Type.atom("a")])/
    end

    test "empty map" do
      assert encode(%{}) == "Type.map([])"
    end

    test "map with more than 32 keys comes out sorted" do
      map = Map.new(40..1//-1, &{&1, &1})

      expected =
        1..40
        |> Enum.map_join(", ", &"[#{&1}, #{&1}]")
        |> then(&"Type.map([#{&1}])")

      assert encode(map) == expected
    end

    test "struct" do
      assert encode(%{__struct__: URI, port: 80}) ==
               ~s/Type.map([[Type.atom("__struct__"), Type.atom("Elixir.URI")], [Type.atom("port"), 80]])/
    end

    test "nested terms" do
      assert encode({:ok, [%{a: {}}, "x"]}) ==
               ~s/Type.tuple([Type.atom("ok"), Type.list([Type.map([[Type.atom("a"), Type.tuple([])]]), Type.bitstring("x")])])/
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("a+", [:export])

      header = <<"re-PCRE2", :erlang.crc32(~s'S2RP0001[2,1,null,0,"a"]')::32, 0, 0>>

      assert encode({:ok, exported}) ==
               ~s/Type.tuple([Type.atom("ok"), Type.tuple([Type.atom("re_exported_pattern"), / <>
                 ~s/#{encode(header)}, Type.bitstring("a+"), Type.list([Type.atom("export")]), / <>
                 ~S/Type.bitstring("S2RP0001[2,1,null,0,\"a\"]")])])/
    end

    test "external fun of an Erlang module" do
      assert encode(&:erlang.abs/1) ==
               ~s/Interpreter.buildFunctionCapture(Type.atom("erlang"), Type.atom("abs"), 1)/
    end

    test "external fun of an Elixir module" do
      assert encode(&Enum.map/2) ==
               ~s/Interpreter.buildFunctionCapture(Type.atom("Elixir.Enum"), Type.atom("map"), 2)/
    end

    test "external fun with a name that needs escaping" do
      fun = Function.capture(:my_mod, :"a\"b", 0)

      assert encode(fun) ==
               ~s/Interpreter.buildFunctionCapture(Type.atom("my_mod"), Type.atom("a\\"b"), 0)/
    end

    test "external fun inside a list" do
      assert encode([&:lists.reverse/1]) ==
               ~s/Type.list([Interpreter.buildFunctionCapture(Type.atom("lists"), Type.atom("reverse"), 1)])/
    end

    test "local fun" do
      assert_raise UnsupportedError,
                   ~r/^can't encode #Function<.+> as a bytecode constant$/,
                   fn ->
                     encode(fn x -> x end)
                   end
    end

    test "pid" do
      assert_raise UnsupportedError, ~r/^can't encode #PID<.+> as a bytecode constant$/, fn ->
        encode(self())
      end
    end
  end

  if String.to_integer(System.otp_release()) >= 29 do
    describe "encode/1, native records" do
      # Field order not alphabetical on purpose: the values follow the declaration order.
      test "exported record with nested values" do
        inner = :records.create(:nr, :inner, [a: 1], %{is_exported: true})
        record = :records.create(:nr, :point, [y: [inner], x: {:ok, "b"}], %{is_exported: true})

        assert encode(record) ==
                 ~s/Type.nativeRecord(Type.nativeRecordDefinition(Type.atom("nr"), Type.atom("point"), true, [Type.atom("y"), Type.atom("x")]), [Type.list([Type.nativeRecord(Type.nativeRecordDefinition(Type.atom("nr"), Type.atom("inner"), true, [Type.atom("a")]), [1])]), Type.tuple([Type.atom("ok"), Type.bitstring("b")])])/
      end

      test "unexported record" do
        record =
          :records.create(Hologram.Test.ConstantRecord, :point, [x: 1], %{is_exported: false})

        assert encode(record) ==
                 ~s/Type.nativeRecord(Type.nativeRecordDefinition(Type.atom("Elixir.Hologram.Test.ConstantRecord"), Type.atom("point"), false, [Type.atom("x")]), [1])/
      end

      test "empty record" do
        record = :records.create(:nr, :empty, [], %{is_exported: true})

        assert encode(record) ==
                 ~s/Type.nativeRecord(Type.nativeRecordDefinition(Type.atom("nr"), Type.atom("empty"), true, []), [])/
      end
    end
  end
end
