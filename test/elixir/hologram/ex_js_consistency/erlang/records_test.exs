defmodule Hologram.ExJsConsistency.Erlang.RecordsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/records_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # OTP 28 has no native records.
  if String.to_integer(System.otp_release()) >= 29 do
    alias Hologram.Test.BytecodeRunner

    @definitions_module :ex_js_consistency_erlang_records_test

    # Loads a module that defines records, since get_definition/2 reads only loaded modules.
    setup_all do
      source = """
      -module(#{@definitions_module}).
      -export_record([point]).
      -record #point{y, x = 5, tag = {a, 1}}.
      -record #hidden{b = undefined, a}.
      -record #empty{}.
      """

      module = @definitions_module
      binary = BytecodeRunner.compile_erlang(source)
      {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
      end)

      :ok
    end

    setup do
      [
        record: :records.create(:nr, :point, [y: 1, x: 2], %{is_exported: true}),
        hidden_record: :records.create(:nr, :hidden, [a: 1], %{is_exported: false}),
        empty_record: :records.create(:nr, :empty, [], %{is_exported: true})
      ]
    end

    defp top_frame(fun, args) do
      apply(:records, fun, args)
    rescue
      _error ->
        [frame | _outer_frames] = __STACKTRACE__
        frame
    end

    describe "get/2" do
      test "returns the value of the field", %{record: record} do
        assert :records.get(:y, record) == 1
        assert :records.get(:x, record) == 2
      end

      test "returns the value of a field of a record that isn't exported", %{
        hidden_record: record
      } do
        assert :records.get(:a, record) == 1
      end

      test "raises ArgumentError if the record doesn't have the field", %{record: record} do
        assert_error ArgumentError, "argument error", {:records, :get, [:z, record]}
      end

      test "raises ArgumentError if the first argument is not an atom", %{record: record} do
        assert_error ArgumentError, "argument error", {:records, :get, [1, record]}
      end

      test "raises ArgumentError if the first argument is a binary with a field's name", %{
        record: record
      } do
        assert_error ArgumentError, "argument error", {:records, :get, ["x", record]}
      end

      test "raises ArgumentError if the second argument is not a native record" do
        assert_error ArgumentError, "argument error", {:records, :get, [:x, {:a}]}
      end

      test "error frame carries args" do
        assert top_frame(:get, [:x, {:a}]) == {:records, :get, [:x, {:a}], []}
      end
    end

    describe "get_definition/2" do
      test "exported record, with defaults for some of the fields" do
        assert :records.get_definition(@definitions_module, :point) ==
                 {%{is_exported: true}, [:y, {:x, 5}, {:tag, {:a, 1}}]}
      end

      test "record that isn't exported, with undefined as a default" do
        assert :records.get_definition(@definitions_module, :hidden) ==
                 {%{is_exported: false}, [{:b, :undefined}, :a]}
      end

      test "record without fields" do
        assert :records.get_definition(@definitions_module, :empty) ==
                 {%{is_exported: false}, []}
      end

      test "raises ArgumentError if the module doesn't define the record" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :get_definition, [@definitions_module, :missing]}
      end

      test "raises ArgumentError if the module isn't there" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :get_definition, [:ex_js_consistency_missing_module, :point]}
      end

      test "raises ArgumentError if the first argument is not an atom" do
        assert_error ArgumentError, "argument error", {:records, :get_definition, [1, :point]}
      end

      test "raises ArgumentError if the second argument is not an atom" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :get_definition, [@definitions_module, 1]}
      end

      test "error frame carries args" do
        assert top_frame(:get_definition, [1, :point]) ==
                 {:records, :get_definition, [1, :point], []}
      end
    end

    describe "get_field_names/1" do
      test "returns the names in declaration order", %{record: record} do
        assert :records.get_field_names(record) == [:y, :x]
      end

      test "record without fields", %{empty_record: record} do
        assert :records.get_field_names(record) == []
      end

      test "raises ErlangError if the argument is not a native record" do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, 1}",
                     {:records, :get_field_names, [1]}
      end

      test "error frame carries args" do
        assert top_frame(:get_field_names, [1]) == {:records, :get_field_names, [1], []}
      end
    end

    describe "get_module/1" do
      test "returns the module", %{record: record} do
        assert :records.get_module(record) == :nr
      end

      test "raises ArgumentError if the argument is not a native record" do
        assert_error ArgumentError, "argument error", {:records, :get_module, [1]}
      end

      test "error frame carries args" do
        assert top_frame(:get_module, [1]) == {:records, :get_module, [1], []}
      end
    end

    describe "get_name/1" do
      test "returns the name", %{record: record} do
        assert :records.get_name(record) == :point
      end

      test "raises ArgumentError if the argument is not a native record" do
        assert_error ArgumentError, "argument error", {:records, :get_name, [1]}
      end

      test "error frame carries args" do
        assert top_frame(:get_name, [1]) == {:records, :get_name, [1], []}
      end
    end

    describe "is_exported/1" do
      test "exported record", %{record: record} do
        assert :records.is_exported(record) == true
      end

      test "record that isn't exported", %{hidden_record: record} do
        assert :records.is_exported(record) == false
      end

      test "raises ErlangError if the argument is not a native record" do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, 1}",
                     {:records, :is_exported, [1]}
      end

      test "error frame carries args" do
        assert top_frame(:is_exported, [1]) == {:records, :is_exported, [1], []}
      end
    end
  end
end
