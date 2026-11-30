defmodule Hologram.Sync.RequestTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Request

  alias Hologram.Runtime.Serializer

  @id_1 "02y1zRviSAYGVwSyzxs4pt"
  @id_2 "02y1zRviSAYGVwSyzxs4pu"

  describe "decode/1" do
    test "the ops, in order" do
      {:ok, request} =
        encode([
          ["release", "key_1"],
          ["subscribe", "key_2", "MyApp.Page", "products", [4, "sa"]],
          ["release", "key_3"]
        ])

      assert [
               {:release, "key_1"},
               {:subscribe, "key_2", "MyApp.Page", "products", encoded_args},
               {:release, "key_3"}
             ] = decode(request)

      assert is_binary(encoded_args)
    end

    test "no ops" do
      {:ok, request} = encode([])

      assert decode(request) == []
    end

    test "shares no memory with the request" do
      key = String.duplicate("a", 100)
      {:ok, request} = encode([["release", key], ["release", key]])

      assert [{:release, key_1}, {:release, key_2}] = decode(request)
      assert :binary.referenced_byte_size(key_1) == 100
      assert :binary.referenced_byte_size(key_2) == 100
    end
  end

  describe "decode_args/1" do
    # The encoded arguments of a subscribe whose arguments a body spells the given way.
    defp encode_args(spelling) do
      {:ok, request} = encode([["subscribe", "my_key", "MyApp.Page", "products", spelling]])
      [{:subscribe, _key, _module, _field, encoded_args}] = decode(request)

      encoded_args
    end

    # The arguments as a browser sends them, nested in the body.
    defp spell_args(args) do
      args
      |> Serializer.serialize!()
      |> Jason.decode!()
    end

    test "arguments" do
      encoded_args =
        ["shoes", :b, 1]
        |> spell_args()
        |> encode_args()

      assert decode_args(encoded_args) == ["shoes", :b, 1]
    end

    test "no arguments" do
      encoded_args =
        []
        |> spell_args()
        |> encode_args()

      assert decode_args(encoded_args) == []
    end

    test "nil for ones naming an atom this build doesn't have" do
      atom = "my_unknown_#{System.unique_integer([:positive])}"
      encoded_args = encode_args([4, %{"t" => "l", "d" => ["a" <> atom]}])

      assert decode_args(encoded_args) == nil
    end

    test "nil for ones that aren't a list" do
      encoded_args =
        %{a: 1}
        |> spell_args()
        |> encode_args()

      assert decode_args(encoded_args) == nil
    end

    test "nil for ones that aren't a term's spelling" do
      Enum.each([nil, "my_args", %{}, [], [4, ["a"]], [99, "sa"]], fn spelling ->
        encoded_args = encode_args(spelling)

        assert decode_args(encoded_args) == nil
      end)
    end
  end

  describe "encode/1" do
    test "a hold, with numbers past 2^53 and without one" do
      rows = [[@id_1, "9007199254740993"], [@id_2, nil]]

      {:ok, request} = encode([["hold", %{"MyApp.Task" => rows}]])

      assert decode(request) == [
               {:hold, [{"MyApp.Task", [{@id_1, 9_007_199_254_740_993}, {@id_2, nil}]}]}
             ]
    end

    test "a hold of no rows" do
      {:ok, request} = encode([["hold", %{}], ["hold", %{"MyApp.Task" => []}]])

      assert decode(request) == [{:hold, []}, {:hold, [{"MyApp.Task", []}]}]
    end

    test "refuses a hold that isn't rows by label" do
      assert encode([["hold", []]]) == :error
      assert encode([["hold", "MyApp.Task", []]]) == :error
      assert encode([["hold", %{"MyApp.Task" => %{}}]]) == :error
      assert encode([["hold", %{"MyApp.Task" => [@id_1]}]]) == :error
      assert encode([["hold", %{"MyApp.Task" => [[@id_1]]}]]) == :error
    end

    test "refuses a hold naming an id this app doesn't generate" do
      assert encode([["hold", %{"MyApp.Task" => [["my_id", "1"]]}]]) == :error
      assert encode([["hold", %{"MyApp.Task" => [[1, "1"]]}]]) == :error
      assert encode([["hold", %{"MyApp.Task" => [[nil, "1"]]}]]) == :error
    end

    test "refuses a hold with a number that isn't a string of digits" do
      too_long = String.duplicate("1", 20)

      Enum.each([1, "", "-1", "1.5", "1\n", "a", too_long, []], fn seq ->
        assert encode([["hold", %{"MyApp.Task" => [[@id_1, seq]]}]]) == :error
      end)
    end

    test "refuses all ops when one is unknown" do
      assert encode([["release", "my_key"], ["my_op", "my_key"]]) == :error
    end

    test "refuses an op with the wrong number of parts" do
      assert encode([["release"]]) == :error
      assert encode([["release", "my_key", "other_key"]]) == :error
      assert encode([["subscribe", "my_key", "MyApp.Page", "products"]]) == :error
    end

    test "refuses an op whose key, module or field isn't a string" do
      assert encode([["release", 1]]) == :error
      assert encode([["subscribe", nil, "MyApp.Page", "products", []]]) == :error
      assert encode([["subscribe", "my_key", %{}, "products", []]]) == :error
      assert encode([["subscribe", "my_key", "MyApp.Page", ["products"], []]]) == :error
    end

    test "refuses an op that isn't a list" do
      assert encode(["release"]) == :error
      assert encode([%{"release" => "my_key"}]) == :error
      assert encode([nil]) == :error
    end

    test "refuses ops that aren't a list" do
      assert encode(nil) == :error
      assert encode(%{}) == :error
      assert encode("release") == :error
    end
  end

  describe "parse_token/1" do
    test "a token" do
      assert parse_token("my_token") == {:ok, "my_token"}
    end

    test "shares no memory with the body" do
      body = String.duplicate("a", 1_000)
      {:ok, token} = parse_token(binary_part(body, 0, 64))

      assert :binary.referenced_byte_size(token) == 64
    end

    test "refuses one longer than any session's" do
      assert {:ok, _token} = parse_token(String.duplicate("a", 64))
      assert parse_token(String.duplicate("a", 65)) == :error
    end

    test "refuses one that isn't a string" do
      assert parse_token(nil) == :error
      assert parse_token(1) == :error
      assert parse_token(["my_token"]) == :error
    end
  end

  describe "size/1" do
    test "the bytes of the request and what any request takes" do
      assert size("my_request") == 260
    end
  end

  describe "too_big?/1" do
    # A body whose external format takes the given number of bytes.
    defp build_body(size) do
      empty_size = :erlang.external_size(%{"ops" => ""})

      %{"ops" => String.duplicate("a", size - empty_size)}
    end

    test "false for a body of a megabyte" do
      refute too_big?(build_body(1_000_000))
    end

    test "true for a body over a megabyte" do
      assert too_big?(build_body(1_000_001))
    end
  end
end
