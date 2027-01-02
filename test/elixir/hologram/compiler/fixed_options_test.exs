defmodule Hologram.Compiler.FixedOptionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.FixedOptions

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile

  @caller {MyModule, :my_fun, 1}

  # Each guarded function whose args can be light, with the index of the arg that decides.
  @format_functions [
    {:io, :format, 1, 0},
    {:io, :format, 2, 0},
    {:io, :format, 3, 1},
    {:io, :fwrite, 1, 0},
    {:io, :fwrite, 2, 0},
    {:io, :fwrite, 3, 1},
    {:io_lib, :bformat, 2, 0},
    {:io_lib, :bfwrite, 2, 0},
    {:io_lib, :format, 2, 0},
    {:io_lib, :fwrite, 2, 0}
  ]

  @heavy_functions [
    {:erl_eval, :eval_str, 1},
    {:erl_eval, :expr, 2},
    {:erl_eval, :expr, 3},
    {:erl_eval, :expr, 4},
    {:erl_eval, :expr, 5},
    {:erl_eval, :expr_list, 2},
    {:erl_eval, :expr_list, 3},
    {:erl_eval, :expr_list, 4},
    {:erl_eval, :exprs, 2},
    {:erl_eval, :exprs, 3},
    {:erl_eval, :exprs, 4},
    {:erl_features, :info, 1},
    {:erl_features, :keywords, 1},
    {:erl_features, :long, 1},
    {:erl_features, :short, 1},
    {:io, :request, 1},
    {:io, :request, 2},
    {:io, :requests, 1},
    {:io, :requests, 2},
    {:io_lib, :bformat, 3},
    {:io_lib, :bfwrite, 3},
    {:io_lib, :build_text, 1},
    {:io_lib, :build_text, 2},
    {:io_lib, :bwrite, 2},
    {:io_lib, :format, 3},
    {:io_lib, :fwrite, 3},
    {:io_lib, :scan_format, 2},
    {:io_lib, :unscan_format, 1},
    {:io_lib, :write, 5},
    {:io_lib, :write_bin, 5},
    {:io_lib_format, :build, 1},
    {:io_lib_format, :build, 2},
    {:io_lib_format, :build_bin, 1},
    {:io_lib_format, :build_bin, 2},
    {:io_lib_format, :fwrite, 2},
    {:io_lib_format, :fwrite, 3},
    {:io_lib_format, :fwrite_bin, 2},
    {:io_lib_format, :fwrite_bin, 3},
    {:io_lib_format, :scan, 2},
    {:io_lib_format, :unscan, 1},
    {:logger_server, :add_filter, 2},
    {:logger_server, :add_handler, 3},
    {:logger_server, :set_config, 2},
    {:logger_server, :set_config, 3},
    {:logger_server, :update_config, 2},
    {:logger_server, :update_config, 3},
    {:sys, :debug_options, 1},
    {:sys, :log_to_file, 2},
    {:sys, :log_to_file, 3}
  ]

  # Each function guarded by its inspect options, with the index of the arg that has them.
  @inspect_functions [
    {IO, :inspect, 2, 1},
    {IO, :inspect, 3, 2},
    {Inspect.Opts, :new, 1, 0},
    {Kernel, :inspect, 2, 1}
  ]

  # Inspect options with no syntax_colors.
  @light_inspect_opts [
    {:fixed, []},
    {:fixed, [limit: 5, pretty: true]},
    {:list, [{:fixed, {:pretty, true}}, {:tuple, [{:fixed, :limit}, :unknown]}]}
  ]

  # Inspect options that have syntax_colors, or can have it.
  @heavy_inspect_opts [
    :unknown,
    {:fixed, [syntax_colors: [atom: :cyan]]},
    {:fixed, [limit: 5, syntax_colors: []]},
    {:list, [{:tuple, [{:fixed, :syntax_colors}, :unknown]}]},
    {:list, [{:fixed, {:limit, 5}}, {:fixed, {:syntax_colors, []}}]},
    # A key or an item that isn't known.
    {:list, [{:tuple, [:unknown, {:fixed, 5}]}]},
    {:list, [{:fixed, {:limit, 5}}, :unknown]},
    # Not a list of pairs.
    {:fixed, nil},
    {:fixed, %{limit: 5}},
    {:fixed, [:limit]},
    {:fixed, [{:limit, 5, 6}]},
    {:fixed, [{:limit, 5} | :pretty]},
    {:list, [{:tuple, [{:fixed, :limit}, :unknown, :unknown]}]},
    {:tuple, [{:fixed, :limit}, :unknown]}
  ]

  defp fixed_call_signs({module, function, _arity}, args, from \\ @caller),
    do: call_signs(from, {:fixed, module}, {:fixed, function}, args)

  # The format as a binary, a charlist and an atom.
  defp format_forms(format) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    [format, String.to_charlist(format), String.to_atom(format)]
  end

  defp format_signs(format),
    do: fixed_call_signs({:io_lib, :format, 2}, [{:fixed, format}, :unknown])

  describe "atom_signs/2" do
    test "the modules of the rules" do
      for {module, rule} <- [
            {:erl_eval, :qlc_query},
            {:erl_features, :unknown_feature},
            {:io, :pretty_print},
            {:io_lib, :pretty_print},
            {:io_lib_format, :pretty_print},
            {:sys, :log_to_file}
          ] do
        assert {module, atom_signs(@caller, module)} == {module, [option_by_name: rule]}
      end
    end

    test "other atoms" do
      assert atom_signs(@caller, :io_lib_pretty) == []
      assert atom_signs(@caller, nil) == []
      assert atom_signs(@caller, String) == []
    end

    # Code that reads the app env of :logger names it too.
    test "the logger's modules" do
      assert atom_signs(@caller, :logger) == []
      assert atom_signs(@caller, :logger_server) == []
    end

    test "in a module of the same rule" do
      assert atom_signs({:io_lib, :test_modules_loaded, 3}, :io_lib_format) == []
      assert atom_signs({:io, :format, 2}, :io) == []
      assert atom_signs({String, :my_fun, 1}, :io) == [option_by_name: :pretty_print]
    end

    test "the option of a rule" do
      assert atom_signs(@caller, :log_to_file) == [option: :log_to_file]
      assert atom_signs(@caller, :syntax_colors) == [option: :syntax_colors]
    end

    test "the option of a rule in the rule's forwarders" do
      for from <- [
            {IO, :inspect, 2},
            {IO, :inspect, 3},
            {Inspect.Opts, :__struct__, 0},
            {Inspect.Opts, :new, 1},
            {Kernel, :inspect, 2},
            {Kernel, :"-inspect/2-fun-0-", 1}
          ] do
        assert {from, atom_signs(from, :syntax_colors)} == {from, []}
      end

      for from <- [
            {:sys, :close_log_file, 1},
            {:sys, :debug_cmd, 2},
            {:sys, :debug_options, 2},
            {:sys, :handle_debug, 4}
          ] do
        assert {from, atom_signs(from, :log_to_file)} == {from, []}
      end
    end

    test "the option of a rule in other functions of the forwarders' modules" do
      for from <- [{IO, :puts, 2}, {Kernel, :inspect, 1}] do
        assert {from, atom_signs(from, :syntax_colors)} == {from, [option: :syntax_colors]}
      end

      # These are called only to log to a file.
      for from <- [{:sys, :log_to_file, 2}, {:sys, :log_to_file, 3}] do
        assert {from, atom_signs(from, :log_to_file)} == {from, [option: :log_to_file]}
      end
    end

    # Only its calls by name and the modules it names are known to be safe.
    test "the option of a rule in a safe by-name caller" do
      from = {Ecto.Type, :format, 1}

      assert atom_signs(from, :io) == []
      assert atom_signs(from, :syntax_colors) == [option: :syntax_colors]
    end
  end

  describe "call_signs/4, formats" do
    test "light" do
      for format <- [
            "",
            "plain text with a p and a P",
            "~s",
            "~w",
            "~W",
            "~ts",
            "~b",
            "~n",
            "~~",
            "~~p",
            "~c~e~f~g~B~x~X~+~#~i",
            "~10.5.0s",
            "~-10s",
            "~*.*.*s",
            # The p is the pad char.
            "~..ps"
          ],
          form <- format_forms(format) do
        assert {form, format_signs(form)} == {form, []}
      end
    end

    test "heavy" do
      for format <- [
            "~p",
            "~P",
            "~tp",
            "~lp",
            "~kp",
            "~Kp",
            "~tlp",
            "~10p",
            "~*p",
            "~-10.5p",
            "~10.5.*p",
            "~..pp",
            "~s and ~p",
            "~~~p"
          ],
          form <- format_forms(format) do
        assert {form, format_signs(form)} == {form, [option: :pretty_print]}
      end
    end

    test "invalid ones are heavy" do
      for format <- ["~", "~10", "~.", "~..", "~q", "~-", [?a | ?b], [?~ | ?s], 1, {}, <<1::1>>] do
        assert {format, format_signs(format)} == {format, [option: :pretty_print]}
      end
    end

    test "a charlist with chars above 255" do
      assert format_signs([0x2603, ?~, ?s]) == []
      assert format_signs([0x2603, ?~, ?p]) == [option: :pretty_print]
    end

    test "a charlist with other elements is heavy" do
      for element <- [%{control_char: ?p}, ~c"abc", "abc"] do
        assert {element, format_signs([element, ?~, ?s])} == {element, [option: :pretty_print]}
      end
    end
  end

  describe "call_signs/4, guarded functions" do
    test "guarded by the format" do
      for {module, function, arity, index} <- @format_functions do
        mfa = {module, function, arity}
        args = List.duplicate(:unknown, arity)

        light_args = List.replace_at(args, index, {:fixed, "~s"})
        assert {mfa, fixed_call_signs(mfa, light_args)} == {mfa, []}

        heavy_args = List.replace_at(args, index, {:fixed, "~p"})
        assert {mfa, fixed_call_signs(mfa, heavy_args)} == {mfa, [option: :pretty_print]}

        assert {mfa, fixed_call_signs(mfa, args)} == {mfa, [option: :pretty_print]}
      end
    end

    test "heavy whatever the args" do
      for {module, _function, arity} = mfa <- @heavy_functions do
        rule =
          case module do
            :erl_eval -> :qlc_query
            :erl_features -> :unknown_feature
            :logger_server -> :logger_settings
            :sys -> :log_to_file
            _io_module -> :pretty_print
          end

        args = List.duplicate({:fixed, ~c"~s"}, arity)

        assert {mfa, fixed_call_signs(mfa, args)} == {mfa, [option: rule]}
      end
    end

    test "io_lib:write/2" do
      mfa = {:io_lib, :write, 2}

      assert fixed_call_signs(mfa, [:unknown, {:fixed, 10}]) == []
      assert fixed_call_signs(mfa, [:unknown, {:fixed, []}]) == [option: :pretty_print]
      assert fixed_call_signs(mfa, [:unknown, :unknown]) == [option: :pretty_print]
    end

    test "guarded by the inspect options" do
      for {module, function, arity, index} <- @inspect_functions do
        mfa = {module, function, arity}
        args = List.duplicate(:unknown, arity)

        for opts <- @light_inspect_opts do
          signs = fixed_call_signs(mfa, List.replace_at(args, index, opts))
          assert {mfa, opts, signs} == {mfa, opts, []}
        end

        for opts <- @heavy_inspect_opts do
          signs = fixed_call_signs(mfa, List.replace_at(args, index, opts))
          assert {mfa, opts, signs} == {mfa, opts, [option: :syntax_colors]}
        end
      end
    end

    test "inspect functions without options" do
      assert fixed_call_signs({IO, :inspect, 1}, [:unknown]) == []
      assert fixed_call_signs({Inspect.Opts, :new, 0}, []) == []
      assert fixed_call_signs({Kernel, :inspect, 1}, [:unknown]) == []
    end

    test "String.replace/3 with string literals" do
      for {pattern, replacement} <- [{"a", "b"}, {"a", ""}, {"ą", "ć"}] do
        args = [:unknown, {:fixed, pattern}, {:fixed, replacement}]
        assert fixed_call_signs({String, :replace, 3}, args) == []
      end

      # The port raises the error of a wrong subject.
      args = [{:fixed, :abc}, {:fixed, "a"}, {:fixed, "b"}]
      assert fixed_call_signs({String, :replace, 3}, args) == []
    end

    test "String.replace/3 with other args" do
      for {pattern, replacement} <- [
            {:unknown, {:fixed, "b"}},
            {{:fixed, "a"}, :unknown},
            {{:fixed, ""}, {:fixed, "b"}},
            {{:fixed, ["a", "b"]}, {:fixed, "c"}},
            {{:list, [:unknown]}, {:fixed, "c"}},
            {{:fixed, <<1::3>>}, {:fixed, "b"}},
            {{:fixed, :a}, {:fixed, "b"}},
            {{:fixed, "a"}, {:fixed, nil}},
            {{:fixed, "a"}, {:fixed, <<1::3>>}}
          ] do
        args = [{:fixed, "abc"}, pattern, replacement]

        assert {args, fixed_call_signs({String, :replace, 3}, args)} ==
                 {args, [option: :replace_args]}
      end
    end

    test "a captured String.replace/3" do
      args = List.duplicate(:unknown, 3)
      assert fixed_call_signs({String, :replace, 3}, args) == [option: :replace_args]
    end

    test "String.replace/4" do
      assert fixed_call_signs({String, :replace, 4}, List.duplicate(:unknown, 4)) == []
    end

    test "logger settings that can't add a handler or a filter" do
      for {_module, _function, arity} = mfa <- [
            {:logger_server, :remove_filter, 2},
            {:logger_server, :remove_handler, 1},
            {:logger_server, :set_module_level, 2},
            {:logger_server, :update_formatter_config, 2}
          ] do
        args = List.duplicate(:unknown, arity)
        assert {mfa, fixed_call_signs(mfa, args)} == {mfa, []}
      end
    end

    test "a function that isn't guarded" do
      assert fixed_call_signs({:erl_eval, :new_bindings, 0}, []) == []
      assert fixed_call_signs({:erl_eval, :partial_eval, 1}, [:unknown]) == []
      assert fixed_call_signs({:io_lib, :write, 1}, [:unknown]) == []
      assert fixed_call_signs({:io_lib_format, :fwrite_g, 1}, [:unknown]) == []
      assert fixed_call_signs({:io_lib_format, :indentation, 2}, [:unknown, :unknown]) == []
      assert fixed_call_signs({MyFormatter, :format, 2}, [:unknown, :unknown]) == []
    end

    test "args that aren't known at all" do
      assert fixed_call_signs({:io, :format, 2}, :unknown) == [option: :pretty_print]
      assert fixed_call_signs({MyFormatter, :format, 2}, :unknown) == []
    end
  end

  describe "call_signs/4, forwarders" do
    test "a function that passes on args its caller was checked for" do
      for from <- [
            {:io_lib, :bformat, 2},
            {:io_lib, :bformat, 3},
            {:io_lib, :bfwrite, 2},
            {:io_lib, :bfwrite, 3},
            {:io_lib, :bwrite, 2},
            {:io_lib, :format, 2},
            {:io_lib, :format, 3},
            {:io_lib, :fwrite, 2},
            {:io_lib, :fwrite, 3},
            {:io_lib, :write, 2},
            {:io_lib_format, :build, 1},
            {:io_lib_format, :"-build/2-fun-0-", 1}
          ] do
        assert {from, fixed_call_signs({:io_lib, :write, 5}, :unknown, from)} == {from, []}
      end
    end

    test "a function made out of a forwarder's code" do
      for from <- [
            {:erl_features, :approved, 0},
            {:erl_features, :configurable, 0},
            {:erl_features, :"-approved/0-lc$^0/1-0-", 1},
            {:erl_features, :"-collect_features/1-lc$^0/1-0-", 1}
          ] do
        assert {from, fixed_call_signs({:erl_features, :info, 1}, [:unknown], from)} == {from, []}
      end
    end

    test "a function that evaluates Elixir code" do
      for from <- [
            {Exception, :blame_arg, 3},
            {:elixir, :erl_eval, 3},
            {:elixir, :eval_forms, 4},
            {:elixir_erl, :definition_to_anonymous, 5},
            {:erl_eval, :eval_str, 1}
          ] do
        assert {from, fixed_call_signs({:erl_eval, :expr, 4}, :unknown, from)} == {from, []}
      end
    end

    test "other functions of the same modules" do
      for from <- [
            {:erl_features, :approved, 1},
            {:erl_features, :"-approved/1-lc$^0/1-0-", 1},
            {:erl_features, :"-long/1-lc$^0/1-0-", 1}
          ] do
        assert {from, fixed_call_signs({:erl_features, :info, 1}, [:unknown], from)} ==
                 {from, [option: :unknown_feature]}
      end

      assert fixed_call_signs({:erl_eval, :expr, 4}, :unknown, {:elixir, :eval_quoted, 4}) ==
               [option: :qlc_query]

      assert fixed_call_signs({:io_lib, :format, 2}, :unknown, {:io_lib, :do_format_prompt, 2}) ==
               [option: :pretty_print]
    end

    test "a function that passes on its inspect options" do
      for from <- [
            {IO, :inspect, 2},
            {IO, :inspect, 3},
            {Inspect.Opts, :new, 1},
            {Kernel, :inspect, 2}
          ],
          {module, function, arity, _index} <- @inspect_functions do
        mfa = {module, function, arity}
        assert {from, mfa, fixed_call_signs(mfa, :unknown, from)} == {from, mfa, []}
      end

      assert fixed_call_signs({Kernel, :inspect, 2}, :unknown, {IO, :puts, 2}) ==
               [option: :syntax_colors]
    end

    test "a function that passes on the debug options of a start function" do
      mfa = {:sys, :debug_options, 1}

      assert fixed_call_signs(mfa, [:unknown], {:gen, :debug_options, 2}) == []
      assert fixed_call_signs(mfa, [:unknown]) == [option: :log_to_file]
    end

    test "a forwarder of another rule" do
      from = {:io_lib, :format, 2}

      assert fixed_call_signs({:erl_features, :info, 1}, [:unknown], from) ==
               [option: :unknown_feature]
    end
  end

  describe "call_signs/4, calls by name that can't be of a guarded function" do
    test "in Ecto.Type.format/1" do
      from = {Ecto.Type, :format, 1}

      assert call_signs(from, :unknown, {:fixed, :format}, [:unknown]) == []

      assert call_signs({Ecto.Type, :format, 2}, :unknown, {:fixed, :format}, [:unknown]) ==
               [option_by_name: :pretty_print]

      # A call with the module written out still counts.
      assert fixed_call_signs({:io, :format, 1}, [:unknown], from) == [option: :pretty_print]
    end

    test "in file:write/2" do
      args = [:unknown, :unknown]

      assert call_signs({:file, :write, 2}, :unknown, {:fixed, :write}, args) == []

      assert call_signs({:file, :write, 3}, :unknown, {:fixed, :write}, args) ==
               [option_by_name: :pretty_print]

      # A call with the module written out still counts.
      assert fixed_call_signs({:io_lib, :write, 2}, args, {:file, :write, 2}) ==
               [option: :pretty_print]
    end

    # The rule leaves out every call by name of the function, so a new OTP version must not add one.
    test "file:write/2 calls only the module of a file descriptor by name" do
      {:file, binary, _path} = :code.get_object_code(:file)

      assert %{body: body} =
               binary
               |> BeamFile.read()
               |> Map.fetch!(:functions)
               |> Enum.find(&match?(%{name: :write, arity: 2}, &1))

      # The module is the 2nd element of the record.
      assert [
               {:test, :is_tagged_tuple, _fail, [{:x, 0}, 3, {:atom, :file_descriptor}]},
               {:allocate, _stack_need, _live},
               {:get_tuple_element, {:x, 0}, 1, {:x, 2}},
               {:move, {:atom, :write}, {:x, 3}},
               {:line, _location},
               {:apply_last, 2, _deallocate} | other_instructions
             ] = Enum.drop_while(body, &(not match?({:test, :is_tagged_tuple, _fail, _args}, &1)))

      instructions_before = Enum.take_while(body, &(not match?({:apply_last, _arity, _n}, &1)))

      by_name_call? = fn instruction ->
        match?({:apply, _arity}, instruction) or
          match?({:apply_last, _arity, _deallocate}, instruction) or
          match?({_call, _arity, {:extfunc, :erlang, _function, _ext_arity}}, instruction) or
          match?({_call, _arity, {:extfunc, :erlang, _function, _ext_arity}, _n}, instruction)
      end

      refute Enum.any?(instructions_before ++ other_instructions, by_name_call?)
    end

    test "in raw_file_io_list:write/2" do
      from = {:raw_file_io_list, :write, 2}
      args = [:unknown, :unknown]

      assert call_signs(from, :unknown, {:fixed, :write}, args) == []

      # A call with the module written out still counts.
      assert fixed_call_signs({:io_lib, :write, 2}, args, from) == [option: :pretty_print]
    end

    # The rule leaves out every call by name of the function, so a new OTP version must not add one.
    test "raw_file_io_list:write/2 calls only the module of a file descriptor by name" do
      {:raw_file_io_list, binary, _path} = :code.get_object_code(:raw_file_io_list)

      assert %{body: body} =
               binary
               |> BeamFile.read()
               |> Map.fetch!(:functions)
               |> Enum.find(&match?(%{name: :write, arity: 2}, &1))

      # The record in the 3rd element of the open file's record, whose module is its 2nd element.
      assert [
               {:test, :is_tagged_tuple, _fail1, [{:x, 0}, 3, {:atom, :file_descriptor}]},
               {:get_tuple_element, {:x, 0}, 2, {:x, 0}},
               {:test, :is_tagged_tuple, _fail2, [{:x, 0}, 3, {:atom, :file_descriptor}]},
               {:allocate, _stack_need, _live},
               {:get_tuple_element, {:x, 0}, 1, {:x, 2}},
               {:move, {:atom, :write}, {:x, 3}},
               {:line, _location},
               {:apply_last, 2, _deallocate} | other_instructions
             ] = body

      assert [
               {:label, _label1},
               {:badrecord, _arg1},
               {:label, _label2},
               _line,
               {:badrecord, _arg2}
             ] =
               other_instructions
    end

    test "in the functions of a file device" do
      for {function, arity} <- [
            get_chars_apply: 7,
            get_chars_empty: 6,
            get_chars_notempty: 6,
            invalid_unicode_error: 4,
            io_request: 2,
            put_chars: 3
          ] do
        from = {:file_io_server, function, arity}

        assert {from, call_signs(from, :unknown, {:fixed, :format}, :unknown)} == {from, []}

        assert {from, named_call_signs(from, {:unknown, :unknown, :unknown}, [:write])} ==
                 {from, []}

        assert {from, atom_signs(from, :io_lib)} == {from, []}

        # A call with the module written out still counts.
        assert {from, call_signs(from, {:fixed, :io_lib}, {:fixed, :format}, :unknown)} ==
                 {from, [option: :pretty_print]}
      end
    end

    test "not in another function of file_io_server" do
      from = {:file_io_server, :io_request, 3}
      by_name = [option_by_name: :pretty_print]

      assert call_signs(from, :unknown, {:fixed, :format}, :unknown) == by_name
      assert named_call_signs(from, {:unknown, :unknown, :unknown}, [:write]) == by_name
      assert atom_signs(from, :io_lib) == by_name
    end

    test "in the function that compares a module with io and io_lib" do
      from = {:erl_lint, :is_format_function, 2}

      assert atom_signs(from, :io) == []
      assert atom_signs(from, :io_lib) == []

      assert atom_signs({:erl_lint, :format_function, 5}, :io_lib) == [
               option_by_name: :pretty_print
             ]
    end

    test "in the functions that compare a module with erl_eval" do
      for from <- [
            {:erl_error, :format_fun, 2},
            {:proc_lib, :"-format_exception/5-fun-0-", 3}
          ] do
        assert {from, atom_signs(from, :erl_eval)} == {from, []}
      end

      assert atom_signs({:erl_error, :format_fun, 3}, :erl_eval) == [option_by_name: :qlc_query]
    end

    test "in the functions that compare a module with sys" do
      assert atom_signs({:otp_internal, :obsolete, 3}, :sys) == []
      assert atom_signs({:proc_lib, :stop, 3}, :sys) == []

      assert atom_signs({:otp_internal, :obsolete_type, 3}, :sys) == [
               option_by_name: :log_to_file
             ]

      assert atom_signs({:proc_lib, :stop, 1}, :sys) == [option_by_name: :log_to_file]
    end

    test "in the function that calls a log handler's formatter" do
      from = {:hologram_logger, :try_format, 3}
      args = [:unknown, :unknown]

      assert call_signs(from, :unknown, {:fixed, :format}, args) == []

      # Its own call with a format that prints with the pretty printer.
      assert call_signs(from, {:fixed, :io_lib}, {:fixed, :format}, [
               {:fixed, ~c"FORMATTER CRASH: ~0tp"},
               :unknown
             ]) == [option: :pretty_print]

      assert call_signs({:hologram_logger, :log, 2}, :unknown, {:fixed, :format}, args) ==
               [option_by_name: :pretty_print]
    end

    test "in the dispatch of a protocol" do
      from = {MyProtocol, :format, 2}
      args = [:unknown, :unknown]
      by_name = [option_by_name: :pretty_print]

      assert call_signs(from, :implementation, {:fixed, :format}, args) == []

      # Another name, another arity and another function of the protocol.
      assert call_signs(from, :implementation, {:fixed, :fwrite}, args) == by_name
      assert call_signs(from, :implementation, {:fixed, :format}, [:unknown]) == by_name
      assert call_signs(from, :implementation, {:fixed, :format}, :unknown) == by_name
      assert call_signs(@caller, :implementation, {:fixed, :format}, args) == by_name
      assert call_signs(from, :unknown, {:fixed, :format}, args) == by_name
    end
  end

  describe "call_signs/4, calls by name" do
    test "are checked with every guarded function of the name and arity" do
      name = {:fixed, :format}

      assert call_signs(@caller, :unknown, name, [{:fixed, "~s"}, :unknown]) == []

      assert call_signs(@caller, :unknown, name, [{:fixed, "~p"}, :unknown]) ==
               [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, name, [:unknown, :unknown]) ==
               [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, name, :unknown) == [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, {:fixed, :info}, [:unknown]) ==
               [option_by_name: :unknown_feature]

      assert call_signs(@caller, :unknown, {:fixed, :expr}, [:unknown, :unknown]) ==
               [option_by_name: :qlc_query]

      assert call_signs(@caller, :unknown, {:fixed, :add_handler}, List.duplicate(:unknown, 3)) ==
               [option_by_name: :logger_settings]
    end

    test "of String.replace/3" do
      name = {:fixed, :replace}
      literals = [:unknown, {:fixed, "a"}, {:fixed, "b"}]

      assert call_signs(@caller, :unknown, name, literals) == []
      assert call_signs(@caller, :unknown, name, :unknown) == [option_by_name: :replace_args]
      assert call_signs(@caller, :unknown, name, [:unknown]) == []

      assert call_signs(@caller, :unknown, name, List.duplicate(:unknown, 3)) ==
               [option_by_name: :replace_args]
    end

    test "of a function that takes inspect options" do
      by_name = [option_by_name: :syntax_colors]

      for {_module, name, arity, index} <- @inspect_functions do
        args = List.duplicate(:unknown, arity)
        signs = &call_signs(@caller, :unknown, {:fixed, name}, List.replace_at(args, index, &1))

        for opts <- @light_inspect_opts,
            do: assert({name, opts, signs.(opts)} == {name, opts, []})

        for opts <- @heavy_inspect_opts,
            do: assert({name, opts, signs.(opts)} == {name, opts, by_name})
      end

      assert call_signs(@caller, :unknown, {:fixed, :inspect}, [:unknown]) == []
      assert call_signs(@caller, :unknown, {:fixed, :inspect}, :unknown) == by_name
    end

    test "with another arity or name" do
      assert call_signs(@caller, :unknown, {:fixed, :format}, List.duplicate(:unknown, 4)) == []
      assert call_signs(@caller, :unknown, {:fixed, :my_name}, [:unknown]) == []
    end

    test "with an unknown name" do
      assert call_signs(@caller, :unknown, :unknown, :unknown) == []
      assert call_signs(@caller, {:fixed, :io}, :unknown, :unknown) == []
    end
  end

  test "gated_call_rule/2" do
    print = {:io_lib_format, :print, 12}

    assert gated_call_rule(print, {:io_lib_pretty, :print, 2}) == :pretty_print
    assert gated_call_rule(print, {:io_lib, :write, 5}) == nil
    assert gated_call_rule(@caller, {:io_lib_pretty, :print, 2}) == nil
  end

  describe "gated_calls/0" do
    # A caller or callee that a new OTP or Elixir version renames is no longer gated.
    test "each one exists in the running OTP and Elixir version" do
      for {{module, function, arity} = from, to} <- gated_calls() do
        {^module, binary, _path} = :code.get_object_code(module)

        calls =
          binary
          |> BeamFile.read()
          |> Bytecode.list_calls()
          |> Map.fetch!({function, arity})

        assert {from, to in calls} == {from, true}
      end
    end
  end

  test "guarded_functions/1" do
    unknown_feature_mfas =
      :unknown_feature
      |> guarded_functions()
      |> Enum.sort()

    assert unknown_feature_mfas == [
             {:erl_features, :info, 1},
             {:erl_features, :keywords, 1},
             {:erl_features, :long, 1},
             {:erl_features, :short, 1}
           ]

    assert {:io_lib, :format, 2} in guarded_functions(:pretty_print)
    assert guarded_functions(:replace_args) == [{String, :replace, 3}]

    syntax_colors_mfas =
      :syntax_colors
      |> guarded_functions()
      |> Enum.sort()

    assert syntax_colors_mfas == [
             {IO, :inspect, 2},
             {IO, :inspect, 3},
             {Inspect.Opts, :new, 1},
             {Kernel, :inspect, 2}
           ]
  end

  describe "named_call_signs/3" do
    test "String.replace/3 run by its name" do
      signs = fn args ->
        named_args = [{:fixed, String}, {:fixed, :replace}, args]

        {:erlang, :apply, 3}
        |> split_named(named_args)
        |> Enum.flat_map(&named_call_signs(@caller, &1, []))
      end

      assert signs.({:list, [:unknown, {:fixed, "a"}, {:fixed, "b"}]}) == []
      assert signs.({:list, [:unknown, :unknown, {:fixed, "b"}]}) == [option: :replace_args]
      assert signs.(:unknown) == [option: :replace_args]
    end

    test "known name" do
      named_call = {:unknown, {:fixed, :format}, :unknown}
      assert named_call_signs(@caller, named_call, [:info]) == [option_by_name: :pretty_print]
    end

    test "unknown name" do
      named_call = {:unknown, :unknown, [:unknown]}

      assert named_call_signs(@caller, named_call, [:format, :fwrite, :info]) ==
               [option_by_name: :pretty_print, option_by_name: :unknown_feature]

      assert named_call_signs(@caller, named_call, []) == []
    end
  end

  test "rules/0" do
    assert Enum.sort(rules()) == [
             :log_to_file,
             :logger_settings,
             :pretty_print,
             :qlc_query,
             :replace_args,
             :syntax_colors,
             :unknown_feature
           ]
  end

  test "source_function/2" do
    assert source_function(:my_fun, 2) == "my_fun/2"
    assert source_function(:"-my_fun/2-fun-0-", 1) == "my_fun/2"
    assert source_function(:"-my_fun/2-lc$^0/1-0-", 3) == "my_fun/2"
    assert source_function(:-, 2) == "-/2"
    assert source_function(:"-my-fun", 2) == "-my-fun/2"
  end

  describe "split_named/2" do
    test "the args list" do
      apply_mfa = {:erlang, :apply, 3}

      assert split_named(apply_mfa, [:m, :f, {:fixed, [1, 2]}]) ==
               [{:m, :f, [{:fixed, 1}, {:fixed, 2}]}]

      assert split_named(apply_mfa, [:m, :f, {:list, [:unknown]}]) == [{:m, :f, [:unknown]}]
      assert split_named(apply_mfa, [:m, :f, {:fixed, [1 | 2]}]) == [{:m, :f, :unknown}]
      assert split_named(apply_mfa, [:m, :f, {:fixed, 1}]) == [{:m, :f, :unknown}]
      assert split_named(apply_mfa, [:m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "each function that runs the function its args name" do
      args = [:m, :f, {:fixed, []}]

      for {module, function} <- [
            {:erlang, :apply},
            {:erlang, :hibernate},
            {:erlang, :spawn},
            {:proc_lib, :hibernate},
            {:proc_lib, :spawn},
            {Process, :hibernate},
            {Task, :async}
          ] do
        assert {module, function, split_named({module, function, 3}, args)} ==
                 {module, function, [{:m, :f, []}]}
      end
    end

    test "both forms of spawn_request/4" do
      mfa = {:erlang, :spawn_request, 4}

      assert split_named(mfa, [:n, :m, {:fixed, :f}, {:fixed, []}]) == [{:m, {:fixed, :f}, []}]
      assert split_named(mfa, [:m, {:fixed, :f}, {:fixed, []}, :o]) == [{:m, {:fixed, :f}, []}]
    end

    test "timer function, whose first arg is the time" do
      for function <- [:apply_after, :apply_interval, :apply_repeatedly] do
        assert {function, split_named({:timer, function, 4}, [:t, :m, :f, {:fixed, []}])} ==
                 {function, [{:m, :f, []}]}
      end
    end

    test "a function that makes a fun" do
      mfa = {:erlang, :make_fun, 3}

      assert split_named(mfa, [:m, :f, {:fixed, 2}]) == [{:m, :f, [:unknown, :unknown]}]
      assert split_named(mfa, [:m, :f, {:fixed, 256}]) == [{:m, :f, :unknown}]
      assert split_named(mfa, [:m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "a function that puts front args before the args list" do
      mfa = {Agent, :get, 4}

      assert split_named(mfa, [:a, :m, :f, {:fixed, [1]}]) == [{:m, :f, [:unknown, {:fixed, 1}]}]
      assert split_named(mfa, [:a, :m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "a function that takes a tuple" do
      mfa = {Registry, :dispatch, 3}
      named_calls = [{{:fixed, :m}, {:fixed, :f}, [:unknown, {:fixed, 1}]}]

      assert split_named(mfa, [:r, :k, {:fixed, {:m, :f, [1]}}]) == named_calls

      assert split_named(mfa, [:r, :k, {:tuple, [{:fixed, :m}, {:fixed, :f}, {:fixed, [1]}]}]) ==
               named_calls

      assert split_named(mfa, [:r, :k, :unknown]) == [{:unknown, :unknown, :unknown}]

      assert split_named({:rpc, :pmap, 3}, [{:tuple, [:m, :f]}, {:fixed, [1]}, :l]) ==
               [{:m, :f, [:unknown, {:fixed, 1}]}]
    end

    test "a function that takes a list of tuples" do
      mfa = {:rpc, :parallel_eval, 1}
      tuple_1 = {:tuple, [:m1, :f1, {:fixed, []}]}
      tuple_2 = {:tuple, [:m2, :f2, :unknown]}
      unknown_call = {:unknown, :unknown, :unknown}

      assert split_named(mfa, [{:list, [tuple_1, tuple_2]}]) ==
               [{:m1, :f1, []}, {:m2, :f2, :unknown}]

      assert split_named(mfa, [{:list, [tuple_1, :unknown]}]) == [unknown_call, {:m1, :f1, []}]
      assert split_named(mfa, [:unknown]) == [unknown_call]
    end

    test "a function that runs the function its args name" do
      mfa = {Task, :start, 3}
      m = {:fixed, :m}
      f = {:fixed, :f}

      assert split_named(mfa, [{:fixed, :timer}, {:fixed, :tc}, {:list, [m, f, {:list, [:x]}]}]) ==
               [
                 {{:fixed, :timer}, {:fixed, :tc}, [m, f, {:list, [:x]}]},
                 {m, f, [:x]}
               ]

      assert split_named(mfa, [{:fixed, :erlang}, {:fixed, :apply}, {:fixed, [:m, :f, [1]]}]) ==
               [
                 {{:fixed, :erlang}, {:fixed, :apply}, [m, f, {:fixed, [1]}]},
                 {m, f, [{:fixed, 1}]}
               ]
    end

    test "a function that runs the function its args name, with args that aren't known" do
      mfa = {Task, :start, 3}
      unknown_call = {:unknown, :unknown, :unknown}

      for {module, function} <- [
            {:timer, :tc},
            {:erlang, :apply},
            {:erlang, :make_fun},
            {Function, :capture}
          ] do
        call = {{:fixed, module}, {:fixed, function}, :unknown}
        args = [{:fixed, module}, {:fixed, function}, :unknown]

        assert split_named(mfa, args) == [call, unknown_call]
      end

      assert split_named(mfa, [{:fixed, :m}, {:fixed, :f}, :unknown]) ==
               [{{:fixed, :m}, {:fixed, :f}, :unknown}]
    end

    test "any other function" do
      assert split_named({:erlang, :error, 3}, [:m, :f, {:fixed, []}]) == nil
      assert split_named({MyModule, :apply, 3}, [:m, :f, {:fixed, []}]) == nil
    end
  end
end
