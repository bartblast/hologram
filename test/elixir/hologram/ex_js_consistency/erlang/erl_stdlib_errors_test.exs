defmodule Hologram.ExJsConsistency.Erlang.ErlStdlibErrorsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erl_stdlib_errors_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @badopt_error_info [error_info: %{cause: :badopt, module: :erl_stdlib_errors}]
  @error_info [error_info: %{module: :erl_stdlib_errors}]
  @non_atom_cause_error_info [error_info: %{cause: {:badopt}, module: :erl_stdlib_errors}]

  # The leaf is nested 50,000 levels deep, as in the JavaScript tests.
  defp deep_iolist(leaf) do
    Enum.reduce(1..25_000, leaf, fn _index, iolist -> [1, [1, iolist, 2] | <<2>>] end)
  end

  defp ets_error_info(cause) do
    [error_info: %{cause: cause, module: :erl_stdlib_errors}]
  end

  defp format_io_error(function, args, cause) do
    stacktrace = [
      {:io, function, args, [error_info: %{cause: cause, module: :erl_stdlib_errors}]}
    ]

    # OTP gives some texts as nested chardata, and the client gives each as a binary.
    :badarg
    |> :erl_stdlib_errors.format_error(stacktrace)
    |> Map.new(fn {key, text} -> {key, IO.chardata_to_string(text)} end)
  end

  defp format_json_error(reason, cause \\ nil) do
    error_info = if cause, do: %{cause: cause}, else: %{}

    stacktrace = [
      {:json, :decode, ["[1, 2"], [error_info: Map.put(error_info, :module, :erl_stdlib_errors)]}
    ]

    # OTP gives the text as nested chardata, and the client gives it as a binary.
    reason
    |> :erl_stdlib_errors.format_error(stacktrace)
    |> Map.new(fn {key, text} -> {key, IO.chardata_to_string(text)} end)
  end

  describe "format_error/2" do
    test "returns an empty map when the module has no formatter" do
      stacktrace = [{:some_module, :f, [1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the frame carries no error_info" do
      stacktrace = [{:some_module, :f, [1], []}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "consults only the first stacktrace frame" do
      stacktrace = [
        {:some_module, :f, [1], @error_info},
        {:maps, :get, [:a, :b], @error_info}
      ]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the module is not an atom" do
      stacktrace = [{{:maps}, :get, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "binary at: bad position" do
      stacktrace = [{:binary, :at, ["abc", :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "binary at: negative position" do
      stacktrace = [{:binary, :at, ["abc", -1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary at: bitstring subject" do
      stacktrace = [{:binary, :at, [<<1::1>>, 0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary at: valid arguments produce no fragments" do
      stacktrace = [{:binary, :at, ["abc", 10], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "binary bin_to_list/1: not a binary" do
      stacktrace = [{:binary, :bin_to_list, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary bin_to_list/2: delegates to the part clauses" do
      stacktrace = [{:binary, :bin_to_list, ["abc", {1, 5}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary bin_to_list/3: delegates to the part clauses" do
      stacktrace = [{:binary, :bin_to_list, ["abc", 1, 5], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
    end

    test "binary compile_pattern: not a valid pattern" do
      stacktrace = [{:binary, :compile_pattern, [""], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid pattern"
             }
    end

    test "binary copy: bad subject and count" do
      stacktrace = [{:binary, :copy, [:x, -1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "out of range"
             }
    end

    test "binary decode_hex: odd number of bytes" do
      stacktrace = [{:binary, :decode_hex, ["abc"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "must contain an even number of bytes"
             }
    end

    test "binary decode_hex: not hex digits" do
      stacktrace = [{:binary, :decode_hex, ["zz"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "must only contain hex digits 0-9, A-F, and a-f"
             }
    end

    test "binary decode_hex: not a binary" do
      stacktrace = [{:binary, :decode_hex, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary decode_hex: bitstring subject" do
      stacktrace = [{:binary, :decode_hex, [<<1::1>>], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary decode_unsigned/1: not a binary" do
      stacktrace = [{:binary, :decode_unsigned, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary decode_unsigned/2: bad endianness" do
      stacktrace = [{:binary, :decode_unsigned, ["abc", :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "must be 'big' or 'little'"
             }
    end

    test "binary decode_unsigned/2: bad subject and endianness" do
      stacktrace = [{:binary, :decode_unsigned, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "must be 'big' or 'little'"
             }
    end

    test "binary decode_unsigned/2: bitstring subject" do
      stacktrace = [{:binary, :decode_unsigned, [<<1::3>>, :little], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary encode_hex/1: not a binary" do
      stacktrace = [{:binary, :encode_hex, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary encode_hex/2: bad subject and case" do
      stacktrace = [{:binary, :encode_hex, [:x, :y], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not 'uppercase' or 'lowercase'"
             }
    end

    test "binary encode_hex/2: lowercase is valid" do
      stacktrace = [{:binary, :encode_hex, [<<1::1>>, :lowercase], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary encode_hex/2: uppercase is valid" do
      stacktrace = [{:binary, :encode_hex, [<<1::1>>, :uppercase], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary encode_unsigned/1: not an integer" do
      stacktrace = [{:binary, :encode_unsigned, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "binary encode_unsigned/1: negative integer" do
      stacktrace = [{:binary, :encode_unsigned, [-1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "binary encode_unsigned/2: bad endianness" do
      stacktrace = [{:binary, :encode_unsigned, [1, :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "must be 'big' or 'little'"
             }
    end

    test "binary encode_unsigned/2: bad value and endianness" do
      stacktrace = [{:binary, :encode_unsigned, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "must be 'big' or 'little'"
             }
    end

    test "binary first: empty binary" do
      stacktrace = [{:binary, :first, [""], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "a zero-sized binary is not allowed"
             }
    end

    test "binary first: not a binary" do
      stacktrace = [{:binary, :first, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary join: not a list of binaries" do
      stacktrace = [{:binary, :join, [["a", :x], ","], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of binaries"
             }
    end

    test "binary join: improper list" do
      stacktrace = [{:binary, :join, [["a" | "b"], ","], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a proper list"}
    end

    test "binary join: not a list" do
      stacktrace = [{:binary, :join, [:x, ","], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "binary join: bad separator hides the bad list" do
      stacktrace = [{:binary, :join, [:x, :y], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a binary"}
    end

    test "binary last: empty binary" do
      stacktrace = [{:binary, :last, [""], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "a zero-sized binary is not allowed"
             }
    end

    test "binary list_to_bin: not an iodata term" do
      stacktrace = [{:binary, :list_to_bin, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "binary longest_common_prefix: not a flat list of binaries" do
      stacktrace = [{:binary, :longest_common_prefix, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a flat list of binaries"
             }
    end

    test "binary longest_common_suffix: not a flat list of binaries" do
      stacktrace = [{:binary, :longest_common_suffix, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a flat list of binaries"
             }
    end

    test "binary match/2: bad subject and pattern" do
      stacktrace = [{:binary, :match, [:x, :y], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not a valid pattern"
             }
    end

    test "binary match/2: empty binary pattern" do
      stacktrace = [{:binary, :match, ["abc", ""], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid pattern"
             }
    end

    test "binary match/2: compiled pattern is valid" do
      compiled_pattern = :binary.compile_pattern("b")
      stacktrace = [{:binary, :match, ["abc", compiled_pattern], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "binary match/3: scope not wholly inside binary" do
      stacktrace = [{:binary, :match, ["abc", "b", [scope: {0, 10}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "specified part is not wholly inside binary"
             }
    end

    test "binary match/3: bad options" do
      stacktrace = [{:binary, :match, ["abc", "b", [:x]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "invalid options"}
    end

    test "binary matches: delegates to the match clauses" do
      stacktrace = [{:binary, :matches, ["abc", ""], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid pattern"
             }
    end

    test "binary part: position inside the binary" do
      stacktrace = [{:binary, :part, ["abcde", {4, 2}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary part: negative position" do
      stacktrace = [{:binary, :part, ["abcde", {-1, 2}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary part: not a 2-tuple" do
      stacktrace = [{:binary, :part, ["abcde", {1, 2, 3}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid {Pos,Length} tuple"
             }
    end

    test "binary part: non-integer position" do
      stacktrace = [{:binary, :part, ["abcde", {:a, 1}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid {Pos,Length} tuple"
             }
    end

    test "binary part: non-integer length" do
      stacktrace = [{:binary, :part, ["abcde", {1, :a}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid {Pos,Length} tuple"
             }
    end

    test "binary part: bitstring subject" do
      stacktrace = [{:binary, :part, [<<1::3>>, {0, 0}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary part: not a binary" do
      stacktrace = [{:binary, :part, [:a, {0, 0}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary part: not a binary with position past the end" do
      stacktrace = [{:binary, :part, [:a, {6, 0}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary part: not a binary with negative position" do
      stacktrace = [{:binary, :part, [:a, {-1, 0}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "out of range"
             }
    end

    test "binary part: not a binary and not a tuple" do
      stacktrace = [{:binary, :part, [:a, :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not a valid {Pos,Length} tuple"
             }
    end

    test "binary part/3: length out of range" do
      stacktrace = [{:binary, :part, ["abcde", 4, 2], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
    end

    test "binary part/3: position past the end" do
      stacktrace = [{:binary, :part, ["abcde", 6, 0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary part/3: negative position" do
      stacktrace = [{:binary, :part, ["abcde", -1, 2], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "binary part/3: position past the end and non-integer length" do
      stacktrace = [{:binary, :part, ["abcde", 6, :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "not an integer"}
    end

    test "binary part/3: no valid argument" do
      stacktrace = [{:binary, :part, [:a, :x, :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not an integer",
               3 => "not an integer"
             }
    end

    test "binary referenced_byte_size: not a binary" do
      stacktrace = [{:binary, :referenced_byte_size, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "binary referenced_byte_size: bitstring subject" do
      stacktrace = [{:binary, :referenced_byte_size, [<<1::3>>], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is a bitstring (expected a binary)"
             }
    end

    test "binary replace/3: bad replacement" do
      stacktrace = [{:binary, :replace, ["abc", "b", :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a valid replacement"
             }
    end

    test "binary replace/4: badopt cause adds the options fragment" do
      stacktrace = [{:binary, :replace, ["abc", "b", "x", [:y]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{4 => "invalid options"}
    end

    test "binary replace/4: bad replacement with badopt cause" do
      stacktrace = [{:binary, :replace, ["abc", "b", :x, [:y]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a valid replacement",
               4 => "invalid options"
             }
    end

    test "binary replace/4: non-atom cause adds no options fragment" do
      stacktrace = [{:binary, :replace, ["abc", "b", :x, [:y]], @non_atom_cause_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a valid replacement"
             }
    end

    test "binary replace/4: valid arguments without cause blame the options" do
      stacktrace = [{:binary, :replace, ["abc", "b", "x", [:y]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{4 => "invalid options"}
    end

    test "binary split/2: bad pattern" do
      stacktrace = [{:binary, :split, ["abc", :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid pattern"
             }
    end

    test "binary split/3: bad options" do
      stacktrace = [{:binary, :split, ["abc", "b", [:x]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "invalid options"}
    end

    test "binary unhex: not a valid hex" do
      stacktrace = [{:binary, :unhex, ["zz"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "zz is not a valid hex"
             }
    end

    test "binary unhex: invalid UTF-8" do
      stacktrace = [{:binary, :unhex, [<<255>>], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => <<255, " is not a valid hex">>
             }
    end

    test "ets delete/1: access cause" do
      stacktrace = [{:ets, :delete, [:my_table], ets_error_info(:access)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier refers to an ETS table with insufficient access rights"
             }
    end

    test "ets delete/1: id cause" do
      stacktrace = [{:ets, :delete, [make_ref()], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets delete/1: type cause with a reference" do
      stacktrace = [{:ets, :delete, [make_ref()], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid table identifier"
             }
    end

    test "ets delete/1: type cause with another term" do
      stacktrace = [{:ets, :delete, [1], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a table identifier"
             }
    end

    test "ets delete/2: access cause" do
      stacktrace = [{:ets, :delete, [:my_table, :a], ets_error_info(:access)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier refers to an ETS table with insufficient access rights"
             }
    end

    test "ets delete/2: id cause" do
      stacktrace = [{:ets, :delete, [make_ref(), :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets delete/2: type cause with a reference" do
      stacktrace = [{:ets, :delete, [make_ref(), :a], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid table identifier"
             }
    end

    test "ets delete/2: type cause with another term" do
      stacktrace = [{:ets, :delete, [1, :a], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a table identifier"
             }
    end

    test "ets delete_object: the table's cause and a bad object" do
      id_message = "the table identifier does not refer to an existing ETS table"

      for {args, cause, expected} <- [
            {[:my_table, {1}], :none, %{}},
            {[:my_table, {}], :none, %{2 => "is an empty tuple"}},
            {[:my_table, [{1}]], :none, %{2 => "not a tuple"}},
            {[:my_table, {1}], :id, %{1 => id_message}},
            {[:my_table, :a], :id, %{1 => id_message, 2 => "not a tuple"}},
            {[:my_table, :a | :b], :none, %{2 => "not a tuple"}}
          ] do
        stacktrace = [{:ets, :delete_object, args, ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets give_away: the table's cause, the owner causes and a bad process" do
      id_message = "the table identifier does not refer to an existing ETS table"
      owned_message = "the process is already the owner of the table"
      not_owned_message = "the current process is not the owner"

      for {args, cause, expected} <- [
            {[:my_table, self(), :a], :none, %{2 => "the pid refers to a terminated process"}},
            {[:my_table, :a, :a], :none, %{2 => "not a pid"}},
            {[:my_table, self(), :a], :id, %{1 => id_message}},
            {[:my_table, :a, :a], :id, %{1 => id_message, 2 => "not a pid"}},
            {[:my_table, self(), :a], :owner, %{2 => owned_message}},
            {[:my_table, :a, :a], :owner, %{2 => owned_message}},
            {[:my_table, self(), :a], :not_owner, %{2 => not_owned_message}},
            {[:my_table, :a, :a], :not_owner, %{2 => not_owned_message}},
            # Other arguments are formatted by the cause alone.
            {3, :owner, %{}},
            {3, :id, %{1 => id_message}},
            {[:my_table, :a], :none, %{}},
            {[:my_table, :a | :a], :none, %{}}
          ] do
        stacktrace = [{:ets, :give_away, args, ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets insert: access cause" do
      stacktrace = [{:ets, :insert, [:my_table, {1}], ets_error_info(:access)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier refers to an ETS table with insufficient access rights"
             }
    end

    test "ets insert: bad object with a cause" do
      stacktrace = [{:ets, :insert, [:my_table, :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table",
               2 => "not a tuple"
             }
    end

    test "ets insert: empty tuple" do
      stacktrace = [{:ets, :insert, [:my_table, {}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "is an empty tuple"}
    end

    test "ets insert: id cause" do
      stacktrace = [{:ets, :insert, [:my_table, []], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets insert: improper list" do
      stacktrace = [{:ets, :insert, [:my_table, [{1} | {2}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a non-empty tuple or a list of non-empty tuples"
             }
    end

    test "ets insert: list with an empty tuple" do
      stacktrace = [{:ets, :insert, [:my_table, [{1}, {}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a non-empty tuple or a list of non-empty tuples"
             }
    end

    test "ets insert: list with a term that is not a tuple" do
      stacktrace = [{:ets, :insert, [:my_table, [{1}, :a]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a non-empty tuple or a list of non-empty tuples"
             }
    end

    test "ets insert: neither a tuple nor a list" do
      stacktrace = [{:ets, :insert, [:my_table, :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a tuple"}
    end

    test "ets insert: type cause with a reference" do
      stacktrace = [{:ets, :insert, [make_ref(), {1}], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid table identifier"
             }
    end

    test "ets insert: type cause with another term" do
      stacktrace = [{:ets, :insert, [1, {1}], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a table identifier"
             }
    end

    test "ets insert: a tuple smaller than keypos gives no fragments" do
      stacktrace = [{:ets, :insert, [:my_table, {1}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "ets insert: a list with a tuple smaller than keypos gives no fragments" do
      stacktrace = [{:ets, :insert, [:my_table, [{1}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "ets insert: improper arguments are formatted by the first two" do
      stacktrace = [{:ets, :insert, [:my_table, {} | :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table",
               2 => "is an empty tuple"
             }
    end

    test "ets insert_new: formatted as insert" do
      id_message = "the table identifier does not refer to an existing ETS table"

      for {objects, cause, expected} <- [
            {{1}, :none, %{}},
            {{}, :none, %{2 => "is an empty tuple"}},
            {[{1}, :a], :none, %{2 => "not a non-empty tuple or a list of non-empty tuples"}},
            {[{1}], :id, %{1 => id_message}},
            {:a, :id, %{1 => id_message, 2 => "not a tuple"}}
          ] do
        stacktrace = [{:ets, :insert_new, [:my_table, objects], ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets internal_delete_all: the table's cause" do
      for {cause, message} <- [
            access: "the table identifier refers to an ETS table with insufficient access rights",
            id: "the table identifier does not refer to an existing ETS table",
            type: "not an atom or a table identifier"
          ] do
        stacktrace = [{:ets, :internal_delete_all, [1, :undefined], ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => message}
      end
    end

    test "ets lookup: access cause" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(:access)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier refers to an ETS table with insufficient access rights"
             }
    end

    test "ets lookup: id cause" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets lookup: table_type cause" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(:table_type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 =>
                 "the table identifier refers to an ETS table of a type not supported by this operation"
             }
    end

    test "ets lookup: type cause with a reference" do
      stacktrace = [{:ets, :lookup, [make_ref(), :a], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid table identifier"
             }
    end

    test "ets lookup: type cause with another term" do
      stacktrace = [{:ets, :lookup, [1, :a], ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a table identifier"
             }
    end

    test "ets lookup: type cause with an arity" do
      stacktrace = [{:ets, :lookup, 2, ets_error_info(:type)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a table identifier"
             }
    end

    test "ets lookup_element: the table's cause, a missing key and a bad position" do
      id_message = "the table identifier does not refer to an existing ETS table"
      key_message = "not a key that exists in the table"
      size_message = "position is greater than the size of the object"

      for {position, cause, expected} <- [
            {1, :none, %{3 => size_message}},
            {0, :none, %{3 => "out of range"}},
            {:b, :none, %{3 => "not an integer"}},
            {1, :badkey, %{2 => key_message}},
            {0, :badkey, %{2 => key_message, 3 => "out of range"}},
            {1, :id, %{1 => id_message}},
            {:b, :id, %{1 => id_message, 3 => "not an integer"}}
          ],
          rest <- [[], [:my_default]] do
        args = [:my_table, :a, position | rest]
        stacktrace = [{:ets, :lookup_element, args, ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets lookup_element: other arguments are formatted by the cause alone" do
      for args <- [3, [:my_table, :a], [:my_table, :a | 0], [:my_table, :a, 0, 1, 2]],
          {cause, expected} <- [
            none: %{},
            id: %{1 => "the table identifier does not refer to an existing ETS table"}
          ] do
        stacktrace = [{:ets, :lookup_element, args, ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets new: name already exists" do
      stacktrace = [{:ets, :new, [:my_table, []], ets_error_info(:already_exists)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "table name already exists"
             }
    end

    test "ets new: bad options" do
      stacktrace = [{:ets, :new, [:my_table, [:abc]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "invalid options"}
    end

    test "ets new: name not an atom" do
      stacktrace = [{:ets, :new, [1, []], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "ets new: options not a list" do
      stacktrace = [{:ets, :new, [:my_table, :abc], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "ets new: options an improper list" do
      stacktrace = [{:ets, :new, [:my_table, [:set | :abc]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "ets new: bad name and options" do
      stacktrace = [{:ets, :new, [1, :abc], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a list"
             }
    end

    test "ets new: bad name with already_exists cause" do
      stacktrace = [{:ets, :new, [1, []], ets_error_info(:already_exists)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "ets new: an arity without a cause gives no fragments" do
      stacktrace = [{:ets, :new, 2, @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "ets new: improper arguments without a cause give no fragments" do
      stacktrace = [{:ets, :new, [1 | :abc], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "ets next, next_lookup, prev and prev_lookup: bad key" do
      for fun <- [:next, :next_lookup, :prev, :prev_lookup], args <- [[:my_table, :a], 2] do
        stacktrace = [{:ets, fun, args, @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 2 => "not a key that exists in the table"
               }
      end
    end

    test "ets next, next_lookup, prev and prev_lookup: id cause" do
      for fun <- [:next, :next_lookup, :prev, :prev_lookup] do
        stacktrace = [{:ets, fun, [:my_table, :a], ets_error_info(:id)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 1 => "the table identifier does not refer to an existing ETS table"
               }
      end
    end

    test "ets rename: name already exists" do
      stacktrace = [{:ets, :rename, [:my_table, :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "table name already exists"
             }
    end

    test "ets rename: bad table name" do
      stacktrace = [{:ets, :rename, [:my_table, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid table name (must be an atom)"
             }
    end

    test "ets rename: id cause" do
      stacktrace = [{:ets, :rename, [:my_table, :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets rename: bad table name with a cause" do
      stacktrace = [{:ets, :rename, [:my_table, 1], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table",
               2 => "invalid table name (must be an atom)"
             }
    end

    test "ets rename: an arity or improper arguments without a cause give no fragments" do
      for args <- [2, [:my_table | 1]] do
        stacktrace = [{:ets, :rename, args, @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "ets info, internal_select_delete, safe_fixtable, select_replace, setopts and slot: a bad second argument, or only the table for a table cause" do
      args = [:my_table, -1]
      id_message = "the table identifier does not refer to an existing ETS table"

      for {fun, message} <- [
            info: "not a valid info item",
            internal_select_delete: "not a valid match specification",
            safe_fixtable: "not a boolean value",
            select_replace: "not a valid match specification",
            setopts: "invalid options",
            slot: "out of range"
          ],
          {args_or_arity, error_info, expected} <- [
            {args, @error_info, %{2 => message}},
            {2, @error_info, %{2 => message}},
            {args, ets_error_info(:id), %{1 => id_message}}
          ] do
        stacktrace = [{:ets, fun, args_or_arity, error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets match, match_object, select and select_reverse with 1 arg: a bad continuation, whatever the cause" do
      for fun <- [:match, :match_object, :select, :select_reverse],
          error_info <- [@error_info | Enum.map([:access, :id, :type, :abc], &ets_error_info/1)] do
        stacktrace = [{:ets, fun, [:a], error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 1 => "invalid continuation"
               }
      end
    end

    test "ets match, match_object, select and select_reverse with 1 or 3 args: an arity or improper arguments without a cause give no fragments" do
      for fun <- [:match, :match_object, :select, :select_reverse],
          args <- [1, 3, [:a, :a | :a]] do
        stacktrace = [{:ets, fun, args, @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "ets match, match_object, select and select_reverse with 3 args: the table's cause and a bad limit" do
      access_message =
        "the table identifier refers to an ETS table with insufficient access rights"

      id_message = "the table identifier does not refer to an existing ETS table"
      type_message = "not an atom or a table identifier"
      spec = [{:_, [], [:"$_"]}]

      # For match and match_object the second argument is a pattern, which can be any term.
      for {table, limit, error_info, expected} <- [
            {:my_table, 1, @error_info, %{}},
            {:my_table, 0, @error_info, %{3 => "out of range"}},
            {:my_table, -1, @error_info, %{3 => "out of range"}},
            {:my_table, 1.5, @error_info, %{3 => "not an integer"}},
            {:my_table, :a, @error_info, %{3 => "not an integer"}},
            {:my_table, 2 ** 64, @error_info, %{}},
            {:my_table, 1, ets_error_info(:access), %{1 => access_message}},
            {:my_table, 1, ets_error_info(:id), %{1 => id_message}},
            {1, 1, ets_error_info(:type), %{1 => type_message}},
            {:my_table, 0, ets_error_info(:id), %{1 => id_message, 3 => "out of range"}}
          ],
          {fun, second_arg} <- [match: :a, match_object: :a, select: spec, select_reverse: spec] do
        stacktrace = [{:ets, fun, [table, second_arg, limit], error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets match_spec_compile: a bad match spec" do
      for {args_or_arity, expected} <- [
            {[:a], %{1 => "not a valid match specification"}},
            {1, %{}},
            {[:a, :a], %{}}
          ],
          reason <- [:badarg, :system_limit] do
        stacktrace = [{:ets, :match_spec_compile, args_or_arity, @error_info}]

        assert :erl_stdlib_errors.format_error(reason, stacktrace) == expected
      end
    end

    test "ets select, select_count and select_reverse: a bad match spec, or only the table for a table cause" do
      args = [:my_table, :a]
      id_message = "the table identifier does not refer to an existing ETS table"

      for {args_or_arity, error_info, expected} <- [
            {args, @error_info, %{2 => "not a valid match specification"}},
            {args, ets_error_info(:id), %{1 => id_message}},
            {2, @error_info, %{}},
            {[:my_table | :a], @error_info, %{}}
          ],
          fun <- [:select, :select_count, :select_reverse],
          reason <- [:badarg, :system_limit] do
        stacktrace = [{:ets, fun, args_or_arity, error_info}]

        assert :erl_stdlib_errors.format_error(reason, stacktrace) == expected
      end
    end

    test "ets select and select_reverse with 3 args: the match spec, a bad one" do
      for spec <- [:a, [], [:a], [{:_, [], [:"$_"]} | :a], [{:_, [], []}], make_ref()],
          fun <- [:select, :select_reverse] do
        stacktrace = [{:ets, fun, [:my_table, spec, 1], @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 2 => "not a valid match specification"
               }
      end
    end

    test "ets select and select_reverse with 3 args: the match spec, a compiled one is fine" do
      compiled_spec = :ets.match_spec_compile([{:_, [], [:"$_"]}])

      for {limit, expected} <- [{1, %{}}, {0, %{3 => "out of range"}}],
          fun <- [:select, :select_reverse] do
        stacktrace = [{:ets, fun, [:my_table, compiled_spec, limit], @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets select and select_reverse with 3 args: the match spec, a bad one with other bad arguments" do
      id_message = "the table identifier does not refer to an existing ETS table"
      spec_message = "not a valid match specification"

      for {limit, error_info, expected} <- [
            {0, @error_info, %{2 => spec_message, 3 => "out of range"}},
            {1, ets_error_info(:id), %{1 => id_message, 2 => spec_message}},
            {1.5, ets_error_info(:id),
             %{1 => id_message, 2 => spec_message, 3 => "not an integer"}}
          ],
          fun <- [:select, :select_reverse] do
        stacktrace = [{:ets, fun, [:my_table, :a, limit], error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    @tag server_only: "the client gives no fragments instead of raising"
    test "ets select and select_reverse with 3 args: the match spec, one past the system limit raises" do
      deep = Enum.reduce(1..50_000, [], fn _index, list -> [list] end)

      for fun <- [:select, :select_reverse] do
        stacktrace = [{:ets, fun, [:my_table, [{:_, [], [deep]}], 0], ets_error_info(:id)}]

        assert_raise SystemLimitError, fn ->
          :erl_stdlib_errors.format_error(:badarg, stacktrace)
        end
      end
    end

    test "ets update_counter: the table's cause, a bad operation and a bad default" do
      counter_message = "the value in the given position, in the object, is not an integer"
      id_message = "the table identifier does not refer to an existing ETS table"
      key_message = "not a key that exists in the table"
      keypos_message = "the position is the same as the key position"
      op_message = "not a valid update operation"
      position_message = "the position in the update operation is out of range"
      size_message = "default tuple too small"

      for {args, cause, expected} <- [
            {[1], :none, %{3 => counter_message}},
            {[{1, 1}], :none, %{3 => counter_message}},
            {[{1, 1, 1, 1}], :none, %{3 => counter_message}},
            {[[{1, 1}, {1, 1, 1, 1}, 1]], :none, %{3 => counter_message}},
            {[:b], :none, %{3 => op_message}},
            {[{1, 1, 1}], :none, %{3 => op_message}},
            {[{1, 1, 1, :b}], :none, %{3 => op_message}},
            {[[{1, 1}, :b]], :none, %{3 => op_message}},
            {[[:b | 1]], :none, %{3 => op_message}},
            {[{1, 1}], :badkey, %{2 => key_message}},
            {[:b], :badkey, %{2 => key_message, 3 => op_message}},
            {[:b], :keypos, %{3 => keypos_message}},
            {[:b], :position, %{3 => position_message}},
            {[{1, 1}], :default, %{}},
            {[{1, 1}], :id, %{1 => id_message}},
            {[:b], :id, %{1 => id_message, 3 => op_message}},
            {[{1, 1}, {:c}], :none, %{3 => counter_message}},
            {[:b, {:c}], :none, %{3 => op_message}},
            {[{1, 1}, {}], :none, %{4 => "is an empty tuple"}},
            {[:b, :c], :none, %{3 => op_message, 4 => "not a tuple"}},
            {[:b, :c], :badkey, %{2 => key_message, 3 => op_message, 4 => "not a tuple"}},
            {[:b, :c], :keypos, %{3 => keypos_message, 4 => "not a tuple"}},
            {[:b, :c], :position, %{3 => position_message}},
            {[{1, 1}, {:c}], :default, %{4 => size_message}},
            {[:b, :c], :id, %{1 => id_message}},
            {[[{1, 1} | 1], :c], :id, %{1 => id_message}}
          ] do
        stacktrace = [{:ets, :update_counter, [:my_table, :a | args], ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets update_element: the table's cause, a bad spec and a bad default" do
      id_message = "the table identifier does not refer to an existing ETS table"
      keypos_message = "the position is the same as the key position"
      position_message = "the position in the update operation is out of range"
      size_message = "default tuple too small"
      spec_message = "is not a valid element specification"

      for {args, cause, expected} <- [
            {[{2, 1}], :none, %{3 => "out of range"}},
            {[[]], :none, %{3 => "out of range"}},
            {[{0, 1}], :none, %{3 => spec_message}},
            {[[{2, 1}, :b]], :none, %{3 => spec_message}},
            {[[:b | 0]], :none, %{3 => spec_message}},
            {[:b], :keypos, %{3 => keypos_message}},
            {[:b], :position, %{3 => position_message}},
            {[{2, 1}], :id, %{1 => id_message}},
            {[:b], :id, %{1 => id_message, 3 => spec_message}},
            {[{2, 1}, {:c}], :none, %{3 => "out of range"}},
            {[:b, {:c}], :none, %{3 => spec_message}},
            {[:b, {}], :none, %{4 => "is an empty tuple"}},
            {[:b, :c], :keypos, %{3 => keypos_message}},
            {[:b, :c], :position, %{3 => position_message}},
            {[:b, {}], :default, %{4 => size_message}},
            {[{2, 1}, :c], :default, %{4 => "not a tuple"}},
            {[{2, 1}, {:c}], :id, %{1 => id_message, 3 => "out of range"}},
            {[:b, :c], :id, %{1 => id_message, 4 => "not a tuple"}}
          ] do
        stacktrace = [{:ets, :update_element, [:my_table, :a | args], ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "ets update_counter and update_element: other arguments are formatted by the cause alone" do
      for args <- [3, [:my_table, :a], [:my_table, :a | 0], [:my_table, :a, 0, 1, 2]],
          fun <- [:update_counter, :update_element] do
        stacktrace = [{:ets, fun, args, @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "ets whereis: bad table name, whatever the cause and arguments" do
      for stacktrace <- [
            [{:ets, :whereis, [1], @error_info}],
            [{:ets, :whereis, [1], ets_error_info(:id)}],
            [{:ets, :whereis, 1, @error_info}]
          ] do
        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 1 => "invalid table name (must be an atom)"
               }
      end
    end

    test "ets unknown functions are formatted by their cause" do
      stacktrace = [{:ets, :my_fun, [:my_table, :a], ets_error_info(:id)}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "the table identifier does not refer to an existing ETS table"
             }
    end

    test "ets causes about other arguments give no fragments" do
      for cause <- [:badkey, :default, :keypos, :none, :not_owner, :owner, :position] do
        stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(cause)}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "io format: terminated device" do
      assert format_io_error(:format, [:my_device, "a", []], {:io, :terminated}) == %{
               1 => "the device has terminated"
             }
    end

    test "io fwrite: current process as the device" do
      assert format_io_error(:fwrite, [:my_device, "a", []], {:io, :calling_self}) == %{
               1 => "the device is not allowed to be the current process"
             }
    end

    test "io format: arguments not a list" do
      assert format_io_error(:format, ["~p", :x], {:device, :format}) == %{2 => "not a list"}
    end

    test "io format: arguments not a list for a device" do
      assert format_io_error(:format, [:my_device, "~p", :x], {:device, :format}) == %{
               3 => "not a list"
             }
    end

    test "io format: bad format and arguments" do
      assert format_io_error(:format, [1, 2], {:device, :format}) == %{
               1 => "not a valid format string",
               2 => "not a list"
             }
    end

    test "io format: bad format and arguments for a device" do
      assert format_io_error(:format, [:my_device, 1, 2], {:device, :format}) == %{
               2 => "not a valid format string",
               3 => "not a list"
             }
    end

    test "io format: bad format and improper arguments" do
      assert format_io_error(:format, [1, [1 | 2]], {:device, :format}) == %{
               1 => "not a valid format string",
               2 => "not a proper list"
             }
    end

    test "io format: bad format and no argument list" do
      assert format_io_error(:format, [1], {:device, :format}) == %{
               1 => "not a valid format string"
             }
    end

    test "io format: a bitstring as the format" do
      assert format_io_error(:format, [<<1::1>>, []], {:device, :format}) == %{
               1 => "not a valid format string"
             }
    end

    test "io format: an improper list as the format" do
      assert format_io_error(:format, [[97 | 98], []], {:device, :format}) == %{
               1 => "not a valid format string"
             }
    end

    test "io format: a list with a binary as the format" do
      assert format_io_error(:format, [["a"], []], {:device, :format}) == %{
               1 => "not a valid format string"
             }
    end

    test "io format: a PID and a format string" do
      assert format_io_error(:format, [self(), "abc"], {:device, :format}) == %{
               1 => "not a valid format string",
               2 => "not a list",
               general: "possibly missing argument list"
             }
    end

    test "io format: a PID and a format string for a device" do
      assert format_io_error(:format, [:my_device, self(), "abc"], {:device, :format}) == %{
               2 => "not a valid format string",
               3 => "not a list",
               general: "possibly missing argument list"
             }
    end

    test "io format: a PID and no format string" do
      assert format_io_error(:format, [self(), [:x]], {:device, :format}) == %{
               1 => "not a valid format string"
             }
    end

    test "io format: too few arguments" do
      assert format_io_error(:format, ["~p", []], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: no argument list" do
      assert format_io_error(:format, ["~p"], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too many arguments for a device" do
      assert format_io_error(:format, [:my_device, "abc", [1]], {:device, :format}) == %{
               2 => "wrong number of arguments"
             }
    end

    test "io format: wrong number of arguments for an atom" do
      assert format_io_error(:format, [:user, [1]], {:device, :format}) == %{
               1 => "wrong number of arguments",
               general: "possibly missing argument list"
             }
    end

    test "io format: wrong number of arguments for an atom and a device" do
      assert format_io_error(:format, [:my_device, :user, [1]], {:device, :format}) == %{
               2 => "wrong number of arguments",
               general: "possibly missing argument list"
             }
    end

    test "io format: too few arguments for width, precision, padding and modifier" do
      assert format_io_error(:format, ["~*.*.*Kp", [1, 2, 3, 4]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too many arguments for width, precision, padding and modifier" do
      assert format_io_error(:format, ["~*.*.*Kp", [1, 2, 3, 4, 5, 6]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too few arguments for a negative width" do
      assert format_io_error(:format, ["~-*p", [1]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too many arguments for a negative width" do
      assert format_io_error(:format, ["~-*p", [1, 2, 3]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too few arguments for literal width, precision and padding" do
      assert format_io_error(:format, ["~-10.5.*tlkp", [1]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too many arguments for literal width, precision and padding" do
      assert format_io_error(:format, ["~-10.5._tlkp", [1, 2]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: too few arguments for controls that take two" do
      assert format_io_error(:format, ["~x~X~W~P", [1, 2, 3, 4, 5, 6, 7]], {:device, :format}) ==
               %{1 => "wrong number of arguments"}
    end

    test "io format: too many arguments for controls that take two" do
      assert format_io_error(
               :format,
               ["~x~X~W~P", [1, 2, 3, 4, 5, 6, 7, 8, 9]],
               {:device, :format}
             ) == %{1 => "wrong number of arguments"}
    end

    test "io format: too few arguments for controls that take one" do
      assert format_io_error(
               :format,
               ["~c~f~e~g~s~w~p~b~B~+~#~i", [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]],
               {:device, :format}
             ) == %{1 => "wrong number of arguments"}
    end

    test "io format: too many arguments for controls that take one" do
      assert format_io_error(
               :format,
               ["~c~f~e~g~s~w~p~b~B~+~#~i", [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]],
               {:device, :format}
             ) == %{1 => "wrong number of arguments"}
    end

    test "io format: arguments for controls that take none" do
      assert format_io_error(:format, ["~~~n", [1]], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: invalid control character" do
      assert format_io_error(:format, ["~y", [1]], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~y)"
             }
    end

    test "io format: invalid control character for a device" do
      assert format_io_error(:format, [:my_device, "~y", [1]], {:device, :format}) == %{
               2 => "format string invalid (invalid control ~y)"
             }
    end

    test "io format: invalid control character in a list" do
      assert format_io_error(:format, [[126, 322], []], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~ł)"
             }
    end

    test "io format: invalid control character in an atom" do
      assert format_io_error(:format, [:"~ł", []], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~ł)"
             }
    end

    test "io format: invalid control character and improper arguments" do
      assert format_io_error(:format, ["~y", [1 | 2]], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~y)"
             }
    end

    test "io format: a minus sign with no width" do
      assert format_io_error(:format, ["~-p", [1]], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~-)"
             }
    end

    test "io format: a dot after the precision at the end" do
      assert format_io_error(:format, ["~5.2.", [1]], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~.)"
             }
    end

    test "io format: the bytes of a binary are read as characters" do
      assert format_io_error(:format, ["~ÿ", []], {:device, :format}) == %{
               1 => "format string invalid (invalid control ~Ã)"
             }
    end

    test "io format: a tilde with a combining character starts no control sequence" do
      assert format_io_error(:format, [[126, 769, 126, 112], []], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: a tilde with more than one combining character starts no control sequence" do
      assert format_io_error(:format, [[126, 769, 770, 126, 112], []], {:device, :format}) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: a surrogate after a tilde with a combining character" do
      assert format_io_error(:format, [[126, 769, 0xD800, 126, 112], []], {:device, :format}) ==
               %{
                 1 => "wrong number of arguments"
               }
    end

    test "io format: a character between a tilde with a combining character and an integer that is no character" do
      assert format_io_error(
               :format,
               [[126, 769, 97, 0x110000, 126, 112], []],
               {:device, :format}
             ) == %{
               1 => "wrong number of arguments"
             }
    end

    test "io format: truncated" do
      assert format_io_error(:format, ["abc~5.2t", [1]], {:device, :format}) == %{
               1 => "format string invalid (truncated)"
             }
    end

    test "io format: truncated after the tilde" do
      assert format_io_error(:format, ["~", []], {:device, :format}) == %{
               1 => "format string invalid (truncated)"
             }
    end

    @tag server_only: "the client gives no fragments instead of raising"
    test "io format: a control character above the last character, raises" do
      assert_raise FunctionClauseError, fn ->
        format_io_error(:format, [[126, 0x110000], []], {:device, :format})
      end
    end

    @tag server_only: "the client gives no fragments instead of raising"
    test "io format: a negative control character after a width, raises" do
      assert_raise ArgumentError, fn ->
        format_io_error(:format, [[126, ?1, -1], []], {:device, :format})
      end
    end

    @tag server_only: "the client gives no fragments instead of raising"
    test "io format: an integer that is no character after a tilde with a combining character, raises" do
      assert_raise FunctionClauseError, fn ->
        format_io_error(:format, [[126, 769, 0x110000], []], {:device, :format})
      end
    end

    @tag server_only: "the client gives no fragments instead of raising"
    test "io format: a negative integer after a tilde with a combining character, raises" do
      assert_raise FunctionClauseError, fn ->
        format_io_error(:format, [[126, 769, -1], []], {:device, :format})
      end
    end

    test "io format: arguments of wrong types" do
      assert format_io_error(:format, ["~s~f~b~c", [1, 1, 1.5, :a]], {:device, :format}) == %{
               2 =>
                 "element 1 must be of type string\nelement 2 must be of type float\nelement 3 must be of type integer\nelement 4 must be of type integer"
             }
    end

    test "io format: arguments of wrong types for a device" do
      assert format_io_error(:format, [:my_device, "~s", [1.5]], {:device, :format}) == %{
               3 => "element 1 must be of type string"
             }
    end

    test "io format: an argument of a wrong type among valid ones" do
      assert format_io_error(:format, ["~p~e~w~B~s", [:a, 1.5, :b, :c, :d]], {:device, :format}) ==
               %{2 => "element 4 must be of type integer"}
    end

    test "io format: arguments of wrong types for width, precision and padding" do
      assert format_io_error(
               :format,
               [:my_device, "~*.*.*p", [:a, :b, :c, 1]],
               {:device, :format}
             ) == %{
               3 =>
                 "element 1 must be of type integer\nelement 2 must be of type integer\nelement 3 must be of type integer"
             }
    end

    test "io format: arguments of wrong types for controls that take two" do
      assert format_io_error(:format, ["~W~x", [1, :a, 2, 3]], {:device, :format}) == %{
               2 => "element 2 must be of type integer\nelement 4 must be of type string"
             }
    end

    test "io format: a bitstring that is no binary for a string" do
      assert format_io_error(:format, ["~s", [<<0b101::3>>]], {:device, :format}) == %{
               2 => "element 1 must be of type string"
             }
    end

    test "io format: a binary that is no valid text for a string" do
      assert format_io_error(:format, ["~s", [<<255>>]], {:device, :format}) == %{
               1 => "failed to format string"
             }
    end

    test "io format: a list that is no chardata for a string" do
      assert format_io_error(:format, ["~ts", [[:x]]], {:device, :format}) == %{
               2 => "element 1 must be of type string"
             }
    end

    test "io format: a string with an invalid character before a term that is no chardata" do
      assert format_io_error(:format, ["~s", [[0xD800, :x]]], {:device, :format}) == %{
               2 => "element 1 must be of type string"
             }
    end

    test "io format: bad order of map keys" do
      assert format_io_error(:format, ["~Kp", [1, 1]], {:device, :format}) == %{
               2 =>
                 "element 1 must be 'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
             }
    end

    test "io format: a fun with a wrong arity as the order of map keys" do
      assert format_io_error(:format, ["~Kp", [fn _a -> true end, 1]], {:device, :format}) == %{
               2 =>
                 "element 1 must be 'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
             }
    end

    test "io format: valid order of map keys" do
      assert format_io_error(
               :format,
               [
                 "~Kp~Kp~Kp~Kp",
                 [:undefined, 1, :ordered, 1, :reversed, 1, fn _a, _b -> true end, 1]
               ],
               {:device, :format}
             ) == %{1 => "failed to format string"}
    end

    test "io format: formatting failed" do
      assert format_io_error(:format, ["~s", [[300]]], {:device, :format}) == %{
               1 => "failed to format string"
             }
    end

    test "io format: formatting failed for a device" do
      assert format_io_error(:format, [:my_device, "~s", [[300]]], {:device, :format}) == %{
               2 => "failed to format string"
             }
    end

    # The device gives put_chars also when formatting failed.
    test "io format: formatting fails again for a device that names no reason" do
      assert format_io_error(:format, ["~s", [[300]]], {:device, :put_chars}) == %{
               1 => "failed to format string"
             }
    end

    test "io format: formatting fails again for a given device that names no reason" do
      assert format_io_error(:format, [:my_device, "~s", [[300]]], {:device, :put_chars}) == %{
               2 => "failed to format string"
             }
    end

    test "io format: formatting works but the device can't print the text" do
      assert format_io_error(:format, ["~ts", [[0xD800]]], {:device, :put_chars}) == %{
               general: "unknown error: put_chars"
             }
    end

    test "io format: formatting works but the given device can't print the text" do
      assert format_io_error(:format, [:my_device, "~ts", [[0xD800]]], {:device, :put_chars}) ==
               %{general: "unknown error: put_chars"}
    end

    test "io fwrite: an argument of a wrong type" do
      assert format_io_error(:fwrite, ["~s", [1.5]], {:device, :format}) == %{
               2 => "element 1 must be of type string"
             }
    end

    test "io fwrite: arguments not a list for a device" do
      assert format_io_error(:fwrite, [:my_device, "~p", :x], {:device, :format}) == %{
               3 => "not a list"
             }
    end

    test "io fwrite: bad format and arguments" do
      assert format_io_error(:fwrite, [1, 2], {:device, :format}) == %{
               1 => "not a valid format string",
               2 => "not a list"
             }
    end

    test "io nl: terminated default device" do
      assert format_io_error(:nl, [], {:io, :terminated}) == %{
               general: "the device has terminated"
             }
    end

    test "io nl: another error of the device" do
      assert format_io_error(:nl, [:my_device], {:device, :abc}) == %{
               general: "unknown error: abc"
             }
    end

    test "io put_chars: unknown device" do
      assert format_io_error(:put_chars, [:my_device, "a"], {:io, :arguments}) == %{
               1 => "the device does not exist"
             }
    end

    test "io put_chars: bad characters" do
      assert format_io_error(:put_chars, [:my_device, [:x]], {:device, :put_chars}) == %{
               2 => "not valid character data (an iodata term)"
             }
    end

    test "io put_chars: invalid UTF-8" do
      assert format_io_error(:put_chars, [:my_device, [<<255>>, 10]], {:device, :put_chars}) == %{
               2 => "not valid character data (an iodata term)"
             }
    end

    test "io write: unknown device" do
      assert format_io_error(:write, [:my_device, 1], {:io, :arguments}) == %{
               1 => "the device does not exist"
             }
    end

    test "io other functions: terminated device" do
      assert format_io_error(:get_line, [:my_device, "a"], {:io, :terminated}) == %{
               general: "the device has terminated"
             }
    end

    # Elixir turns the error into the bare "argument error", as it does no fragments.
    @tag server_only: "the client gives no fragments instead of raising"
    test "io put_chars: bad characters for the user device, raises" do
      assert_raise ArgumentError, fn ->
        format_io_error(:put_chars, [:my_device, [:x]], {:device, {:put_chars, :unicode, [:x]}})
      end
    end

    # The functions with the device given.
    @io_calls_with_device [
      format: [:my_device, "a", []],
      fwrite: [:my_device, "a", []],
      nl: [:my_device],
      put_chars: [:my_device, "a"],
      write: [:my_device, 1]
    ]

    @io_calls_without_device [
      format: ["a", []],
      fwrite: ["a", []],
      nl: [],
      put_chars: ["a"],
      write: [1]
    ]

    @no_translation {:device, {:no_translation, :unicode, :latin1}}
    @no_translation_text "device failed to transcode string from unicode to latin1"

    # What io_lib:format("~ts (~tp)", ...) gives.
    @posix_text "operation not supported (enotsup)"

    test "io: reasons of a device process, failed translation, with the device given" do
      for {name, args} <- @io_calls_with_device do
        assert format_io_error(name, args, @no_translation) == %{1 => @no_translation_text}
      end
    end

    test "io: reasons of a device process, failed translation, without the device" do
      for {name, args} <- @io_calls_without_device do
        assert format_io_error(name, args, @no_translation) == %{general: @no_translation_text}
      end
    end

    test "io: reasons of a device process, failed translation, another function" do
      assert format_io_error(:get_line, [:my_device], @no_translation) == %{
               general: @no_translation_text
             }
    end

    test "io: reasons of a device process, failed translation, encodings that aren't plain atoms" do
      long_list = Enum.to_list(1000..1030)

      test_cases = [
        {"é", :"Ã©", ~s(device failed to transcode string from <<"Ã©">> to 'Ã©')},
        {long_list, :latin1,
         "device failed to transcode string from [1000,1001,1002,1003,1004,1005,1006,\n" <>
           "                                        1007,1008,1009,1010,1011,1012,1013,\n" <>
           "                                        1014,1015,1016,1017,1018,1019,1020,\n" <>
           "                                        1021,1022,1023,1024,1025,1026,1027,\n" <>
           "                                        1028,1029,1030] to latin1"},
        {:unicode, long_list,
         "device failed to transcode string from unicode to [1000,1001,1002,1003,1004,\n" <>
           "                                                   1005,1006,1007,1008,1009,\n" <>
           "                                                   1010,1011,1012,1013,1014,\n" <>
           "                                                   1015,1016,1017,1018,1019,\n" <>
           "                                                   1020,1021,1022,1023,1024,\n" <>
           "                                                   1025,1026,1027,1028,1029,\n" <>
           "                                                   1030]"},
        {long_list, long_list,
         "device failed to transcode string from [1000,1001,1002,1003,1004,1005,1006,\n" <>
           "                                        1007,1008,1009,1010,1011,1012,1013,\n" <>
           "                                        1014,1015,1016,1017,1018,1019,1020,\n" <>
           "                                        1021,1022,1023,1024,1025,1026,1027,\n" <>
           "                                        1028,1029,1030] to [1000,1001,1002,\n" <>
           "                                                            1003,1004,1005,\n" <>
           "                                                            1006,1007,1008,\n" <>
           "                                                            1009,1010,1011,\n" <>
           "                                                            1012,1013,1014,\n" <>
           "                                                            1015,1016,1017,\n" <>
           "                                                            1018,1019,1020,\n" <>
           "                                                            1021,1022,1023,\n" <>
           "                                                            1024,1025,1026,\n" <>
           "                                                            1027,1028,1029,\n" <>
           "                                                            1030]"}
      ]

      for {from, to, text} <- test_cases do
        cause = {:device, {:no_translation, from, to}}

        assert format_io_error(:nl, [:my_device], cause) == %{1 => text}
      end
    end

    test "io: reasons of a device process, POSIX error, with the device given" do
      for {name, args} <- @io_calls_with_device do
        assert format_io_error(name, args, {:device, :enotsup}) == %{1 => @posix_text}
      end
    end

    test "io: reasons of a device process, POSIX error, without the device" do
      for {name, args} <- @io_calls_without_device do
        assert format_io_error(name, args, {:device, :enotsup}) == %{general: @posix_text}
      end
    end

    test "io: reasons of a device process, POSIX error, put_chars with bad characters" do
      bad_char_data = "not valid character data (an iodata term)"

      assert format_io_error(:put_chars, [:my_device, [:x]], {:device, :enotsup}) == %{
               1 => @posix_text,
               2 => bad_char_data
             }

      assert format_io_error(:put_chars, [[:x]], {:device, :enotsup}) == %{
               :general => @posix_text,
               1 => bad_char_data
             }
    end

    test "io: reasons of a device process, POSIX error, another function" do
      assert format_io_error(:get_line, [:my_device], {:device, :enotsup}) == %{}
    end

    # The JavaScript test also covers format and fwrite, which OTP explains by the format string.
    test "io: reasons of a device process, another atom, quoted when Erlang quotes it" do
      for {reason, text} <- [
            {:"Foo bar", "unknown error: 'Foo bar'"},
            {:zażółć, "unknown error: 'zażółć'"}
          ],
          {name, args} <- @io_calls_with_device ++ @io_calls_without_device,
          name not in [:format, :fwrite] do
        assert format_io_error(name, args, {:device, reason}) == %{general: text}
      end
    end

    # Elixir turns the error into the bare "argument error", as it does no fragments.
    @tag server_only: "the client gives no fragments instead of raising"
    test "io: reasons of a device process, a reason that isn't an atom, raises" do
      for {name, args} <- @io_calls_with_device ++ @io_calls_without_device do
        assert_raise ArgumentError, fn ->
          format_io_error(name, args, {:device, {:foo, 1}})
        end
      end
    end

    test "json decode: a printable byte" do
      assert format_json_error({:invalid_byte, 97}, %{position: 5}) == %{
               general: "invalid byte 16#61 'a' at byte position 5"
             }
    end

    test "json decode: a byte that isn't printable" do
      assert format_json_error({:invalid_byte, 255}, %{position: 5}) == %{
               general: "invalid byte 16#FF at byte position 5"
             }
    end

    test "json decode: the last byte before the printable ones" do
      assert format_json_error({:invalid_byte, 31}, %{position: 5}) == %{
               general: "invalid byte 16#1F at byte position 5"
             }
    end

    test "json decode: the first printable byte" do
      assert format_json_error({:invalid_byte, 32}, %{position: 5}) == %{
               general: "invalid byte 16#20 ' ' at byte position 5"
             }
    end

    test "json decode: the last printable byte" do
      assert format_json_error({:invalid_byte, 126}, %{position: 5}) == %{
               general: "invalid byte 16#7E '~' at byte position 5"
             }
    end

    test "json decode: the first byte after the printable ones" do
      assert format_json_error({:invalid_byte, 127}, %{position: 5}) == %{
               general: "invalid byte 16#7F at byte position 5"
             }
    end

    test "json decode: a byte with one hex digit" do
      assert format_json_error({:invalid_byte, 10}, %{position: 5}) == %{
               general: "invalid byte 16#0A at byte position 5"
             }
    end

    test "json decode: another reason" do
      assert format_json_error({:unexpected_sequence, "\\ud800"}, %{position: 5}) == %{}
    end

    test "json decode: a reason that isn't a tuple" do
      assert format_json_error(:unexpected_end, %{position: 5}) == %{}
    end

    test "json decode: no cause" do
      assert format_json_error({:invalid_byte, 97}) == %{}
    end

    test "json decode: a cause with no position" do
      assert format_json_error({:invalid_byte, 97}, %{}) == %{}
    end

    test "lists keyfind: bad position" do
      stacktrace = [{:lists, :keyfind, [:k, :bad, [k: 1]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "lists keyfind: position out of range" do
      stacktrace = [{:lists, :keyfind, [:k, 0, [k: 1]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "lists keyfind: not a list" do
      stacktrace = [{:lists, :keyfind, [:k, 1, :bad], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "lists keyfind: improper list" do
      stacktrace = [{:lists, :keyfind, [:k, 1, [{:k, 1} | :tail]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "lists keyfind: bad position and bad list" do
      stacktrace = [{:lists, :keyfind, [:k, 0, :bad], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "out of range",
               3 => "not a list"
             }
    end

    test "lists keymember delegates to the keyfind clause" do
      stacktrace = [{:lists, :keymember, [:k, :bad, [k: 1]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "lists keysearch delegates to the keyfind clause" do
      stacktrace = [{:lists, :keysearch, [:k, :bad, [k: 1]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "lists member: not a list" do
      stacktrace = [{:lists, :member, [1, :bad], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "lists member: improper list" do
      stacktrace = [{:lists, :member, [5, [1 | 2]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "lists reverse: not a list" do
      stacktrace = [{:lists, :reverse, [:bad, []], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "lists reverse: improper list" do
      stacktrace = [{:lists, :reverse, [[1 | 2], []], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a proper list"}
    end

    test "lists seq: non-integer arguments" do
      stacktrace = [{:lists, :seq, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not an integer",
               3 => "not an integer"
             }
    end

    test "lists seq: zero increment" do
      stacktrace = [{:lists, :seq, [1, 10, 0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a positive increment"
             }
    end

    test "lists seq: wrong positive increment" do
      stacktrace = [{:lists, :seq, [10, 1, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a negative increment"
             }
    end

    test "lists seq: wrong negative increment" do
      stacktrace = [{:lists, :seq, [1, 10, -1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a positive increment"
             }
    end

    test "maps filter delegates to the map clause" do
      stacktrace = [{:maps, :filter, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes two arguments",
               2 => "not a map or an iterator"
             }
    end

    test "maps filtermap delegates to the map clause" do
      stacktrace = [{:maps, :filtermap, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes two arguments",
               2 => "not a map or an iterator"
             }
    end

    test "maps find: not a map" do
      stacktrace = [{:maps, :find, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps fold: bad fun and bad collection" do
      stacktrace = [{:maps, :fold, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes three arguments",
               3 => "not a map or an iterator"
             }
    end

    test "maps fold: valid fun and iterator skip their fragments" do
      fun = fn acc, _key, _value -> acc end
      stacktrace = [{:maps, :fold, [fun, :b, [0 | %{a: 1}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "maps fold: iterator validity is checked recursively" do
      fun = fn acc, _key, _value -> acc end
      stacktrace = [{:maps, :fold, [fun, :b, {1, 2, 3}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a map or an iterator"
             }
    end

    test "maps fold: ordered iterator skips its fragment" do
      fun = fn acc, _key, _value -> acc end
      stacktrace = [{:maps, :fold, [fun, :b, [[:b, :a] | %{a: 1, b: 2}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "maps fold: ordered iterator that names a missing key" do
      fun = fn acc, _key, _value -> acc end
      stacktrace = [{:maps, :fold, [fun, :b, [[:a, :c] | %{a: 1, b: 2}]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a map or an iterator"
             }
    end

    test "maps foreach delegates to the map clause" do
      stacktrace = [{:maps, :foreach, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes two arguments",
               2 => "not a map or an iterator"
             }
    end

    test "maps from_keys: improper list" do
      stacktrace = [{:maps, :from_keys, [[1 | 2], :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a proper list"}
    end

    test "maps from_list: not a list" do
      stacktrace = [{:maps, :from_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "maps get/2: key not present in map" do
      stacktrace = [{:maps, :get, [:a, %{b: 2}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badkey, stacktrace) == %{1 => "not present in map"}
    end

    test "maps get/2: not a map" do
      stacktrace = [{:maps, :get, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps get/3: not a map" do
      stacktrace = [{:maps, :get, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps groups_from_list/2: bad fun and bad list" do
      stacktrace = [{:maps, :groups_from_list, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes one argument",
               2 => "not a list"
             }
    end

    test "maps groups_from_list/3: bad second fun and improper list" do
      stacktrace = [
        {:maps, :groups_from_list, [fn _arg -> :ok end, fn _arg1, _arg2 -> :ok end, [1 | 2]],
         @error_info}
      ]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a fun that takes one argument",
               3 => "not a proper list"
             }
    end

    test "maps groups_from_list/3: bad first fun" do
      stacktrace = [
        {:maps, :groups_from_list, [fn _arg1, _arg2 -> :ok end, fn _arg -> :ok end, []],
         @error_info}
      ]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes one argument"
             }
    end

    test "maps intersect: both arguments not maps" do
      stacktrace = [{:maps, :intersect, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map",
               2 => "not a map"
             }
    end

    test "maps intersect_with: bad fun and bad maps" do
      stacktrace = [{:maps, :intersect_with, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes three arguments",
               2 => "not a map",
               3 => "not a map"
             }
    end

    test "maps is_key: not a map" do
      stacktrace = [{:maps, :is_key, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps iterator: not a map" do
      stacktrace = [{:maps, :iterator, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps iterator/2: bad map and order" do
      stacktrace = [{:maps, :iterator, [1, :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map",
               2 => "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
             }
    end

    test "maps iterator/2: undefined order is valid" do
      stacktrace = [{:maps, :iterator, [1, :undefined], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps iterator/2: ordered order is valid" do
      stacktrace = [{:maps, :iterator, [1, :ordered], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps iterator/2: fun order is valid" do
      stacktrace = [{:maps, :iterator, [1, fn _arg1, _arg2 -> :ok end], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps iterator/2: fun order with a wrong arity" do
      stacktrace = [{:maps, :iterator, [1, fn _arg -> :ok end], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map",
               2 => "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
             }
    end

    test "maps iterator/2: reversed order gets a fragment" do
      stacktrace = [{:maps, :iterator, [1, :reversed], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map",
               2 => "not 'undefined', 'ordered', 'reversed', or a fun that takes two arguments"
             }
    end

    test "maps keys: not a map" do
      stacktrace = [{:maps, :keys, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps map: bad fun and bad collection" do
      stacktrace = [{:maps, :map, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes two arguments",
               2 => "not a map or an iterator"
             }
    end

    test "maps merge: both arguments not maps" do
      stacktrace = [{:maps, :merge, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map",
               2 => "not a map"
             }
    end

    test "maps merge_with: bad fun and bad maps" do
      stacktrace = [{:maps, :merge_with, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a fun that takes three arguments",
               2 => "not a map",
               3 => "not a map"
             }
    end

    test "maps next: bad iterator" do
      stacktrace = [{:maps, :next, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid iterator"
             }
    end

    test "maps put: not a map" do
      stacktrace = [{:maps, :put, [:a, :b, :c], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "not a map"}
    end

    test "maps remove: not a map" do
      stacktrace = [{:maps, :remove, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps size: not a map" do
      stacktrace = [{:maps, :size, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps take: not a map" do
      stacktrace = [{:maps, :take, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "maps to_list: not a map or iterator" do
      stacktrace = [{:maps, :to_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a map or an iterator"
             }
    end

    test "maps update: key not present in map" do
      stacktrace = [{:maps, :update, [:a, 1, %{b: 2}], @error_info}]

      assert :erl_stdlib_errors.format_error(:badkey, stacktrace) == %{
               1 => "not present in map"
             }
    end

    test "maps update: not a map" do
      stacktrace = [{:maps, :update, [:a, 1, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "not a map"}
    end

    test "maps update_with/3: bad fun and bad map" do
      stacktrace = [{:maps, :update_with, [:k, :x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a fun that takes one argument",
               3 => "not a map"
             }
    end

    test "maps update_with/4: bad fun and bad map" do
      stacktrace = [{:maps, :update_with, [:k, :x, 0, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a fun that takes one argument",
               4 => "not a map"
             }
    end

    test "maps values: not a map" do
      stacktrace = [{:maps, :values, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a map"}
    end

    test "maps with: bad list and bad map" do
      stacktrace = [{:maps, :with, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list",
               2 => "not a map"
             }
    end

    test "maps without: bad list and bad map" do
      stacktrace = [{:maps, :without, [:x, 1], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list",
               2 => "not a map"
             }
    end

    test "math ceil: not a number" do
      stacktrace = [{:math, :ceil, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "math fmod: zero divisor is outside the domain" do
      for divisor <- [0, 0.0, -0.0] do
        stacktrace = [{:math, :fmod, [5, divisor], @error_info}]

        assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
                 2 => "is outside the domain for this function"
               }
      end
    end

    test "math fmod: nonzero divisor gives no fragments" do
      stacktrace = [{:math, :fmod, [5, 2.0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "math fmod: first argument not a number" do
      stacktrace = [{:math, :fmod, [:a, 0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "math fmod: second argument not a number" do
      stacktrace = [{:math, :fmod, [5, :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a number"}
    end

    test "math log: domain error" do
      stacktrace = [{:math, :log, [0], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "is outside the domain for this function"
             }
    end

    test "math log: not a number" do
      stacktrace = [{:math, :log, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "math pow: both arguments not numbers" do
      stacktrace = [{:math, :pow, [:a, :b], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a number",
               2 => "not a number"
             }
    end

    test "math pow: valid number skips its fragment" do
      stacktrace = [{:math, :pow, [7, :a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a number"}
    end

    test "math unknown functions fall to the argument-count clauses" do
      stacktrace = [{:math, :unknown, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "math non-atom function falls to the argument-count clauses" do
      stacktrace = [{:math, 1, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "re compile/1: not an iodata term" do
      stacktrace = [{:re, :compile, [:abc], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "re compile/2: parse-error pattern" do
      stacktrace = [{:re, :compile, ["a(", []], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 =>
                 "could not parse regular expression\nmissing closing parenthesis on character 2"
             }
    end

    test "re compile/2: valid pattern with badopt cause" do
      stacktrace = [{:re, :compile, ["abc", [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "invalid options"}
    end

    test "re compile/2: parse-error pattern with badopt cause" do
      stacktrace = [{:re, :compile, ["a(", [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 =>
                 "could not parse regular expression\nmissing closing parenthesis on character 2",
               2 => "invalid options"
             }
    end

    test "re compile/2: non-iodata pattern with badopt cause" do
      stacktrace = [{:re, :compile, [:abc, [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "invalid options"
             }
    end

    test "re compile/2: non-atom cause adds no options fragment" do
      stacktrace = [{:re, :compile, ["abc", [:bad]], @non_atom_cause_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re import: not an exported regular expression" do
      stacktrace = [{:re, :import, [:abc], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an exported regular expression"
             }
    end

    test "re inspect: not a compiled regular expression" do
      stacktrace = [{:re, :inspect, [:abc, :namelist], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a compiled regular expression"
             }
    end

    test "re inspect: bad item" do
      {:ok, compiled_pattern} = :re.compile("a")
      stacktrace = [{:re, :inspect, [compiled_pattern, :bad_item], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{2 => "not a valid item"}
    end

    test "re inspect: non-atom item with a non-compiled first argument" do
      stacktrace = [{:re, :inspect, [:abc, "namelist"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a compiled regular expression",
               2 => "not a valid item"
             }
    end

    test "re replace/3: bad subject, pattern and replacement" do
      stacktrace = [{:re, :replace, [:abc, :bad, :x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression",
               3 => "not a valid replacement"
             }
    end

    test "re replace/3: arity 2 function replacement" do
      stacktrace = [{:re, :replace, ["abc", "a", fn _arg1, _arg2 -> :ok end], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a valid replacement"
             }
    end

    test "re replace/3: arity 1 function replacement is valid" do
      stacktrace = [{:re, :replace, ["abc", "a", fn _arg -> :ok end], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re replace/3: iolist replacement is valid" do
      stacktrace = [{:re, :replace, ["abc", "a", [98, "c"]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re replace/4: valid arguments with badopt cause" do
      stacktrace = [{:re, :replace, ["abc", "a", "b", [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{4 => "invalid options"}
    end

    test "re replace/4: bad subject, pattern and replacement with badopt cause" do
      stacktrace = [{:re, :replace, [:abc, :bad, :x, [:y]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression",
               3 => "not a valid replacement",
               4 => "invalid options"
             }
    end

    test "re replace/4: non-atom cause adds no options fragment" do
      stacktrace = [{:re, :replace, ["abc", "a", "b", [:bad]], @non_atom_cause_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re replace/4: bad replacement without a cause" do
      stacktrace = [{:re, :replace, ["abc", "a", :x, [:global]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               3 => "not a valid replacement"
             }
    end

    test "re run/2: bad subject and pattern" do
      stacktrace = [{:re, :run, [:abc, :bad], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression"
             }
    end

    test "re run/2: parse-error pattern" do
      stacktrace = [{:re, :run, ["abc", "a("], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 =>
                 "could not parse regular expression\nmissing closing parenthesis on character 2"
             }
    end

    test "re run/2: compiled pattern is valid" do
      {:ok, compiled_pattern} = :re.compile("a")
      stacktrace = [{:re, :run, ["abc", compiled_pattern], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re run/2: fake compiled pattern tuple" do
      fake_pattern = {:re_pattern, 0, 0, 0, :fake}
      stacktrace = [{:re, :run, ["abc", fake_pattern], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "neither an iodata term nor a compiled regular expression"
             }
    end

    test "re run/2: improper iolist subject with binary tail is valid" do
      stacktrace = [{:re, :run, [[97 | "b"], "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re run/2: improper iolist subject with non-binary tail" do
      stacktrace = [{:re, :run, [[97 | 98], "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "re run/2: iolist subject with out-of-range integer" do
      stacktrace = [{:re, :run, [[256], "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "re run/2: deeply nested iolist subject is valid" do
      stacktrace = [{:re, :run, [deep_iolist([97]), "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re run/2: deeply nested iolist subject with out-of-range integer at the bottom" do
      stacktrace = [{:re, :run, [deep_iolist([256]), "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "re run/2: deeply nested iolist subject with non-binary tail at the bottom" do
      stacktrace = [{:re, :run, [deep_iolist([97 | 98]), "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term"
             }
    end

    test "re run/3: valid arguments with badopt cause" do
      stacktrace = [{:re, :run, ["abc", "a", [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "invalid options"}
    end

    test "re run/3: bad subject and pattern with badopt cause" do
      stacktrace = [{:re, :run, [:abc, :bad, [:x]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression",
               3 => "invalid options"
             }
    end

    test "re run/3: non-atom cause adds no options fragment" do
      stacktrace = [{:re, :run, ["abc", "a", [:bad]], @non_atom_cause_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re run/3: valid arguments produce no fragments" do
      stacktrace = [{:re, :run, ["abc", "a", [:caseless]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re split/2: bad subject and pattern" do
      stacktrace = [{:re, :split, [:abc, :bad], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression"
             }
    end

    test "re split/2: valid arguments produce no fragments" do
      stacktrace = [{:re, :split, ["abc", "a"], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re split/3: valid arguments with badopt cause" do
      stacktrace = [{:re, :split, ["abc", "a", [:bad]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{3 => "invalid options"}
    end

    test "re split/3: bad subject and pattern with badopt cause" do
      stacktrace = [{:re, :split, [:abc, :bad, [:x]], @badopt_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an iodata term",
               2 => "neither an iodata term nor a compiled regular expression",
               3 => "invalid options"
             }
    end

    test "re split/3: non-atom cause adds no options fragment" do
      stacktrace = [{:re, :split, ["abc", "a", [:bad]], @non_atom_cause_error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "re split/3: bad subject without a cause" do
      stacktrace = [{:re, :split, [:abc, "a", [:trim]], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "unicode category: bad character" do
      stacktrace = [{:unicode, :category, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid character"
             }
    end

    test "unicode characters_to_binary/1: bad chardata" do
      stacktrace = [{:unicode, :characters_to_binary, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_binary/2: bad chardata and encoding" do
      stacktrace = [{:unicode, :characters_to_binary, [:a, :foo], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)",
               2 => "not a valid encoding"
             }
    end

    test "unicode characters_to_binary/3: bad chardata with valid encodings" do
      stacktrace = [{:unicode, :characters_to_binary, [:a, :utf8, :utf8], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_binary/3: bad encodings" do
      stacktrace = [{:unicode, :characters_to_binary, ["abc", :foo, :bar], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a valid encoding",
               3 => "not a valid encoding"
             }
    end

    test "unicode characters_to_binary/3: endianness tuple encodings are valid" do
      stacktrace = [
        {:unicode, :characters_to_binary, ["abc", {:utf16, :big}, {:utf32, :little}], @error_info}
      ]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "unicode characters_to_binary/3: latin1 and unicode encodings are valid" do
      stacktrace = [{:unicode, :characters_to_binary, ["abc", :latin1, :unicode], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "unicode characters_to_list delegates to the characters_to_binary clauses" do
      stacktrace = [{:unicode, :characters_to_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfc_binary: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfc_binary, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfc_list: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfc_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfd_binary: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfd_binary, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfd_list: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfd_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfkc_binary: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfkc_binary, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfkc_list: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfkc_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfkd_binary: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfkd_binary, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode characters_to_nfkd_list: bad chardata" do
      stacktrace = [{:unicode, :characters_to_nfkd_list, [:a], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not valid character data (an iodata term)"
             }
    end

    test "unicode is_id_continue: bad character" do
      stacktrace = [{:unicode, :is_id_continue, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid character"
             }
    end

    test "unicode is_id_start: bad character" do
      stacktrace = [{:unicode, :is_id_start, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid character"
             }
    end

    test "unicode is_whitespace: bad character" do
      stacktrace = [{:unicode, :is_whitespace, [:x], @error_info}]

      assert :erl_stdlib_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid character"
             }
    end

    test "raises FunctionClauseError when the stacktrace is empty" do
      stacktrace = []

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_error/2", [
                     :badarg,
                     stacktrace
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the top frame is not a 4-tuple" do
      fun = fn -> :ok end
      stacktrace = [{fun, [1], @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_error/2", [
                     :badarg,
                     stacktrace
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a binary clause needs args but the frame carries an arity" do
      stacktrace = [{:binary, :at, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_binary_error/3", [
                     :at,
                     2,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the binary function is not an atom" do
      stacktrace = [{:binary, 1, ["abc", 0], @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_binary_error/3", [
                     1,
                     ["abc", 0],
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when bin_to_list delegates a frame that carries an arity" do
      stacktrace = [{:binary, :bin_to_list, 1, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_binary_error/3", [
                     :part,
                     1,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when matches delegates a frame that carries an arity" do
      stacktrace = [{:binary, :matches, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_binary_error/3", [
                     :match,
                     2,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError for an unknown io cause" do
      stacktrace = [
        {:io, :nl, [], [error_info: %{cause: {:io, :abc}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_io_error/4", [
                     :nl,
                     [],
                     {:io, :abc},
                     false
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when an io format has no arguments" do
      stacktrace = [
        {:io, :format, [], [error_info: %{cause: {:device, :format}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.check_io_format/2", [
                     [],
                     :format
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when an io format frame carries an arity" do
      stacktrace = [
        {:io, :format, 2, [error_info: %{cause: {:device, :format}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.check_io_format/2", [
                     2,
                     :format
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when an io format frame carries improper arguments" do
      stacktrace = [
        {:io, :format, ["a" | "b"],
         [error_info: %{cause: {:device, :format}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.check_io_format/2", [
                     ["a" | "b"],
                     :format
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when an io format has an improper argument list" do
      stacktrace = [
        {:io, :format, ["~p~s", [1 | 2]],
         [error_info: %{cause: {:device, :format}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.check_io_arguments/3", [
                     [:string],
                     2,
                     2
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when an io format has an improper argument list with more elements than the format takes" do
      stacktrace = [
        {:io, :format, ["abc", [1 | 2]],
         [error_info: %{cause: {:device, :format}, module: :erl_stdlib_errors}]}
      ]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.check_io_arguments/3", [
                     [],
                     [1 | 2],
                     1
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises CaseClauseError for an unknown ets cause" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(:abc)}]

      assert_error CaseClauseError,
                   build_case_clause_error_msg(:abc),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises the raw case_clause reason for an unknown ets cause" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info(:abc)}]

      assert catch_error(:erl_stdlib_errors.format_error(:badarg, stacktrace)) ==
               {:case_clause, :abc}
    end

    test "raises CaseClauseError for an ets cause that is not an atom" do
      stacktrace = [{:ets, :lookup, [:my_table, :a], ets_error_info({:id})}]

      assert_error CaseClauseError,
                   build_case_clause_error_msg({:id}),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises CaseClauseError for the already_exists ets cause when the frame carries an arity" do
      stacktrace = [{:ets, :new, 2, ets_error_info(:already_exists)}]

      assert_error CaseClauseError,
                   build_case_clause_error_msg(:already_exists),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the ets delete_object frame has no second argument" do
      for args <- [2, [:my_table], [:my_table | :a]] do
        stacktrace = [{:ets, :delete_object, args, ets_error_info(:id)}]

        assert_error FunctionClauseError,
                     build_function_clause_error_msg(":erl_stdlib_errors.format_object/2", [
                       args,
                       :id
                     ]),
                     {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
      end
    end

    test "raises FunctionClauseError when the ets insert frame carries an arity" do
      stacktrace = [{:ets, :insert, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_objects/2", [
                     2,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the ets insert frame has too few arguments" do
      stacktrace = [{:ets, :insert, [:my_table], ets_error_info(:id)}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_objects/2", [
                     [:my_table],
                     :id
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the ets insert frame has too few arguments before an improper tail" do
      stacktrace = [{:ets, :insert, [:my_table | :a], ets_error_info(:id)}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_objects/2", [
                     [:my_table | :a],
                     :id
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the ets insert_new frame carries an arity" do
      stacktrace = [{:ets, :insert_new, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_objects/2", [
                     2,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when the ets update_counter operation or update_element spec is an improper list of valid ones" do
      for {fun, cause, rest} <- [
            {:update_counter, :badkey, []},
            {:update_counter, :id, []},
            {:update_counter, :none, [{:c}]},
            {:update_counter, :none, [:c]},
            {:update_element, :id, []},
            {:update_element, :id, [{:c}]},
            {:update_element, :id, [:c]}
          ] do
        args = [:my_table, :a, [{2, 1} | 0] | rest]
        stacktrace = [{:ets, fun, args, ets_error_info(cause)}]

        assert_error FunctionClauseError,
                     ~r"^no function clause matching in :lists\.all_1/2",
                     {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
      end
    end

    test "raises FunctionClauseError for an unknown lists function" do
      expected_msg =
        build_function_clause_error_msg(":erl_stdlib_errors.format_lists_error/2", [
          :zip,
          [[], []]
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :erl_stdlib_errors.format_error(:badarg, [{:lists, :zip, [[], []], @error_info}])
      end
    end

    test "raises FunctionClauseError when a lists clause needs args but the frame carries an arity" do
      expected_msg =
        build_function_clause_error_msg(":erl_stdlib_errors.format_lists_error/2", [:keyfind, 3])

      assert_error FunctionClauseError, expected_msg, fn ->
        :erl_stdlib_errors.format_error(:badarg, [{:lists, :keyfind, 3, @error_info}])
      end
    end

    test "raises FunctionClauseError when a maps clause needs args but the frame carries an arity" do
      stacktrace = [{:maps, :get, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :get,
                     2
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when filter delegates a frame that carries an arity" do
      stacktrace = [{:maps, :filter, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :map,
                     2
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a maps groups_from_list frame carries an arity" do
      stacktrace = [{:maps, :groups_from_list, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :groups_from_list,
                     2
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a maps iterator frame carries an arity" do
      stacktrace = [{:maps, :iterator, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :iterator,
                     2
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a maps update_with frame carries an arity" do
      stacktrace = [{:maps, :update_with, 3, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :update_with,
                     3
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError for a maps function named like an object member" do
      stacktrace = [{:maps, :constructor, [:a], @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_maps_error/2", [
                     :constructor,
                     [:a]
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a math clause needs args but the frame carries an arity" do
      stacktrace = [{:math, :ceil, 1, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_math_error/2", [
                     :ceil,
                     1
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a math domain-error clause needs args but the frame carries an arity" do
      stacktrace = [{:math, :log, 1, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.maybe_domain_error/1", [1]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError for an unknown re function" do
      stacktrace = [{:re, :version, [], @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_re_error/3", [
                     :version,
                     [],
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a re clause needs args but the frame carries an arity" do
      stacktrace = [{:re, :run, 2, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_re_error/3", [
                     :run,
                     2,
                     :none
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when a unicode clause needs args but the frame carries an arity" do
      stacktrace = [{:unicode, :characters_to_nfc_binary, 1, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_unicode_error/2", [
                     :characters_to_nfc_binary,
                     1
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "raises FunctionClauseError when characters_to_list delegates a frame that carries an arity" do
      stacktrace = [{:unicode, :characters_to_list, 1, @error_info}]

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_stdlib_errors.format_unicode_error/2", [
                     :characters_to_binary,
                     1
                   ]),
                   {:erl_stdlib_errors, :format_error, [:badarg, stacktrace]}
    end

    test "error frame carries args" do
      stacktrace = wrap_term([])

      top_frame =
        try do
          :erl_stdlib_errors.format_error(:badarg, stacktrace)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside erl_stdlib_errors.erl,
      # so its frame location also carries the corresponding file and line,
      # which the client doesn't mirror.
      assert {module, function, args, location} = top_frame

      assert {module, function, args} == {:erl_stdlib_errors, :format_error, [:badarg, []]}
      assert location[:error_info] == nil
    end
  end
end
