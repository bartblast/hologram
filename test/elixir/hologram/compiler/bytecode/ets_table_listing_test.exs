defmodule Hologram.Compiler.Bytecode.EtsTableListingTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @continue_prompt :"(c)ontinue (q)uit (p)Digits (k)ill /Regexp -->"

  @end_prompt :"EOT  (q)uit (p)Digits (k)ill /Regexp -->"

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The OTP modules the calls reach, compiled from their BEAM files.
  @otp_modules [
    :epp,
    :erl_features,
    :erl_posix_msg,
    :erl_scan,
    :erlang,
    :ets,
    :file,
    :io,
    :io_lib,
    :io_lib_format,
    :io_lib_pretty,
    :lists,
    :maps,
    :proplists,
    :re,
    :string,
    :unicode,
    :unicode_util
  ]

  # Defines ets_table_listing_test_js:printed/0, which returns what was printed since its last call.
  @printed_js """
  let printed = "";
  ERTS.standardDevices.terminal = {write: (text) => (printed += text)};

  Interpreter.defineErlangFunction("ets_table_listing_test_js", "printed", 0, () => {
    const text = printed;
    printed = "";

    return Type.bitstring(text);
  });
  """

  # The functions with the fed_ prefix set a process as the group leader. It answers the prompts with
  # the given lines, then with eof, and collects what was printed. ExUnit's capture_io can't do that,
  # because ets:i/1,2,3 give the prompt as an atom, which crashes StringIO.
  @source """
  -module(ets_table_listing_test_calls).
  -export([
    fed_i/4, fed_list_other_owners/0, fed_list_own/0, i/3, i_deleted/0, i_missing/0, list_own/0,
    printed/0
  ]).
  device(Lines, Output) ->
    receive
      {io_request, From, ReplyAs, {get_line, _, Prompt}} ->
        {Reply, Rest} = case Lines of [] -> {eof, []}; [Line | Others] -> {Line, Others} end,
        From ! {io_reply, ReplyAs, Reply},
        device(Rest, [{prompt, Prompt} | Output]);
      {io_request, From, ReplyAs, {put_chars, _, Module, Function, Args}} ->
        From ! {io_reply, ReplyAs, ok},
        device(Lines, [unicode:characters_to_binary(apply(Module, Function, Args)) | Output]);
      {io_request, From, ReplyAs, {put_chars, _, Chars}} ->
        From ! {io_reply, ReplyAs, ok},
        device(Lines, [unicode:characters_to_binary(Chars) | Output]);
      {report, From} ->
        From ! {output, self(), lists:reverse(Output)}
    end.
  fed_i(Options, Objects, Args, Lines) ->
    Table = new(Options, Objects),
    {Result, Output} = with_device(Lines, fun() -> i(Table, Args) end),
    Size = ets:info(Table, size),
    Size =:= undefined orelse ets:delete(Table),
    {Result, Size, Output}.
  fed_list_other_owners() ->
    Registered = start_owner(ets_table_listing_test_registered, fun() ->
      register(ets_table_listing_test_owner, self())
    end),
    Unregistered = start_owner(ets_table_listing_test_unregistered, fun() -> ok end),
    Unnamed = ets:new(ets_table_listing_test_unnamed, []),
    Listed = with_device([], fun() -> ets:i() end),
    ets:delete(Unnamed),
    stop_owner(Unregistered),
    stop_owner(Registered),
    Listed.
  fed_list_own() -> with_device([], fun() -> list_own() end).
  i(Options, Objects, Args) ->
    Table = new(Options, Objects),
    Result = i(Table, Args),
    ets:delete(Table),
    Result.
  i(Table, []) -> ets:i(Table);
  i(Table, [Height]) -> ets:i(Table, Height);
  i(Table, [Height, Width]) -> ets:i(Table, Height, Width).
  i_deleted() ->
    Table = ets:new(ets_table_listing_test_deleted, []),
    ets:delete(Table),
    ets:i(Table).
  i_missing() -> ets:i(ets_table_listing_test_missing).
  list_own() ->
    Named = new([named_table, ordered_set], [{1, a}, {2, b}]),
    Unnamed = ets:new(ets_table_listing_test_unnamed, [bag]),
    Before = ets:i(),
    register(ets_table_listing_test_owner, self()),
    After = ets:i(),
    unregister(ets_table_listing_test_owner),
    ets:delete(Unnamed),
    ets:delete(Named),
    {Before, After}.
  new(Options, Objects) ->
    Table = ets:new(ets_table_listing_test_table, Options),
    lists:foreach(fun(Object) -> ets:insert(Table, Object) end, Objects),
    Table.
  printed() -> ets_table_listing_test_js:printed().
  start_owner(Name, Prepare) ->
    Caller = self(),
    Owner = spawn(fun() ->
      Prepare(),
      ets:new(Name, [named_table]),
      Caller ! {started, self()},
      receive stop -> ets:delete(Name) end
    end),
    receive {started, Owner} -> Owner end.
  stop_owner(Owner) ->
    Ref = monitor(process, Owner),
    Owner ! stop,
    receive {'DOWN', Ref, process, Owner, normal} -> ok end.
  with_device(Lines, Fun) ->
    Leader = group_leader(),
    Device = spawn(fun() -> device(Lines, []) end),
    true = group_leader(Device, self()),
    Result = Fun(),
    true = group_leader(Leader, self()),
    Device ! {report, self()},
    receive {output, Device, Output} -> {Result, Output} end.
  """

  @moduletag :tmp_dir

  # The hand ports of the OTP modules run, as in a build with pausable execution on, which compiles
  # io:execute_request/3 instead of using its port.
  defp otp_opts do
    other_modules =
      for module <- @otp_modules do
        {^module, binary, _file} = :code.get_object_code(module)
        binary
      end

    ported =
      for module <- @otp_modules,
          {name, arity} <- CompiledErlang.hand_ported_functions(module, @erlang_js_dir),
          mfa = {module, name, arity},
          mfa != {:io, :execute_request, 3} do
        mfa
      end

    [other_modules: other_modules, ported: ported, setup_js: @printed_js]
  end

  # The answers to the prompts come from another process, which only pausable code can wait for.
  defp assert_answers_like_beam(calls, tmp_dir) do
    binary = compile_erlang(@source)
    expected = run_beam(binary, calls)

    assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | otp_opts()]) == expected

    Enum.map(expected, fn {:ok, result} -> result end)
  end

  defp output_text(output) do
    Enum.map_join(output, fn
      {:prompt, prompt} -> Atom.to_string(prompt)
      text -> text
    end)
  end

  # The BEAM lists every table of the VM, so only the headers and the rows of the test's own tables
  # are kept. The memory is an estimate on the client, and the refs and PIDs differ in each run. The
  # memory is looked up from the end of a row, since a long field pushes the ones after it right.
  defp own_rows(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.filter(&(&1 =~ ~r/^ id |^ -+$|ets_table_listing_test/))
    |> Enum.map(fn line ->
      line
      |> String.replace(~r/\d[\d ]{7} (\S+)$/, "MEMORY \\1")
      |> String.replace(~r/#Ref<[\d.]+> +/, "REF ")
      |> String.replace(~r/<\d+\.\d+\.\d+>$/, "PID")
    end)
  end

  describe "i/0" do
    @header [
      " id              name              type  size   mem      owner",
      " ----------------------------------------------------------------------------"
    ]

    test "tables of the caller, before and after it registers a name", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@source)

      [{:ok, {result, output}}] = run_beam(binary, [{:fed_list_own, []}])
      expected_rows = own_rows(output_text(output))

      assert result == {:ok, :ok}

      assert expected_rows ==
               @header ++
                 [
                   " ets_table_listing_test_table ets_table_listing_test_table ordered_set 2      MEMORY PID",
                   " REF ets_table_listing_test_unnamed bag   0      MEMORY PID"
                 ] ++
                 @header ++
                 [
                   " ets_table_listing_test_table ets_table_listing_test_table ordered_set 2      MEMORY ets_table_listing_test_owner",
                   " REF ets_table_listing_test_unnamed bag   0      MEMORY ets_table_listing_test_owner"
                 ]

      for pausable <- [nil, :all] do
        opts = [{:pausable, pausable} | otp_opts()]

        assert [{:ok, ^result}, {:ok, text}] =
                 run_js(binary, [{:list_own, []}, {:printed, []}], tmp_dir, opts)

        assert own_rows(text) == expected_rows
      end
    end

    # The caller waits for the owners, which only pausable code can do.
    test "tables of other processes, with and without a registered name", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@source)
      calls = [{:fed_list_other_owners, []}]

      [{:ok, {beam_result, beam_output}}] = run_beam(binary, calls)

      [{:ok, {js_result, js_output}}] =
        run_js(binary, calls, tmp_dir, [{:pausable, :all} | otp_opts()])

      beam_rows = own_rows(output_text(beam_output))

      assert beam_result == :ok

      assert beam_rows ==
               @header ++
                 [
                   " ets_table_listing_test_registered ets_table_listing_test_registered set   0      MEMORY ets_table_listing_test_owner",
                   " ets_table_listing_test_unregistered ets_table_listing_test_unregistered set   0      MEMORY PID",
                   " REF ets_table_listing_test_unnamed set   0      MEMORY PID"
                 ]

      assert js_result == beam_result
      assert own_rows(output_text(js_output)) == beam_rows
    end
  end

  # The tables are ordered sets, since the other types list the keys in another order on the client.
  describe "i/1, i/2 and i/3" do
    # The standard input of the client has no lines, so the call ends at the first prompt.
    test "print the first page to the default device", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@source)

      objects = for n <- 1..45, do: {n, List.duplicate(:abc, n), "żółć"}

      args_list = [
        [[:ordered_set], objects, []],
        [[:ordered_set], objects, [4]],
        [[:ordered_set], objects, [50]],
        [[:ordered_set], objects, [4, 30]],
        [[:ordered_set], [], []],
        [[:named_table, :ordered_set], Enum.take(objects, 2), []]
      ]

      beam_calls =
        for [options, objects, args] <- args_list, do: {:fed_i, [options, objects, args, []]}

      beam_results = run_beam(binary, beam_calls)

      expected =
        Enum.flat_map(beam_results, fn {:ok, {result, _size, output}} ->
          [{:ok, result}, {:ok, output_text(output)}]
        end)

      js_calls = Enum.flat_map(args_list, &[{:i, &1}, {:printed, []}])

      for pausable <- [nil, :all] do
        opts = [{:pausable, pausable} | otp_opts()]

        assert run_js(binary, js_calls, tmp_dir, opts) == expected
      end

      assert [
               {:ok, :ok},
               {:ok, first_40},
               {:ok, :ok},
               {:ok, first_3},
               {:ok, :ok},
               {:ok, all},
               {:ok, :ok},
               {:ok, narrow},
               {:ok, :ok},
               {:ok, empty},
               {:ok, :ok},
               {:ok, named}
             ] = expected

      two_rows = """
      <1   > {1,[abc],<<197,188,195,179,197,130,196,135>>}
      <2   > {2,[abc,abc],<<197,188,195,179,197,130,196,135>>}
      """

      assert first_3 ==
               two_rows <>
                 "<3   > {3,[abc,abc,abc],<<197,188,195,179,197,130,196,135>>}\n" <>
                 "#{@continue_prompt}"

      assert String.starts_with?(first_40, two_rows)
      assert first_40 =~ "\n<39  > {39,"
      refute first_40 =~ "\n<40  >"
      assert String.ends_with?(first_40, "  ...\n#{@continue_prompt}")

      assert all =~ "\n<45  > {45,"
      assert String.ends_with?(all, "  ...\n#{@end_prompt}")

      assert narrow ==
               """
               <1   > {1,[abc],<<197,18  ...
               <2   > {2,[abc,abc],<<19  ...
               <3   > {3,[abc,abc,abc],  ...
               """ <> "#{@continue_prompt}"

      assert empty == "#{@end_prompt}"
      assert named == two_rows <> "#{@end_prompt}"
    end

    test "answers to the prompt before the end of the table", %{tmp_dir: tmp_dir} do
      objects = for n <- 1..9, do: {n, "v#{n}"}

      call = fn lines -> {:fed_i, [[:ordered_set], objects, [3], lines]} end

      calls = [
        call.([~c"c\n", "\n", "c\n", ~c"\n", "q\n"]),
        call.(["p2\n", ~c"p9\n", "q\n", "c\n"]),
        call.(["pabc\n", ~c"p\n", "p0\n", "p10\n", "q\n"]),
        call.(["abc\n", ~c"q", "", "q\n"]),
        call.(["k\n", "c\n"]),
        call.([~c"k\n"]),
        call.(["/(\n", ~c"/(\n", "q\n"])
      ]

      assert [continued, printed, bad_numbers, unknown, killed, killed, bad_regexp] =
               assert_answers_like_beam(calls, tmp_dir)

      prompt = {:prompt, @continue_prompt}
      first_page = [~s'<1   > {1,<<"v1">>}\n', ~s'<2   > {2,<<"v2">>}\n', prompt]

      assert {:ok, 9, continued_output} = continued

      assert Enum.take(continued_output, 6) ==
               first_page ++ [~s'<3   > {3,<<"v3">>}\n', ~s'<4   > {4,<<"v4">>}\n', prompt]

      assert Enum.take(continued_output, -2) == [
               ~s'<9   > {9,<<"v9">>}\n',
               {:prompt, @end_prompt}
             ]

      assert printed ==
               {:ok, 9, first_page ++ [~s'{2,<<"v2">>}\n', prompt, ~s'{9,<<"v9">>}\n', prompt]}

      assert bad_numbers ==
               {:ok, 9,
                first_page ++
                  ["Bad digits\n", prompt, "Bad digits\n", prompt, prompt, prompt]}

      assert unknown == {:ok, 9, first_page ++ [prompt, prompt, prompt]}
      assert killed == {:ok, :undefined, first_page}

      assert bad_regexp ==
               {:ok, 9,
                first_page ++
                  [
                    "missing closing parenthesis\n",
                    prompt,
                    "missing closing parenthesis\n",
                    prompt
                  ]}
    end

    test "answers to the prompt at the end of the table", %{tmp_dir: tmp_dir} do
      objects = [{1, :a}, {2, :b}]

      call = fn lines -> {:fed_i, [[:ordered_set], objects, [5], lines]} end

      calls = [
        call.(["c\n", ~c"\n", "p2\n", ~c"p3\n", "q\n"]),
        call.(["k\n"])
      ]

      assert [asked_again, killed] = assert_answers_like_beam(calls, tmp_dir)

      prompt = {:prompt, @end_prompt}
      page = ["<1   > {1,a}\n", "<2   > {2,b}\n", prompt]

      assert asked_again == {:ok, 2, page ++ [prompt, prompt, "{2,b}\n", prompt, prompt]}
      assert killed == {:ok, :undefined, page}
    end

    test "searches with a regexp", %{tmp_dir: tmp_dir} do
      objects = for n <- 1..20, do: {n, :a}

      call = fn lines -> {:fed_i, [[:ordered_set], objects, [3], lines]} end

      calls = [
        call.(["/^.1\n", ~c"c\n", "p3\n", "pabc\n", "p99\n", "q\n"]),
        call.([~c"/^.2,\n", "c\n", ~c"\n", "p1\n", "/b\n", "q\n"]),
        call.(["/^.1\n", "k\n"])
      ]

      assert [found, reached_end, killed] = assert_answers_like_beam(calls, tmp_dir)

      continue = {:prompt, @continue_prompt}
      at_end = {:prompt, @end_prompt}

      first_page = ["<1   > {1,a}\n", "<2   > {2,a}\n", continue]
      first_matches = ["<1   > {1,a}\n", "<2   > {10,a}\n", continue]

      assert found ==
               {:ok, 20,
                first_page ++
                  first_matches ++
                  ["<3   > {11,a}\n", "<4   > {12,a}\n", continue] ++
                  ["{11,a}\n", continue, "Bad digits\n", continue, continue]}

      assert reached_end ==
               {:ok, 20,
                first_page ++
                  ["<1   > {2,a}\n", at_end, at_end, at_end, "{2,a}\n", at_end, at_end]}

      assert killed == {:ok, :undefined, first_page ++ first_matches}
    end

    # With a single key there's no order of the keys to differ from the BEAM's.
    test "tables with many objects for a key", %{tmp_dir: tmp_dir} do
      objects = for n <- 1..10, do: {:key, n}
      lines = ["c\n", "p5\n", "p10\n", "/[3-8]\n", "c\n", "p2\n", "q\n"]

      calls = for type <- [:bag, :duplicate_bag], do: {:fed_i, [[type], objects, [4], lines]}

      assert [result, result] = assert_answers_like_beam(calls, tmp_dir)

      prompt = {:prompt, @end_prompt}
      row = fn position, n -> "<#{String.pad_trailing("#{position}", 4)}> {key,#{n}}\n" end

      assert result ==
               {:ok, 10,
                Enum.map(1..10, &row.(&1, &1)) ++
                  [prompt, prompt, "{key,5}\n", prompt, "{key,10}\n", prompt] ++
                  Enum.map(1..6, &row.(&1, &1 + 2)) ++
                  [prompt, prompt, "{key,4}\n", prompt]}
    end

    test "raise for a table that doesn't exist", %{tmp_dir: tmp_dir} do
      calls = [{:i_missing, []}, {:i_deleted, []}]

      assert run_beam(compile_erlang(@source), calls) == [
               {:error, :error, :badarg},
               {:error, :error, :badarg}
             ]

      assert_runs_like_beam(@source, calls, tmp_dir, otp_opts())
    end
  end
end
