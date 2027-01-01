defmodule Hologram.Compiler.Bytecode.Instructions.Calls do
  @moduledoc false

  # Calls, returns, BIFs and float registers (#2279).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Blocks
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.ExactComparisons
  alias Hologram.Compiler.Bytecode.GuardChecks
  alias Hologram.Compiler.Bytecode.SmallIntegers
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.JsCode

  # Registers are JS locals of the function, so a frame needs no setup, and no GC accounting is
  # kept.
  @no_ops [
    :allocate,
    :allocate_heap,
    :allocate_heap_zero,
    :allocate_zero,
    :deallocate,
    :init_yregs,
    :test_heap
  ]

  # The float register ops, which aren't erlang functions, and their JS operators.
  @float_ops %{fadd: "+", fdiv: "/", fmul: "*", fsub: "-"}

  # The hand-ported functions that can pause the process, with the names of the scheduler's blocks for
  # them, which pausable code enters instead of calling the ports. The BEAM implements the ones of
  # erlang in C. The others aren't C functions: they wait for a task or an output device, or call a
  # function that can wait.
  @scheduler_blocks %{
    {IO, :inspect, 1} => "inspect1",
    {IO, :inspect, 2} => "inspect2",
    {IO, :inspect, 3} => "inspect3",
    {IO, :warn, 1} => "warn1",
    {IO, :warn, 2} => "warn2",
    {IO, :warn_once, 3} => "warnOnce",
    {String, :replace, 3} => "replaceString",
    {Task, :await, 1} => "awaitTask",
    {:elixir_erl_pass, :no_parens_remote, 2} => "noParensRemote",
    {:erlang, :hibernate, 3} => "hibernate",
    {:erlang, :yield, 0} => "yield",
    {:error_handler, :undefined_function, 3} => "undefinedFunction",
    {:error_handler, :undefined_lambda, 3} => "undefinedLambda",
    {:file, :format_error, 1} => "formatFileError"
  }

  # The BIFs computed in place when both operands are small integers.
  @in_place_bifs [:*, :+, :-]

  # erlc swaps the operands of > and =<, so it emits only these two ordering comparisons.
  @ordering_bifs [:<, :>=]

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      :return,
      :call,
      :call_last,
      :call_only,
      :call_ext,
      :call_ext_last,
      :call_ext_only,
      :apply,
      :apply_last,
      :bif,
      :gc_bif,
      {:bif, :fadd},
      {:bif, :fdiv},
      {:bif, :fmul},
      {:bif, :fnegate},
      {:bif, :fsub},
      :fconv,
      :fmove,
      :trim | @no_ops
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  def encode(:return, context) do
    {x0, new_context} = Context.register(context, {:x, 0})
    {Context.return_js(new_context, x0), new_context}
  end

  # A function that calls itself pushes its frame and jumps to its own entry, without the bounce
  # through the scheduler loop (see Blocks.split_jump_call/4).
  def encode(
        {:call, _arity, {module, name, arity} = mfa},
        %Context{self_calls?: true, module: module, function: name, arity: arity} = context
      ),
      do: jump_call(context, mfa, context.entry)

  # So does a function that calls another one of its group, whose entry is in the same JS function.
  def encode({:call, _arity, {_module, name, arity} = mfa}, %Context{group: group} = context)
      when is_map_key(group, {name, arity}),
      do: jump_call(context, mfa, group[{name, arity}])

  def encode({:call, _arity, mfa}, context) do
    if split?(context, mfa),
      do: split_call(context, mfa, local_entry(context, mfa)),
      else: direct_call(context, mfa)
  end

  def encode({:call_last, arity, mfa, _dealloc}, context),
    do: encode({:call_only, arity, mfa}, context)

  # The args are already in x0..x(a-1), so a tail call to the function itself jumps back to its
  # entry, which keeps self-recursive loops from growing the JS stack.
  def encode(
        {:call_only, _arity, {module, name, arity}},
        %Context{
          module: module,
          function: name,
          arity: arity,
          entry: entry
        } = context
      ),
      do: Context.jump(context, entry)

  # A function of the same group shares this one's JS function, registers included, so its entry is
  # a jump away too.
  def encode({:call_only, _arity, {_module, name, arity}}, %Context{group: group} = context)
      when is_map_key(group, {name, arity}) do
    context
    |> Context.put_call({:local, {name, arity}})
    |> Context.jump(group[{name, arity}])
  end

  def encode({:call_only, _arity, mfa}, context) do
    if split?(context, mfa),
      do: split_tail_call(context, mfa, local_entry(context, mfa)),
      else: direct_tail_call(context, mfa)
  end

  def encode({:call_ext, _arity, {:extfunc, :erlang, :apply, arity}}, context)
      when arity in [2, 3],
      do: encode_apply(context, erlang_apply(context, arity))

  def encode(
        {:call_ext, _arity, {:extfunc, module, name, arity}},
        %Context{mode: :pausable} = context
      )
      when is_map_key(@scheduler_blocks, {module, name, arity}) do
    mfa = {module, name, arity}
    split_call(context, mfa, scheduler_entry(context, mfa))
  end

  def encode({:call_ext, _arity, {:extfunc, module, name, arity}}, context) do
    mfa = {module, name, arity}

    if split_external?(context, mfa) do
      split_call(context, mfa, external_entry(context, mfa))
    else
      {target, target_context} = external_target(context, module, name, arity)
      {x0, new_context} = Context.register(target_context, {:x, 0})
      {[Context.location_js(context), x0, " = ", target, ";"], new_context}
    end
  end

  def encode({:call_ext_last, arity, mfa, _dealloc}, context),
    do: encode({:call_ext_only, arity, mfa}, context)

  def encode({:call_ext_only, _arity, {:extfunc, :erlang, :apply, arity}}, context)
      when arity in [2, 3],
      do: encode_tail_apply(context, erlang_apply(context, arity))

  def encode(
        {:call_ext_only, _arity, {:extfunc, module, name, arity}},
        %Context{mode: :pausable} = context
      )
      when is_map_key(@scheduler_blocks, {module, name, arity}) do
    mfa = {module, name, arity}
    split_tail_call(context, mfa, scheduler_entry(context, mfa))
  end

  def encode({:call_ext_only, _arity, {:extfunc, module, name, arity}}, context) do
    mfa = {module, name, arity}

    if split_external?(context, mfa) do
      split_tail_call(context, mfa, external_entry(context, mfa))
    else
      {target, new_context} = external_target(context, module, name, arity)

      {[tail_call_js(context, module, name, arity), Context.return_js(new_context, target)],
       new_context}
    end
  end

  # The hand-written apply/3 gives the BEAM's badarg and undef errors and checks exports, through
  # the Interpreter's forms of it that also handle a function returning a promise.
  def encode({:apply, arity}, context), do: encode_apply(context, apply_call(context, arity))

  def encode({:apply_last, arity, _dealloc}, context),
    do: encode_tail_apply(context, apply_call(context, arity))

  def encode({:bif, name, _fail, [left, right], dst}, context)
      when is_map_key(@float_ops, name) do
    {left, left_context} = Context.operand(context, left)
    {right, right_context} = Context.operand(left_context, right)
    {dst, dst_context} = Context.operand(right_context, dst)
    {check, new_context} = badarith_check(dst_context, dst)
    {["#{dst} = #{left} #{@float_ops[name]} #{right};\n", check], new_context}
  end

  # Negating a finite number can't overflow, so no badarith check is needed.
  def encode({:bif, :fnegate, _fail, [src], dst}, context) do
    {src, src_context} = Context.operand(context, src)
    {dst, new_context} = Context.operand(src_context, dst)
    {"#{dst} = -#{src};", new_context}
  end

  # A bif0 can't fail, so it needs no location.
  def encode({:bif, name, :nofail, args, dst}, context) do
    {target, target_context} = bif_target(context, name, args)
    {dst, new_context} = Context.operand(target_context, dst)
    {"#{dst} = #{target};", new_context}
  end

  def encode({:bif, name, fail, args, dst}, context),
    do: encode_bif(name, fail, args, dst, context)

  def encode({:gc_bif, name, fail, _live, args, dst}, context),
    do: encode_bif(name, fail, args, dst, context)

  # An fr register holds a raw JS number, unboxed as on the BEAM. A non-number becomes NaN, so the
  # badarith check raises for it as for an integer too big for a double.
  def encode({:fconv, src, {:fr, _n} = dst}, context) do
    {src, src_context} = Context.operand(context, src)
    {dst, dst_context} = Context.register(src_context, dst)
    {check, new_context} = badarith_check(dst_context, dst)

    {[
       "#{dst} = Type.isFloat(#{src}) ? Type.floatToNumber(#{src}) : ",
       "Type.isInteger(#{src}) ? Type.integerToNumber(#{src}) : NaN;\n",
       check
     ], new_context}
  end

  # Never in OTP's own code.
  def encode({:fmove, {:fr, _a} = src, {:fr, _b} = dst}, context) do
    {src, src_context} = Context.register(context, src)
    {dst, new_context} = Context.register(src_context, dst)
    {"#{dst} = #{src};", new_context}
  end

  def encode({:fmove, {:fr, _n} = src, dst}, context) do
    {src, src_context} = Context.register(context, src)
    {dst, new_context} = Context.operand(src_context, dst)
    {"#{dst} = Type.float(#{src});", new_context}
  end

  # The literal is written as Constant.encode/1 writes floats, which keeps -0.0.
  def encode({:fmove, {:float, value}, {:fr, _n} = dst}, context) do
    {dst, new_context} = Context.register(context, dst)
    {"#{dst} = #{:erlang.float_to_binary(value, [:short])};", new_context}
  end

  # The validator guarantees the source holds a float.
  def encode({:fmove, src, {:fr, _n} = dst}, context) do
    {src, src_context} = Context.operand(context, src)
    {dst, new_context} = Context.register(src_context, dst)
    {"#{dst} = Type.floatToNumber(#{src});", new_context}
  end

  # Every source index is above its target, so copying in ascending order is safe.
  def encode({:trim, n, remaining}, context) do
    {statements, new_context} =
      Enum.map_reduce(0..(remaining - 1)//1, context, fn i, acc ->
        {dst, dst_context} = Context.register(acc, {:y, i})
        {src, new_acc} = Context.register(dst_context, {:y, n + i})
        {"#{dst} = #{src};", new_acc}
      end)

    {Enum.intersperse(statements, " "), new_context}
  end

  def encode(instruction, context)
      when is_tuple(instruction) and elem(instruction, 0) in @no_ops,
      do: {[], context}

  # Pausable code enters a function of the pausable set, or a hand port that waits for a promise,
  # through the scheduler loop, and calls any other function directly. The pausable set can hold a
  # server-only function, since it's worked out from the BEAM files, but no bundle has its entry: a
  # call to one raises in place.
  defp split?(%Context{mode: :pausable} = context, mfa),
    do:
      not Context.server_only?(context, mfa) and
        (Context.pausable?(context, mfa) or Context.waiting_port?(context, mfa))

  defp split?(_context, _mfa), do: false

  defp split_external?(%Context{mode: :pausable} = context, mfa),
    do:
      not Context.server_only?(context, mfa) and
        (Context.pausable_external_call?(context, mfa) or Context.waiting_port?(context, mfa))

  defp split_external?(_context, _mfa), do: false

  defp direct_call(context, mfa) do
    {target, target_context} = local_target(context, mfa)
    {x0, new_context} = Context.register(target_context, {:x, 0})
    {[Context.location_js(context), x0, " = ", target, ";"], new_context}
  end

  defp direct_tail_call(context, {module, name, arity} = mfa) do
    {target, new_context} = local_target(context, mfa)

    {[tail_call_js(context, module, name, arity), Context.return_js(new_context, target)],
     new_context}
  end

  defp split_call(context, {module, name, arity} = mfa, {entry_js, entry_context}) do
    {args_js, args_context} = pass_args(entry_context, mfa)
    callee = "the call of #{Exception.format_mfa(module, name, arity)}"
    {js, new_context} = Blocks.split_call(args_context, entry_js, callee)
    {[Context.location_js(context), args_js, js], new_context}
  end

  defp jump_call(context, {_module, name, arity} = mfa, entry) do
    {args_js, args_context} = pass_args(context, mfa)
    call_context = Context.put_call(args_context, {:local, {name, arity}})
    {js, new_context} = Blocks.split_jump_call(call_context, mfa, entry, args_js)
    {[Context.location_js(context), js], new_context}
  end

  # The frame goes away before the callee starts, as on the BEAM, so no location is written on it.
  defp entry_tail_call(mfa, {entry_js, entry_context}) do
    {args_js, new_context} = pass_args(entry_context, mfa)
    {[args_js, Blocks.tail_call_js(entry_js)], new_context}
  end

  # A tail call through the scheduler loop. The BEAM keeps the caller's frame for a function it
  # implements in C, so the frame is dropped only for the others.
  defp split_tail_call(context, {module, name, arity} = mfa, {entry_js, entry_context} = entry) do
    if Context.c_function?(module, name, arity) do
      {args_js, new_context} = pass_args(entry_context, mfa)
      {[Context.location_js(context), args_js, "return #{entry_js};"], new_context}
    else
      entry_tail_call(mfa, entry)
    end
  end

  defp pass_args(context, {_module, _name, arity}) do
    Enum.map_reduce(0..(arity - 1)//1, context, fn i, acc ->
      {name, new_acc} = Context.register(acc, {:x, i})
      {"X[#{i}] = #{name}; ", new_acc}
    end)
  end

  # A function left out of the output is entered through the module proxy, as in local_target/2.
  defp local_entry(%Context{module: module} = context, {module, name, arity} = mfa)
       when is_map_key(context.functions, {name, arity}) do
    {"#{Context.local_function(context, mfa)}.entry",
     Context.put_call(context, {:local, {name, arity}})}
  end

  defp local_entry(context, mfa), do: external_entry(context, mfa)

  # The proxy gives a function it doesn't have, like an unexported one, an entry that raises undef.
  defp external_entry(context, {module, name, arity} = mfa) do
    {"#{external_function(context, module, name, arity)}.entry", Context.put_call(context, mfa)}
  end

  # The port is recorded, so it ships too: calls through apply or a fun look for it.
  defp scheduler_entry(context, mfa),
    do: {"$.#{@scheduler_blocks[mfa]}", Context.put_call(context, mfa)}

  defp encode_bif(name, {:f, 0}, args, dst, context) do
    {assignment, new_context} = bif_assignment(context, name, args, dst)
    {[Context.location_js(context), assignment], new_context}
  end

  # A guard BIF whose arguments have a check (see GuardChecks) jumps to the fail label when the
  # check fails, so the error the call would raise is never built. Without a check, or after one
  # that doesn't rule out every raise, a boxed error from the call means the guard failed. Any
  # other JS error is a bug or a function that isn't ported yet and keeps propagating. No boxed
  # error escapes, so no location is written.
  defp encode_bif(name, {:f, label}, args, dst, context) do
    case GuardChecks.check(context, name, args) do
      {:exact, check, check_context} ->
        {assignment, assignment_context} = bif_assignment(check_context, name, args, dst)
        {jump, new_context} = Context.jump(assignment_context, label)
        {["if (!(", check, ")) ", jump, "\n", assignment], new_context}

      {:never_raises, check_context} ->
        bif_assignment(check_context, name, args, dst)

      {:always_raises, check_context} ->
        Context.jump(check_context, label)

      {:partial, check, check_context} ->
        {assignment, assignment_context} = bif_assignment(check_context, name, args, dst)
        {jump, new_context} = Context.jump(assignment_context, label)
        {["if (!(", check, ")) ", jump, "\n", guard_try_js(assignment, jump)], new_context}

      :none ->
        {assignment, assignment_context} = bif_assignment(context, name, args, dst)
        {jump, new_context} = Context.jump(assignment_context, label)
        {guard_try_js(assignment, jump), new_context}
    end
  end

  defp guard_try_js(assignment, jump) do
    catch_js = "if (!(error instanceof HologramBoxedError)) throw error; "
    ["try { ", assignment, " } catch (error) { ", catch_js, jump, " }"]
  end

  defp bif_assignment(context, name, args, dst) do
    {target, target_context} = bif_target(context, name, args)
    {dst, new_context} = Context.operand(target_context, dst)
    {[dst, " = ", target, ";"], new_context}
  end

  # error/1 always throws, so nothing follows the raise. It's called from the function itself, so
  # the error is attributed to it, as on the BEAM.
  defp badarith_check(context, fr) do
    {reason, reason_context} = Context.constant(context, :badarith)

    {[
       "if (!Number.isFinite(#{fr})) {\n",
       Context.location_js(context),
       ~s/Erlang["error\/1"](#{reason});\n}/
     ], Context.put_call(reason_context, {:erlang, :error, 1})}
  end

  # The BEAM drops the caller's frame on a tail call, but keeps it for a BIF, which runs without a
  # frame of its own, apart from apply/2,3, which call their target as a tail call would. A call to a
  # server-only function raises in the caller itself, so its frame stays too.
  defp tail_call_js(context, module, name, arity) do
    cond do
      Context.server_only?(context, {module, name, arity}) or
          Context.c_function?(module, name, arity) ->
        Context.location_js(context)

      context.drops_frames? and context.mode == :pausable ->
        "$.dropFrame();\n"

      true ->
        Context.tail_call_js(context)
    end
  end

  defp bif_target(context, name, args) when name in [:"=:=", :"=/="] do
    case ExactComparisons.condition(context, args, name == :"=/=") do
      {:ok, js, new_context} -> {"Type.boolean(#{js})", new_context}
      :error -> general_bif_target(context, name, args)
    end
  end

  defp bif_target(context, name, [_left, _right] = args) when name in @in_place_bifs,
    do: in_place_bif_target(context, name, args)

  # The runtime's own comparison gives what the port gives, but the port still counts as called.
  defp bif_target(context, name, [_left, _right] = args) when name in @ordering_bifs do
    {js, new_context} = SmallIntegers.ordering(context, name, args)
    {"Type.boolean(#{js})", Context.put_call(new_context, {:erlang, name, 2})}
  end

  # Only a literal divisor is known not to be 0, which has to raise.
  defp bif_target(context, name, [_dividend, {:integer, divisor}] = args)
       when name in [:div, :rem] and divisor != 0,
       do: in_place_bif_target(context, name, args)

  defp bif_target(context, name, args), do: general_bif_target(context, name, args)

  defp general_bif(context, name, args_js) do
    arity = length(args_js)
    key = JsCode.encode_as_string("#{name}/#{arity}")

    {"Erlang[#{key}](#{Enum.join(args_js, ", ")})",
     Context.put_call(context, {:erlang, name, arity})}
  end

  defp general_bif_target(context, name, args) do
    {args_js, args_context} = operands(context, args)
    general_bif(args_context, name, args_js)
  end

  defp in_place_bif_target(context, name, args) do
    case SmallIntegers.operands(context, args) do
      {:ok, [left, right], check, args_context} ->
        {general, new_context} = general_bif(args_context, name, [left, right])
        {"#{in_place_js(name, check, left, right)} : #{general}", new_context}

      :error ->
        general_bif_target(context, name, args)
    end
  end

  # A result past the safe range may be rounded and has to be a BigInt, so the general call gives
  # it. No operand is -0, so the result isn't either.
  defp in_place_js(name, check, left, right) when name in [:+, :-] do
    result = "#{left} #{name} #{right}"
    "#{check} && Number.isSafeInteger(#{result}) ? #{result}"
  end

  # JS gives -0 for a zero product with a negative operand, and + 0 turns it into 0.
  defp in_place_js(:*, check, left, right) do
    result = "#{left} * #{right}"
    "#{check} && Number.isSafeInteger(#{result}) ? #{result} + 0"
  end

  # The same as Type.integerDiv and Type.integerRem, with + 0 for a -0 result. The result is never
  # larger than the dividend, so it's always in the safe range.
  defp in_place_js(:div, check, left, right),
    do: "#{check} ? (#{left} - (#{left} % #{right})) / #{right} + 0"

  defp in_place_js(:rem, check, left, right), do: "#{check} ? (#{left} % #{right}) + 0"

  defp operands(context, operands),
    do: Enum.map_reduce(operands, context, &Context.operand(&2, &1))

  # A local function left out of the output (implemented in C, skipped or in another bundle) has no
  # JS name, so it's called through the module proxy, like an external function. In waiting mode, a
  # function of the async set is awaited, and so is the waiting copy of a function that has one in
  # the output. Any other compiled function never returns a promise, so its plain version is called
  # unawaited.
  defp local_target(context, {module, name, arity} = mfa) do
    if Map.has_key?(context.functions, {name, arity}) do
      {args, args_context} = args(context, arity)
      copy = if context.mode == :waiting, do: Context.copy_function(context, {name, arity})

      call =
        cond do
          Context.async?(context, mfa) ->
            Context.maybe_await(context, "#{Context.local_function(context, mfa)}(#{args})")

          copy != nil ->
            "(await #{copy}(#{args}))"

          true ->
            "#{Context.local_function(context, mfa)}(#{args})"
        end

      {call, Context.put_call(args_context, {:local, {name, arity}})}
    else
      external_target(context, module, name, arity)
    end
  end

  # The call whose function is known only at run time is given as the JS of the plain call, and the
  # name and the args of the scheduler function that makes it in pausable code.
  defp encode_apply(
         %Context{mode: :pausable} = context,
         {plain_js, {name, args_js}, call_context}
       ) do
    target_js = %{
      call: "$.#{name}(#{args_js})",
      entry: "$.#{name}Entry(#{args_js})",
      plain: plain_js
    }

    {js, new_context} = Blocks.split_dynamic_call(call_context, target_js, "the apply")
    {[Context.location_js(context), js], new_context}
  end

  defp encode_apply(context, {plain_js, _scheduler_call, call_context}) do
    {x0, new_context} = Context.register(call_context, {:x, 0})
    {[Context.location_js(context), x0, " = ", plain_js, ";"], new_context}
  end

  # The BEAM drops the caller's frame whatever apply calls, a BIF included.
  defp encode_tail_apply(
         %Context{mode: :pausable} = context,
         {_plain_js, {name, args_js}, new_context}
       ),
       do: {[Context.tail_call_js(context), "return $.#{name}Last(#{args_js});"], new_context}

  defp encode_tail_apply(context, {plain_js, _scheduler_call, new_context}),
    do: {[Context.tail_call_js(context), Context.return_js(context, plain_js)], new_context}

  # The args are in x0..x(n-1), the module in x(n) and the function in x(n+1).
  defp apply_call(context, arity) do
    {args, args_context} = args(context, arity)
    {module, module_context} = Context.register(args_context, {:x, arity})
    {name, name_context} = Context.register(module_context, {:x, arity + 1})

    apply_function(name_context, module, name, "Type.list([#{args}])")
  end

  defp erlang_apply(context, 2) do
    {call_js, new_context} = external_target(context, :erlang, :apply, 2)
    {call_js, {"applyFun", "x0, x1"}, new_context}
  end

  defp erlang_apply(context, 3) do
    {[module, name, args_list], args_context} =
      Enum.map_reduce(0..2, context, &Context.register(&2, {:x, &1}))

    apply_function(args_context, module, name, args_list)
  end

  defp apply_function(context, module, name, args_list) do
    {apply_js(context, module, name, args_list), {"apply", "#{module}, #{name}, #{args_list}"},
     put_external_call(context, {:erlang, :apply, 3})}
  end

  # Waiting code waits for the function apply calls. Other code raises when it returns a promise,
  # which it would otherwise carry on as a value.
  defp apply_js(%Context{mode: :waiting}, module, name, args_list),
    do: "(await Interpreter.asyncApply(#{module}, #{name}, #{args_list}))"

  defp apply_js(_context, module, name, args_list),
    do: "Interpreter.applySync(#{module}, #{name}, #{args_list})"

  defp external_target(context, module, name, arity) do
    mfa = {module, name, arity}

    if Context.server_only?(context, mfa),
      do: server_only_target(context, mfa),
      else: client_target(context, mfa)
  end

  # No bundle defines a server-only function (see Context.server_only?/2), so a call to one raises an
  # error that names the function making it. The raise is synchronous, so waiting code has nothing to
  # await. Only the call is recorded, as for any other function: the constant would record the module
  # as one the code names, which would add an edge to the call graph.
  #
  # The set of server-only functions isn't in the digest that decides whether a module's kept info is
  # still good (see Hologram.Compiler.CompiledErlang.digest/4). The info holds the recorded calls,
  # which are the same with any set, and the JS is kept for one build only, in compiled_erlang_plt.
  defp server_only_target(context, {module, name, arity} = mfa) do
    {module_js, constant_context} = Context.constant(context, module)
    {args, args_context} = args(%{constant_context | calls: context.calls}, arity)
    name_js = JsCode.encode_as_string("#{name}")

    caller_js =
      context
      |> caller_text()
      |> JsCode.encode_as_string()

    {"Interpreter.raiseServerOnlyCallError(#{module_js}, #{name_js}, [#{args}], #{caller_js})",
     put_external_call(args_context, mfa)}
  end

  defp client_target(context, {module, name, arity} = mfa) do
    {args, args_context} = external_args(context, mfa)
    new_context = put_external_call(args_context, mfa)

    call =
      case context.mode do
        :waiting ->
          class = JsCode.encode_module_ref(module, context.module)
          JsCode.encode_waiting_remote_call(class, mfa, args, context.async_mfas)

        _plain_or_pausable ->
          "#{external_function(context, module, name, arity)}(#{args})"
      end

    {call, new_context}
  end

  # An anonymous function or a comprehension is a function of its own in the BEAM file, so the text
  # names the function it was written in, which is the one the source has.
  defp caller_text(%Context{arity: arity, function: function, module: module}) do
    {module, name, arity} = CallGraph.enclosing_function({module, function, arity})
    Exception.format_mfa(module, name, arity)
  end

  # The port of erlang:error/1,2,3 takes the function that raises as an extra argument.
  defp external_args(context, {:erlang, :error, arity}) when arity in 1..3 do
    {args, new_context} = args(context, arity)
    {"#{args}, #{Context.raiser_js(context)}", new_context}
  end

  defp external_args(context, {_module, _name, arity}), do: args(context, arity)

  defp external_function(context, module, name, arity) do
    class = JsCode.encode_module_ref(module, context.module)
    "#{class}[#{JsCode.encode_as_string("#{name}/#{arity}")}]"
  end

  # apply/3 calls a function known only at run time, whether erlc emits it as an apply instruction
  # or, when the length of the args list isn't known, as an external call.
  defp put_external_call(context, {:erlang, :apply, 3} = mfa) do
    context
    |> Context.put_call(mfa)
    |> Context.put_call(:callback)
  end

  defp put_external_call(context, mfa), do: Context.put_call(context, mfa)

  defp args(context, arity) do
    {names, new_context} =
      Enum.map_reduce(0..(arity - 1)//1, context, &Context.register(&2, {:x, &1}))

    {Enum.join(names, ", "), new_context}
  end
end
