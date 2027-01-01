defmodule Hologram.Compiler.Bytecode.Context do
  @moduledoc false

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Constant
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.FrameSizes
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.FixedOptions
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.NativeRecord

  # The state the instruction families get while one function of a module is compiled. functions,
  # md5, lambda_md5s, async_mfas, copy_mfas, pausable_mfas, server_only_mfas, waiting_ports,
  # stacktraces?, the constants and lambdas are module-wide; the other fields belong to the current
  # function. md5 is the module's MD5 (see BeamFile.read/1), or nil, and lambda_md5s holds the new
  # uniqs of the lambdas that have another one (see BeamFile). async_mfas holds the functions of the
  # build that wait for what they call (the async set), which are compiled as async JS functions.
  # copy_mfas holds the functions the bundle has a waiting copy of besides their plain version (from
  # the copy set). pausable_mfas holds the functions of the build that run as blocks of the scheduler
  # loop (the pausable set). server_only_mfas holds the functions no bundle has, since only the server
  # can run them, and a call to one raises an error that says so. waiting_ports holds the hand ports
  # that wait for a promise, which pausable code enters as blocks. mode is :waiting for the code of
  # a function of the async set or of a waiting copy, which awaits what may wait, :pausable for the
  # code of a function of the pausable set, and :plain otherwise. In pausable mode, frame_size is
  # the number of y registers the stack frame has at the current instruction (see
  # Hologram.Compiler.Bytecode.FrameSizes), and resume_labels holds the labels the function goes on
  # at after its split calls, newest first. catches? says whether the function has a try or a catch
  # anywhere, which its split calls and waits have to know before the code reaches it. self_calls?
  # says whether the JS function that holds the function's code calls itself in a non-tail call:
  # for a function compiled in pausable mode without a try or a catch, whether it calls itself, and
  # in a group, whether any member calls a member. Such a call pushes the frame and jumps to the
  # callee's entry, and the returns in that JS function go on in place when the caller on the stack
  # is in it too. group maps the functions that share the current function's JS function (see
  # Hologram.Compiler.Bytecode.CallGroups), itself included, to their entry labels, and is empty
  # when the function has a JS function of its own. functions maps each compiled function to its JS
  # name. constants maps each interned term to its JS name and encoding, and constant_order lists
  # the terms newest first. lambdas maps each lambda the compiled functions make a fun of to the JS
  # name of its definition and the JS that gives its function. location is the {file, line} of the
  # last line instruction, or nil, and head_location the line of the function head (its func_info),
  # or nil. site is the number of the current instruction among those with its location,
  # location_counts how many of them each location had so far, and previous_call the location and
  # site of the instruction before it when that's a call whose frames wait right after it, or nil
  # (see put_site/2). registers holds the registers the function uses, locals the other
  # function-local JS variables, labels the labels a jump can target, last_label the highest label
  # the function has, or in a group the highest one its members have so far, jumps? whether the
  # function jumps to one of its labels, catch the JS of the function's catch block, or nil, calls
  # what the function's code calls or refers to, and error_info_formatters the formatters its
  # literals name in an error_info option, which it calls when it raises through erlang:error/3
  # (Hologram.Compiler.Bytecode.ErrorInfoFormatters finds those named in the maps it builds at
  # runtime). stacktraces? says whether the code writes source locations, for client stacktraces.
  # drops_frames? says whether a pausable function drops its frame before a tail call of a function
  # that can't pause too (see the option in Hologram.Compiler.Bytecode.compile/3).
  # unicode_lookups holds the table lookups of :unicode_util, which are compiled to calls on the
  # client's StringUnicode class (see Hologram.Compiler.Bytecode.UnicodeTables).
  @type t :: %Context{
          arity: arity | nil,
          async_mfas: MapSet.t(mfa),
          copy_mfas: MapSet.t(mfa),
          calls: MapSet.t(call),
          catch: String.t() | nil,
          catches?: boolean,
          constant_order: [term],
          constants: %{term => {String.t(), String.t()}},
          drops_frames?: boolean,
          entry: pos_integer | nil,
          error_info_formatters: MapSet.t(mfa),
          fail: pos_integer | nil,
          frame_size: FrameSizes.size() | nil,
          function: atom | nil,
          functions: %{{atom, arity} => String.t()},
          group: %{{atom, arity} => pos_integer},
          head_location: BeamFile.location() | nil,
          jumps?: boolean,
          labels: MapSet.t(pos_integer),
          lambda_md5s: %{{atom, arity} => binary},
          lambdas: %{lambda => {String.t(), String.t()}},
          last_label: non_neg_integer,
          locals: MapSet.t(String.t()),
          location: BeamFile.location() | nil,
          location_counts: %{(BeamFile.location() | nil) => pos_integer},
          md5: binary | nil,
          mode: mode,
          module: module,
          pausable_mfas: MapSet.t(PausableFunctions.pausable()),
          previous_call: {BeamFile.location() | nil, non_neg_integer} | nil,
          registers: MapSet.t(register),
          resume_labels: [pos_integer],
          self_calls?: boolean,
          server_only_mfas: MapSet.t(mfa),
          site: non_neg_integer,
          stacktraces?: boolean,
          unicode_lookups: MapSet.t({atom, arity}),
          waiting_ports: MapSet.t(mfa)
        }

  # What compiled code calls or refers to: a function of the same module called by its JS name or
  # made into a lambda, a function reached through a module proxy, a fun or function only known at
  # run time, the native record definitions of a module, an Elixir module its code names by its
  # alias atom, a module whose callbacks OTP calls because the code starts a server with it, makes a
  # running one switch to it or hands sys a system message with it, a module the code sets as the
  # error handler of its process, or the code that only some option values of the functions it calls
  # need (see Hologram.Compiler.FixedOptions).
  @type call ::
          {:local, {atom, arity}}
          | mfa
          | :callback
          | {:records, module}
          | {:module, module}
          | {:otp, module}
          | {:error_handler, module}
          | FixedOptions.sign()

  # A function funs are made of: its name, its arity with the env values counted in, and the index
  # and old uniq erlc gave it.
  @type lambda :: {atom, arity, non_neg_integer, non_neg_integer}

  @type mode :: :pausable | :plain | :waiting

  @type register :: {:x | :y | :fr, non_neg_integer}

  # The sets are built in the constructors: a MapSet default reads as concrete to Dialyzer and
  # won't unify with the opaque MapSet.t() in the type (see Hologram.Compiler.IR).
  defstruct arity: nil,
            async_mfas: nil,
            copy_mfas: nil,
            calls: nil,
            catch: nil,
            catches?: false,
            constant_order: [],
            constants: %{},
            drops_frames?: false,
            entry: nil,
            error_info_formatters: nil,
            fail: nil,
            frame_size: nil,
            function: nil,
            functions: %{},
            group: %{},
            head_location: nil,
            jumps?: false,
            labels: nil,
            lambda_md5s: %{},
            lambdas: %{},
            last_label: 0,
            locals: nil,
            location: nil,
            location_counts: %{},
            md5: nil,
            mode: :plain,
            module: nil,
            pausable_mfas: nil,
            previous_call: nil,
            registers: nil,
            resume_labels: [],
            self_calls?: false,
            server_only_mfas: nil,
            site: 0,
            stacktraces?: true,
            unicode_lookups: nil,
            waiting_ports: nil

  @doc """
  Builds the module-wide context, naming the module's functions f0, f1, ... in BEAM order, with the
  build's async set, copy set and pausable set, the functions that only the server can run (by
  default the ones of `Hologram.Compiler.CallGraph.server_only_mfas/0`), and the hand ports that wait
  for a promise (by default the ones of `Hologram.Compiler.CallGraph.waiting_ported_mfas/0`).

  Functions the BEAM implements in C (BIFs, whose BEAM code is a stub) get no name: they stay
  hand-written.
  """
  @spec new(
          BeamFile.t(),
          MapSet.t(mfa),
          MapSet.t(mfa),
          MapSet.t(mfa),
          MapSet.t(mfa),
          MapSet.t(mfa)
        ) :: t
  def new(
        %BeamFile{module: module, functions: functions, md5: md5, lambda_md5s: lambda_md5s},
        async_mfas \\ MapSet.new(),
        copy_mfas \\ MapSet.new(),
        pausable_mfas \\ MapSet.new(),
        server_only_mfas \\ MapSet.new(CallGraph.server_only_mfas()),
        waiting_ports \\ MapSet.new(CallGraph.waiting_ported_mfas())
      ) do
    function_names =
      functions
      |> Enum.reject(&:erlang.is_builtin(module, &1.name, &1.arity))
      |> Enum.with_index()
      |> Map.new(fn {function, index} -> {{function.name, function.arity}, "f#{index}"} end)

    %Context{
      async_mfas: async_mfas,
      copy_mfas: copy_mfas,
      calls: MapSet.new(),
      error_info_formatters: MapSet.new(),
      functions: function_names,
      labels: MapSet.new(),
      lambda_md5s: lambda_md5s,
      locals: MapSet.new(),
      md5: md5,
      module: module,
      pausable_mfas: pausable_mfas,
      registers: MapSet.new(),
      server_only_mfas: server_only_mfas,
      unicode_lookups: MapSet.new(),
      waiting_ports: waiting_ports
    }
  end

  @doc """
  Starts compiling the given function in the given mode: resets the per-function fields and keeps
  the module-wide ones.
  """
  @spec for_function(t, BeamFile.function_info(), mode) :: t
  def for_function(%Context{} = context, function, mode \\ :plain) do
    # The entry label is a target too: a self-recursive tail call jumps back to it.
    labels =
      for {:label, label} <- function.body, into: MapSet.new([function.entry]), do: label

    catches? = catches?(function)

    %{
      context
      | arity: function.arity,
        calls: MapSet.new(),
        catch: nil,
        catches?: catches?,
        entry: function.entry,
        error_info_formatters: MapSet.new(),
        fail: function.fail,
        frame_size: nil,
        function: function.name,
        group: %{},
        head_location: function.location,
        jumps?: false,
        labels: labels,
        last_label: Enum.max([function.fail | MapSet.to_list(labels)]),
        locals: MapSet.new(),
        location: function.location,
        location_counts: %{},
        mode: mode,
        previous_call: nil,
        registers: MapSet.new(),
        resume_labels: [],
        self_calls?:
          mode == :pausable and not catches? and self_calls?(context.module, [function]),
        site: 0
    }
  end

  @doc """
  Makes the current function a member of a group of functions that share one JS function, given the
  members, itself included, and the highest label the group has so far. Code can then jump to the
  entry of each member, and new labels start above the given one.
  """
  @spec in_group(t, [BeamFile.function_info()], pos_integer) :: t
  def in_group(%Context{labels: labels, module: module} = context, members, last_label) do
    %{
      context
      | group: Map.new(members, &{{&1.name, &1.arity}, &1.entry}),
        labels: Enum.into(members, labels, & &1.entry),
        last_label: last_label,
        self_calls?: self_calls?(module, members)
    }
  end

  @doc """
  Returns whether the function has a try or a catch.
  """
  @spec catches?(BeamFile.function_info()) :: boolean
  def catches?(function) do
    Enum.any?(function.body, &match?({opcode, _tag, _label} when opcode in [:catch, :try], &1))
  end

  @doc """
  Returns whether the function is in the build's async set.
  """
  @spec async?(t, mfa) :: boolean
  def async?(%Context{async_mfas: async_mfas}, mfa), do: MapSet.member?(async_mfas, mfa)

  @doc """
  Returns whether the function is in the build's pausable set.
  """
  @spec pausable?(t, mfa) :: boolean
  def pausable?(%Context{pausable_mfas: pausable_mfas}, mfa),
    do: MapSet.member?(pausable_mfas, mfa)

  @doc """
  Returns whether a call of the function by its module's name can pause: the function can, or it's a
  private one, so an error handler answers for the call (see
  `Hologram.Compiler.PausableFunctions`).
  """
  @spec pausable_external_call?(t, mfa) :: boolean
  def pausable_external_call?(%Context{pausable_mfas: pausable_mfas} = context, mfa),
    do: pausable?(context, mfa) or MapSet.member?(pausable_mfas, {:call_ext, mfa})

  @doc """
  Returns whether only the server can run the function, so no bundle has it.
  """
  @spec server_only?(t, mfa) :: boolean
  def server_only?(%Context{server_only_mfas: server_only_mfas}, mfa),
    do: MapSet.member?(server_only_mfas, mfa)

  @doc """
  Returns whether the function is a hand port that waits for a promise.
  """
  @spec waiting_port?(t, mfa) :: boolean
  def waiting_port?(%Context{waiting_ports: waiting_ports}, mfa),
    do: MapSet.member?(waiting_ports, mfa)

  @doc """
  Returns the JS name of the waiting copy of a function of the module, wN for the function named
  fN, or nil when the output has no copy of it: the function is left out of the output, isn't in
  the copy set, or is in the async set, where its only version already waits.
  """
  @spec copy_function(t, {atom, arity}) :: String.t() | nil
  def copy_function(%Context{functions: functions, module: module} = context, function) do
    {name, arity} = function

    case functions do
      %{^function => "f" <> index} ->
        mfa = {module, name, arity}

        if MapSet.member?(context.copy_mfas, mfa) and not async?(context, mfa),
          do: "w" <> index

      _no_function ->
        nil
    end
  end

  @doc """
  Returns the JS of a call, awaited when the current function is compiled in waiting mode, for
  calls that may return a promise there.
  """
  @spec maybe_await(t, String.t()) :: String.t()
  def maybe_await(%Context{mode: :waiting}, call_js), do: "(await #{call_js})"

  def maybe_await(%Context{mode: mode}, call_js) when mode in [:pausable, :plain], do: call_js

  @doc """
  Returns the JS of an instruction operand: the name of a register, recording it, or the name of
  a constant, interning it.

  Raises `ArgumentError` for any other operand shape: families handle their own shapes, like
  `{:list, ...}` or `{:f, label}`.
  """
  @spec operand(t, term) :: {String.t(), t}
  def operand(context, operand)

  def operand(context, {kind, n} = reg) when kind in [:x, :y, :fr] and is_integer(n),
    do: register(context, reg)

  def operand(context, {:tr, reg, _type}), do: register(context, reg)

  def operand(context, {kind, term}) when kind in [:atom, :integer, :float, :literal],
    do: constant(context, term)

  def operand(context, nil), do: constant(context, [])

  def operand(_context, operand) do
    raise ArgumentError, "not a register or constant operand: #{inspect(operand)}"
  end

  @doc """
  Returns the JS name of a register, recording it, for registers an instruction writes without
  naming them, like the x0 a call writes.
  """
  @spec register(t, register) :: {String.t(), t}
  def register(%Context{registers: registers} = context, {kind, n} = reg)
      when kind in [:x, :y, :fr] and is_integer(n) do
    {"#{kind}#{n}", %{context | registers: MapSet.put(registers, reg)}}
  end

  @doc """
  Returns the JS name of the constant holding the given term, interning the term on its first
  use. Every use records the external funs, the native records, the alias atoms (see
  `put_alias/2`) and the exported regex patterns (as calls to `:re.import/1`) the term holds as
  calls of the current function, since the module's functions share its constants.

  Raises `Hologram.Compiler.Bytecode.UnsupportedError` naming the term and the function when the
  term can't be encoded.
  """
  @spec constant(t, term) :: {String.t(), t}
  def constant(%Context{constants: constants} = context, term) do
    case constants do
      %{^term => {name, _js}} ->
        {name, put_term_calls(term, context)}

      _no_constant ->
        name = "c#{map_size(constants)}"

        js =
          try do
            Constant.encode(term)
          rescue
            UnsupportedError ->
              reraise UnsupportedError,
                      [
                        message:
                          "the bytecode compiler can't compile the literal #{inspect(term)} " <>
                            "yet, in #{function_label(context)}"
                      ],
                      __STACKTRACE__
          end

        new_context = %{
          context
          | constants: Map.put(constants, term, {name, js}),
            constant_order: [term | context.constant_order]
        }

        {name, put_term_calls(term, new_context)}
    end
  end

  @doc """
  Returns whether the context's module is Elixir-named, which makes the alias atoms it names calls.
  """
  @spec names_modules?(t) :: boolean
  def names_modules?(%Context{module: module}), do: alias?(module)

  @doc """
  Records something the current function calls or refers to.
  """
  @spec put_call(t, call) :: t
  def put_call(%Context{calls: calls} = context, call) do
    %{context | calls: MapSet.put(calls, call)}
  end

  @doc """
  Records the given atom as a module the current function names when it is an Elixir alias, the
  module's own included, and the module is Elixir-named. Erlang modules record none, so their infos
  stay as they are.
  """
  @spec put_alias(t, atom) :: t
  def put_alias(context, atom) do
    if alias?(atom) and names_modules?(context) do
      put_call(context, {:module, atom})
    else
      context
    end
  end

  @doc """
  Returns the new uniq of the funs made of the given lambda (its name and its arity with the env
  values counted in), or nil when the module's MD5 isn't known.
  """
  @spec new_uniq(t, {atom, arity}) :: binary | nil
  def new_uniq(%Context{lambda_md5s: lambda_md5s, md5: md5}, lambda),
    do: Map.get(lambda_md5s, lambda, md5)

  @doc """
  Returns the JS name of the definition of a lambda the compiled functions make a fun of, recording
  the lambda, with the JS that gives its function, on its first use. The names are l0, l1, ... in the
  order of first use.
  """
  @spec put_lambda(t, lambda, String.t()) :: {String.t(), t}
  def put_lambda(%Context{lambdas: lambdas} = context, lambda, js) do
    case lambdas do
      %{^lambda => {name, _js}} ->
        {name, context}

      _no_lambda ->
        name = "l#{map_size(lambdas)}"
        {name, %{context | lambdas: Map.put(lambdas, lambda, {name, js})}}
    end
  end

  @doc """
  Records a function-local JS variable a family needs, declared at the top of the function.
  """
  @spec local(t, String.t()) :: t
  def local(%Context{locals: locals} = context, name) do
    %{context | locals: MapSet.put(locals, name)}
  end

  @doc """
  Returns a statement that jumps to the given label and never falls through.

  A jump to the func_info label raises function_clause with the argument registers and the
  location of the function head, as the BEAM does, or with no location when client stacktraces are
  off. A jump to any other label marks the function as one that jumps, so the layout gives it the
  loop that jumps continue. Raises `ArgumentError` for label 0 and for a label outside the
  function: a family handles `{:f, 0}` itself.
  """
  @spec jump(t, non_neg_integer) :: {String.t(), t}
  def jump(%Context{fail: fail} = context, label) do
    {js, new_context} = jump_statements(context, label)
    if label == fail, do: {js, new_context}, else: {"{#{js}}", new_context}
  end

  @doc """
  Returns the statements of `jump/2` without the braces around them, for a place that takes several
  statements, like a clause of a JS switch.
  """
  @spec jump_statements(t, non_neg_integer) :: {String.t(), t}
  def jump_statements(%Context{fail: label} = context, label) do
    # The x registers hold the arguments at every jump to the func_info label.
    args = Enum.map_join(0..(context.arity - 1)//1, ", ", &"x#{&1}")

    location_js =
      case context do
        %{stacktraces?: false} ->
          ""

        %{head_location: nil} ->
          ""

        %{head_location: location} ->
          {file_js, line_js} = encode_location(context, location)
          ", #{file_js}, #{line_js}"
      end

    js =
      "return Interpreter.raiseFunctionClause(" <>
        "m, #{encode_name(context.function)}, " <>
        "[#{args}]#{location_js});"

    {js, context}
  end

  def jump_statements(%Context{labels: labels} = context, label) do
    if MapSet.member?(labels, label) do
      {"label = #{label_js(context, label)}; continue body;", %{context | jumps?: true}}
    else
      raise ArgumentError, "no label #{label} in #{function_label(context)}"
    end
  end

  @doc """
  Returns the number the output has for the given label of the current function.

  BEAM labels run through the whole module, so the output numbers them as if the function were the
  module's first: its func_info label is 1, its entry label 2, and so on. That makes similar
  functions the same text, which compresses better. The context itself keeps the BEAM's labels.
  Raises `ArgumentError` for a label below the func_info label, which erlc never gives.

  The labels of a group stay as they are, since its members share one switch and
  `Hologram.Compiler.Bytecode.CallGroups.number_labels/1` numbered them from 1 already.
  """
  @spec label_js(t, pos_integer) :: String.t()
  def label_js(%Context{group: group}, label) when group != %{}, do: Integer.to_string(label)

  def label_js(%Context{fail: fail}, label) when label >= fail,
    do: Integer.to_string(label - fail + 1)

  def label_js(%Context{fail: fail} = context, label) do
    raise ArgumentError,
          "label #{label} is below the func_info label #{fail} in #{function_label(context)}"
  end

  @doc """
  Returns the JS of the raiser, the extra argument a call to erlang:error/1,2,3 passes: an array with
  the atom texts of the current function's module (the output's m) and name, and its arity. It names
  the raising frame when client stacktraces are off, as messages depend on it.
  """
  @spec raiser_js(t) :: String.t()
  def raiser_js(%Context{arity: arity, function: function}) do
    "[m, #{encode_name(function)}, #{arity}]"
  end

  @doc """
  Returns the JS name of a local function.
  """
  @spec local_function(t, mfa) :: String.t()
  def local_function(%Context{functions: functions, module: module}, {module, name, arity}) do
    Map.fetch!(functions, {name, arity})
  end

  @doc """
  Returns a new label for the current function, above every label it has, which code can jump to.
  """
  @spec new_label(t) :: {pos_integer, t}
  def new_label(%Context{labels: labels, last_label: last_label} = context) do
    label = last_label + 1
    {label, %{context | labels: MapSet.put(labels, label), last_label: label}}
  end

  @doc """
  Returns a new label for the current function to go on at after a call that returns to the scheduler
  loop. It's above every label the function has.
  """
  @spec resume_label(t) :: {pos_integer, t}
  def resume_label(%Context{last_label: last_label, resume_labels: resume_labels} = context) do
    label = last_label + 1
    {label, %{context | last_label: label, resume_labels: [label | resume_labels]}}
  end

  @doc """
  Returns the statements that return the given result from the current function. A pausable function
  returns by leaving its result in X[0] and going on with the label its caller put on the stack.
  When its JS function calls itself (see `self_calls?`), it first checks whether the JS function
  under that label is its own, and then goes on at the label in place, with the result in x0. The
  result is computed before anything is popped, so a call in it that raises leaves the caller's
  label on the stack.
  """
  @spec return_js(t, iodata) :: iodata
  def return_js(%Context{mode: :pausable, self_calls?: true}, result) do
    set_js = if IO.iodata_to_binary(result) == "x0", do: [], else: ["x0 = ", result, "; "]

    [
      set_js,
      "{ const l = S.pop(); if (S[S.length - 1] === p) { S.pop(); label = l; continue body; } ",
      "X[0] = x0; return l; }"
    ]
  end

  def return_js(%Context{mode: :pausable}, result), do: ["X[0] = ", result, "; return S.pop();"]

  def return_js(_context, result), do: ["return ", result, ";"]

  @doc """
  Returns whether the BEAM implements the function in C, so that calling it keeps the caller's frame
  and leaves no frame waiting. It does for apply too, but that one goes on to call another function.
  """
  @spec c_function?(module, atom, arity) :: boolean
  def c_function?(:erlang, :apply, _arity), do: false

  def c_function?(module, name, arity), do: :erlang.is_builtin(module, name, arity)

  @doc """
  Returns the statement that sets the frame's file, line and site (see `put_site/2`) before a call
  or a raise, so a stacktrace points at the source line and keeps an entry for each call on it. With
  no line known, it clears the file and line, as the BEAM gives none there. Returns an empty iodata
  when client stacktraces are off.
  """
  @spec location_js(t) :: iodata
  def location_js(%Context{stacktraces?: false}), do: []

  def location_js(context), do: "Interpreter.setFrameLocation(#{location_args_js(context)});\n"

  @doc """
  Returns the statement that sets the frame's file, line and site before a tail call, as
  `location_js/1` does, and hides the frame from stacktraces, since the BEAM drops the caller's
  frame on a tail call. Returns an empty iodata when client stacktraces are off.
  """
  @spec tail_call_js(t) :: iodata
  def tail_call_js(%Context{stacktraces?: false}), do: []

  def tail_call_js(context), do: "Interpreter.markTailCall(#{location_args_js(context)});\n"

  @doc """
  Sets the site of the instruction about to be compiled: the number of instructions before it in the
  function with the same location, or without one.

  Two calls on one line have different return addresses on the BEAM, so its stacktraces keep an entry
  for each. The site tells them apart on the client. All instructions count, whether or not they write
  a location, since the plain, waiting and pausable versions of a function write it for different
  ones, and a call must have the same site in each.

  A call of a function the BEAM implements in C has the address right before it when it raises. When a
  call of another function comes right before it, like in `error(f(x))`, that's the address the frames
  of that call wait at, so the two share a site. Labels and line instructions have no code on the
  BEAM, so they can stand between the two, and this function isn't called for them.
  """
  @spec put_site(t, BeamFile.instruction()) :: t
  def put_site(%Context{location: location, location_counts: counts} = context, instruction) do
    count = Map.get(counts, location, 0)
    bif_call? = bif_call?(instruction)

    site =
      case context.previous_call do
        {^location, call_site} when bif_call? -> call_site
        _no_call -> count
      end

    %{
      context
      | location_counts: Map.put(counts, location, count + 1),
        previous_call: if(not bif_call? and call?(instruction), do: {location, site}),
        site: site
    }
  end

  @doc """
  Sets the JS of the function's catch block. It must rethrow, or set label (and registers) and
  continue body.
  """
  @spec set_catch(t, String.t()) :: t
  def set_catch(context, js), do: %{context | catch: js}

  # Whether one of the functions, which share a JS function, calls one of them. Only non-tail local
  # calls count: a tail call between them already jumps, and an external call to the module's own
  # function stays a remote call, as on the BEAM.
  defp self_calls?(module, functions) do
    mfas = MapSet.new(functions, &{module, &1.name, &1.arity})

    functions
    |> Enum.flat_map(& &1.body)
    |> Enum.any?(fn instruction ->
      match?({:call, _arity, _mfa}, instruction) and MapSet.member?(mfas, elem(instruction, 2))
    end)
  end

  # Whether the instruction calls a function the BEAM implements in C. The guard BIFs with an
  # instruction of their own, like hd/1, raise at an address of their own.
  defp bif_call?({name, _arity, {:extfunc, module, function, arity}})
       when name in [:call_ext, :call_ext_only],
       do: c_function?(module, function, arity)

  defp bif_call?({:call_ext_last, arity, mfa, _dealloc}), do: bif_call?({:call_ext, arity, mfa})

  defp bif_call?(_instruction), do: false

  # Whether the instruction calls a function and goes on after it, so not a tail call.
  defp call?(instruction),
    do:
      is_tuple(instruction) and
        elem(instruction, 0) in [:apply, :call, :call_ext, :call_fun, :call_fun2]

  # The args that give the frame its location. A site of 0 is left out, since it's the default.
  defp location_args_js(%Context{location: location, site: site} = context) do
    {file_js, line_js} =
      if location == nil, do: {"null", "null"}, else: encode_location(context, location)

    if site == 0, do: "#{file_js}, #{line_js}", else: "#{file_js}, #{line_js}, #{site}"
  end

  # A module compiled without a source file has the file [], which the BEAM names
  # "<module>.erl" in its stacktraces.
  defp encode_location(%Context{module: module}, {file, line}) do
    file_text = if file == [], do: "#{module}.erl", else: List.to_string(file)
    {JsCode.encode_as_string(file_text), Integer.to_string(line)}
  end

  defp encode_name(name) do
    name
    |> Atom.to_string()
    |> JsCode.encode_as_string()
  end

  # Only external funs are BEAM literals: Constant.encode/1 raises for a local one.
  defp put_term_calls(term, context) when is_function(term) do
    info = Function.info(term)
    put_call(context, {info[:module], info[:name], info[:arity]})
  end

  # An error_info option of erlang:error/3 makes the runtime call the format function it names when
  # deriving the error message (see EEP-54). No code calls it, so it's recorded here.
  # erlc makes the tuple a literal of its own when an option after it holds a runtime value.
  defp put_term_calls({:error_info, %{} = error_info} = term, context) do
    new_context =
      case error_info_formatter(error_info, context.module) do
        nil -> context
        mfa -> %{context | error_info_formatters: MapSet.put(context.error_info_formatters, mfa)}
      end

    term
    |> Tuple.to_list()
    |> put_term_calls(new_context)
  end

  # A list may be improper.
  defp put_term_calls([head | tail], context),
    do: put_term_calls(tail, put_term_calls(head, context))

  # The exported pattern of a regex literal with the E modifier. The client imports it when the regex
  # runs, which the code doesn't name. The full tuple is matched, not the atom alone, since code that
  # matches on such tuples holds the atom too.
  defp put_term_calls({:re_exported_pattern, _header, _source, _opts, _code}, context),
    do: put_call(context, {:re, :import, 1})

  defp put_term_calls(term, context) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> put_term_calls(context)
  end

  defp put_term_calls(term, context) when is_map(term) do
    term
    |> Map.to_list()
    |> put_term_calls(context)
  end

  if NativeRecord.supported?() do
    defp put_term_calls(term, context) when :erlang.is_record(term) do
      {module, _name, _exported?, pairs} = NativeRecord.to_parts(term)
      put_term_calls(pairs, put_call(context, {:records, module}))
    end
  end

  defp put_term_calls(term, context) when is_atom(term), do: put_alias(context, term)

  defp put_term_calls(_term, context), do: context

  # Hologram.Reflection.alias?/1, kept here because an info's digest covers the compiler's own
  # modules only (see Hologram.Compiler.CompiledErlang.compiler_modules/0).
  defp alias?(atom) do
    atom
    |> Atom.to_string()
    |> String.starts_with?("Elixir.")
  end

  defp error_info_formatter(error_info, default_module) do
    module = Map.get(error_info, :module, default_module)
    function = Map.get(error_info, :function, :format_error)

    if is_atom(module) and is_atom(function), do: {module, function, 2}
  end

  defp function_label(%Context{module: module, function: function, arity: arity}) do
    Exception.format_mfa(module, function, arity)
  end
end
