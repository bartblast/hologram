defmodule Hologram.Compiler.Bytecode do
  @moduledoc """
  Compiles a module's BEAM bytecode to JavaScript.

  The output is an IIFE that declares the module's constants once, registers the module's native
  record definitions with `Interpreter.defineNativeRecord`, then registers every compiled function
  with `Interpreter.defineErlangFunction`, local functions with `isExported` false, which leaves
  them off the module proxy, as compiled code calls them by their JS names. A function of the copy
  set gets a waiting copy after it, registered with `Interpreter.defineErlangFunctionCopy`. Last, it
  registers each lambda the compiled functions make a fun of with
  `Interpreter.defineCompiledLambda`, so a fun restored from its saved form finds its code. Each
  function takes its arguments as the registers `x0`, `x1`, ... and declares every other register
  and local it uses at its top. Registers hold terms, and also binary match contexts and match
  positions, which aren't terms and never reach user code. A function without labels, jumps or a
  catch block is straight code. Any other function runs a labeled loop around a switch on `label`,
  one case per label, consecutive cases falling through like BEAM code, wrapped in `try` when it has
  a catch block. The table lookups of `:unicode_util` are the exception: each one searches a table
  built from the module instead (see `Hologram.Compiler.Bytecode.UnicodeTables`).

  The layout handles labels and line instructions itself, and first turns each tail fun call
  (call_fun or call_fun2 followed by deallocate and return) into the pseudo-instruction
  call_fun_last or call_fun2_last, as the BEAM loader does. It sends every other instruction to
  the instruction family that claims its key: the opcode, or `{opcode, name}` for instructions
  like `{:test, :is_list, ...}` or `{:bif, :raise, ...}`, which is looked up first. A family
  module has `instructions/0`, returning the keys it claims, and
  `encode(instruction, context) :: {iodata, context}`, using the helpers of
  `Hologram.Compiler.Bytecode.Context`. The statements it returns must:

    1. use only declared names: registers and locals recorded through the context helpers,
       constants, local functions and the runtime globals,
    2. wrap any temporary declaration in its own `{ ... }` block, since all cases of a switch
       share one scope,
    3. jump only through `Context.jump/2` (`continue body;` also works from inside the family's
       own loop),
    4. never fall through after a jump or a return,
    5. write the current location (`context.location`) onto the function's frame with
       `Context.location_js/1` before a call or a raise, since frames are registered without a
       file or line, or with `Context.tail_call_js/1` before a tail call the BEAM drops the
       caller's frame on (a runtime function that checks the call first, like
       `Interpreter.callFunLast`, hides the frame itself). Both write nothing when client
       stacktraces are off,
    6. never change a term in place: each constant is one JS object shared by every call, so
       neither compiled code nor the runtime functions it calls may mutate a term they get.
       The one exception is `set_tuple_element`, which changes the fresh tuple
       `erlang:setelement/3` just returned, as the BEAM does. A match context isn't a term:
       compiled code moves its position in place, as the BEAM does,
    7. record with `Context.put_call/2` each function the statements reach by its JS name or
       through a module proxy, each fun call and each native record definition they name by its
       module, since `list_calls/2` returns only what is recorded (`Context.constant/2` records
       what a constant holds). `list_calls/2` adds the formatter each error_info option in the
       function's constants names to the calls of a function that calls `erlang:error/3`, and
       the function each `erlang:spawn/3` call names (see
       `Hologram.Compiler.Bytecode.SpawnTargets`). An atom operand a family reads itself instead
       of through `Context.operand/2`, like a select_val value, goes through
       `Context.put_alias/2`, which records the Elixir module an Elixir-named module's code names
       by its alias atom.
  """

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.Compiler.Bytecode.SpawnTargets
  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.Encoder

  @families [
    Instructions.Moves,
    Instructions.Calls,
    Instructions.Collections,
    Instructions.Binaries,
    Instructions.Exceptions,
    Instructions.Funs,
    Instructions.Records
  ]

  @register_kinds [:x, :y, :fr]

  @doc """
  Returns the JS of the given module, encoding its instructions with the given families.

  Functions the BEAM implements in C (BIFs, whose BEAM code is a stub) are left out: they stay
  hand-written. The module's records are always registered. Options:

    * `:functions` - the functions to compile, along with every local function they call or make
      a fun of, directly or through each other (default: all). Functions the module doesn't
      define are ignored.
    * `:skip` - functions to leave out, like the hand-ported ones, even when they are in
      `:functions` or compiled code calls them, which it then does through the module proxy
      (default: none)
    * `:async_mfas` - the build's async set, the functions that wait for what they call (default:
      none). A function of the module in it is compiled in waiting mode as its only version: an
      async JS function that awaits the functions of the set it calls, the waiting versions of
      other functions (see `Hologram.Compiler.Encoder.encode_waiting_remote_call/4`), funs and
      apply. Outside waiting mode, apply raises when the function it calls returns a promise.
    * `:copy_mfas` - the build's copy set, the functions that also get a waiting version (default:
      none). Each function of the output in it and not in the async set gets a waiting copy, an
      async JS function named wN after its plain function fN, compiled in waiting mode. Waiting
      code calls a local function's copy when it has one, and a fun it makes of a local function
      carries the function's copy, or its waiting version looked up at run time when the function
      is left out of the output.
    * `:stacktraces?` - whether client stacktraces are on (default: `true`). When they are off,
      the output holds no source file or line, and no statement that sets a frame's location.

  Raises `Hologram.Compiler.Bytecode.UnsupportedError` for an instruction or a literal it can't
  compile yet in a function it compiles, and `ArgumentError` when two families claim one key.
  """
  @spec compile(BeamFile.t(), [module],
          functions: MapSet.t({atom, arity}),
          skip: MapSet.t({atom, arity}),
          async_mfas: MapSet.t(mfa),
          copy_mfas: MapSet.t(mfa),
          stacktraces?: boolean
        ) :: String.t()
  def compile(%BeamFile{} = beam_file, families \\ families(), opts \\ []) do
    table = build_table(families)

    module_context =
      beam_file
      |> new_context(opts)
      |> skip_functions(opts[:skip])
      |> keep_needed_functions(opts[:functions], beam_file, table)

    {functions_js, context} =
      beam_file
      |> compiled_functions(module_context)
      |> Enum.map_reduce(module_context, fn function, context ->
        {js, plain_context} =
          compile_function(function, context, beam_file.exports, table, mode(context, function))

        {copy_js, new_context} = compile_copy(function, plain_context, beam_file.exports, table)
        {[js, copy_js], new_context}
      end)

    IO.iodata_to_binary([
      "(() => {\n",
      constants_js(context),
      Enum.map(beam_file.records, &record_js(&1, beam_file.module)),
      functions_js,
      lambdas_js(context),
      "})();\n"
    ])
  end

  @doc """
  Returns the instruction families used by default. The family of sends and receives is one of them
  only when pausable execution is on (see `Hologram.pausable_execution?/0`), read on each call.
  """
  @spec families() :: [module]
  def families do
    if Hologram.pausable_execution?(),
      do: [Instructions.Receives | @families],
      else: @families
  end

  @doc """
  Returns what each function of the given module calls (see `t:Context.call/0`), or `:unsupported`
  for a function holding an instruction or a literal that can't be compiled yet. A function that
  calls `erlang:spawn/3` with the module, the function and the args list written out also calls the
  function it spawns, when the instructions show it (see `Hologram.Compiler.Bytecode.SpawnTargets`),
  and one that calls `erlang:error/3` the formatters its error_info options name.

  Functions the BEAM implements in C are left out, as in `compile/2`. Any error other
  than `Hologram.Compiler.Bytecode.UnsupportedError` is a bug in the compiler and is raised.
  """
  @spec list_calls(BeamFile.t(), [module]) :: %{
          {atom, arity} => MapSet.t(Context.call()) | :unsupported
        }
  def list_calls(%BeamFile{} = beam_file, families \\ families()) do
    table = build_table(families)
    module_context = new_context(beam_file)

    {calls, _context} =
      beam_file
      |> compiled_functions(module_context)
      |> Enum.map_reduce(module_context, &function_calls(&1, &2, beam_file.exports, table))

    Map.new(calls)
  end

  defp build_table(families) do
    for family <- families, key <- family.instructions(), reduce: %{} do
      table -> put_family(table, key, family)
    end
  end

  defp put_family(table, key, family) do
    case table do
      %{^key => other} ->
        raise ArgumentError, "#{inspect(other)} and #{inspect(family)} both claim #{inspect(key)}"

      _no_family ->
        Map.put(table, key, family)
    end
  end

  defp new_context(beam_file, opts \\ []) do
    context =
      Context.new(
        beam_file,
        Keyword.get(opts, :async_mfas, MapSet.new()),
        Keyword.get(opts, :copy_mfas, MapSet.new())
      )

    %{
      context
      | stacktraces?: Keyword.get(opts, :stacktraces?, true),
        tables: UnicodeTables.literals(beam_file)
    }
  end

  defp skip_functions(module_context, nil), do: module_context

  defp skip_functions(module_context, skip) do
    %{module_context | functions: Map.drop(module_context.functions, MapSet.to_list(skip))}
  end

  # Compiled code calls a local function by its JS name, which only exists inside the module's
  # IIFE, so the functions kept are closed under local calls. What a function calls is only known
  # once it's compiled, so the needed ones are compiled here and again for the output, where only
  # their constants are interned, in BEAM order. Waiting mode calls the same functions, so they are
  # compiled in plain mode here.
  defp keep_needed_functions(module_context, nil, _beam_file, _table), do: module_context

  defp keep_needed_functions(module_context, functions, beam_file, table) do
    infos =
      beam_file
      |> compiled_functions(module_context)
      |> Map.new(&{{&1.name, &1.arity}, &1})

    local_calls = fn function ->
      {_js, context} =
        infos
        |> Map.fetch!(function)
        |> compile_function(module_context, beam_file.exports, table, :plain)

      for {:local, callee} <- context.calls, do: callee
    end

    needed =
      functions
      |> Enum.filter(&Map.has_key?(infos, &1))
      |> close_under_calls(local_calls, %{})

    %{module_context | functions: Map.take(module_context.functions, Map.keys(needed))}
  end

  # closed is a map used as a set: Dialyzer rejects a MapSet built as an argument here, since its
  # type is opaque.
  defp close_under_calls([], _local_calls, closed), do: closed

  defp close_under_calls([function | rest], local_calls, closed) do
    if Map.has_key?(closed, function) do
      close_under_calls(rest, local_calls, closed)
    else
      close_under_calls(
        local_calls.(function) ++ rest,
        local_calls,
        Map.put(closed, function, true)
      )
    end
  end

  defp compiled_functions(beam_file, module_context) do
    Enum.filter(
      beam_file.functions,
      &Map.has_key?(module_context.functions, {&1.name, &1.arity})
    )
  end

  defp mode(context, function) do
    if Context.async?(context, {context.module, function.name, function.arity}),
      do: :waiting,
      else: :plain
  end

  # Waiting mode calls the same functions, so the calls are those of plain mode.
  defp function_calls(function, module_context, exports, table) do
    {_js, context} = compile_function(function, module_context, exports, table, :plain)

    calls =
      context.calls
      |> MapSet.union(error_info_formatters(context))
      |> MapSet.union(spawn_targets(function, context))

    {{{function.name, function.arity}, calls}, context}
  rescue
    UnsupportedError -> {{{function.name, function.arity}, :unsupported}, module_context}
  end

  # erlang:error/3 calls the formatter its error_info option names when the error is formatted, so
  # a function calling it calls the formatters its literals name.
  defp error_info_formatters(context) do
    if MapSet.member?(context.calls, {:erlang, :error, 3}),
      do: context.error_info_formatters,
      else: MapSet.new()
  end

  # The function a spawn/3 call names runs in the new process.
  defp spawn_targets(function, context) do
    if MapSet.member?(context.calls, {:erlang, :spawn, 3}) do
      function.body
      |> SpawnTargets.list()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # The copy is compiled in waiting mode, after the plain function, whose constants it shares.
  defp compile_copy(function, context, exports, table) do
    case Context.copy_function(context, {function.name, function.arity}) do
      nil -> {[], context}
      copy -> compile_function(function, context, exports, table, :waiting, copy)
    end
  end

  # The table lookups of :unicode_util search a table instead of running their instructions, so
  # they call nothing. A copy is defined under its own JS name.
  defp compile_function(function, module_context, exports, table, mode, copy \\ nil) do
    function_context = Context.for_function(module_context, function, mode)
    key = {function.name, function.arity}

    {js_name, define} =
      case copy do
        nil -> {Map.fetch!(function_context.functions, key), "Function"}
        copy -> {copy, "FunctionCopy"}
      end

    {prefix_js, body_js, context} =
      case Map.fetch(function_context.tables, key) do
        {:ok, literal} ->
          {table_js, body_js} = UnicodeTables.function_js(key, literal, js_name)
          {table_js, body_js, function_context}

        :error ->
          {body_js, context} = compile_body(function, function_context, table)
          {[], body_js, context}
      end

    params = Enum.map_join(0..(function.arity - 1)//1, ", ", &"x#{&1}")
    exported? = MapSet.member?(exports, key)

    js = [
      prefix_js,
      "const ",
      js_name,
      " = Interpreter.defineErlang",
      define,
      "(",
      encode_atom(context.module),
      ", ",
      encode_atom(function.name),
      ", ",
      Integer.to_string(function.arity),
      if(mode == :waiting, do: ", async (", else: ", ("),
      params,
      ") => {\n",
      body_js,
      if(exported?, do: "});\n", else: "}, false);\n")
    ]

    {js, context}
  end

  defp compile_body(function, function_context, table) do
    body = fold_fun_tail_calls(function.body)

    {body_js, context} =
      Enum.map_reduce(body, function_context, &compile_instruction(&1, &2, table))

    loop? =
      context.jumps? or context.catch != nil or Enum.any?(body, &match?({:label, _label}, &1))

    {[declarations_js(context), if(loop?, do: loop_js(context, body_js), else: body_js)], context}
  end

  # erlc gives a fun call no tail form: it always allocates a frame around it, and follows a tail
  # fun call with deallocate and return. The BEAM loader turns those three into one tail call
  # (i_call_fun_last), which drops the caller's frame, so they become the pseudo-instruction
  # call_fun_last or call_fun2_last here. erlc emits the three adjacent, so a label between them
  # leaves them as they are.
  defp fold_fun_tail_calls([{:call_fun, arity}, {:deallocate, _n}, :return | rest]),
    do: [{:call_fun_last, arity} | fold_fun_tail_calls(rest)]

  defp fold_fun_tail_calls([{:call_fun2, tag, arity, fun}, {:deallocate, _n}, :return | rest]),
    do: [{:call_fun2_last, tag, arity, fun} | fold_fun_tail_calls(rest)]

  defp fold_fun_tail_calls([instruction | rest]), do: [instruction | fold_fun_tail_calls(rest)]

  defp fold_fun_tail_calls([]), do: []

  defp compile_instruction({:label, label}, context, _table), do: {"case #{label}:\n", context}

  defp compile_instruction({:line, [{:location, file, line}]}, context, _table),
    do: {[], %{context | location: {file, line}}}

  defp compile_instruction({:line, []}, context, _table), do: {[], %{context | location: nil}}

  defp compile_instruction(instruction, context, _table)
       when is_tuple(instruction) and elem(instruction, 0) in [:executable_line, :debug_line],
       do: {[], context}

  defp compile_instruction(instruction, context, table) do
    {js, context} = family!(instruction, context, table).encode(instruction, context)

    # An instruction with no JS, like allocate, leaves no blank line.
    if IO.iodata_length(js) == 0, do: {[], context}, else: {[js, "\n"], context}
  end

  defp family!(instruction, context, table) do
    keys = instruction_keys(instruction)

    case Enum.find_value(keys, &Map.get(table, &1)) do
      nil ->
        raise UnsupportedError,
          message:
            "the bytecode compiler can't compile the #{key_name(hd(keys))} instruction yet, " <>
              "in #{Exception.format_mfa(context.module, context.function, context.arity)}"

      family ->
        family
    end
  end

  # An atom second element names the test or BIF (nil is the [] operand, not a name).
  defp instruction_keys(opcode) when is_atom(opcode), do: [opcode]

  defp instruction_keys(instruction) do
    opcode = elem(instruction, 0)
    name = if tuple_size(instruction) > 1, do: elem(instruction, 1)

    if is_atom(name) and name != nil, do: [{opcode, name}, opcode], else: [opcode]
  end

  defp key_name({opcode, name}), do: "#{opcode} #{name}"

  defp key_name(opcode), do: Atom.to_string(opcode)

  defp constants_js(%Context{constant_order: []}), do: []

  defp constants_js(context) do
    constants =
      context.constant_order
      |> Enum.reverse()
      |> Enum.map_join(", ", fn term ->
        {name, js} = Map.fetch!(context.constants, term)
        "#{name} = #{js}"
      end)

    ["const ", constants, ";\n"]
  end

  defp record_js(record, module) do
    field_names =
      Enum.map_join(record.fields, ", ", fn {name, _default} -> Constant.encode(name) end)

    defaults = Enum.map_join(record.fields, ", ", fn {_name, default} -> default_js(default) end)

    [
      "Interpreter.defineNativeRecord(",
      encode_atom(module),
      ", ",
      encode_atom(record.name),
      ", ",
      to_string(record.exported?),
      ", [",
      field_names,
      "], [",
      defaults,
      "]);\n"
    ]
  end

  # Sorted by index, then name, so the output is stable. The module's MD5 is the lambdas' new_uniq:
  # every lambda was put there by a make_fun3, which interned the MD5, so its constant is already
  # in the constants block.
  defp lambdas_js(context) do
    new_uniq_js =
      case context.md5 do
        nil ->
          ""

        md5 ->
          {md5_js, _context} = Context.constant(context, md5)
          ", #{md5_js}"
      end

    context.lambdas
    |> Enum.sort_by(fn {{name, _arity, index, _old_uniq}, _js} -> {index, name} end)
    |> Enum.map(fn {{name, arity, index, old_uniq}, js} ->
      [
        "Interpreter.defineCompiledLambda(",
        encode_atom(context.module),
        ", ",
        encode_atom(name),
        ", #{arity}, #{index}, #{old_uniq}, ",
        js,
        new_uniq_js,
        ");\n"
      ]
    end)
  end

  defp default_js(:none), do: "undefined"

  defp default_js({:default, term}), do: Constant.encode(term)

  # Params aren't declared, x0 always is: a call writes it even in a function of arity 0.
  defp declarations_js(context) do
    registers =
      context.registers
      |> MapSet.put({:x, 0})
      |> Enum.reject(fn {kind, n} -> kind == :x and n < context.arity end)
      |> Enum.sort_by(fn {kind, n} -> {Enum.find_index(@register_kinds, &(&1 == kind)), n} end)
      |> Enum.map(fn {kind, n} -> "#{kind}#{n}" end)

    case registers ++ Enum.sort(context.locals) do
      [] -> []
      names -> ["let ", Enum.join(names, ", "), ";\n"]
    end
  end

  defp loop_js(context, body_js) do
    switch_js = ["switch (label) {\ncase #{context.entry}:\n", body_js, "}\n"]

    loop_js =
      if context.catch do
        ["body: for (;;) try {\n", switch_js, "} catch (error) {\n", context.catch, "\n}\n"]
      else
        ["body: for (;;) {\n", switch_js, "}\n"]
      end

    ["let label = #{context.entry};\n", loop_js]
  end

  defp encode_atom(atom) do
    atom
    |> Atom.to_string()
    |> Encoder.encode_as_string()
  end
end
