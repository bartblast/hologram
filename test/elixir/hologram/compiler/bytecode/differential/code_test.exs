defmodule Hologram.Compiler.Bytecode.Differential.CodeTest do
  # Evaluated code, run on nothing but the functions the call graph finds for the functions of Code
  # that evaluate it, and the errors that Code.string_to_quoted!/1 raises, run the same way.
  #
  # Not async, because the evaluated code prints to :standard_error on the BEAM, and capturing that
  # would capture the output of other tests too.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO

  import Hologram.Test.BytecodeRunner,
    only: [
      compile_erlang: 1,
      ported_functions_js: 0,
      prepare_other_modules: 2,
      run_beam: 2,
      run_js: 4
    ]

  import Hologram.Test.OtpModules

  alias Hologram.Reflection

  @moduletag :tmp_dir

  @mfas [
    {Code, :env_for_eval, 1},
    {Code, :eval_quoted, 1},
    {Code, :eval_quoted_with_env, 3},
    {Code, :eval_string, 1},
    {Code, :eval_string, 2},
    {Code, :eval_string, 3},
    {CompileError, :message, 1},
    {Exception, :normalize, 3},
    {Regex, :match?, 2},
    {UndefinedFunctionError, :message, 1}
  ]

  @source """
  -module(code_test_eval).
  -export([printed/0, quoted/1, quoted_with_env/2, regex/2, string/1, string/2, string/3]).
  printed() -> bytecode_runner_js:printed().
  quoted(Quoted) -> result(fun() -> 'Elixir.Code':eval_quoted(Quoted) end).
  quoted_with_env(Quoted, Binding) ->
    result(fun() ->
      Env = 'Elixir.Code':env_for_eval([]),
      {Value, NewBinding, _} = 'Elixir.Code':eval_quoted_with_env(Quoted, Binding, Env),
      {Value, NewBinding}
    end).
  regex(Code, String) ->
    result(fun() ->
      {Regex, _} = 'Elixir.Code':eval_string(Code),
      'Elixir.Regex':'match?'(Regex, String)
    end).
  string(Code) -> result(fun() -> 'Elixir.Code':eval_string(Code) end).
  string(Code, Binding) -> result(fun() -> 'Elixir.Code':eval_string(Code, Binding) end).
  string(Code, Binding, OptsOrEnv) ->
    result(fun() -> 'Elixir.Code':eval_string(Code, Binding, OptsOrEnv) end).
  result(Fun) ->
    try Fun()
    catch error:Reason:Stacktrace ->
      \#{'__struct__' := Module} = Error =
        'Elixir.Exception':normalize(error, Reason, Stacktrace),
      {Module, Module:message(Error)}
    end.
  """

  @setup_js """
  const printed = [];
  const log = console.log;

  for (const method of ["debug", "error", "info", "log", "warn"]) {
    console[method] = (text) =>
      String(text).startsWith("BYTECODE_RUNNER_RESULT ") ? log(text) : printed.push(text);
  }

  Interpreter.defineErlangFunction("bytecode_runner_js", "printed", 0, () =>
    Type.list(printed.splice(0).map((text) => Type.bitstring(text))),
  );
  """

  @syntax_error_mfas [
    {Code, :string_to_quoted!, 1},
    {MismatchedDelimiterError, :message, 1},
    {SyntaxError, :message, 1},
    {TokenMissingError, :message, 1}
  ]

  # Checks that each call gives the BEAM's result and prints the BEAM's text, and returns the results
  # with the text.
  defp assert_evaluates_like_beam(calls, context, opts \\ []) do
    binary = compile_erlang(@source)

    js_results =
      binary
      |> run_js(
        Enum.flat_map(calls, &[&1, {:printed, []}]),
        context.tmp_dir,
        [
          prepared_other_modules: context.eval_modules,
          setup_js: ported_functions_js() <> @setup_js
        ] ++ opts
      )
      |> Enum.chunk_every(2)
      |> Enum.map(fn [result, {:ok, texts}] ->
        {result, normalize_text(Enum.join(texts, "\n"))}
      end)

    assert Enum.zip(calls, js_results) ==
             Enum.zip(calls, Enum.map(calls, &run_on_beam(binary, &1)))

    js_results
  end

  # The browser's console ends each printed text itself and gets styles as %c, and the BEAM's text can
  # have ANSI codes.
  defp normalize_text(text) do
    text
    |> String.replace(~r/\e\[\d+m|%c/, "")
    |> String.replace(~r/\n+/, "\n")
    |> String.trim()
  end

  defp run_on_beam(binary, call) do
    {{[result], stdout}, stderr} =
      with_io(:stderr, fn -> with_io(fn -> run_beam(binary, [call]) end) end)

    {result, normalize_text(stdout <> stderr)}
  end

  defp elixir_modules do
    {:ok, modules} = :application.get_key(:elixir, :modules)
    Enum.filter(modules, &Reflection.alias?/1)
  end

  # Finding the functions and compiling their modules can take over a minute on a busy machine, so it's
  # done here, since setup_all has no timeout, and once for all the runs of evaluated code. The
  # functions of the syntax error test are found on their own, since sharing the others would hide a
  # missing edge.
  setup_all do
    elixir_modules = elixir_modules()

    eval_modules =
      @mfas
      |> reached_modules(elixir_modules: elixir_modules, gated_calls: :needed)
      |> prepare_other_modules(pausable: :all)

    server_mfas =
      reached_mfas([{Code, :eval_string, 1}, {GenServer, :start_link, 3}],
        elixir_modules: elixir_modules,
        gated_calls: :needed
      )

    syntax_error_modules =
      @syntax_error_mfas
      |> reached_modules(elixir_modules: elixir_modules)
      |> prepare_other_modules(pausable: :all)

    [
      eval_modules: eval_modules,
      server_mfas: server_mfas,
      syntax_error_modules: syntax_error_modules
    ]
  end

  # A server's errors are printed by code that names erl_eval, which must not count as a need for qlc.
  test "Erlang's compiler isn't reached, with a server too", context do
    module_names = MapSet.new(context.server_mfas, fn {module, _function, _arity} -> module end)

    assert :erl_eval in module_names
    assert :proc_lib in module_names
    assert Enum.filter([:compile, :qlc, :qlc_pt], &(&1 in module_names)) == []
  end

  test "code that evaluates", context do
    calls = [
      string: ["[1, 2.5, :a, \"b\", {nil, %{c: 1}}]"],
      string: ["x = 1; x + y", [y: 2]],
      string: ["if 1 in [1, 2], do: :yes"],
      string: ["-1 |> abs() |> Kernel.+(1)"],
      string: ["\"a\#{1}b\""],
      string: ["case 5 do x when is_integer(x) and x > 3 -> :big; _ -> :small end"],
      string: ["(fn x when is_atom(x) -> x end).(:a)"],
      regex: ["~r/a.c/", "xabc"],
      regex: ["~r/a.c/", "xab"],
      regex: ["~r/A\#{\"b\"}/i", "ab"],
      string: ["dbg(1 + 1)"],
      quoted: [quote(do: if(true, do: 1 + 2))],
      quoted_with_env: [quote(do: var!(a) + 1), [a: 1]]
    ]

    results = assert_evaluates_like_beam(calls, context)

    assert [
             {{:ok, {[1, 2.5, :a, "b", {nil, %{c: 1}}], []}}, ""},
             {{:ok, {3, _binding}}, ""} | _rest
           ] =
             results

    assert {{:ok, {2, _binding}}, "[nofile:1: (file)]\n1 + 1 #=> 2"} = Enum.at(results, 10)
  end

  # The code that these macros return calls functions that the evaluated code doesn't name.
  test "macros of Kernel that need other functions", context do
    codes = [
      "put_in(x[:a], 2)",
      "update_in(x[:a], fn v -> v + 1 end)",
      "get_and_update_in(x[:a], fn v -> {v, 3} end)",
      "pop_in(x[:a])",
      "pop_in(x.b[:c])",
      "pop_in(x[:b][:c])",
      "destructure([a, b], [1]); {a, b}",
      "n..5//2",
      "~c(a\#{n})",
      "~D[2020-01-02]",
      "~N[2020-01-02 10:00:00]",
      "~T[10:00:00]",
      "~U[2020-01-02 10:00:00Z]"
    ]

    binding = [n: 1, x: %{a: 1, b: %{c: 2}}]
    results = assert_evaluates_like_beam(Enum.map(codes, &{:string, [&1, binding]}), context)

    assert [
             %{a: 2, b: %{c: 2}},
             %{a: 2, b: %{c: 2}},
             {1, %{a: 3, b: %{c: 2}}},
             {1, %{b: %{c: 2}}},
             {2, %{a: 1, b: %{}}},
             {2, %{a: 1, b: %{}}},
             {1, nil},
             1..5//2,
             ~c"a1",
             ~D[2020-01-02],
             ~N[2020-01-02 10:00:00],
             ~T[10:00:00],
             ~U[2020-01-02 10:00:00Z]
           ] == Enum.map(results, fn {{:ok, {value, _binding}}, ""} -> value end)
  end

  test "code that receives messages", context do
    codes = [
      "send(self(), :hi); receive do :hi -> 1 end",
      "send(self(), {:n, 5}); receive do {:n, n} when n > 3 -> n end",
      "send(self(), :a); send(self(), :b); " <>
        "{receive do :b -> 1 end, receive do x -> x end}",
      "send(self(), :hi); receive do :hi -> 1 after 1000 -> 2 end",
      "send(self(), :a); send(self(), :b); " <>
        "{receive do :b -> 1 after 1000 -> 2 end, receive do x -> x after 1000 -> 2 end}"
    ]

    results = assert_evaluates_like_beam(Enum.map(codes, &{:string, [&1]}), context)

    assert Enum.map(results, fn {{:ok, {value, _binding}}, ""} -> value end) ==
             [1, 5, {1, :a}, 1, {1, :a}]
  end

  test "code that waits", context do
    timeout_code = "receive do x -> x after 10 -> :done end"

    # The PID isn't kept in a variable of the code, since the result has those, and the PIDs differ.
    message_code =
      "(fn parent -> spawn(fn -> receive do after 10 -> send(parent, {:n, n + 1}) end end) end)" <>
        ".(self()); receive do {:n, n} -> n end"

    nested_code = "{value, _} = Code.eval_string(\"#{timeout_code}\"); {value, n}"
    {:ok, timeout_quoted} = Code.string_to_quoted(timeout_code)

    calls = [
      string: [timeout_code],
      string: [message_code, [n: 1]],
      string: [timeout_code, [], [file: "typed.ex"]],
      string: [nested_code, [n: 1]],
      quoted: [timeout_quoted],
      quoted_with_env: [timeout_quoted, []],
      string: ["receive do after 10 -> Foo.bar() end"]
    ]

    for stacktraces? <- [false, true] do
      results = assert_evaluates_like_beam(calls, context, stacktraces: stacktraces?)

      assert Enum.map(results, fn {{:ok, {value, _binding_or_message}}, ""} -> value end) ==
               [:done, 2, :done, {:done, 1}, :done, :done, UndefinedFunctionError]
    end
  end

  test "code with errors and warnings", context do
    calls = [
      string: ["x + 1"],
      string: ["fn x when String.length(x) == 1 -> x end"],
      string: ["%{a: 1, a: 2}"],
      string: ["if true, do: zz"],
      string: ["1; 2"],
      quoted: [quote(do: zz + 1)],
      quoted_with_env: [quote(do: zz + 1), []],
      string: ["Foo.bar()"]
    ]

    results = assert_evaluates_like_beam(calls, context)

    assert {{:ok, {CompileError, _message}}, "error: undefined variable \"x\"" <> _rest} =
             hd(results)

    assert {{:ok, {2, []}}, "warning: " <> _rest} = Enum.at(results, 4)

    assert {{:ok, {UndefinedFunctionError, "function Foo.bar/0 is undefined" <> _rest}}, ""} =
             List.last(results)
  end

  # The file doesn't exist on the server either, so the BEAM doesn't print the source line, which the
  # client can't read.
  test "code with errors and warnings that has a file name", context do
    opts = [file: "typed.ex", line: 7]

    calls = [
      string: ["y + 1", [x: 3], opts],
      string: ["x; 2", [x: 3], opts],
      string: ["y + 1", [x: 3], %{__ENV__ | file: "typed.ex", line: 7}]
    ]

    assert [
             {{:ok, {CompileError, _opts_message}},
              "error: undefined variable \"y\"" <> opts_rest},
             {{:ok, {2, [x: 3]}}, "warning: " <> warning_rest},
             {{:ok, {CompileError, _env_message}}, "error: undefined variable \"y\"" <> env_rest}
           ] = assert_evaluates_like_beam(calls, context)

    for text <- [opts_rest, warning_rest, env_rest], do: assert(text =~ "typed.ex:7")
  end

  # Client stacktraces are off in the other tests.
  test "code with errors, with client stacktraces on", context do
    calls = [string: ["x + 1"], string: ["Foo.bar()"]]

    assert [
             {{:ok, {CompileError, _message}}, "error: undefined variable \"x\"" <> _rest},
             {{:ok, {UndefinedFunctionError, "function Foo.bar/0 is undefined" <> _message_rest}},
              ""}
           ] = assert_evaluates_like_beam(calls, context, stacktraces: true)
  end

  # Client stacktraces are off in the run. Elixir takes the first frame off the stacktrace of a syntax
  # error, and there is none then.
  test "Code.string_to_quoted!/1 raises its own error for each syntax error", context do
    source = """
    -module(code_test_syntax_errors).
    -export([f/1]).
    f(Code) ->
      try 'Elixir.Code':'string_to_quoted!'(Code)
      catch error:\#{'__struct__' := Module} = Error -> {Module, Module:message(Error)}
      end.
    """

    calls = [f: ["5 + 5h"], f: ["foo("], f: ["[1, 2)"]]
    binary = compile_erlang(source)

    js_results =
      run_js(binary, calls, context.tmp_dir,
        prepared_other_modules: context.syntax_error_modules,
        setup_js: ported_functions_js()
      )

    assert [
             ok: {SyntaxError, _syntax_error_message},
             ok: {TokenMissingError, _token_missing_message},
             ok: {MismatchedDelimiterError, _mismatched_delimiter_message}
           ] = js_results

    assert js_results == run_beam(binary, calls)
  end
end
