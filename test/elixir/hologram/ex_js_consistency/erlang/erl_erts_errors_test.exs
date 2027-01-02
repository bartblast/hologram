defmodule Hologram.ExJsConsistency.Erlang.ErlErtsErrorsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erl_erts_errors_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @badopt_error_info [error_info: %{cause: :badopt, module: :erl_erts_errors}]

  @badtype_error_info [error_info: %{cause: :badtype, module: :erl_erts_errors}]

  @error_info [error_info: %{module: :erl_erts_errors}]

  defp bs_stacktrace(error_info_map) do
    [{:m, :f, 1, [error_info: error_info_map]}]
  end

  defp counters_array(size, tag), do: :counters.new(size, [tag])

  defp expected_bs_result(general) do
    %{general: general, reason: "construction of binary failed"}
  end

  # A PID of another node
  defp remote_pid(node \\ :a@host, creation \\ 7) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 88, 119, byte_size(name), name::binary, 5::32, 0::32, creation::32>>
    )
  end

  # A port of another node
  defp remote_port do
    :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)
  end

  describe "format_bs_fail/2" do
    test "returns an empty map when the error_info carries no cause" do
      stacktrace = bs_stacktrace(%{module: :erl_erts_errors})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the frame carries no error_info" do
      stacktrace = [{:m, :f, 1, []}]

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) == %{}
    end

    test "formats an integer type mismatch" do
      stacktrace = bs_stacktrace(%{cause: {1, :integer, :type, 1.5}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result("segment 1 of type 'integer': expected an integer but got: 1.5")
    end

    test "formats a binary type mismatch" do
      stacktrace = bs_stacktrace(%{cause: {1, :binary, :type, 5}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result("segment 1 of type 'binary': expected a binary but got: 5")
    end

    test "formats a utf type mismatch" do
      stacktrace = bs_stacktrace(%{cause: {2, :utf8, :type, 5}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 2 of type 'utf8': expected a non-negative integer encodable as utf8 but got: 5"
               )
    end

    test "formats an invalid float size" do
      stacktrace = bs_stacktrace(%{cause: {1, :float, :invalid, 8}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'float': expected one of the supported sizes 16, 32, or 64 but got: 8"
               )
    end

    test "formats a short value" do
      stacktrace = bs_stacktrace(%{cause: {1, :integer, :short, 5}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'integer': the value 5 is shorter than the size of the segment"
               )
    end

    test "formats an invalid size" do
      stacktrace = bs_stacktrace(%{cause: {1, :integer, :size, -1}})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'integer': expected a non-negative integer as size but got: -1"
               )
    end

    test "honors the override_segment_position" do
      stacktrace =
        bs_stacktrace(%{cause: {1, :integer, :type, 5}, override_segment_position: 3})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result("segment 3 of type 'integer': expected an integer but got: 5")
    end

    test "applies the error_info pretty printer" do
      stacktrace =
        bs_stacktrace(%{cause: {1, :binary, :unit, <<1::size(3)>>}, pretty_printer: &inspect/1})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'binary': the size of the value <<1::size(3)>> is not a multiple of the unit for the segment"
               )
    end

    test "formats a float outside the expressible range with the pretty printer" do
      stacktrace =
        bs_stacktrace(%{cause: {1, :float, :no_float, :abc}, pretty_printer: &inspect/1})

      assert :erl_erts_errors.format_bs_fail(:badarg, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'float': the value :abc is outside the range expressible as a float"
               )
    end

    test "formats a too large size for a system_limit reason" do
      stacktrace = bs_stacktrace(%{cause: {1, :integer, :size, 99}})

      assert :erl_erts_errors.format_bs_fail(:system_limit, stacktrace) ==
               expected_bs_result("segment 1 of type 'integer': the size 99 is too large")
    end

    test "formats a too large binary for a system_limit reason" do
      stacktrace = bs_stacktrace(%{cause: {1, :binary, :binary, :size}})

      assert :erl_erts_errors.format_bs_fail(:system_limit, stacktrace) ==
               expected_bs_result(
                 "segment 1 of type 'binary': the size of the binary/bitstring is too large (exceeding 2147483647 bits)"
               )
    end

    test "raises FunctionClauseError when the stacktrace is empty" do
      stacktrace = []

      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erl_erts_errors.format_bs_fail/2", [
                     :badarg,
                     stacktrace
                   ]),
                   {:erl_erts_errors, :format_bs_fail, [:badarg, stacktrace]}
    end
  end

  describe "format_error/2" do
    test "returns an empty map when the module has no formatter" do
      stacktrace = [{:some_module, :f, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map for a system_limit reason" do
      stacktrace = [{:erlang, :length, [:x], @error_info}]

      assert :erl_erts_errors.format_error(:system_limit, stacktrace) == %{}
    end

    test "returns an empty map for a function without a formatter clause" do
      stacktrace = [{:erlang, :++, [:x, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the module is not an atom" do
      stacktrace = [{{:erlang}, :atom_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "returns an empty map when the function is not an atom" do
      stacktrace = [{:erlang, 1, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang adler32/1: not an iodata term" do
      stacktrace = [{:erlang, :adler32, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang adler32/2: sum not an integer" do
      stacktrace = [{:erlang, :adler32, [:a, "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang adler32/2: sum out of range and data not iodata" do
      stacktrace = [{:erlang, :adler32, [4_294_967_296, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "out of range",
               2 => "not an iodata term"
             }
    end

    test "erlang adler32/2: valid args" do
      stacktrace = [{:erlang, :adler32, [4_294_967_295, "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang adler32_combine: args not integers" do
      stacktrace = [{:erlang, :adler32_combine, [:a, :b, :c], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not an integer",
               3 => "not an integer"
             }
    end

    test "erlang adler32_combine: args out of range" do
      stacktrace = [{:erlang, :adler32_combine, [-1, 4_294_967_296, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "out of range",
               2 => "out of range",
               3 => "out of range"
             }
    end

    test "erlang adler32_combine: size over 32 bits" do
      stacktrace = [{:erlang, :adler32_combine, [1, 1, 4_294_967_296], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang atom_to_binary/1: not an atom" do
      stacktrace = [{:erlang, :atom_to_binary, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang atom_to_binary/2: not an atom" do
      stacktrace = [{:erlang, :atom_to_binary, [1, :utf8], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang atom_to_binary/2: latin1-inexpressible atom" do
      stacktrace = [{:erlang, :atom_to_binary, [:hologram, :latin1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "contains a character not expressible in latin1"
             }
    end

    test "erlang atom_to_binary/2: invalid encoding" do
      stacktrace = [{:erlang, :atom_to_binary, [:a, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "is an invalid encoding option"
             }
    end

    test "erlang atom_to_list: not an atom" do
      stacktrace = [{:erlang, :atom_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang binary_to_atom/1: not a binary" do
      stacktrace = [{:erlang, :binary_to_atom, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_atom/1: invalid UTF-8" do
      stacktrace = [{:erlang, :binary_to_atom, [<<255>>], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid UTF8 encoding"}
    end

    test "erlang binary_to_atom/2: invalid encoding" do
      stacktrace = [{:erlang, :binary_to_atom, ["a", :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not one of the atoms: latin1, utf8, or unicode"
             }
    end

    test "erlang binary_to_atom/2: latin1 with a non-binary" do
      stacktrace = [{:erlang, :binary_to_atom, [1, :latin1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_existing_atom/1: valid binary" do
      stacktrace = [{:erlang, :binary_to_existing_atom, ["nonexistent"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an already existing atom"
             }
    end

    test "erlang binary_to_float: not a binary" do
      stacktrace = [{:erlang, :binary_to_float, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_float: bad content" do
      stacktrace = [{:erlang, :binary_to_float, ["abc"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "a float"]
             }
    end

    test "erlang binary_to_integer/1: bad content" do
      stacktrace = [{:erlang, :binary_to_integer, ["abc"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "an integer"]
             }
    end

    test "erlang binary_to_integer/2: bad base" do
      stacktrace = [{:erlang, :binary_to_integer, ["abc", 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang binary_to_integer/2: not a binary and bad base" do
      stacktrace = [{:erlang, :binary_to_integer, [1, 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang binary_to_list: not a binary" do
      stacktrace = [{:erlang, :binary_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_list/3: not a binary, a start out of range and a stop that is not an integer" do
      stacktrace = [{:erlang, :binary_to_list, [:abc, 0, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "out of range",
               3 => "not an integer"
             }
    end

    test "erlang binary_to_list/3: start greater than stop" do
      stacktrace = [{:erlang, :binary_to_list, ["abc", 3, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "start position greater than stop position"
             }
    end

    test "erlang binary_to_list/3: start and stop past the end" do
      stacktrace = [{:erlang, :binary_to_list, ["abc", 4, 5], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "out of range",
               3 => "out of range"
             }
    end

    test "erlang binary_to_list/3: stop past the end" do
      stacktrace = [{:erlang, :binary_to_list, ["abc", 1, 4], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
    end

    test "erlang binary_to_term: bad content" do
      stacktrace = [{:erlang, :binary_to_term, ["abc"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid external representation of a term"
             }
    end

    test "erlang binary_to_term: not a binary" do
      stacktrace = [{:erlang, :binary_to_term, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_term/2: bad content" do
      stacktrace = [{:erlang, :binary_to_term, ["abc", [:used]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid external representation of a term"
             }
    end

    test "erlang binary_to_term/2: bad content with the safe option" do
      stacktrace = [{:erlang, :binary_to_term, ["abc", [:used, :safe]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid or unsafe external representation of a term"
             }
    end

    test "erlang binary_to_term/2: not a binary" do
      stacktrace = [{:erlang, :binary_to_term, [1, [:safe]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_to_term/2: bad option" do
      stacktrace = [{:erlang, :binary_to_term, ["abc", [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang binary_to_term/2: bad option next to a non-binary" do
      stacktrace = [{:erlang, :binary_to_term, [1, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "invalid option in list"
             }
    end

    test "erlang binary_to_term/2: options not a list" do
      stacktrace = [{:erlang, :binary_to_term, ["abc", :used], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang binary_to_term/2: options not a proper list" do
      stacktrace = [{:erlang, :binary_to_term, ["abc", [:used | :a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang bit_size: arity or a wrong argument count instead of args" do
      for args <- [1, []] do
        stacktrace = [{:erlang, :bit_size, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang bit_size: not a bitstring" do
      stacktrace = [{:erlang, :bit_size, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a bitstring"}
    end

    test "erlang bitstring_to_list: arity or a wrong argument count instead of args" do
      for args <- [1, []] do
        stacktrace = [{:erlang, :bitstring_to_list, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang bitstring_to_list: not a bitstring" do
      stacktrace = [{:erlang, :bitstring_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a bitstring"}
    end

    test "erlang bump_reductions: arity or a wrong argument count instead of args" do
      for args <- [1, []] do
        stacktrace = [{:erlang, :bump_reductions, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang bump_reductions: bad argument" do
      for {arg, text} <- [{:a, "not an integer"}, {-1, "out of range"}] do
        stacktrace = [{:erlang, :bump_reductions, [arg], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => text}
      end
    end

    test "erlang bump_reductions: integer that is too large, which isn't blamed" do
      stacktrace = [{:erlang, :bump_reductions, [Integer.pow(2, 59)], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang byte_size: arity or a wrong argument count instead of args" do
      for args <- [1, []] do
        stacktrace = [{:erlang, :byte_size, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang byte_size: not a bitstring" do
      stacktrace = [{:erlang, :byte_size, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a bitstring"}
    end

    test "erlang cancel_timer: arity instead of args" do
      stacktrace = [{:erlang, :cancel_timer, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang cancel_timer/1: not a reference" do
      stacktrace = [{:erlang, :cancel_timer, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang cancel_timer/2: options not a list" do
      stacktrace = [{:erlang, :cancel_timer, [make_ref(), :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang cancel_timer/2: options not a proper list" do
      stacktrace = [{:erlang, :cancel_timer, [make_ref(), [1 | 2]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang cancel_timer/2: bad option" do
      stacktrace = [{:erlang, :cancel_timer, [make_ref(), [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang cancel_timer/2: not a reference and options not a list" do
      stacktrace = [{:erlang, :cancel_timer, [:a, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a reference",
               2 => "not a list"
             }
    end

    test "erlang cancel_timer/2: bad option not blamed next to a bad reference" do
      stacktrace = [{:erlang, :cancel_timer, [:a, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang ceil: not a number" do
      stacktrace = [{:erlang, :ceil, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang crc32/1: not an iodata term" do
      stacktrace = [{:erlang, :crc32, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang crc32/2: sum not an integer" do
      stacktrace = [{:erlang, :crc32, [:a, "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang crc32/2: sum out of range and data not iodata" do
      stacktrace = [{:erlang, :crc32, [4_294_967_296, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "out of range",
               2 => "not an iodata term"
             }
    end

    test "erlang crc32/2: valid args" do
      stacktrace = [{:erlang, :crc32, [4_294_967_295, "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang crc32_combine: args not integers" do
      stacktrace = [{:erlang, :crc32_combine, [:a, :b, :c], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not an integer",
               3 => "not an integer"
             }
    end

    test "erlang crc32_combine: args out of range" do
      stacktrace = [{:erlang, :crc32_combine, [-1, 4_294_967_296, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "out of range",
               2 => "out of range",
               3 => "out of range"
             }
    end

    test "erlang crc32_combine: size over 32 bits" do
      stacktrace = [{:erlang, :crc32_combine, [1, 1, 4_294_967_296], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang check_old_code: arity instead of args" do
      stacktrace = [{:erlang, :check_old_code, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang check_old_code: not an atom" do
      stacktrace = [{:erlang, :check_old_code, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang check_old_code: wrong arg count" do
      stacktrace = [{:erlang, :check_old_code, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang load_module and prepare_loading: arity instead of args" do
      for function <- [:load_module, :prepare_loading] do
        stacktrace = [{:erlang, function, 2, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang load_module and prepare_loading: invalid args" do
      for function <- [:load_module, :prepare_loading],
          {args, expected} <- [
            {[:m, "code"], %{}},
            {[1, "code"], %{1 => "not an atom"}},
            {[:m, :code], %{2 => "not a binary"}},
            {[1, <<1::1>>], %{1 => "not an atom", 2 => "not a binary"}},
            {[1], %{}}
          ] do
        stacktrace = [{:erlang, function, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == expected
      end
    end

    test "erlang check_process_code: arity instead of args" do
      for arity <- [2, 3] do
        stacktrace = [{:erlang, :check_process_code, arity, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
      end
    end

    test "erlang check_process_code: wrong PID and module" do
      for {pid, module, errors} <- [
            {self(), :a, %{}},
            {1, :a, %{1 => "not a pid"}},
            {remote_pid(), :a, %{1 => "not a local pid"}},
            {self(), 1, %{2 => "not an atom"}},
            {1, 1, %{1 => "not a pid", 2 => "not an atom"}}
          ],
          options <- [[], [[]]] do
        stacktrace = [{:erlang, :check_process_code, [pid, module | options], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == errors
      end
    end

    test "erlang check_process_code: wrong options" do
      info = [error_info: %{module: :erl_erts_errors, cause: :bad_option}]
      stacktrace = [{:erlang, :check_process_code, [self(), 1, :a], info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an atom",
               3 => "invalid option in list"
             }
    end

    test "erlang check_process_code: wrong arg count" do
      stacktrace = [{:erlang, :check_process_code, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang delete_module: arity instead of args" do
      stacktrace = [{:erlang, :delete_module, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang delete_module: not an atom" do
      stacktrace = [{:erlang, :delete_module, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang delete_module: wrong arg count" do
      stacktrace = [{:erlang, :delete_module, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang floor: not a number" do
      stacktrace = [{:erlang, :floor, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang display_string/1: not a string" do
      stacktrace = [{:erlang, :display_string, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of characters"
             }
    end

    test "erlang display_string/2: not a string" do
      stacktrace = [{:erlang, :display_string, [:stdout, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a list of characters"
             }
    end

    test "erlang display_string/2: not a device" do
      stacktrace = [{:erlang, :display_string, [:a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid device type"
             }
    end

    test "erlang display_string/2: POSIX error" do
      stacktrace = [
        {:erlang, :display_string, [:stdin, ~c"a"],
         [error_info: %{cause: :enxio, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "no such device or address (enxio)"
             }
    end

    test "erlang float_to_binary/1: not a float" do
      stacktrace = [{:erlang, :float_to_binary, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a float"}
    end

    test "erlang float_to_binary/2: bad option" do
      stacktrace = [{:erlang, :float_to_binary, [1.0, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang float_to_binary/2: not a float" do
      stacktrace = [{:erlang, :float_to_binary, [1, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a float"}
    end

    test "erlang float_to_binary/2: improper options" do
      stacktrace = [{:erlang, :float_to_binary, [1.0, [:a | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang float_to_list/1: not a float" do
      stacktrace = [{:erlang, :float_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a float"}
    end

    test "erlang integer_to_binary/1: not an integer" do
      stacktrace = [{:erlang, :integer_to_binary, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang integer_to_binary/2: bad base" do
      stacktrace = [{:erlang, :integer_to_binary, [1, 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang integer_to_list/1: not an integer" do
      stacktrace = [{:erlang, :integer_to_list, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang integer_to_list/2: not an integer and bad base" do
      stacktrace = [{:erlang, :integer_to_list, [:a, 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang link/1: pid" do
      stacktrace = [{:erlang, :link, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid does not refer to an existing process"
             }
    end

    test "erlang link/1: port" do
      stacktrace = [{:erlang, :link, [remote_port()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the port identifier does not refer to an existing port"
             }
    end

    test "erlang link/1: not a pid or a port" do
      stacktrace = [{:erlang, :link, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid or a port"}
    end

    test "erlang link: arity instead of args" do
      stacktrace = [{:erlang, :link, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang link/2: not a pid or a port" do
      stacktrace = [{:erlang, :link, [:a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid or a port"}
    end

    test "erlang link/2: bad option next to an invalid pid or port" do
      stacktrace = [
        {:erlang, :link, [:a, [:a]], [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang link/2: options not a list" do
      stacktrace = [
        {:erlang, :link, [:a, :a], [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang link/2: options not a proper list" do
      stacktrace = [
        {:erlang, :link, [:a, [:a | :a]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang list_to_atom: not a list" do
      stacktrace = [{:erlang, :list_to_atom, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang list_to_atom: improper list" do
      stacktrace = [{:erlang, :list_to_atom, [[97 | 98]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a proper list"}
    end

    test "erlang list_to_atom: bad content" do
      stacktrace = [{:erlang, :list_to_atom, [[:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of characters"
             }
    end

    test "erlang list_to_binary: not an iolist" do
      stacktrace = [{:erlang, :list_to_binary, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iolist term"}
    end

    test "erlang list_to_bitstring: not a bitstring list" do
      stacktrace = [{:erlang, :list_to_bitstring, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a bitstring list"}
    end

    test "erlang list_to_existing_atom: flat char list" do
      stacktrace = [{:erlang, :list_to_existing_atom, [[104, 105]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an already existing atom"
             }
    end

    test "erlang list_to_existing_atom: bad content" do
      stacktrace = [{:erlang, :list_to_existing_atom, [[:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of characters"
             }
    end

    test "erlang list_to_float: bad content" do
      stacktrace = [{:erlang, :list_to_float, [[97]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "a float"]
             }
    end

    test "erlang list_to_float: not a list" do
      stacktrace = [{:erlang, :list_to_float, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang list_to_float: improper list" do
      stacktrace = [{:erlang, :list_to_float, [[97 | 98]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang list_to_integer/1: bad content" do
      stacktrace = [{:erlang, :list_to_integer, [[97]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "an integer"]
             }
    end

    test "erlang list_to_integer/2: bad base" do
      stacktrace = [{:erlang, :list_to_integer, [[97], 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang list_to_integer/2: not a list and bad base" do
      stacktrace = [{:erlang, :list_to_integer, [:a, 50], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list",
               2 => "not an integer in the range 2 through 36"
             }
    end

    test "erlang list_to_pid: bad content" do
      stacktrace = [{:erlang, :list_to_pid, [[97]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "a pid"]
             }
    end

    test "erlang list_to_port: bad content" do
      stacktrace = [{:erlang, :list_to_port, [[97]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "a port"]
             }
    end

    test "erlang list_to_port: arity instead of args" do
      stacktrace = [{:erlang, :list_to_port, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang list_to_ref: bad content" do
      stacktrace = [{:erlang, :list_to_ref, [[97]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => ["not a textual representation of ", "a reference"]
             }
    end

    test "erlang list_to_tuple: not a list" do
      stacktrace = [{:erlang, :list_to_tuple, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang localtime_to_universaltime/1: not a valid local time" do
      stacktrace = [{:erlang, :localtime_to_universaltime, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid local time"
             }
    end

    test "erlang localtime_to_universaltime/2: not a valid local time" do
      stacktrace = [{:erlang, :localtime_to_universaltime, [:bad, true], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid local time"
             }
    end

    test "erlang localtime_to_universaltime/2: bad DST flag" do
      stacktrace = [
        {:erlang, :localtime_to_universaltime, [{{2026, 7, 15}, {12, 0, 0}}, :bad], @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not 'true', 'false', or 'undefined'"
             }
    end

    test "erlang localtime_to_universaltime/2: not a valid local time and bad DST flag" do
      stacktrace = [{:erlang, :localtime_to_universaltime, [:bad, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid local time",
               2 => "not 'true', 'false', or 'undefined'"
             }
    end

    test "erlang tuple_to_list: not a tuple" do
      stacktrace = [{:erlang, :tuple_to_list, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a tuple"}
    end

    test "erlang element: bad index" do
      stacktrace = [{:erlang, :element, [:x, {:a}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang element: index out of range" do
      stacktrace = [{:erlang, :element, [0, {:a}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang element: index beyond the tuple size" do
      stacktrace = [{:erlang, :element, [5, {:a}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang element: not a tuple" do
      stacktrace = [{:erlang, :element, [1, :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a tuple"}
    end

    test "erlang element: bad index and not a tuple" do
      stacktrace = [{:erlang, :element, [:x, :y], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not a tuple"
             }
    end

    test "erlang exit/2: invalid destination" do
      stacktrace = [{:erlang, :exit, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang exit: arity instead of args" do
      stacktrace = [{:erlang, :exit, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang exit/3: invalid destination" do
      stacktrace = [{:erlang, :exit, [:a, :a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang exit/3: bad option next to an invalid destination" do
      stacktrace = [
        {:erlang, :exit, [:a, :a, [:a]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang exit/3: options not a list" do
      stacktrace = [
        {:erlang, :exit, [:a, :a, :a], [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang exit/3: options not a proper list" do
      stacktrace = [
        {:erlang, :exit, [:a, :a, [:a | :a]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang exit_signal: arity instead of args" do
      stacktrace = [{:erlang, :exit_signal, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang exit_signal/2: invalid destination" do
      stacktrace = [{:erlang, :exit_signal, [:a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    # exit_signal/3 is new in OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "erlang exit_signal/3: invalid destination" do
        stacktrace = [{:erlang, :exit_signal, [:a, :a, []], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
      end

      test "erlang exit_signal/3: bad option next to an invalid destination" do
        stacktrace = [
          {:erlang, :exit_signal, [:a, :a, [:a]],
           [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
        ]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 3 => "invalid option in list"
               }
      end

      test "erlang exit_signal/3: options not a list" do
        stacktrace = [
          {:erlang, :exit_signal, [:a, :a, :a],
           [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
        ]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
      end

      test "erlang exit_signal/3: options not a proper list" do
        stacktrace = [
          {:erlang, :exit_signal, [:a, :a, [:a | :a]],
           [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
        ]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
      end
    end

    test "erlang external_size/2: bad option" do
      stacktrace = [{:erlang, :external_size, [1, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang external_size/2: options not a list" do
      stacktrace = [{:erlang, :external_size, [1, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang external_size/2: improper options" do
      stacktrace = [{:erlang, :external_size, [1, [:a | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang is_function/2: non-integer arity" do
      stacktrace = [{:erlang, :is_function, [:f, :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "erlang is_function/2: negative arity" do
      stacktrace = [{:erlang, :is_function, [:f, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    # is_integer/3 is new in OTP 29.
    if String.to_integer(System.otp_release()) >= 29 do
      test "erlang is_integer/3: non-integer bound" do
        stacktrace = [{:erlang, :is_integer, [5, 1, :a], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
      end
    end

    test "erlang is_map_key: not a map" do
      stacktrace = [{:erlang, :is_map_key, [:k, :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "erlang is_process_alive/1: not a pid" do
      stacktrace = [{:erlang, :is_process_alive, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang is_process_alive/1: process of another node" do
      stacktrace = [{:erlang, :is_process_alive, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang is_record/2: not an atom" do
      stacktrace = [{:erlang, :is_record, [{}, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang is_record/3: not an atom" do
      stacktrace = [{:erlang, :is_record, [{}, 1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an atom"}
    end

    test "erlang is_record/3: not an integer" do
      stacktrace = [{:erlang, :is_record, [{}, :a, 2.0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not an integer"}
    end

    test "erlang is_record/3: not an atom and not an integer" do
      stacktrace = [{:erlang, :is_record, [{}, 1, 2.0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an atom",
               3 => "not an integer"
             }
    end

    test "erlang is_record/3: not an atom with an atom size" do
      stacktrace = [{:erlang, :is_record, [{}, 1, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an atom",
               3 => "not an integer"
             }
    end

    test "erlang is_record/3: bignum size" do
      stacktrace = [{:erlang, :is_record, [{}, :a, 576_460_752_303_423_488], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang length: not a list" do
      stacktrace = [{:erlang, :length, [:x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang map_get: key not present in map" do
      stacktrace = [{:erlang, :map_get, [:k, %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not present in map"}
    end

    test "erlang map_get: not a map" do
      stacktrace = [{:erlang, :map_get, [:k, :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "erlang match_spec_test: trace dialect with a term that is not a list" do
      stacktrace = [{:erlang, :match_spec_test, [:a, [], :trace], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang match_spec_test: invalid type" do
      stacktrace = [{:erlang, :match_spec_test, [:a, [], :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid type for match spec"
             }
    end

    test "atomics, compare_exchange: args out of range, signed array" do
      ref = :erts_internal.atomics_new(3, 1)
      args = [ref, 4, -0x8000000000000001, 0x8000000000000000]
      stacktrace = [{:atomics, :compare_exchange, args, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "out of range",
               3 => "out of range",
               4 => "out of range"
             }
    end

    test "atomics, compare_exchange: args out of range, unsigned array" do
      ref = :erts_internal.atomics_new(3, 0)
      args = [ref, 0, -1, 0x10000000000000000]
      stacktrace = [{:atomics, :compare_exchange, args, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "out of range",
               3 => "out of range",
               4 => "out of range"
             }
    end

    test "atomics, compare_exchange: highest index and values" do
      ref = :erts_internal.atomics_new(3, 1)
      args = [ref, 3, -0x8000000000000000, 0x7FFFFFFFFFFFFFFF]
      stacktrace = [{:atomics, :compare_exchange, args, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "atomics, compare_exchange: wrong reference" do
      args = [make_ref(), 0, 0x10000000000000000, :a]
      stacktrace = [{:atomics, :compare_exchange, args, @error_info}]

      # Without an array there is no range to check the values against.
      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid atomics reference",
               2 => "out of range",
               4 => "not an integer"
             }
    end

    test "atomics, get: index out of range" do
      stacktrace = [{:atomics, :get, [:erts_internal.atomics_new(3, 1), 4], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "atomics, info: wrong reference" do
      stacktrace = [{:atomics, :info, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid atomics reference"
             }
    end

    test "atomics, new: bad size" do
      for {size, text} <- [{0, "out of range"}, {1.0, "not an integer"}] do
        stacktrace = [{:atomics, :new, [size, []], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => text}
      end
    end

    test "atomics, new: bad options" do
      for {options, text} <- [
            {[:a], "invalid option in list"},
            {:a, "not a list"},
            {[{:signed, true} | :a], "not a proper list"}
          ] do
        stacktrace = [{:atomics, :new, [0, options], @badopt_error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 1 => "out of range",
                 2 => text
               }
      end
    end

    test "atomics, new: size over the limit" do
      stacktrace = [{:atomics, :new, [0x10000000000000000, []], @error_info}]

      assert :erl_erts_errors.format_error(:system_limit, stacktrace) == %{
               1 => "atomics array size reached a system limit"
             }
    end

    test "atomics, functions with a value: not integers" do
      ref = :erts_internal.atomics_new(3, 1)

      for function <- [:add, :add_get, :exchange, :put, :sub, :sub_get] do
        stacktrace = [{:atomics, function, [ref, 1.0, :a], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 2 => "not an integer",
                 3 => "not an integer"
               }
      end
    end

    test "counters, get: index out of range" do
      for tag <- [:atomics, :write_concurrency], index <- [0, 4] do
        stacktrace = [{:counters, :get, [counters_array(3, tag), index], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
      end
    end

    test "counters, get: good args" do
      # OTP blames a third argument, which the function doesn't have.
      for tag <- [:atomics, :write_concurrency] do
        stacktrace = [{:counters, :get, [counters_array(3, tag), 3], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
      end
    end

    test "counters, get: wrong reference" do
      stacktrace = [{:counters, :get, [:a, 0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid atomics reference",
               2 => "out of range"
             }
    end

    test "counters, info: wrong reference" do
      stacktrace = [{:counters, :info, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid atomics reference"
             }
    end

    test "counters, new: bad size" do
      for {size, text} <- [{0, "out of range"}, {1.0, "not an integer"}] do
        stacktrace = [{:counters, :new, [size, []], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => text}
      end
    end

    test "counters, new: bad options" do
      for {options, text} <- [
            {[:a], "invalid option in list"},
            {:a, "not a list"},
            {[:atomics | :a], "not a proper list"}
          ] do
        stacktrace = [{:counters, :new, [0, options], @badopt_error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 1 => "out of range",
                 2 => text
               }
      end
    end

    test "counters, new: size over the limit" do
      stacktrace = [{:counters, :new, [0x10000000000000000, []], @error_info}]

      assert :erl_erts_errors.format_error(:system_limit, stacktrace) == %{
               1 => "counters array size reached a system limit"
             }
    end

    test "counters, functions with a value, value out of range" do
      for tag <- [:atomics, :write_concurrency], function <- [:add, :put, :sub] do
        args = [counters_array(3, tag), 3, 0x10000000000000000]
        stacktrace = [{:counters, function, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
      end
    end

    test "counters, functions with a value, value not an integer" do
      for tag <- [:atomics, :write_concurrency], function <- [:add, :put, :sub] do
        stacktrace = [{:counters, function, [counters_array(3, tag), 1, 1.0], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not an integer"}
      end
    end

    test "counters, functions with a value, wrong index and value" do
      # The error of the index hides the one of the value.
      for tag <- [:atomics, :write_concurrency],
          {index, text} <- [{4, "out of range"}, {1.0, "not an integer"}],
          function <- [:add, :put, :sub] do
        stacktrace = [{:counters, function, [counters_array(3, tag), index, :a], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => text}
      end
    end

    test "counters, functions with a value, wrong reference, index and value" do
      {:atomics, atomics_ref} = counters_array(3, :atomics)
      {:write_concurrency, counters_ref} = counters_array(3, :write_concurrency)

      for ref <- [
            :a,
            counters_ref,
            {:a, counters_ref},
            {:atomics, make_ref()},
            {:atomics, counters_ref},
            {:atomics, atomics_ref, :a},
            {:write_concurrency, atomics_ref}
          ],
          function <- [:add, :put, :sub] do
        stacktrace = [{:counters, function, [ref, 0, :a], @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 1 => "invalid atomics reference",
                 2 => "out of range",
                 3 => "not an integer"
               }
      end
    end

    test "counters, functions with a value, wrong reference, index and value good for any array" do
      # Without an array there is no range to check the index and value against.
      args = [:a, 0x10000000000000000, 0x10000000000000000]

      for function <- [:add, :put, :sub] do
        stacktrace = [{:counters, function, args, @error_info}]

        assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
                 1 => "invalid atomics reference"
               }
      end
    end

    test "erlang abs: not a number" do
      stacktrace = [{:erlang, :abs, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang alias: not a list" do
      stacktrace = [{:erlang, :alias, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang alias: not a proper list" do
      stacktrace = [{:erlang, :alias, [[:reply | :a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a proper list"}
    end

    test "erlang alias: invalid option" do
      stacktrace = [{:erlang, :alias, [[:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid option in list"
             }
    end

    test "erlang append_element: not a tuple" do
      stacktrace = [{:erlang, :append_element, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a tuple"}
    end

    test "erlang apply: bad module and args" do
      stacktrace = [{:erlang, :apply, [1, :f, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang binary_part/2: bad binary" do
      stacktrace = [{:erlang, :binary_part, [:a, {1, 2}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang binary_part/2: range not a tuple of two integers" do
      stacktrace = [{:erlang, :binary_part, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "not a valid {Pos,Length} tuple"
             }
    end

    test "erlang binary_part/2: bad binary and negative start" do
      stacktrace = [{:erlang, :binary_part, [:a, {-1, 2}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "out of range"
             }
    end

    test "erlang binary_part/2: length out of range" do
      stacktrace = [{:erlang, :binary_part, ["abc", {1, 5}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    @tag server_only: "on the client format_error/2 returns no details instead of raising"
    test "erlang binary_part/2: start out of range, raises" do
      stacktrace = [{:erlang, :binary_part, ["abc", {5, 1}], @error_info}]

      assert_raise CaseClauseError, fn ->
        :erl_erts_errors.format_error(:badarg, stacktrace)
      end
    end

    test "erlang binary_part: bad positions" do
      stacktrace = [{:erlang, :binary_part, ["abc", :a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not an integer",
               3 => "not an integer"
             }
    end

    test "erlang binary_part: start out of range" do
      stacktrace = [{:erlang, :binary_part, ["abc", 5, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "erlang binary_part: length out of range" do
      stacktrace = [{:erlang, :binary_part, ["abc", 1, 5], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "out of range"}
    end

    test "erlang convert_time_unit: bad time and unit" do
      stacktrace = [{:erlang, :convert_time_unit, [:a, :second, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               3 => "invalid time unit"
             }
    end

    test "erlang decode_packet: arity instead of args" do
      stacktrace = [{:erlang, :decode_packet, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang decode_packet: bad type" do
      stacktrace = [{:erlang, :decode_packet, [:a, "abc", []], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid packet type",
               3 => "invalid option in list"
             }
    end

    test "erlang decode_packet: bad type and not a binary" do
      stacktrace = [{:erlang, :decode_packet, [:a, :a, []], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid packet type",
               2 => "not a binary"
             }
    end

    test "erlang decode_packet: not a binary" do
      stacktrace = [{:erlang, :decode_packet, [:raw, :a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a binary"}
    end

    test "erlang decode_packet: bitstring instead of a binary" do
      stacktrace = [{:erlang, :decode_packet, [:raw, <<5::size(3)>>, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a binary"}
    end

    test "erlang decode_packet: options not a list" do
      stacktrace = [{:erlang, :decode_packet, [:raw, "abc", :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang decode_packet: options not a proper list" do
      stacktrace = [{:erlang, :decode_packet, [:raw, "abc", [:a | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang decode_packet: bad option" do
      stacktrace = [{:erlang, :decode_packet, [:raw, "abc", [:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang decode_packet: bad option not blamed next to a bad binary" do
      stacktrace = [{:erlang, :decode_packet, [:raw, :a, [:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a binary"}
    end

    test "erlang decode_packet: not a binary and options not a list" do
      stacktrace = [{:erlang, :decode_packet, [:raw, :a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a binary",
               3 => "not a list"
             }
    end

    test "erlang delete_element delegates to the element clause" do
      stacktrace = [{:erlang, :delete_element, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not a tuple"
             }
    end

    test "erlang demonitor: arity instead of args" do
      stacktrace = [{:erlang, :demonitor, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang demonitor/1: not a reference" do
      stacktrace = [{:erlang, :demonitor, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang demonitor/2: options not a proper list" do
      stacktrace = [{:erlang, :demonitor, [make_ref(), [:info | :flush]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang demonitor/2: bad option" do
      stacktrace = [{:erlang, :demonitor, [make_ref(), [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang demonitor/2: not a reference and options not a list" do
      stacktrace = [{:erlang, :demonitor, [:a, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a reference",
               2 => "not a list"
             }
    end

    test "erlang demonitor/2: bad option not blamed next to a bad reference" do
      stacktrace = [{:erlang, :demonitor, [:a, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang float: not a number" do
      stacktrace = [{:erlang, :float, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang fun_info: not a fun" do
      stacktrace = [{:erlang, :fun_info, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang fun_info_mfa: not a fun" do
      stacktrace = [{:erlang, :fun_info_mfa, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang fun_to_list: not a fun" do
      stacktrace = [{:erlang, :fun_to_list, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang function_exported: bad args" do
      stacktrace = [{:erlang, :function_exported, [1, 2, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an integer"
             }
    end

    test "erlang garbage_collect: arity instead of args" do
      stacktrace = [{:erlang, :garbage_collect, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang garbage_collect/1: another creation of the local node" do
      stacktrace = [
        {:erlang, :garbage_collect, [remote_pid(node(), :erlang.system_info(:creation) + 1)],
         @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang garbage_collect/1: not a PID" do
      stacktrace = [{:erlang, :garbage_collect, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang garbage_collect/1: PID of another node" do
      stacktrace = [{:erlang, :garbage_collect, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang garbage_collect/2: another creation of the local node" do
      stacktrace = [
        {:erlang, :garbage_collect,
         [remote_pid(node(), :erlang.system_info(:creation) + 1), [:a]],
         [error_info: %{cause: :bad_option, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang garbage_collect/2: bad option" do
      stacktrace = [
        {:erlang, :garbage_collect, [self(), [:a]],
         [error_info: %{cause: :bad_option, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang garbage_collect/2: bad option next to an invalid PID" do
      stacktrace = [
        {:erlang, :garbage_collect, [:a, [:a]],
         [error_info: %{cause: :bad_option, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a pid",
               2 => "invalid option in list"
             }
    end

    test "erlang garbage_collect/2: not a PID" do
      stacktrace = [{:erlang, :garbage_collect, [:a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang garbage_collect/2: PID of another node" do
      stacktrace = [{:erlang, :garbage_collect, [remote_pid(), []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang garbage_collect: wrong arg count" do
      stacktrace = [{:erlang, :garbage_collect, [:a, :a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang get_cookie: arity instead of args" do
      stacktrace = [{:erlang, :get_cookie, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang get_cookie/1: node not an atom" do
      stacktrace = [{:erlang, :get_cookie, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang group_leader: arity instead of args" do
      stacktrace = [{:erlang, :group_leader, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang group_leader/2: both arguments PIDs" do
      stacktrace = [{:erlang, :group_leader, [remote_pid(), remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang group_leader/2: no argument a PID" do
      stacktrace = [{:erlang, :group_leader, [:a, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a pid",
               2 => "not a pid"
             }
    end

    test "erlang hd: not a nonempty list" do
      stacktrace = [{:erlang, :hd, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a nonempty list"}
    end

    test "erlang hibernate/3: bad module, function and args" do
      stacktrace = [{:erlang, :hibernate, [1, 2, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang insert_element delegates to the element clause" do
      stacktrace = [{:erlang, :insert_element, [:a, :b, :c], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               2 => "not a tuple"
             }
    end

    test "erlang iolist_size: not an iodata term" do
      stacktrace = [{:erlang, :iolist_size, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang iolist_to_binary: not an iodata term" do
      stacktrace = [{:erlang, :iolist_to_binary, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang iolist_to_iovec: not an iodata term" do
      stacktrace = [{:erlang, :iolist_to_iovec, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang make_fun: bad args" do
      stacktrace = [{:erlang, :make_fun, [1, 2, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "out of range"
             }
    end

    test "erlang make_tuple/2: bad arity" do
      stacktrace = [{:erlang, :make_tuple, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang make_tuple/3: arity not an integer" do
      stacktrace = [{:erlang, :make_tuple, [:a, :b, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang make_tuple/3: negative arity" do
      stacktrace = [{:erlang, :make_tuple, [-1, :b, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang make_tuple/3: arity past the max tuple size" do
      stacktrace = [{:erlang, :make_tuple, [16_777_216, :b, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang make_tuple/3: not a list" do
      stacktrace = [{:erlang, :make_tuple, [3, :b, :c], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang make_tuple/3: improper list" do
      stacktrace = [{:erlang, :make_tuple, [3, :b, [{1, :x} | :c]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang make_tuple/3: bad list item" do
      stacktrace = [{:erlang, :make_tuple, [3, :b, [:c]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang make_tuple/3: bad arity and not a list" do
      stacktrace = [{:erlang, :make_tuple, [:a, :b, :c], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an integer",
               3 => "not a list"
             }
    end

    test "erlang md5: not an iodata term" do
      stacktrace = [{:erlang, :md5, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an iodata term"}
    end

    test "erlang md5_final: context not a binary" do
      stacktrace = [{:erlang, :md5_final, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang md5_final: context with a wrong size" do
      stacktrace = [{:erlang, :md5_final, ["abc"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid MD5 context"}
    end

    test "erlang md5_final: valid context" do
      stacktrace = [{:erlang, :md5_final, [:erlang.md5_init()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang md5_update: context not a binary" do
      stacktrace = [{:erlang, :md5_update, [:a, "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a binary"}
    end

    test "erlang md5_update: context with a wrong size" do
      stacktrace = [{:erlang, :md5_update, ["abc", "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid MD5 context"}
    end

    test "erlang md5_update: data not iodata" do
      stacktrace = [{:erlang, :md5_update, [:erlang.md5_init(), :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an iodata term"}
    end

    test "erlang md5_update: bad context and data" do
      stacktrace = [{:erlang, :md5_update, ["abc", :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid MD5 context",
               2 => "not an iodata term"
             }
    end

    test "erlang md5_update: valid args" do
      stacktrace = [{:erlang, :md5_update, [:erlang.md5_init(), "data"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang memory: arity instead of args" do
      stacktrace = [{:erlang, :memory, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang memory: improper list" do
      stacktrace = [{:erlang, :memory, [[:a | :a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a list of atoms"
             }
    end

    test "erlang memory: invalid type" do
      stacktrace = [{:erlang, :memory, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid memory type option"
             }
    end

    test "erlang memory: list with an invalid type" do
      stacktrace = [{:erlang, :memory, [[:a]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid option in list"
             }
    end

    test "erlang memory: not an atom or a list" do
      stacktrace = [{:erlang, :memory, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom or a list of atoms"
             }
    end

    test "erlang memory: valid type with the notsup reason" do
      stacktrace = [{:erlang, :memory, [:total], @error_info}]

      assert :erl_erts_errors.format_error(:notsup, stacktrace) == %{
               1 => "invalid memory type option"
             }
    end

    test "erlang memory: wrong arg count" do
      stacktrace = [{:erlang, :memory, [:a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor: arity instead of args" do
      stacktrace = [{:erlang, :monitor, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor/2: badtype cause" do
      stacktrace = [{:erlang, :monitor, [:a, self()], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid monitor type"}
    end

    test "erlang monitor/2: process type and not a pid" do
      stacktrace = [{:erlang, :monitor, [:process, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a pid"}
    end

    test "erlang monitor/2: process type and a pid" do
      stacktrace = [{:erlang, :monitor, [:process, self()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor/2: port type and not a port" do
      stacktrace = [{:erlang, :monitor, [:port, {:a, :b}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a port"}
    end

    test "erlang monitor/2: port type and a server node port" do
      stacktrace = [{:erlang, :monitor, [:port, remote_port()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a local port"}
    end

    test "erlang monitor/2: port type and a name" do
      stacktrace = [{:erlang, :monitor, [:port, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor/3: bad option" do
      stacktrace = [{:erlang, :monitor, [:process, self(), [:a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang monitor/3: bad options next to a bad process item" do
      stacktrace = [{:erlang, :monitor, [:process, 1, :a], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a pid",
               3 => "not a list"
             }
    end

    test "erlang monitor/3: bad option next to a bad port item" do
      stacktrace = [{:erlang, :monitor, [:port, 1, [:a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a port",
               3 => "invalid option in list"
             }
    end

    test "erlang monitor/3: improper list of options next to a bad type" do
      stacktrace = [{:erlang, :monitor, [:a, self(), [:a | :a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang monitor/3: badtype cause" do
      stacktrace = [{:erlang, :monitor, [:a, self(), []], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid monitor type"}
    end

    test "erlang monitor/3: bad item" do
      stacktrace = [{:erlang, :monitor, [:process, 1, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a pid"}
    end

    test "erlang monitor_node: arity instead of args" do
      stacktrace = [{:erlang, :monitor_node, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor_node/2: bad node and flag" do
      stacktrace = [{:erlang, :monitor_node, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a boolean ('true' or 'false')"
             }
    end

    test "erlang monitor_node/2: bad flag" do
      stacktrace = [{:erlang, :monitor_node, [:a, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "not a boolean ('true' or 'false')"
             }
    end

    test "erlang monitor_node/2: bad flag with the notalive reason" do
      stacktrace = [{:erlang, :monitor_node, [:a@host, 2], @error_info}]

      assert :erl_erts_errors.format_error(:notalive, stacktrace) == %{
               2 => "not a boolean ('true' or 'false')"
             }
    end

    test "erlang monitor_node/2: valid args" do
      stacktrace = [{:erlang, :monitor_node, [:a@host, true], @error_info}]

      assert :erl_erts_errors.format_error(:notalive, stacktrace) == %{}
    end

    test "erlang monitor_node/3: bad node, flag and option" do
      stacktrace = [{:erlang, :monitor_node, [1, 2, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a boolean ('true' or 'false')",
               3 => "invalid option in list"
             }
    end

    test "erlang monitor_node/3: bad option without the badopt cause" do
      stacktrace = [{:erlang, :monitor_node, [:a, true, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang monitor_node/3: options are not a list" do
      stacktrace = [{:erlang, :monitor_node, [:a, true, :bad], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang monitor_node/3: options are an improper list" do
      stacktrace = [
        {:erlang, :monitor_node, [:a, true, [:allow_passive_connect | :bad]], @badopt_error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang monitor_node/3: options are not a list, without the badopt cause" do
      stacktrace = [{:erlang, :monitor_node, [:a, true, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang monitor_node/3: bad flag with the notalive reason" do
      stacktrace = [{:erlang, :monitor_node, [:a@host, 2, []], @error_info}]

      assert :erl_erts_errors.format_error(:notalive, stacktrace) == %{
               2 => "not a boolean ('true' or 'false')"
             }
    end

    test "erlang monitor_node/3: valid args" do
      stacktrace = [{:erlang, :monitor_node, [:a@host, true, []], @error_info}]

      assert :erl_erts_errors.format_error(:notalive, stacktrace) == %{}
    end

    test "erlang monotonic_time: invalid time unit" do
      stacktrace = [{:erlang, :monotonic_time, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid time unit"}
    end

    test "erlang node: arity instead of args" do
      stacktrace = [{:erlang, :node, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang node: not a pid" do
      stacktrace = [{:erlang, :node, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang nodes: arity instead of args" do
      stacktrace = [{:erlang, :nodes, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang nodes/1: invalid node type" do
      stacktrace = [{:erlang, :nodes, [:abc], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a valid node type"}
    end

    test "erlang nodes/1: invalid list of node types" do
      stacktrace = [{:erlang, :nodes, [[:abc]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types"
             }
    end

    test "erlang nodes/1: improper list" do
      stacktrace = [{:erlang, :nodes, [[:this | :known]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types"
             }
    end

    test "erlang nodes/1: not an atom or a list" do
      stacktrace = [{:erlang, :nodes, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid node type or list of valid node types"
             }
    end

    test "erlang nodes/2: invalid type" do
      stacktrace = [{:erlang, :nodes, [:abc, %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a valid node type"}
    end

    test "erlang nodes/2: list with an invalid type" do
      stacktrace = [{:erlang, :nodes, [[:this, :abc], %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types"
             }
    end

    test "erlang nodes/2: list with an item that isn't an atom" do
      stacktrace = [{:erlang, :nodes, [[1], %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types"
             }
    end

    test "erlang nodes/2: types not an atom or a list" do
      stacktrace = [{:erlang, :nodes, [1, %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid node type or list of valid node types"
             }
    end

    test "erlang nodes/2: improper list with an invalid type before the tail" do
      stacktrace = [{:erlang, :nodes, [[:abc | :this], %{}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types"
             }
    end

    test "erlang nodes/2: improper list with an invalid type before the tail, options not a map" do
      stacktrace = [{:erlang, :nodes, [[:abc | :this], 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types",
               2 => "not a map"
             }
    end

    test "erlang nodes/2: options not a map" do
      stacktrace = [{:erlang, :nodes, [:this, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a map"}
    end

    test "erlang nodes/2: unknown option" do
      stacktrace = [{:erlang, :nodes, [:this, %{abc: true}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid options in map"
             }
    end

    test "erlang nodes/2: unknown option next to a valid one" do
      stacktrace = [{:erlang, :nodes, [:this, %{abc: true, node_type: true}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid options in map"
             }
    end

    test "erlang nodes/2: option key not an atom" do
      stacktrace = [{:erlang, :nodes, [:this, %{1 => true}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid options in map"
             }
    end

    test "erlang nodes/2: option value not a boolean" do
      stacktrace = [{:erlang, :nodes, [:this, %{node_type: 1}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid options in map"
             }
    end

    test "erlang nodes/2: invalid type, options not a map" do
      stacktrace = [{:erlang, :nodes, [:abc, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid node type",
               2 => "not a map"
             }
    end

    test "erlang nodes/2: list with an invalid type, unknown option" do
      stacktrace = [{:erlang, :nodes, [[:abc], %{abc: true}], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a list of valid node types",
               2 => "invalid options in map"
             }
    end

    test "erlang open_port: arity instead of args" do
      stacktrace = [{:erlang, :open_port, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang open_port: badopt cause, name is a tuple" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [:b]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang open_port: badopt cause, name is not a tuple" do
      stacktrace = [{:erlang, :open_port, [:a, [:b]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a tuple",
               2 => "invalid option in list"
             }
    end

    test "erlang open_port: no args option" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [:eof]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid port name"}
    end

    test "erlang open_port: reason other than badarg" do
      stacktrace = [{:erlang, :open_port, [{:spawn_executable, "a"}, []], @error_info}]

      assert :erl_erts_errors.format_error(:enoent, stacktrace) == %{1 => "invalid port name"}
    end

    test "erlang open_port: args option and spawn_executable" do
      stacktrace = [{:erlang, :open_port, [{:spawn_executable, "a"}, [args: []]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid port name"}
    end

    test "erlang open_port: args option and another kind of name" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [:eof, {:args, []}]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "must be spawn_executable"
             }
    end

    test "erlang open_port: args option and an empty name tuple" do
      stacktrace = [{:erlang, :open_port, [{}, [args: []]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid port name"}
    end

    test "erlang open_port: args in a tuple with one element" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [{:args}]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "must be spawn_executable"
             }
    end

    test "erlang open_port: args not as the first element of a tuple" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [:args, {}, {:b, :args}]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid port name"}
    end

    test "erlang open_port: improper list of options with args" do
      stacktrace = [{:erlang, :open_port, [{:spawn, "a"}, [{:args, []} | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "must be spawn_executable"
             }
    end

    test "erlang phash: arity instead of args" do
      stacktrace = [{:erlang, :phash, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang phash: range not an integer" do
      stacktrace = [{:erlang, :phash, [:a, 1.0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "erlang phash: range below 1" do
      stacktrace = [{:erlang, :phash, [:a, 0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "erlang phash: range over 2^32" do
      stacktrace = [{:erlang, :phash, [:a, 4_294_967_297], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang phash: wrong arg count" do
      stacktrace = [{:erlang, :phash, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang phash2: arity instead of args" do
      stacktrace = [{:erlang, :phash2, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang phash2: range not an integer" do
      stacktrace = [{:erlang, :phash2, [:a, 1.0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "erlang phash2: range below 1" do
      stacktrace = [{:erlang, :phash2, [:a, 0], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "erlang phash2: range over 2^32" do
      stacktrace = [{:erlang, :phash2, [:a, 4_294_967_297], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang phash2: wrong arg count" do
      stacktrace = [{:erlang, :phash2, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang pid_to_list: not a pid" do
      stacktrace = [{:erlang, :pid_to_list, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang port_call: arity instead of args" do
      stacktrace = [{:erlang, :port_call, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_call: two args" do
      stacktrace = [{:erlang, :port_call, [1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_call: closed local port and the lowest operation" do
      stacktrace = [{:erlang, :port_call, [port("0.99999"), 0, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_call: closed local port and the highest operation" do
      stacktrace = [{:erlang, :port_call, [port("0.99999"), 4_294_967_295, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_call: server node port and a negative operation" do
      stacktrace = [{:erlang, :port_call, [remote_port(), -1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a local port",
               2 => "out of range"
             }
    end

    test "erlang port_call: not a port and a too large operation" do
      stacktrace = [{:erlang, :port_call, [1, 4_294_967_296, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "out of range"
             }
    end

    test "erlang port_call: operation is not an integer" do
      stacktrace = [{:erlang, :port_call, [port("0.99999"), 1.0, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not an integer"}
    end

    test "erlang port_close: arity instead of args" do
      stacktrace = [{:erlang, :port_close, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_close: closed local port" do
      stacktrace = [{:erlang, :port_close, [port("0.99999")], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_close: atom" do
      stacktrace = [{:erlang, :port_close, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_close: server node port" do
      stacktrace = [{:erlang, :port_close, [remote_port()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local port"}
    end

    test "erlang port_close: not a port" do
      stacktrace = [{:erlang, :port_close, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a port"}
    end

    test "erlang port_command: arity instead of args" do
      stacktrace = [{:erlang, :port_command, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_command/2: closed local port and iodata" do
      stacktrace = [{:erlang, :port_command, [port("0.99999"), ["a", 98]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_command/2: server node port and not iodata" do
      stacktrace = [{:erlang, :port_command, [remote_port(), [256]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a local port",
               2 => "not an iodata term"
             }
    end

    test "erlang port_command/3: badopt cause, unknown option" do
      stacktrace = [{:erlang, :port_command, [1, :a, [:b]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "not an iodata term",
               3 => "invalid option in list"
             }
    end

    test "erlang port_command/3: badopt cause, options are not a list" do
      stacktrace = [{:erlang, :port_command, [port("0.99999"), "a", :b], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang port_command/3: badopt cause, options are an improper list" do
      stacktrace = [
        {:erlang, :port_command, [port("0.99999"), "a", [:b | :c]], @badopt_error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang port_command/3: no badopt cause" do
      stacktrace = [{:erlang, :port_command, [1, :a, [:b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "not an iodata term"
             }
    end

    test "erlang port_connect: arity instead of args" do
      stacktrace = [{:erlang, :port_connect, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_connect: closed local port and local PID" do
      stacktrace = [{:erlang, :port_connect, [port("0.99999"), self()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_connect: server node port and PID" do
      stacktrace = [{:erlang, :port_connect, [remote_port(), remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a local port",
               2 => "not a local pid"
             }
    end

    test "erlang port_connect: not a port and not a PID" do
      stacktrace = [{:erlang, :port_connect, [1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "not a pid"
             }
    end

    test "erlang port_control: arity instead of args" do
      stacktrace = [{:erlang, :port_control, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_control: closed local port, valid operation and iodata" do
      stacktrace = [{:erlang, :port_control, [port("0.99999"), 0, "a"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_control: server node port, operation out of range and not iodata" do
      stacktrace = [{:erlang, :port_control, [remote_port(), -1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a local port",
               2 => "out of range",
               3 => "not an iodata term"
             }
    end

    test "erlang port_control: not a port and the operation is not an integer" do
      stacktrace = [{:erlang, :port_control, [1, :a, "a"], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "not an integer"
             }
    end

    test "erlang port_info: arity instead of args" do
      stacktrace = [{:erlang, :port_info, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang port_info/1: not a port" do
      stacktrace = [{:erlang, :port_info, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a port"}
    end

    test "erlang port_info/2: badtype cause" do
      stacktrace = [{:erlang, :port_info, [1, :id], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a port"}
    end

    test "erlang port_info/2: no badtype cause" do
      stacktrace = [{:erlang, :port_info, [1, :id], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a port",
               2 => "invalid option in list"
             }
    end

    test "erlang port_to_list: not a port" do
      stacktrace = [{:erlang, :port_to_list, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a port"}
    end

    test "erlang posixtime_to_universaltime: arity instead of args" do
      stacktrace = [{:erlang, :posixtime_to_universaltime, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang posixtime_to_universaltime: not an integer" do
      stacktrace = [{:erlang, :posixtime_to_universaltime, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang process_flag/2: invalid flag" do
      stacktrace = [{:erlang, :process_flag, [:a, true], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid process flag"}
    end

    test "erlang process_flag/2: invalid value" do
      stacktrace = [{:erlang, :process_flag, [:trap_exit, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid value for this process flag"
             }
    end

    test "erlang process_flag/3: bad PID and flag with the badtype cause" do
      stacktrace = [{:erlang, :process_flag, [:a, :priority, :high], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a pid",
               2 => "invalid process flag"
             }
    end

    test "erlang process_flag/3: dead process" do
      stacktrace = [{:erlang, :process_flag, [self(), :save_calls, 1], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid does not refer to an existing process"
             }
    end

    test "erlang process_flag/3: invalid flag" do
      stacktrace = [{:erlang, :process_flag, [self(), :priority, :high], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "invalid process flag"}
    end

    test "erlang process_flag/3: invalid value" do
      stacktrace = [{:erlang, :process_flag, [self(), :save_calls, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid value for process flag 'save_calls'"
             }
    end

    test "erlang process_flag/3: process of another node" do
      stacktrace = [{:erlang, :process_flag, [remote_pid(), :save_calls, 1], @badtype_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang process_flag/3: process of another node without the badtype cause" do
      stacktrace = [{:erlang, :process_flag, [remote_pid(), :save_calls, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang process_info/1: not a PID" do
      stacktrace = [{:erlang, :process_info, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang process_info/1: PID of another node" do
      stacktrace = [{:erlang, :process_info, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang process_info/2: arity instead of args" do
      stacktrace = [{:erlang, :process_info, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang process_info/2: invalid item" do
      stacktrace = [{:erlang, :process_info, [self(), :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid item or item list"
             }
    end

    test "erlang process_info/2: invalid item, another creation of the local node" do
      stacktrace = [
        {:erlang, :process_info, [remote_pid(node(), :erlang.system_info(:creation) + 1), :a],
         @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid item or item list"
             }
    end

    test "erlang process_info/2: not a PID" do
      stacktrace = [{:erlang, :process_info, [:a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang process_info/2: PID of another node" do
      stacktrace = [{:erlang, :process_info, [remote_pid(), :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang process_info: wrong arg count" do
      stacktrace = [{:erlang, :process_info, [:a, :a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang processes_next: arity instead of args" do
      stacktrace = [{:erlang, :processes_next, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang processes_next: invalid iterator" do
      stacktrace = [{:erlang, :processes_next, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid processes iterator"
             }
    end

    test "erlang processes_next: wrong arg count" do
      stacktrace = [{:erlang, :processes_next, [:a, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang read_timer/1: not a reference" do
      stacktrace = [{:erlang, :read_timer, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang read_timer/2: bad option" do
      stacktrace = [{:erlang, :read_timer, [make_ref(), [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang read_timer/2: not a reference and options not a list" do
      stacktrace = [{:erlang, :read_timer, [:a, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a reference",
               2 => "not a list"
             }
    end

    test "erlang ref_to_list: not a reference" do
      stacktrace = [{:erlang, :ref_to_list, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang register: another creation of the local node" do
      stacktrace = [
        {:erlang, :register, [:a, remote_pid(node(), :erlang.system_info(:creation) + 1)],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "name is in use"}
    end

    test "erlang register: arity instead of args" do
      stacktrace = [
        {:erlang, :register, 2, [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang register: both args invalid" do
      stacktrace = [
        {:erlang, :register, [1, 2], [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a pid or port"
             }
    end

    test "erlang register: name is undefined" do
      stacktrace = [
        {:erlang, :register, [:undefined, self()],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "'undefined' is not a valid name"
             }
    end

    test "erlang register: name not an atom" do
      stacktrace = [
        {:erlang, :register, [1, self()], [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang register: no invalid args, PID" do
      stacktrace = [
        {:erlang, :register, [:a, self()],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "name is in use"}
    end

    test "erlang register: no invalid args, port" do
      stacktrace = [
        {:erlang, :register, [:a, port("0.99999")],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "name is in use"}
    end

    test "erlang register: not a PID or a port" do
      stacktrace = [
        {:erlang, :register, [:a, 1], [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a pid or port"}
    end

    test "erlang register: notalive cause" do
      stacktrace = [
        {:erlang, :register, [:a, self()],
         [error_info: %{cause: :notalive, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "the pid does not refer to an existing process"
             }
    end

    test "erlang register: PID of another node" do
      stacktrace = [
        {:erlang, :register, [:a, remote_pid()],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a local pid"}
    end

    test "erlang register: port of another node" do
      stacktrace = [
        {:erlang, :register, [:a, remote_port()],
         [error_info: %{cause: :none, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a local port"}
    end

    test "erlang register: registered_name cause" do
      stacktrace = [
        {:erlang, :register, [:a, self()],
         [error_info: %{cause: :registered_name, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "this process or port already has a name"
             }
    end

    test "erlang register: wrong arg count" do
      stacktrace = [
        {:erlang, :register, [:a],
         [error_info: %{cause: :registered_name, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang resume_process: another creation of the local node" do
      stacktrace = [
        {:erlang, :resume_process, [remote_pid(node(), :erlang.system_info(:creation) + 1)],
         @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "process is not suspended or is not alive"
             }
    end

    test "erlang resume_process: arity instead of args" do
      stacktrace = [{:erlang, :resume_process, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang resume_process: local PID" do
      stacktrace = [{:erlang, :resume_process, [self()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "process is not suspended or is not alive"
             }
    end

    test "erlang resume_process: not a PID" do
      stacktrace = [{:erlang, :resume_process, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang resume_process: PID of another node" do
      stacktrace = [{:erlang, :resume_process, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang round: not a number" do
      stacktrace = [{:erlang, :round, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang send: invalid destination" do
      stacktrace = [{:erlang, :send, [1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang send: arity instead of args" do
      stacktrace = [{:erlang, :send, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang send/3: invalid destination" do
      stacktrace = [{:erlang, :send, [1, :a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang send/3: bad option next to an invalid destination" do
      stacktrace = [
        {:erlang, :send, [1, :a, [:a]], [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang send/3: options not a list" do
      stacktrace = [
        {:erlang, :send, [1, :a, :a], [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang send/3: options not a proper list" do
      stacktrace = [
        {:erlang, :send, [1, :a, [:a | :a]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang send_nosuspend: arity instead of args" do
      stacktrace = [{:erlang, :send_nosuspend, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang send_nosuspend/2: invalid destination" do
      stacktrace = [{:erlang, :send_nosuspend, [1, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang send_nosuspend/3: bad option next to an invalid destination" do
      stacktrace = [{:erlang, :send_nosuspend, [1, :a, [:a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang send_nosuspend/3: invalid destination" do
      stacktrace = [{:erlang, :send_nosuspend, [1, :a, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid destination"}
    end

    test "erlang send_nosuspend/3: options not a list" do
      stacktrace = [{:erlang, :send_nosuspend, [1, :a, :a], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang send_nosuspend/3: options not a proper list" do
      stacktrace = [{:erlang, :send_nosuspend, [1, :a, [:a | :a]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang send_nosuspend: wrong arg count" do
      stacktrace = [{:erlang, :send_nosuspend, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang send_after: arity instead of args" do
      stacktrace = [
        {:erlang, :send_after, 3, [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang send_after/3: time not an integer" do
      stacktrace = [
        {:erlang, :send_after, [:a, self(), :m],
         [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an integer"}
    end

    test "erlang send_after/3: negative time" do
      stacktrace = [
        {:erlang, :send_after, [-1, self(), :m],
         [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang send_after/3: time past the end of the clock" do
      stacktrace = [
        {:erlang, :send_after, [1, self(), :m],
         [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "exceeds the maximum supported time value"
             }
    end

    test "erlang send_after/3: PID of another node" do
      stacktrace = [{:erlang, :send_after, [1, remote_pid(), :m], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a local pid"}
    end

    test "erlang send_after/3: destination not a PID or an atom" do
      stacktrace = [{:erlang, :send_after, [1, 2, :m], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a pid or an atom"}
    end

    test "erlang send_after/3: no invalid args" do
      stacktrace = [{:erlang, :send_after, [1, :a, :m], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang send_after/4: options not a list" do
      stacktrace = [
        {:erlang, :send_after, [1, self(), :m, :bad],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a list"}
    end

    test "erlang send_after/4: options not a proper list" do
      stacktrace = [
        {:erlang, :send_after, [1, self(), :m, [1 | 2]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang send_after/4: bad option" do
      stacktrace = [
        {:erlang, :send_after, [1, self(), :m, [:bad]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang send_after/4: all args bad" do
      stacktrace = [
        {:erlang, :send_after, [-1, 2, :m, [:bad]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "out of range",
               2 => "not a pid or an atom",
               3 => "invalid option in list"
             }
    end

    test "erlang send_after/4: options not blamed for another cause" do
      stacktrace = [
        {:erlang, :send_after, [1, self(), :m, []],
         [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "exceeds the maximum supported time value"
             }
    end

    test "erlang set_cookie: arity instead of args" do
      stacktrace = [{:erlang, :set_cookie, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang set_cookie/1: cookie not an atom" do
      stacktrace = [{:erlang, :set_cookie, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang set_cookie/2: bad node and cookie" do
      stacktrace = [{:erlang, :set_cookie, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom"
             }
    end

    test "erlang set_cookie/2: local node" do
      stacktrace = [{:erlang, :set_cookie, [:nonode@nohost, :a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the node name is not part of a distributed system"
             }
    end

    test "erlang setelement delegates to the element clause" do
      stacktrace = [{:erlang, :setelement, [0, {:a}, :x], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "out of range"}
    end

    test "erlang size: arity instead of args" do
      stacktrace = [{:erlang, :size, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang size: not a tuple or a bitstring" do
      stacktrace = [{:erlang, :size, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not tuple or binary"}
    end

    test "erlang spawn/1: not a fun" do
      stacktrace = [{:erlang, :spawn, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang spawn/3: bad module, function and args" do
      stacktrace = [{:erlang, :spawn, [1, 2, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn/2: bad node and not a fun" do
      stacktrace = [{:erlang, :spawn, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a fun"
             }
    end

    test "erlang spawn/4: bad node, module, function and args" do
      stacktrace = [{:erlang, :spawn, [1, 2, 3, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a list"
             }
    end

    test "erlang spawn_link/1: not a fun" do
      stacktrace = [{:erlang, :spawn_link, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang spawn_link/2: bad node and not a fun" do
      stacktrace = [{:erlang, :spawn_link, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a fun"
             }
    end

    test "erlang spawn_link/2: a fun" do
      stacktrace = [{:erlang, :spawn_link, [1, fn -> :ok end], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang spawn_link/3: bad module, function and args" do
      stacktrace = [{:erlang, :spawn_link, [1, 2, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn_link/4: bad node, module, function and args" do
      stacktrace = [{:erlang, :spawn_link, [1, 2, 3, [1 | 2]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a proper list"
             }
    end

    test "erlang spawn_monitor/1: not a fun" do
      stacktrace = [{:erlang, :spawn_monitor, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang spawn_monitor/2: bad node and not a fun" do
      stacktrace = [{:erlang, :spawn_monitor, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a fun"
             }
    end

    test "erlang spawn_monitor/3: bad module, function and args" do
      stacktrace = [{:erlang, :spawn_monitor, [1, 2, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn_monitor/4: bad node, module, function and args" do
      stacktrace = [{:erlang, :spawn_monitor, [1, 2, 3, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a list"
             }
    end

    test "erlang spawn_opt/2: not a fun" do
      stacktrace = [{:erlang, :spawn_opt, [1, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang spawn_opt/2: bad option" do
      stacktrace = [{:erlang, :spawn_opt, [fn -> :ok end, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "invalid spawn option"}
    end

    test "erlang spawn_opt/3: bad node, not a fun and options not a list" do
      stacktrace = [{:erlang, :spawn_opt, [1, 2, :bad], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not a fun",
               3 => "not a list"
             }
    end

    test "erlang spawn_opt/4: bad module, function and args" do
      stacktrace = [{:erlang, :spawn_opt, [1, 2, :bad, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn_opt/4: bad option" do
      stacktrace = [{:erlang, :spawn_opt, [:m, :f, [], [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{4 => "invalid spawn option"}
    end

    test "erlang spawn_opt/4: options not a proper list" do
      stacktrace = [{:erlang, :spawn_opt, [:m, :f, [], [:link | :bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{4 => "not a proper list"}
    end

    test "erlang spawn_opt/5: all args bad" do
      stacktrace = [{:erlang, :spawn_opt, [1, 2, 3, :bad, :bad], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a list",
               5 => "not a list"
             }
    end

    test "erlang spawn_opt: arity instead of args" do
      stacktrace = [{:erlang, :spawn_opt, 4, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang spawn_request/1: not a fun" do
      stacktrace = [{:erlang, :spawn_request, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun"}
    end

    test "erlang spawn_request/2: a fun and a bad option" do
      stacktrace = [{:erlang, :spawn_request, [fn -> :ok end, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang spawn_request/2: a fun and no cause" do
      stacktrace = [{:erlang, :spawn_request, [fn -> :ok end, []], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang spawn_request/2: bad node" do
      stacktrace = [{:erlang, :spawn_request, [1, fn -> :ok end], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang spawn_request/2: a node and not a fun" do
      stacktrace = [{:erlang, :spawn_request, [:n, 1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a fun"}
    end

    test "erlang spawn_request/2: neither a fun nor a node" do
      stacktrace = [{:erlang, :spawn_request, [1, 2], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a fun or an atom"}
    end

    test "erlang spawn_request/3: a fun, bad node and bad option" do
      stacktrace = [{:erlang, :spawn_request, [1, fn -> :ok end, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               3 => "invalid option in list"
             }
    end

    test "erlang spawn_request/3: a fun and options not a proper list" do
      stacktrace = [
        {:erlang, :spawn_request, [:n, fn -> :ok end, [:link | :bad]], @badopt_error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{3 => "not a proper list"}
    end

    test "erlang spawn_request/3: a fun and no cause" do
      stacktrace = [{:erlang, :spawn_request, [1, fn -> :ok end, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang spawn_request/3: bad module, function and args" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn_request/4: bad node, module and args" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, :f, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               4 => "not a list"
             }
    end

    test "erlang spawn_request/4: bad module, function, args and option" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, 3, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list",
               4 => "invalid option in list"
             }
    end

    test "erlang spawn_request/4: bad module, function and args, and no cause" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, 3, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not a list"
             }
    end

    test "erlang spawn_request/5: bad node, module, function, args and option" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, 3, :bad, [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a list",
               5 => "invalid option in list"
             }
    end

    test "erlang spawn_request/5: bad node, module, function and args, and no cause" do
      stacktrace = [{:erlang, :spawn_request, [1, 2, 3, :bad, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not an atom",
               2 => "not an atom",
               3 => "not an atom",
               4 => "not a list"
             }
    end

    test "erlang spawn_request: arity instead of args" do
      stacktrace = [{:erlang, :spawn_request, 3, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang spawn_request_abandon/1: not a reference" do
      stacktrace = [{:erlang, :spawn_request_abandon, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang spawn_request_abandon: arity instead of args" do
      stacktrace = [{:erlang, :spawn_request_abandon, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang split_binary: bad args" do
      stacktrace = [{:erlang, :split_binary, [:a, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a binary",
               2 => "out of range"
             }
    end

    test "erlang split_binary: position out of range" do
      stacktrace = [{:erlang, :split_binary, ["abc", 5], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "out of range"}
    end

    test "erlang start_timer/3: bad time and destination" do
      stacktrace = [
        {:erlang, :start_timer, [1, 2, :m],
         [error_info: %{cause: :time, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "exceeds the maximum supported time value",
               2 => "not a pid or an atom"
             }
    end

    test "erlang start_timer/4: bad option" do
      stacktrace = [
        {:erlang, :start_timer, [1, self(), :m, [:bad]],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               3 => "invalid option in list"
             }
    end

    test "erlang suspend_process/1: another creation of the local node" do
      stacktrace = [
        {:erlang, :suspend_process, [remote_pid(node(), :erlang.system_info(:creation) + 1)],
         @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid does not refer to an existing process"
             }
    end

    test "erlang suspend_process/1: not a PID" do
      stacktrace = [{:erlang, :suspend_process, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang suspend_process/1: PID of another node" do
      stacktrace = [{:erlang, :suspend_process, [remote_pid()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a local pid"}
    end

    test "erlang suspend_process/1: PID of another process" do
      stacktrace = [{:erlang, :suspend_process, [:erlang.whereis(:init)], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid does not refer to an existing process"
             }
    end

    test "erlang suspend_process/1: PID of the caller" do
      stacktrace = [{:erlang, :suspend_process, [self()], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid refers to the current process"
             }
    end

    test "erlang suspend_process/2: another creation of the local node" do
      stacktrace = [
        {:erlang, :suspend_process, [remote_pid(node(), :erlang.system_info(:creation) + 1), []],
         @error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid does not refer to an existing process"
             }
    end

    test "erlang suspend_process/2: bad option" do
      stacktrace = [
        {:erlang, :suspend_process, [:erlang.whereis(:init), [:bad]], @badopt_error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang suspend_process/2: bad option next to an invalid PID" do
      stacktrace = [{:erlang, :suspend_process, [remote_pid(), [:bad]], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a local pid",
               2 => "invalid option in list"
             }
    end

    test "erlang suspend_process/2: not a PID" do
      stacktrace = [{:erlang, :suspend_process, [:a, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang suspend_process/2: options not a list" do
      stacktrace = [{:erlang, :suspend_process, [:erlang.whereis(:init), :a], @badopt_error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang suspend_process/2: options not a proper list" do
      stacktrace = [
        {:erlang, :suspend_process, [:erlang.whereis(:init), [:a | :b]], @badopt_error_info}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang suspend_process/2: PID of the caller" do
      stacktrace = [{:erlang, :suspend_process, [self(), [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "the pid refers to the current process"
             }
    end

    test "erlang suspend_process: arity instead of args" do
      stacktrace = [{:erlang, :suspend_process, 2, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang system_flag: invalid flag" do
      stacktrace = [
        {:erlang, :system_flag, [:bad, 1],
         [error_info: %{cause: :badopt, module: :erl_erts_errors}]}
      ]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid system flag"}
    end

    test "erlang system_flag: invalid value" do
      stacktrace = [{:erlang, :system_flag, [:backtrace_depth, -1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid value for this system flag"
             }
    end

    test "erlang system_info: invalid item" do
      stacktrace = [{:erlang, :system_info, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid system info item"
             }
    end

    test "erlang system_monitor: arity instead of args" do
      stacktrace = [{:erlang, :system_monitor, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang system_monitor/1: invalid item" do
      stacktrace = [{:erlang, :system_monitor, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "invalid system monitor item"
             }
    end

    test "erlang system_time: invalid time unit" do
      stacktrace = [{:erlang, :system_time, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid time unit"}
    end

    test "erlang term_to_binary/2: bad option" do
      stacktrace = [{:erlang, :term_to_binary, [1, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang term_to_binary/2: options not a list" do
      stacktrace = [{:erlang, :term_to_binary, [1, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang term_to_binary/2: improper options" do
      stacktrace = [{:erlang, :term_to_binary, [1, [:a | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang term_to_iovec/2: bad option" do
      stacktrace = [{:erlang, :term_to_iovec, [1, [:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               2 => "invalid option in list"
             }
    end

    test "erlang term_to_iovec/2: options not a list" do
      stacktrace = [{:erlang, :term_to_iovec, [1, :bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a list"}
    end

    test "erlang term_to_iovec/2: improper options" do
      stacktrace = [{:erlang, :term_to_iovec, [1, [:a | :b]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{2 => "not a proper list"}
    end

    test "erlang time_offset: invalid time unit" do
      stacktrace = [{:erlang, :time_offset, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid time unit"}
    end

    test "erlang tl: not a nonempty list" do
      stacktrace = [{:erlang, :tl, [[]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a nonempty list"}
    end

    test "erlang trunc: not a number" do
      stacktrace = [{:erlang, :trunc, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a number"}
    end

    test "erlang tuple_size: not a tuple" do
      stacktrace = [{:erlang, :tuple_size, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a tuple"}
    end

    test "erlang unalias: not a reference" do
      stacktrace = [{:erlang, :unalias, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a reference"}
    end

    test "erlang unique_integer: not a list" do
      stacktrace = [{:erlang, :unique_integer, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a list"}
    end

    test "erlang unique_integer: invalid modifier" do
      stacktrace = [{:erlang, :unique_integer, [[:bad]], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "invalid modifier"}
    end

    test "erlang universaltime_to_localtime: arity instead of args" do
      stacktrace = [{:erlang, :universaltime_to_localtime, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang universaltime_to_localtime: not a valid universal time" do
      stacktrace = [{:erlang, :universaltime_to_localtime, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid universal time"
             }
    end

    test "erlang universaltime_to_posixtime: arity instead of args" do
      stacktrace = [{:erlang, :universaltime_to_posixtime, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang universaltime_to_posixtime: not a valid universal time" do
      stacktrace = [{:erlang, :universaltime_to_posixtime, [:bad], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "not a valid universal time"
             }
    end

    test "erlang unlink: not a pid" do
      stacktrace = [{:erlang, :unlink, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang unregister: arity instead of args" do
      stacktrace = [{:erlang, :unregister, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang unregister: unused name" do
      stacktrace = [{:erlang, :unregister, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not a pid"}
    end

    test "erlang unregister: wrong arg count" do
      stacktrace = [{:erlang, :unregister, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang whereis: arity instead of args" do
      stacktrace = [{:erlang, :whereis, 1, @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "erlang whereis: not an atom" do
      stacktrace = [{:erlang, :whereis, [1], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{1 => "not an atom"}
    end

    test "erlang whereis: wrong arg count" do
      stacktrace = [{:erlang, :whereis, [:a, :b], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{}
    end

    test "persistent_term get: missing key" do
      stacktrace = [{:persistent_term, :get, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:badarg, stacktrace) == %{
               1 => "no persistent term stored with this key"
             }
    end

    test "persistent_term get: missing key with a system_limit reason" do
      stacktrace = [{:persistent_term, :get, [:a], @error_info}]

      assert :erl_erts_errors.format_error(:system_limit, stacktrace) == %{
               1 => "no persistent term stored with this key"
             }
    end

    test "raises FunctionClauseError when the stacktrace is empty" do
      expected_msg =
        build_function_clause_error_msg(":erl_erts_errors.format_error/2", [:badarg, []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :erl_erts_errors.format_error(:badarg, [])
      end
    end

    test "raises FunctionClauseError when the top frame is not a 4-tuple" do
      expected_msg =
        build_function_clause_error_msg(":erl_erts_errors.format_error/2", [:badarg, [{:erlang}]])

      assert_error FunctionClauseError, expected_msg, fn ->
        :erl_erts_errors.format_error(:badarg, [{:erlang}])
      end
    end

    test "error frame carries args" do
      stacktrace = wrap_term([])

      top_frame =
        try do
          :erl_erts_errors.format_error(:badarg, stacktrace)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside erl_erts_errors.erl,
      # so its frame location also carries the corresponding file and line,
      # which the client doesn't mirror.
      assert {module, function, args, location} = top_frame

      assert {module, function, args} == {:erl_erts_errors, :format_error, [:badarg, []]}
      assert location[:error_info] == nil
    end
  end
end
