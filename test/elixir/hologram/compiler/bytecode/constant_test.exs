defmodule Hologram.Compiler.Bytecode.ConstantTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.Constant

  describe "encode/1" do
    test "integer" do
      assert encode(-5) == "Type.integer(-5n)"
    end

    test "big integer" do
      assert encode(123_456_789_012_345_678_901_234_567_890) ==
               "Type.integer(123456789012345678901234567890n)"
    end

    test "float" do
      assert encode(1.5e300) == "Type.float(1.5e300)"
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

    test "improper list" do
      assert encode([1, 2 | :a]) ==
               ~s/Type.improperList([Type.integer(1n), Type.integer(2n), Type.atom("a")])/
    end

    test "empty map" do
      assert encode(%{}) == "Type.map([])"
    end

    test "map with more than 32 keys comes out sorted" do
      map = Map.new(40..1//-1, &{&1, &1})

      expected =
        1..40
        |> Enum.map_join(", ", &"[Type.integer(#{&1}n), Type.integer(#{&1}n)]")
        |> then(&"Type.map([#{&1}])")

      assert encode(map) == expected
    end

    test "struct" do
      assert encode(%{__struct__: URI, port: 80}) ==
               ~s/Type.map([[Type.atom("__struct__"), Type.atom("Elixir.URI")], [Type.atom("port"), Type.integer(80n)]])/
    end

    test "nested terms" do
      assert encode({:ok, [%{a: {}}, "x"]}) ==
               ~s/Type.tuple([Type.atom("ok"), Type.list([Type.map([[Type.atom("a"), Type.tuple([])]]), Type.bitstring("x")])])/
    end

    test "fun" do
      assert_raise ArgumentError, ~r/^can't encode &:erlang.abs\/1 as a bytecode constant$/, fn ->
        encode(&:erlang.abs/1)
      end
    end

    test "pid" do
      assert_raise ArgumentError, ~r/^can't encode #PID<.+> as a bytecode constant$/, fn ->
        encode(self())
      end
    end
  end
end
