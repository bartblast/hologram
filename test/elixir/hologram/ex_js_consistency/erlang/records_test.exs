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
      -export([make_point/1]).
      -export_record([point]).
      -record #point{y, x = 5, tag = {a, 1}}.
      -record #hidden{b = undefined, a}.
      -record #empty{}.
      make_point(Y) -> #point{y = Y}.
      """

      module = @definitions_module
      binary = BytecodeRunner.compile_erlang(source)
      {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
        :code.purge(module)
      end)

      [definitions_module: module]
    end

    setup do
      [
        record: :records.create(:nr, :point, [y: 1, x: 2], %{is_exported: true}),
        hidden_record: :records.create(:nr, :hidden, [a: 1], %{is_exported: false}),
        empty_record: :records.create(:nr, :empty, [], %{is_exported: true}),
        updatable_record: :records.create(:nr, :point, [x: 1, y: 2], %{is_exported: true})
      ]
    end

    defp top_frame(fun, args) do
      apply(:records, fun, args)
    rescue
      _error ->
        [frame | _outer_frames] = __STACKTRACE__
        frame
    end

    defp assert_bad_key(record, keys, expected) do
      updates = Map.new(keys, &{&1, 9})

      assert_error ErlangError,
                   "Erlang error: {:badfield, {{:nr, :point}, #{expected}}}",
                   {:records, :update, [record, :nr, :point, updates]}
    end

    describe "create/4" do
      test "exported record, with the fields in the given order" do
        record = :records.create(:nr, :point, [y: 1, x: 2], %{is_exported: true})

        assert :records.get_module(record) == :nr
        assert :records.get_name(record) == :point
        assert :records.get_field_names(record) == [:y, :x]
        assert :records.get(:y, record) == 1
        assert :records.get(:x, record) == 2
        assert :records.is_exported(record) == true
      end

      test "record that isn't exported" do
        record = :records.create(:nr, :hidden, [a: 1], %{is_exported: false})

        assert :records.get(:a, record) == 1
        assert :records.is_exported(record) == false
      end

      test "record without fields" do
        record = :records.create(:nr, :empty, [], %{is_exported: true})

        assert :records.get_field_names(record) == []
      end

      test "doesn't use the module's own definition" do
        record =
          :records.create(@definitions_module, :point, [other: 1], %{is_exported: true})

        assert :records.get_field_names(record) == [:other]
      end

      test "gives a record strictly equal to the one the module makes", %{
        definitions_module: module
      } do
        fields = [y: 1, x: 5, tag: {:a, 1}]
        record = :records.create(@definitions_module, :point, fields, %{is_exported: true})

        assert record === module.make_point(1)
      end

      test "raises ErlangError if the name is not an atom" do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, 2}",
                     {:records, :create, [:nr, 2, [], %{is_exported: true}]}

        assert_error ErlangError,
                     "Erlang error: {:badrecord, 2}",
                     {:records, :create, [1, 2, [], 3]}
      end

      test "raises ErlangError with the name if the module is not an atom, before it checks the options" do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, :point}",
                     {:records, :create, [1, :point, [], 3]}
      end

      test "raises BadMapError if the options are not a map, before it checks the fields" do
        assert_error BadMapError,
                     "expected a map, got:\n\n    3\n",
                     {:records, :create, [:nr, :point, [{1, 2}], 3]}
      end

      test "raises ArgumentError if the options have no is_exported, before it checks the fields" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [{1, 2}], %{}]}

        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [{1, 2}], %{a: 1}]}
      end

      test "raises ArgumentError if the options have an extra key" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [], %{is_exported: true, a: 1}]}
      end

      test "raises ArgumentError if is_exported is not a boolean" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [], %{is_exported: 1}]}
      end

      test "raises ArgumentError if the fields are not a list" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, :foo, %{is_exported: true}]}
      end

      test "raises ArgumentError if the fields are an improper list, before it checks each of them" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [{1, 2} | :z], %{is_exported: true}]}
      end

      test "raises ArgumentError if a field is not a pair" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [:z, {1, 2}], %{is_exported: true}]}

        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [{:x, 1, 2}], %{is_exported: true}]}
      end

      test "raises ErlangError if a field's name is not an atom" do
        assert_error ErlangError,
                     "Erlang error: {:badfield, {{:nr, :point}, 1}}",
                     {:records, :create, [:nr, :point, [{1, 2}, :z], %{is_exported: true}]}
      end

      test "raises ArgumentError if a field is given twice" do
        assert_error ArgumentError,
                     "argument error",
                     {:records, :create, [:nr, :point, [x: 1, x: 2], %{is_exported: true}]}
      end

      test "checks all the fields before it looks for one given twice" do
        fields = [{:x, 1}, {:x, 1}, {3, 3}]

        assert_error ErlangError,
                     "Erlang error: {:badfield, {{:nr, :point}, 3}}",
                     {:records, :create, [:nr, :point, fields, %{is_exported: true}]}
      end

      test "error frame carries args" do
        args = [:nr, :point, :foo, %{is_exported: true}]

        assert top_frame(:create, args) == {:records, :create, args, []}
      end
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

    describe "update/4" do
      test "sets one field and leaves the given record as it was", %{updatable_record: record} do
        assert :records.update(record, :nr, :point, %{y: 9}) ===
                 :records.create(:nr, :point, [x: 1, y: 9], %{is_exported: true})

        assert record === :records.create(:nr, :point, [x: 1, y: 2], %{is_exported: true})
      end

      test "sets all the fields", %{updatable_record: record} do
        assert :records.update(record, :nr, :point, %{y: 9, x: 9}) ===
                 :records.create(:nr, :point, [x: 9, y: 9], %{is_exported: true})
      end

      test "record that isn't exported", %{hidden_record: record} do
        assert :records.update(record, :nr, :hidden, %{a: 9}) ===
                 :records.create(:nr, :hidden, [a: 9], %{is_exported: false})
      end

      test "empty map", %{updatable_record: record} do
        assert :records.update(record, :nr, :point, %{}) === record
      end

      test "takes any record and module if the name is _", %{updatable_record: record} do
        expected = :records.create(:nr, :point, [x: 9, y: 2], %{is_exported: true})

        assert :records.update(record, :other, :_, %{x: 9}) === expected
        assert :records.update(record, 1, :_, %{x: 9}) === expected
      end

      test "names the record's own module and name in the error if the name is _", %{
        updatable_record: record
      } do
        assert_error ErlangError,
                     "Erlang error: {:badfield, {{:nr, :point}, :z}}",
                     {:records, :update, [record, :other, :_, %{z: 1}]}
      end

      test "raises ErlangError if the first argument is not a native record, before it checks the map" do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, 1}",
                     {:records, :update, [1, :nr, :point, 3]}
      end

      test "raises ErlangError with the given name if the module is not the record's, before it checks the map",
           %{updatable_record: record} do
        for module <- [:z, :_, 1] do
          assert_error ErlangError,
                       "Erlang error: {:badrecord, :point}",
                       {:records, :update, [record, module, :point, 3]}
        end
      end

      test "raises ErlangError with the given name if it is not the record's", %{
        updatable_record: record
      } do
        assert_error ErlangError,
                     "Erlang error: {:badrecord, :c}",
                     {:records, :update, [record, :nr, :c, %{}]}

        assert_error ErlangError,
                     "Erlang error: {:badrecord, 1}",
                     {:records, :update, [record, :nr, 1, %{}]}
      end

      test "raises BadMapError if the last argument is not a map", %{updatable_record: record} do
        assert_error BadMapError,
                     "expected a map, got:\n\n    3\n",
                     {:records, :update, [record, :nr, :point, 3]}
      end

      test "raises ErlangError if the record doesn't have a field", %{updatable_record: record} do
        assert_bad_key(record, [:x, :z], ":z")
      end

      test "raises ErlangError if a key is a binary with a field's name", %{
        updatable_record: record
      } do
        assert_bad_key(record, [:x, "x"], ~s("x"))
      end

      test "names false, then true, before the other atoms", %{updatable_record: record} do
        assert_bad_key(record, [:aa, false], "false")
        assert_bad_key(record, [:aa, true], "true")
        assert_bad_key(record, [true, false], "false")
      end

      test "names the smallest key across types", %{updatable_record: record} do
        assert_bad_key(record, [false, 1], "1")
        assert_bad_key(record, [false, 1.5], "1.5")
        assert_bad_key(record, [{1}, :zz], ":zz")
        assert_bad_key(record, ["a", [], %{}, {1}], "{1}")
      end

      test "names an integer before a float", %{updatable_record: record} do
        assert_bad_key(record, [1.0, 2], "2")
      end

      test "names -0.0 before 0.0", %{updatable_record: record} do
        assert_bad_key(record, [+0.0, -0.0], "-0.0")
      end

      test "names the smallest key of a map with more than 32 keys", %{updatable_record: record} do
        assert_bad_key(record, [0.5, :zz | Enum.to_list(1..40)], "1")
      end

      test "error frame carries args", %{updatable_record: record} do
        args = [record, :nr, :point, 3]

        assert top_frame(:update, args) == {:records, :update, args, []}
      end
    end
  end
end
