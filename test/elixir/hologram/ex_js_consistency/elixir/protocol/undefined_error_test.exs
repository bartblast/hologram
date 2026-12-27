defmodule Hologram.ExJsConsistency.Elixir.Protocol.UndefinedErrorTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/protocol/undefined_error_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module1
  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module2
  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module3
  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module4
  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module5

  @moduletag :consistency

  defp message(protocol, value, description \\ "") do
    Protocol.UndefinedError.message(%Protocol.UndefinedError{
      protocol: protocol,
      value: value,
      description: description
    })
  end

  defp expected_message(type, inspected) do
    "protocol #{inspect(Module1)} not implemented for #{type}\n\nGot value:\n\n    #{inspected}\n"
  end

  describe "message/1" do
    test "atom" do
      assert message(Module1, :abc) == expected_message("Atom", ":abc")
    end

    test "binary" do
      assert message(Module1, "abc") == expected_message("BitString", ~s'"abc"')
    end

    test "bitstring that isn't a binary" do
      assert message(Module1, <<5::size(3)>>) ==
               expected_message("BitString", "<<5::size(3)>>")
    end

    test "float" do
      assert message(Module1, 1.5) == expected_message("Float", "1.5")
    end

    test "function" do
      assert message(Module1, &String.contains?/2) ==
               expected_message("Function", "&String.contains?/2")
    end

    test "integer" do
      assert message(Module1, 123) == expected_message("Integer", "123")
    end

    test "list" do
      assert message(Module1, [1, 2]) == expected_message("List", "[1, 2]")
    end

    test "map" do
      assert message(Module1, %{a: 1}) == expected_message("Map", "%{a: 1}")
    end

    test "PID" do
      assert message(Module1, pid("0.11.222")) == expected_message("PID", "#PID<0.11.222>")
    end

    test "port" do
      assert message(Module1, port("0.11")) == expected_message("Port", "#Port<0.11>")
    end

    test "reference" do
      assert message(Module1, ref("0.1.2.3")) ==
               expected_message("Reference", "#Reference<0.1.2.3>")
    end

    test "struct" do
      assert message(Module1, 1..3) == expected_message("Range (a struct)", "1..3")
    end

    test "tuple" do
      assert message(Module1, {1, 2}) == expected_message("Tuple", "{1, 2}")
    end

    test "value wider than 80 columns" do
      text = String.duplicate("a", 40)

      assert message(Module1, {text, text}) ==
               expected_message("Tuple", ~s'{"#{text}",\n     "#{text}"}')
    end

    test "with description" do
      assert message(Module1, 123, "my description") ==
               expected_message("Integer, my description", "123")
    end

    test "with description that is not a binary" do
      assert_error ArgumentError,
                   "construction of binary failed: segment 2 of type 'binary': expected a binary but got: :abc",
                   fn -> message(Module1, 123, wrap_term(:abc)) end
    end

    test "protocol with no implementations" do
      assert message(Module2, 123, "my description") ==
               "protocol #{inspect(Module2)} not implemented for Integer, my description. There are no implementations for this protocol.\n\nGot value:\n\n    123\n"
    end

    test "protocol with several implementations" do
      assert message(Module3, 123) ==
               "protocol #{inspect(Module3)} not implemented for Integer. This protocol is implemented for: Atom, :my_type, List\n\nGot value:\n\n    123\n"
    end

    test "protocol module without the __protocol__/1 function" do
      assert_error UndefinedFunctionError,
                   build_undefined_function_error_msg({Module4, :__protocol__, 1}),
                   fn -> message(Module4, 123) end
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "raises FunctionClauseError if the value is a native record" do
        value = Hologram.NativeRecord.from_parts(:nr, :point, true, x: 1, y: 2)

        expected_msg = ~r"""
        no function clause matching in Protocol\.UndefinedError\.value_type/1

        The following arguments were given to Protocol\.UndefinedError\.value_type/1:

            # 1
            #nr:point\{x = 1,y = 2\}
        """

        assert_error FunctionClauseError, expected_msg, fn -> message(Module1, value) end
      end
    end

    test "raises FunctionClauseError if the struct lacks the protocol" do
      struct = wrap_term(%{value: 123, description: ""})

      # Only the first line, since the order of the map's keys in the rest isn't fixed.
      assert_raise FunctionClauseError,
                   "no function clause matching in Protocol.UndefinedError.message/1",
                   fn -> Protocol.UndefinedError.message(struct) end
    end

    test "raises FunctionClauseError if the struct lacks the value" do
      struct = wrap_term(%{protocol: Module1, description: ""})

      # Only the first line, since the order of the map's keys in the rest isn't fixed.
      assert_raise FunctionClauseError,
                   "no function clause matching in Protocol.UndefinedError.message/1",
                   fn -> Protocol.UndefinedError.message(struct) end
    end

    test "raises FunctionClauseError if the struct lacks the description" do
      struct = wrap_term(%{protocol: Module1, value: 123})

      # Only the first line, since the order of the map's keys in the rest isn't fixed.
      assert_raise FunctionClauseError,
                   "no function clause matching in Protocol.UndefinedError.message/1",
                   fn -> Protocol.UndefinedError.message(struct) end
    end

    test "raises FunctionClauseError if the argument is not a map" do
      expected_msg =
        build_function_clause_error_msg("Protocol.UndefinedError.message/1", [:abc], [
          "def message(-%{protocol: protocol, value: value, description: description}-)"
        ])

      arg = wrap_term(:abc)

      assert_error FunctionClauseError, expected_msg, fn ->
        Protocol.UndefinedError.message(arg)
      end
    end

    # The client's inspect doesn't use the Inspect protocol, so the JavaScript twin stubs it.
    test "indents only the lines with contents when the inspected value has several lines" do
      assert message(Module1, %Module5{}) ==
               expected_message(
                 "#{inspect(Module5)} (a struct)",
                 "line 1\n\n      line 3"
               )
    end
  end
end
