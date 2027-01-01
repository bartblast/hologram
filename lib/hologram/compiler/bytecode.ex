defmodule Hologram.Compiler.Bytecode do
  @moduledoc """
  Compiles a module's BEAM bytecode to JavaScript.

  The output is an IIFE that declares the module's name as `m` and the module's constants once,
  registers the module's native record definitions with `Interpreter.defineNativeRecord`, then
  registers every compiled function with `Interpreter.defineErlangFunction`, local functions with
  `isExported` false, which leaves them off the module proxy, as compiled code calls them by their JS
  names. A function of the copy set gets a waiting copy after it, registered with
  `Interpreter.defineErlangFunctionCopy`. Last, it registers each lambda the compiled functions make
  a fun of with `Interpreter.defineCompiledLambda`, so a fun restored from its saved form finds its
  code, and keeps the definition it returns as `l0`, `l1`, ..., which the functions make their funs
  from with `Type.compiledFunctionOf`. The functions read the definitions only when they are called,
  and nothing calls them while the IIFE runs. When the module's exported
  `'$handle_undefined_function'/2` is among the functions, an
  `Interpreter.defineUndefinedFunctionHandler` call follows with all the functions the module exports
  on the server, which tell a function the module doesn't have, which the handler answers for, from
  one that is only left out of the bundle. When the module's `module_info/0` or `module_info/1` is
  among the functions, the IIFE ends with an `Interpreter.defineModuleInfo` call that registers what
  they answer from (see "Module info"). Each function takes its arguments as the registers
  `x0`, `x1`, ... and declares every other register and local it uses at its top. Registers hold
  terms, and also binary match contexts and match positions, which aren't terms and never reach user
  code. A function without labels, jumps or a catch block is straight code. Any other function runs
  a labeled loop around a switch on `label`, one case per label, consecutive cases falling through
  like BEAM code, wrapped in `try` when it has a catch block. Around the loop of such a function,
  another `try` puts off the error reports (see `HologramBoxedError`). BEAM labels run through the
  whole module, but the output numbers each function's labels as if it were the module's first, from
  its entry label 2 on, so similar functions give the same text, which compresses better. The table
  lookups of `:unicode_util` aren't compiled from their code: each one is a call on the module's
  instance of the `StringUnicode` class, `unicode`, declared after the constants (see
  `Hologram.Compiler.Bytecode.UnicodeTables`).

  The output spells out what it uses from the runtime, like `Type.tupleGet(`, so it runs on its own. A
  build replaces those with short names that a bundle declares once, by a pass over the output's text.
  The pass needs strings to be only in double quotes, and no comments, template literals or regex
  literals (see `Hologram.Compiler.Bytecode.SharedNames`).

  ## Pausable functions

  A function of the pausable set runs as blocks of the scheduler loop (see
  `assets/js/erts/scheduler.mjs` for the rules blocks follow), so its calls live on its process's
  stack and it can stop in the middle. All its blocks are one JS function, `p(S, label)`, registered
  with `Interpreter.definePausableFunction`. It takes the process's stack and the label to start at,
  which is the function's first label when it's not given, so `p` is the function's entry block too.
  It runs the same loop and switch as a plain function. The output of a module with such a function
  starts with two more constants: `$`, the scheduler, and `X`, the register file that passes
  arguments and results between blocks. JS code, like a hand-written function, calls such a function
  like a plain one: the call runs its blocks to the end and returns the result, so it can't wait.

  With client stacktraces off, functions without a `try` or a `catch` that call each other in a cycle
  through local calls form a group (see `Hologram.Compiler.Bytecode.CallGroups`), and all their
  blocks are one JS function, `p(S, label)`, named after the first member, like `f3g`. Its switch has
  the cases of every member, with their labels numbered from 1 without gaps instead of the
  bytecode's numbers, since V8 runs a switch with cases far apart much slower. It declares the
  registers and locals of all the members. Each member is registered with an entry block of its own,
  which starts that JS function at the member's first label.

  A call to a function of the set, other than a tail call, is a split call: it ends the block, and
  the function goes on in another block after it. The block writes the args to `X`, pushes the y
  registers of the stack frame, then `p` and the label to go on at after the call, and returns the
  callee's entry block. The number of y registers comes from
  `Hologram.Compiler.Bytecode.FrameSizes`. A function without a `try` or a `catch` that calls
  itself, or another function of its group, pushes the same, then jumps to the callee's entry label
  instead, with the args already in their registers. With client stacktraces compiled in, a function
  that calls itself jumps only when its entry block is `p`, since the traced entry block gives the
  call a frame of its own. The case after the split call, its resume label, has a number above the
  other labels of the function, or of its group, and pops the y registers. A return writes the
  result to `X[0]` and returns what it pops from the stack, the caller's label, which makes the
  scheduler pop the caller's `p` and run it at that label. In a function that calls itself, and in
  every function of a group with a non-tail call between its functions, a return first checks
  whether the caller under the label is its own `p`, and then pops it and goes on at the label in
  place, with the result in `x0`. A tail call to a function of the set returns the callee's entry
  and pushes nothing. A tail call of a function to itself, or to another function of its group, is
  a jump to the callee's entry label, with the args already in their registers.

  A call to `erlang:yield/0` or `erlang:hibernate/3`, which the BEAM implements in C and which can
  pause the process, is a split call too, with the scheduler's own block `$.yield` or `$.hibernate`
  as the callee's entry. A tail call to one returns that block and keeps the caller's frame, as on
  the BEAM. A call to `Task.await/1`, which is ported by hand and waits for a JS promise, enters
  `$.awaitTask` the same way, but a tail call to it drops the caller's frame. So does a call to
  `String.replace/3`, `elixir_erl_pass:no_parens_remote/2`, `file:format_error/1`,
  `error_handler:undefined_function/3` or `error_handler:undefined_lambda/3`, which are ported by hand
  and call a function that can wait: it enters `$.replaceString`, `$.noParensRemote`,
  `$.formatFileError`, `$.undefinedFunction` or `$.undefinedLambda`. And so does a call to
  `IO.inspect/1,2,3`, `IO.warn/1,2` or `IO.warn_once/3`, which waits when the text goes to an output
  process of the app's own or the app's `String.Chars` code for the label or the message waits, and
  the last one also when its message function waits: it enters `$.inspect1`, `$.inspect2`,
  `$.inspect3`, `$.warn1`, `$.warn2` or `$.warnOnce`. A call to a hand port that waits for a promise
  (see `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`) is compiled like a call to a function of
  the set, with the entry block `Interpreter.defineWaitingPort` gives the port. A call to any other
  function is the same JS call as in a plain function.

  A fun call or an apply is a split call too, as whether its target can pause is known only at run
  time. Outside a function with a `try` or a `catch` (see below), it returns what `$.callFun`,
  `$.applyFun` or `$.apply` returns: the target's entry block, or, after the plain call of a
  target that can't pause, the label the function goes on at. A tail call of this kind returns
  what `$.callFunLast`, `$.applyFunLast` or `$.applyLast` returns.

  A receive with no matching message pushes the y registers and `p`, and returns
  `$.waitForMessage(label)` with the label of the case that goes back to the receive when a message
  arrives. A receive with a timeout returns `$.waitForMessage(label, timeout, timeoutLabel)`, with
  the label of the case to go on at when the timeout passes. It reads the timeout before it pushes
  anything, since a bad one raises.

  A function with a `try` or a `catch` also saves `handler`, the label of its innermost active
  handler, under the y registers. When it has a split call, `p` is marked with `catches`, so the
  scheduler gives it an error the callee raises as its third argument, `thrown`. The case after
  the split call then throws the error again inside the JS `try` around the switch, whose catch
  block goes to the handler, or throws the error on when none is active, as for an error of a
  plain call. A fun call or an apply in such a function pushes nothing before it knows the target
  can pause, since the catch block would find it still on the stack when a plain call raises. It
  asks the scheduler for the target's entry block first. With none, it makes the plain call in the
  same block and jumps over the code that pops what was saved, to a further case after it.

  ## Module info

  A module's info is what the server's `module_info/0,1` answer from (see
  `Hologram.Compiler.Bytecode.BeamFile`), apart from what's left out because a bundle is public:

    * `compile` has only the `version`, as for a module compiled with erlc's `deterministic` option,
      so neither the source path nor the compiler options get out,
    * `attributes` has no `external_resource`, which holds paths, and none of the attributes whose
      name starts with `__hologram_`, which are Hologram's own.

  In an Elixir module's attributes, the server-only defaults in entity structs, the options of
  server-only attributes and the values policy rules compare attributes with are hidden, as in its
  functions (see `Hologram.Compiler.Bytecode.ServerOnlyDefaults`).

  An attribute whose value can't be written as JS, like a reference, is left out too. The functions
  that the other attributes hold captures of count as called by `module_info/0,1`, so the client has
  them. For a module that's preloaded into the VM, like `:erlang`, the info is what the running VM
  gives, which can differ from its BEAM file's.

  The NIFs are the ones in the module's `-nifs` list, so there are none without one. The server lists
  the ones that the loaded C library defines, which can be fewer than the list, or some where there's
  no list, but the client has no such library.

  ## Instruction families

  The layout handles labels and line instructions itself, and first turns each tail fun call
  (call_fun or call_fun2 followed by deallocate and return) into the pseudo-instruction
  call_fun_last or call_fun2_last, as the BEAM loader does, and each is_tuple test followed by a
  test_arity test of the same term with the same fail label into the test is_tuple_of_size.
  `erlang:hibernate/0`, whose body only stands for an instruction of the BEAM, is compiled from a
  body that waits for a message instead. The layout sends every other instruction to the
  instruction family that claims its key: the opcode, or `{opcode, name}` for instructions like
  `{:test, :is_list, ...}` or `{:bif, :raise, ...}`, which is looked up first. A family module has
  `instructions/0`, returning the keys it claims, and
  `encode(instruction, context) :: {iodata, context}`, using the helpers of
  `Hologram.Compiler.Bytecode.Context`. The statements it returns must:

    1. use only declared names: registers and locals recorded through the context helpers,
       constants, local functions and the runtime globals,
    2. wrap any temporary declaration in its own `{ ... }` block, since all cases of a switch
       share one scope,
    3. jump only through `Context.jump/2`, or `Context.jump_statements/2` where several statements
       fit without braces, like in a clause of a JS switch (`continue body;` also works from inside
       the family's own loop), and write any other label with `Context.label_js/2`,
    4. never fall through after a jump or a return,
    5. write the current location (`context.location`) onto the function's frame with
       `Context.location_js/1` before a call or a raise, since frames are registered without a
       file or line, or with `Context.tail_call_js/1` before a tail call the BEAM drops the
       caller's frame on (a runtime function that checks the call first, like
       `Interpreter.callFunLast`, hides the frame itself). Both write the instruction's number
       among those on its line too (see `Context.put_site/2`), clear the file and line when the
       instruction has none, and write nothing when client stacktraces are off,
    6. never change a term in place: each constant is one JS object shared by every call, so
       neither compiled code nor the runtime functions it calls may mutate a term they get.
       The one exception is `set_tuple_element`, which changes the fresh tuple
       `erlang:setelement/3` just returned, as the BEAM does. A match context isn't a term:
       compiled code moves its position in place, as the BEAM does,
    7. record with `Context.put_call/2` each function the statements reach by its JS name or
       through a module proxy, each fun call and each native record definition they name by its
       module, since `list_calls/2` returns only what is recorded (`Context.constant/2` records
       what a constant holds). `list_calls/2` adds the formatter each error_info option names, in
       the function's constants or in a map its instructions build (see
       `Hologram.Compiler.Bytecode.ErrorInfoFormatters`), to the calls of a function that calls
       `erlang:error/3`, each function a call of one in `Hologram.Compiler.MFARunners` names and
       each one those run in turn (see `Hologram.Compiler.Bytecode.NamedTargets`), the
       `module_info/0,1` of a module whose info the function asks for in another way (see
       `Hologram.Compiler.Bytecode.ModuleInfoCalls`), what a function gives OTP to run (see
       `Hologram.Compiler.Bytecode.OtpTargets`), the error handlers it sets for its process (see
       `Hologram.Compiler.Bytecode.ErrorHandlers`), the function that starts each server the
       function names that the client starts on demand, like `kernel_sup` (see
       `Hologram.Compiler.Bytecode.OnDemandServers`), and the rules whose option code the function
       can need (see `Hologram.Compiler.Bytecode.OptionCalls`). An atom operand a family reads
       itself instead of through `Context.operand/2`, like a select_val value, goes through
       `Context.put_alias/2`, which records the Elixir module an Elixir-named module's code names
       by its alias atom,
    8. return a result with `Context.return_js/2`, as a function in pausable mode returns by
       writing it to `X[0]` and returning `S.pop()`, or, when its JS function calls itself, by
       going on in place when the caller is in the same JS function. `return` alone stands only
       before a call that always raises. When the `return` instruction follows statements that are
       only `x0 = <expression>;`, the output returns the expression itself, so what comes after
       `x0 = ` has to be one expression, with no comma outside brackets.
  """

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.CallGroups
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.ErrorHandlers
  alias Hologram.Compiler.Bytecode.ErrorInfoFormatters
  alias Hologram.Compiler.Bytecode.FrameSizes
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.Compiler.Bytecode.ModuleInfoCalls
  alias Hologram.Compiler.Bytecode.NamedTargets
  alias Hologram.Compiler.Bytecode.OnDemandServers
  alias Hologram.Compiler.Bytecode.OptionCalls
  alias Hologram.Compiler.Bytecode.OtpTargets
  alias Hologram.Compiler.Bytecode.UnicodeTables
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.PausableFunctions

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

  # The function the BEAM calls in place of one that its module doesn't export.
  @undefined_function_handler {:"$handle_undefined_function", 2}

  @doc """
  Returns the JS of the given module, encoding its instructions with the given families.

  Functions the BEAM implements in C (BIFs, whose BEAM code is a stub) are left out: they stay
  hand-written. The module's records are always registered. Options:

    * `:functions` - the functions to compile, along with every local function they call or make
      a fun of, directly or through each other (default: all). Functions the module doesn't
      define are ignored.
    * `:skip` - functions to leave out, like the hand-ported ones, even when they are in
      `:functions` or compiled code calls them, which it then does through the module proxy
      (default: none). They have no compiled version anywhere, so none can be in the pausable set.
    * `:external` - functions another bundle has the compiled versions of (default: none). They are
      left out and called like the ones in `:skip`, but they may be in the pausable set: a pausable
      function then enters the version the other bundle has through the module proxy.
    * `:async_mfas` - the build's async set, the functions that wait for what they call (default:
      none). A function of the module in it is compiled in waiting mode as its only version: an
      async JS function that awaits the functions of the set it calls, the waiting versions of
      other functions (see `Hologram.Compiler.JsCode.encode_waiting_remote_call/4`), funs and
      apply. Outside waiting mode, apply raises when the function it calls returns a promise.
    * `:copy_mfas` - the functions the bundle holds a waiting version of besides their plain one,
      from the build's copy set (default: none). Each function of the output in it and not in the
      async set gets a waiting copy, an async JS function named wN after its plain function fN,
      compiled in waiting mode. Waiting code calls a local function's copy when it has one, and a
      fun it makes of a local function carries the function's copy, or its waiting version looked
      up at run time when the function is left out of the output.
    * `:pausable_mfas` - the build's pausable set, the functions that run as blocks of the
      scheduler loop, and the private ones whose calls by their module's name can pause (default:
      none, see `Hologram.Compiler.PausableFunctions`). A function of the module in it is compiled
      in pausable mode (see "Pausable functions" in the module docs), with its waiting copy when
      it's in the copy set too.
    * `:drops_frames?` - whether a pausable function takes its frame off the process's stack also
      before a tail call of a function that can't pause (default: `false`). The code of a module
      loaded at run time needs it, so that the client can tell which processes run the module (see
      `assets/js/erts/code_table.mjs`). Every function of the module that this call compiles must
      be in `:pausable_mfas` then, since a process isn't found while it runs a plain function that
      was tail-called or that it started with.
    * `:server_only_mfas` - the functions that only the server can run (default: the ones of
      `Hologram.Compiler.CallGraph.server_only_mfas/0`). A call to one raises an error that names
      the function and its caller. One that the module itself defines must be in `:skip` too, or
      the module's own calls run its compiled version.
    * `:waiting_ports` - the hand ports that wait for a promise (default: the ones of
      `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`). A pausable function enters one as a block
      of the scheduler loop. One that the module itself defines must be in `:skip` too, like any
      hand port.
    * `:stacktraces?` - whether client stacktraces are on (default: `true`). When they are off,
      the output holds no source file or line, and no statement that sets a frame's location.

  Raises `Hologram.Compiler.Bytecode.UnsupportedError` for an instruction or a literal it can't
  compile yet in a function it compiles, and `ArgumentError` when two families claim one key, or
  when a function of the module in the pausable set is in the async set or in `:skip` too, is a BIF,
  or is a table lookup of `:unicode_util`.
  """
  @spec compile(BeamFile.t(), [module],
          functions: MapSet.t({atom, arity}),
          skip: MapSet.t({atom, arity}),
          external: MapSet.t({atom, arity}),
          async_mfas: MapSet.t(mfa),
          copy_mfas: MapSet.t(mfa),
          pausable_mfas: MapSet.t(PausableFunctions.pausable()),
          drops_frames?: boolean,
          server_only_mfas: MapSet.t(mfa),
          waiting_ports: MapSet.t(mfa),
          stacktraces?: boolean
        ) :: String.t()
  def compile(%BeamFile{} = beam_file, families \\ families(), opts \\ []) do
    table = build_table(families)

    module_context =
      beam_file
      |> new_context(opts)
      |> check_pausable_functions!(beam_file, opts[:skip] || MapSet.new())
      |> drop_functions(opts[:skip])
      |> drop_functions(opts[:external])
      |> keep_needed_functions(opts[:functions], beam_file, table)

    {functions_js, context} =
      beam_file
      |> compiled_functions(module_context)
      |> units(module_context)
      |> Enum.map_reduce(module_context, &compile_unit(&1, &2, beam_file.exports, table))

    IO.iodata_to_binary([
      "(() => {\n",
      module_name_js(context, beam_file.records),
      scheduler_js(context),
      constants_js(context),
      unicode_js(context),
      Enum.map(beam_file.records, &record_js/1),
      functions_js,
      lambdas_js(context),
      undefined_function_handler_js(context, beam_file.exports),
      module_info_js(context, beam_file.info),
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
  calls one that runs the function its args name, like a spawn or a `hibernate/3` (see
  `Hologram.Compiler.MFARunners`), with the module, the function and the args list written out also
  calls each function it names, and each one those run in turn, when the instructions show it (see
  `Hologram.Compiler.Bytecode.NamedTargets`), and one that calls `erlang:error/3` the formatters its
  error_info options name, as literals or in maps built at runtime whose instructions show the
  formatter (see `Hologram.Compiler.Bytecode.ErrorInfoFormatters`). A function that asks for a
  module's info with `erlang:get_module_info/1,2` or `__info__/1` also calls the module's
  `module_info/0` or `module_info/1`, which brings the info into the bundle (see
  `Hologram.Compiler.Bytecode.ModuleInfoCalls`). `module_info/0,1` themselves also call the functions
  that the attributes they give on the client hold captures of, and `:re.import/1` when one holds a
  regex with the `E` modifier. A function that can need the
  code only some option values need has a sign of it among its calls (see
  `Hologram.Compiler.Bytecode.OptionCalls`). With pausable execution on, a function that names a
  server the client starts on demand, like `kernel_sup`, also calls the function that starts it (see
  `Hologram.Compiler.Bytecode.OnDemandServers`), and one that starts a server, makes a running one
  switch to another module, hands `:sys` a system message or holds child specs also calls what OTP
  then runs, when the instructions show it (see `Hologram.Compiler.Bytecode.OtpTargets`). One that
  sets the error handler of its process has a sign of the module among its calls, when the
  instructions show the module (see `Hologram.Compiler.Bytecode.ErrorHandlers`).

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

    option_signs = OptionCalls.list(beam_file.functions, beam_file.module)
    attribute_calls = attribute_calls(beam_file)

    Map.new(calls, fn
      {function, :unsupported} ->
        {function, :unsupported}

      {function, calls} ->
        added = Map.get(option_signs, function, []) ++ Map.get(attribute_calls, function, [])
        {function, Enum.into(added, calls)}
    end)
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
        Keyword.get(opts, :copy_mfas, MapSet.new()),
        Keyword.get(opts, :pausable_mfas, MapSet.new()),
        Keyword.get(opts, :server_only_mfas, MapSet.new(CallGraph.server_only_mfas())),
        Keyword.get(opts, :waiting_ports, MapSet.new(CallGraph.waiting_ported_mfas()))
      )

    %{
      context
      | drops_frames?: Keyword.get(opts, :drops_frames?, false),
        stacktraces?: Keyword.get(opts, :stacktraces?, true),
        unicode_lookups: UnicodeTables.lookups(beam_file)
    }
  end

  defp drop_functions(module_context, nil), do: module_context

  defp drop_functions(module_context, dropped) do
    %{module_context | functions: Map.drop(module_context.functions, MapSet.to_list(dropped))}
  end

  # Callers read the same sets and enter or call a function by them, so compiling one of these in
  # another mode, or skipping it, would break its callers. Checked for every function of the module,
  # BIFs included, since one left out of the output can still have callers. An external function is
  # fine, since the bundle that has it compiles it by the same sets.
  defp check_pausable_functions!(%Context{module: module} = module_context, beam_file, skip) do
    for %{name: name, arity: arity} <- beam_file.functions,
        Context.pausable?(module_context, {module, name, arity}),
        problem = pausable_problem(module_context, {name, arity}, skip) do
      raise ArgumentError, "#{Exception.format_mfa(module, name, arity)} is in #{problem}"
    end

    module_context
  end

  # Why the function can't be in the pausable set, or nil when it can. The build skips BIFs too, so
  # they're checked before the skipped functions.
  defp pausable_problem(%Context{module: module} = context, {name, arity} = function, skip) do
    cond do
      Context.async?(context, {module, name, arity}) ->
        "both the pausable set and the async set"

      MapSet.member?(context.unicode_lookups, function) ->
        "the pausable set, but it's a Unicode table lookup, which can't pause"

      :erlang.is_builtin(module, name, arity) ->
        "the pausable set, but it's a BIF, so it has no pausable version"

      MapSet.member?(skip, function) ->
        "the pausable set, but it's skipped, so it has no pausable version"

      true ->
        nil
    end
  end

  # The functions of the output that are compiled in pausable mode.
  defp pausable_functions(context) do
    for {{name, arity} = function, _js_name} <- context.functions,
        Context.pausable?(context, {context.module, name, arity}),
        do: function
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
    mfa = {context.module, function.name, function.arity}

    cond do
      Context.async?(context, mfa) -> :waiting
      Context.pausable?(context, mfa) -> :pausable
      true -> :plain
    end
  end

  # Waiting mode calls the same functions, so the calls are those of plain mode.
  defp function_calls(function, module_context, exports, table) do
    {_js, context} = compile_function(function, module_context, exports, table, :plain)

    named_calls = MapSet.union(context.calls, named_targets(function, context))

    calls =
      named_calls
      |> MapSet.union(error_info_formatters(function, context))
      |> MapSet.union(module_info_calls(function, named_calls))
      |> MapSet.union(server_starters(function))
      |> MapSet.union(otp_targets(function))
      |> MapSet.union(error_handlers(function, context))

    {{{function.name, function.arity}, calls}, context}
  rescue
    UnsupportedError -> {{{function.name, function.arity}, :unsupported}, module_context}
  end

  # erlang:error/3 calls the formatter its error_info option names when the error is formatted, so
  # a function calling it calls the formatters its literals and the maps it builds name.
  defp error_info_formatters(function, context) do
    if MapSet.member?(context.calls, {:erlang, :error, 3}) do
      function.body
      |> ErrorInfoFormatters.list(context.module)
      |> Enum.into(context.error_info_formatters)
    else
      MapSet.new()
    end
  end

  # What module_info/0,1 call because of the attributes in the module's info on the client: the
  # functions they hold captures of, with the signs of their options, and the import of the regexes in
  # them. A module or a {module, function, args} tuple in an attribute doesn't mean that code calls it.
  defp attribute_calls(%BeamFile{info: nil}), do: %{}

  defp attribute_calls(%BeamFile{info: info, module: module}) do
    calls =
      info
      |> client_attributes()
      |> ModuleInfoCalls.list_term_calls()

    Map.new([0, 1], fn arity ->
      signs = OptionCalls.list_fun_signs(calls, {module, :module_info, arity})
      {{:module_info, arity}, calls ++ signs}
    end)
  end

  # The module_info/0,1 of the modules whose info this function asks for in another way, which bring
  # the info into the bundle. The calls are the ones it makes and names.
  defp module_info_calls(function, calls) do
    if Enum.any?(calls, &ModuleInfoCalls.module_info_call?/1) do
      function
      |> ModuleInfoCalls.list()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # The functions this function names in its calls of the ones in Hologram.Compiler.MFARunners, which
  # run them, and the ones those run in turn.
  defp named_targets(function, context) do
    if Enum.any?(NamedTargets.naming_mfas(), &MapSet.member?(context.calls, &1)) do
      function.body
      |> NamedTargets.list()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # Without pausable execution there's no scheduler to start the servers.
  defp server_starters(function) do
    if Hologram.pausable_execution?() do
      function.body
      |> OnDemandServers.starters()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # Without pausable execution no server can run.
  defp otp_targets(function) do
    if Hologram.pausable_execution?() do
      function.body
      |> OtpTargets.list()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # Without pausable execution there's no process that could have an error handler.
  defp error_handlers(function, context) do
    if Hologram.pausable_execution?() and
         MapSet.member?(context.calls, ErrorHandlers.setter()) do
      function.body
      |> ErrorHandlers.list()
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  # The functions in the order they are compiled, as lists: the members of a group, at the place of
  # its first member, or one function that's in no group.
  defp units(functions, context) do
    infos = Map.new(functions, &{{&1.name, &1.arity}, &1})
    groups = for group <- groups(functions, context), key <- group, into: %{}, do: {key, group}

    Enum.flat_map(functions, fn function ->
      key = {function.name, function.arity}

      case groups do
        %{^key => [^key | _rest] = group} -> [Enum.map(group, &Map.fetch!(infos, &1))]
        %{^key => _group} -> []
        _no_group -> [[function]]
      end
    end)
  end

  # The groups of functions compiled into one JS function each. With client stacktraces compiled in
  # there are none, since each call then enters the callee through its traced entry block, which
  # gives the call a frame of its own. A function with a try or a catch needs a JS try around its
  # code and the thrown parameter, so it stays on its own.
  defp groups(_functions, %Context{stacktraces?: true}), do: []

  defp groups(functions, context) do
    functions
    |> Enum.filter(&(mode(context, &1) == :pausable and not Context.catches?(&1)))
    |> CallGroups.list(context.module)
  end

  defp compile_unit(functions, module_context, exports, table) do
    {js, context} =
      case functions do
        [function] ->
          mode = mode(module_context, function)
          compile_function(function, module_context, exports, table, mode)

        members ->
          compile_group(members, module_context, exports, table)
      end

    {copies_js, new_context} =
      Enum.map_reduce(functions, context, &compile_copy(&1, &2, exports, table))

    {[js, copies_js], new_context}
  end

  # The members' cases go into one switch, with their labels numbered without gaps. The labels the
  # compiler adds start above all of them and count on from member to member.
  defp compile_group(functions, module_context, exports, table) do
    members = CallGroups.number_labels(functions)

    last_label =
      members
      |> Enum.map(&Context.for_function(module_context, &1, :pausable).last_label)
      |> Enum.max()

    start_context = %{module_context | last_label: last_label}

    {compiled, context} =
      Enum.map_reduce(members, start_context, fn member, %{last_label: last_label} = context ->
        member_context =
          context
          |> Context.for_function(member, :pausable)
          |> Context.in_group(members, last_label)

        {code_js, new_context} = compile_instructions(member, member_context, table)

        {{["case #{member.entry}:\n", code_js], new_context.registers, new_context.locals},
         new_context}
      end)

    {cases_js, registers, locals} = merge_members(compiled)

    max_arity =
      members
      |> Enum.map(& &1.arity)
      |> Enum.max()

    [first | _rest] = members
    group_name = "#{Map.fetch!(context.functions, {first.name, first.arity})}g"

    js = [
      "const #{group_name} = function p(S, label) {\n",
      pausable_declarations_js(max_arity, registers, locals),
      "body: for (;;) {\nswitch (label) {\n",
      cases_js,
      "}\n}\n};\n",
      Enum.map(members, &member_js(&1, context, group_name, exports))
    ]

    {js, context}
  end

  # The code of the group's members together, and the registers and locals any of them uses.
  defp merge_members(compiled) do
    Enum.reduce(compiled, {[], MapSet.new(), MapSet.new()}, fn {js, registers, locals},
                                                               {all_js, all_registers, all_locals} ->
      {[all_js, js], MapSet.union(all_registers, registers), MapSet.union(all_locals, locals)}
    end)
  end

  # The entry block of a group's member starts the group's JS function at the member's first label.
  defp member_js(member, context, group_name, exports) do
    key = {member.name, member.arity}

    [
      "const ",
      Map.fetch!(context.functions, key),
      " = Interpreter.definePausableFunction(m, ",
      encode_atom(member.name),
      ", #{member.arity}, (S) => #{group_name}(S, #{member.entry})",
      if(MapSet.member?(exports, key), do: ");\n", else: ", false);\n")
    ]
  end

  # The copy is compiled in waiting mode, after the plain function, whose constants it shares.
  defp compile_copy(function, context, exports, table) do
    case Context.copy_function(context, {function.name, function.arity}) do
      nil -> {[], context}
      copy -> compile_function(function, context, exports, table, :waiting, copy)
    end
  end

  # The table lookups of :unicode_util call a JS class instead of running their instructions, so
  # they call no function. A copy is defined under its own JS name.
  defp compile_function(function, module_context, exports, table, mode, copy \\ nil) do
    function = replace_hibernate_body(function, module_context.module)
    function_context = Context.for_function(module_context, function, mode)
    key = {function.name, function.arity}

    {js_name, define} =
      case copy do
        nil -> {Map.fetch!(function_context.functions, key), "Function"}
        copy -> {copy, "FunctionCopy"}
      end

    {body_js, context} =
      if MapSet.member?(function_context.unicode_lookups, key),
        do: {UnicodeTables.function_js(key), function_context},
        else: compile_body(function, function_context, table)

    exported? = MapSet.member?(exports, key)

    js =
      if mode == :pausable,
        do: pausable_function_js(function, context, js_name, body_js, exported?),
        else: direct_function_js(context, js_name, define, body_js, exported?)

    {js, context}
  end

  defp direct_function_js(context, js_name, define, body_js, exported?) do
    params = Enum.map_join(0..(context.arity - 1)//1, ", ", &"x#{&1}")

    [
      "const ",
      js_name,
      " = Interpreter.defineErlang",
      define,
      "(m, ",
      encode_atom(context.function),
      ", ",
      Integer.to_string(context.arity),
      if(context.mode == :waiting, do: ", async (", else: ", ("),
      params,
      ") => {\n",
      body_js,
      if(exported?, do: "});\n", else: "}, false);\n")
    ]
  end

  # The scheduler calls the JS function with the process's stack to enter the function, with a label
  # too to go on after a split call or a wait, and, when the function catches errors, with the error
  # its callee raised.
  defp pausable_function_js(function, context, js_name, body_js, exported?) do
    catches? = context.catches? and context.resume_labels != []
    entry_label = Context.label_js(context, context.entry)

    params =
      cond do
        catches? -> "S, label = #{entry_label}, thrown"
        loop?(function, context) -> "S, label = #{entry_label}"
        true -> "S"
      end

    optional_args_js =
      cond do
        catches? -> ", #{exported?}, true"
        exported? -> ""
        true -> ", false"
      end

    [
      "const ",
      js_name,
      " = Interpreter.definePausableFunction(m, ",
      encode_atom(context.function),
      ", ",
      Integer.to_string(context.arity),
      ", function p(",
      params,
      ") {\n",
      body_js,
      "}",
      optional_args_js,
      ");\n"
    ]
  end

  defp compile_body(function, function_context, table) do
    {body_js, context} = compile_instructions(function, function_context, table)
    code_js = if loop?(function, context), do: loop_js(context, body_js), else: body_js

    {[declarations_js(context), code_js], context}
  end

  defp compile_instructions(function, function_context, table) do
    {reversed_body_js, context} =
      function.body
      |> fold_instructions()
      |> with_frame_sizes(function_context)
      |> Enum.reduce({[], function_context}, fn {instruction, frame_size}, {body_js, context} ->
        {js, new_context} =
          compile_instruction(instruction, %{context | frame_size: frame_size}, table)

        {put_js(body_js, instruction, js, new_context), new_context}
      end)

    {Enum.reverse(reversed_body_js), context}
  end

  # Puts an instruction's JS before the JS of the instructions that precede it. An instruction with
  # no JS, like deallocate or line, leaves nothing, so it can stand between an x0 = <expression>;
  # and the return that takes the expression. A label always has JS, so a return that code can jump
  # to keeps reading x0. Pausable code returns through X[0] and keeps x0 too.
  defp put_js(body_js, _instruction, [], _context), do: body_js

  defp put_js([previous_js | rest] = body_js, :return, js, %Context{mode: mode} = context)
       when mode != :pausable do
    case x0_value(previous_js) do
      nil -> [js | body_js]
      value_js -> [[Context.return_js(context, value_js), "\n"] | rest]
    end
  end

  defp put_js(body_js, _instruction, js, _context), do: [js | body_js]

  # The expression an instruction's JS sets x0 to, or nil when the JS isn't that one statement alone.
  # A semicolon in a string counts as the end of a statement too, which only leaves the code as it
  # is.
  defp x0_value(js) do
    case Regex.run(~r/\Ax0 = ([^;\n]+);\n\z/, IO.iodata_to_binary(js)) do
      [_js, value_js] -> value_js
      nil -> nil
    end
  end

  # Whether the function's code is in the loop and switch over labels.
  defp loop?(function, context) do
    context.jumps? or context.catch != nil or context.resume_labels != [] or
      Enum.any?(function.body, &match?({:label, _label}, &1))
  end

  # Only split calls and waits need the sizes, and only pausable mode has them.
  defp with_frame_sizes(body, %Context{mode: :pausable}),
    do: Enum.zip(body, FrameSizes.list(body))

  defp with_frame_sizes(body, _context), do: Enum.map(body, &{&1, nil})

  # erlc gives a fun call no tail form: it always allocates a frame around it, and follows a tail
  # fun call with deallocate and return. The BEAM loader turns those three into one tail call
  # (i_call_fun_last), which drops the caller's frame, so they become the pseudo-instruction
  # call_fun_last or call_fun2_last here. erlc emits the three adjacent, so a label between them
  # leaves them as they are.
  defp fold_instructions([{:call_fun, arity}, {:deallocate, _n}, :return | rest]),
    do: [{:call_fun_last, arity} | fold_instructions(rest)]

  defp fold_instructions([{:call_fun2, tag, arity, fun}, {:deallocate, _n}, :return | rest]),
    do: [{:call_fun2_last, tag, arity, fun} | fold_instructions(rest)]

  # erlc tests the size of a tuple right after testing that the term is one. With one operand and one
  # fail label, the two become the pseudo-instruction is_tuple_of_size. An operand can have a type
  # in one test and not in the other.
  defp fold_instructions([
         {:test, :is_tuple, fail, [term]} = is_tuple,
         {:test, :test_arity, other_fail, [tuple, size]} = test_arity | rest
       ]) do
    if fail == other_fail and untyped(term) == untyped(tuple),
      do: [{:test, :is_tuple_of_size, fail, [term, size]} | fold_instructions(rest)],
      else: [is_tuple, test_arity | fold_instructions(rest)]
  end

  defp fold_instructions([instruction | rest]), do: [instruction | fold_instructions(rest)]

  defp fold_instructions([]), do: []

  defp untyped({:tr, register, _type}), do: register

  defp untyped(operand), do: operand

  # In the BEAM file erlang:hibernate/0 only calls itself. The BEAM loader turns each call of it into
  # an instruction that puts the process to sleep until its mailbox has a message. So it's compiled
  # from a receive loop here, which returns ok once there's a message and leaves it in the mailbox,
  # with the receive cursor still at it, for the next receive. It isn't a BIF for is_builtin/3, so
  # it's not left out like the other functions of erlang whose body calls themselves.
  defp replace_hibernate_body(%{name: :hibernate, arity: 0} = function, :erlang) do
    wait = max(function.entry, function.fail) + 1

    body = [
      {:loop_rec, {:f, wait}, {:x, 0}},
      {:move, {:atom, :ok}, {:x, 0}},
      :return,
      {:label, wait},
      {:wait, {:f, function.entry}}
    ]

    %{function | body: body}
  end

  defp replace_hibernate_body(function, _module), do: function

  defp compile_instruction({:label, label}, context, _table),
    do: {"case #{Context.label_js(context, label)}:\n", context}

  defp compile_instruction({:line, [{:location, file, line}]}, context, _table),
    do: {[], %{context | location: {file, line}}}

  defp compile_instruction({:line, []}, context, _table), do: {[], %{context | location: nil}}

  defp compile_instruction(instruction, context, _table)
       when is_tuple(instruction) and elem(instruction, 0) in [:executable_line, :debug_line],
       do: {[], context}

  defp compile_instruction(instruction, context, table) do
    family = family!(instruction, context, table)
    {js, context} = family.encode(instruction, Context.put_site(context, instruction))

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

  # The module's atom text, which every function and record definition takes, and which the code of
  # the functions names too. A module with neither has no use for it.
  defp module_name_js(%Context{functions: functions}, []) when functions == %{}, do: []

  defp module_name_js(context, _records), do: ["const m = ", encode_atom(context.module), ";\n"]

  # The scheduler never replaces the register file, so it's read once.
  defp scheduler_js(context) do
    if pausable_functions(context) == [],
      do: [],
      else: "const $ = Interpreter.scheduler(), X = $.state.x;\n"
  end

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

  # The module's functions are the ones in the output here, so the instance gets only the data they
  # need.
  defp unicode_js(context) do
    context.functions
    |> Map.keys()
    |> Enum.filter(&MapSet.member?(context.unicode_lookups, &1))
    |> UnicodeTables.instance_js(Map.has_key?(context.functions, {:lookup, 1}))
  end

  defp record_js(record) do
    field_names =
      Enum.map_join(record.fields, ", ", fn {name, _default} -> Constant.encode(name) end)

    defaults = Enum.map_join(record.fields, ", ", fn {_name, default} -> default_js(default) end)

    [
      "Interpreter.defineNativeRecord(m, ",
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

  # Sorted by index, then name, so the output is stable. Every lambda was put there by a make_fun3,
  # which interned the lambda's new uniq, so its constant is already in the constants block.
  defp lambdas_js(context) do
    context.lambdas
    |> Enum.sort_by(fn {{name, _arity, index, _old_uniq}, _lambda} -> {index, name} end)
    |> Enum.map(fn {{name, arity, index, old_uniq}, {js_name, js}} ->
      [
        "const ",
        js_name,
        " = Interpreter.defineCompiledLambda(m, ",
        encode_atom(name),
        ", #{arity}, #{index}, #{old_uniq}, ",
        js,
        new_uniq_js(context, {name, arity}),
        ");\n"
      ]
    end)
  end

  # The new uniq arg of a lambda's definition, with the comma before it.
  defp new_uniq_js(context, lambda) do
    case Context.new_uniq(context, lambda) do
      nil ->
        ""

      new_uniq ->
        {js, _context} = Context.constant(context, new_uniq)
        ", #{js}"
    end
  end

  # The BEAM calls the handler only when the module exports it. The exports are sorted because the order
  # of a set of atoms depends on the VM.
  defp undefined_function_handler_js(context, exports) do
    if Map.has_key?(context.functions, @undefined_function_handler) and
         MapSet.member?(exports, @undefined_function_handler) do
      exports_js =
        exports
        |> Enum.sort()
        |> Enum.map_join(", ", fn {name, arity} -> JsCode.encode_as_string("#{name}/#{arity}") end)

      ["Interpreter.defineUndefinedFunctionHandler(m, [", exports_js, "]);\n"]
    else
      []
    end
  end

  defp module_info_js(_context, nil), do: []

  defp module_info_js(context, info) do
    if Map.has_key?(context.functions, {:module_info, 0}) or
         Map.has_key?(context.functions, {:module_info, 1}),
       do: define_module_info_js(info),
       else: []
  end

  # The functions come with 1 or 0 for exported, so the exports aren't written twice. The terms are
  # in a function, so nothing is built until the info is asked for.
  defp define_module_info_js(info) do
    functions_js =
      Enum.map_join(info.functions, ", ", fn {name, arity} = function ->
        exported = if function in info.exports, do: 1, else: 0
        "#{encode_atom(name)}, #{arity}, #{exported}"
      end)

    nifs_js =
      Enum.map_join(info.nifs, ", ", fn {name, arity} -> "#{encode_atom(name)}, #{arity}" end)

    terms_js =
      info
      |> module_info_terms()
      |> Enum.map_join(", ", &Constant.encode/1)

    [
      "Interpreter.defineModuleInfo(m, [",
      functions_js,
      "], [",
      nifs_js,
      "], () => [",
      terms_js,
      "]);\n"
    ]
  end

  # The attributes, the compile info and the MD5 as the client gives them (see "Module info" in the
  # module docs).
  defp module_info_terms(info) do
    [client_attributes(info), Keyword.take(info.compile, [:version]), info.md5]
  end

  defp client_attributes(info) do
    Enum.filter(info.attributes, fn {name, _value} = attribute ->
      public_attribute?(name) and encodable?(attribute)
    end)
  end

  defp public_attribute?(:external_resource), do: false

  defp public_attribute?(name) do
    not (name
         |> Atom.to_string()
         |> String.starts_with?("__hologram_"))
  end

  defp encodable?(term) do
    Constant.encode(term)
    true
  rescue
    UnsupportedError -> false
  end

  defp default_js(:none), do: "undefined"

  defp default_js({:default, term}), do: Constant.encode(term)

  defp declarations_js(%Context{mode: :pausable} = context),
    do: pausable_declarations_js(context.arity, context.registers, context.locals)

  # Params aren't declared, x0 always is: a call writes it even in a function of arity 0.
  defp declarations_js(context) do
    registers =
      context.registers
      |> MapSet.put({:x, 0})
      |> Enum.reject(fn {kind, n} -> kind == :x and n < context.arity end)
      |> register_names()

    case registers ++ Enum.sort(context.locals) do
      [] -> []
      names -> ["let ", Enum.join(names, ", "), ";\n"]
    end
  end

  # The blocks of a pausable function read the args, or the result of a call in x0, from the register
  # file. All the args are read, as the raise of a function_clause names them without recording them.
  # The blocks of a group read as many as the member with the highest arity has.
  defp pausable_declarations_js(arity, registers, locals) do
    read_count = max(arity, 1)
    read = for n <- 0..(read_count - 1), do: "x#{n} = X[#{n}]"

    others =
      registers
      |> Enum.reject(fn {kind, n} -> kind == :x and n < read_count end)
      |> register_names()

    names = Enum.join(read ++ others ++ Enum.sort(locals), ", ")
    "let #{names};\n"
  end

  defp register_names(registers) do
    registers
    |> Enum.sort_by(fn {kind, n} -> {Enum.find_index(@register_kinds, &(&1 == kind)), n} end)
    |> Enum.map(fn {kind, n} -> "#{kind}#{n}" end)
  end

  defp loop_js(context, body_js) do
    entry_label = Context.label_js(context, context.entry)
    switch_js = ["switch (label) {\ncase #{entry_label}:\n", body_js, "}\n"]

    loop_js =
      if context.catch do
        defer_reports(context, [
          "body: for (;;) try {\n",
          switch_js,
          "} catch (error) {\n",
          context.catch,
          "\n}\n"
        ])
      else
        ["body: for (;;) {\n", switch_js, "}\n"]
      end

    # In pausable mode the label to start at is a param.
    if context.mode == :pausable,
      do: loop_js,
      else: ["let label = #{entry_label};\n", loop_js]
  end

  # Runs the loop of a function that catches errors with the deferring flag of HologramBoxedError on,
  # so an error the function catches doesn't build its report, and one that leaves it does, unless a
  # catcher further up has the flag on too. The flag is written directly in the finally block, since a
  # call there could overflow the JS stack and leave it on. In pausable mode the scheduler turns the
  # flag on around the blocks, and in waiting mode it stays off, as it must never be on across an
  # await.
  defp defer_reports(%Context{mode: :plain}, loop_js) do
    [
      "const previous = HologramBoxedError.deferring;\n",
      "HologramBoxedError.deferring = true;\n",
      "try {\n",
      loop_js,
      "} catch (error) {\n",
      "throw HologramBoxedError.settle(error, previous);\n",
      "} finally {\n",
      "HologramBoxedError.deferring = previous;\n",
      "}\n"
    ]
  end

  defp defer_reports(_context, loop_js), do: loop_js

  defp encode_atom(atom) do
    atom
    |> Atom.to_string()
    |> JsCode.encode_as_string()
  end
end
