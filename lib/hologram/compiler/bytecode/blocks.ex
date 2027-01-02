defmodule Hologram.Compiler.Bytecode.Blocks do
  @moduledoc false

  # The ways the code of a pausable function ends a block of the scheduler loop. See "Pausable
  # functions" in the docs of Hologram.Compiler.Bytecode, and assets/js/erts/scheduler.mjs for the
  # rules blocks follow.

  alias Hologram.Compiler.Bytecode.Context

  @doc """
  Returns the JS of a call that enters the callee's block and goes on in another block after it. The
  args must be in `X` already. `callee` names the call in an error, like "the fun call".

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_call(Context.t(), String.t(), String.t()) :: {iodata, Context.t()}
  def split_call(context, entry_js, callee) do
    {push_js, restore_js, new_context} = split(context, callee)

    {[push_js, " return ", entry_js, ";\n", restore_js], new_context}
  end

  @doc """
  Returns the JS of a non-tail call to a function that shares the current function's JS function, or
  to the current function itself, given the callee, its entry label and the JS that writes the args
  to `X`. It pushes the frame as a split call does and jumps to the callee's entry, with the args
  already in their registers. With client stacktraces compiled in, when a function can only call
  itself this way, it jumps only when the function's entry block is the function itself, and
  otherwise enters it like any split call, through the traced entry block that gives the call a
  frame of its own.

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_jump_call(Context.t(), mfa, pos_integer, iodata) :: {iodata, Context.t()}
  def split_jump_call(context, {module, name, arity} = mfa, entry, args_js) do
    callee = "the call of #{Exception.format_mfa(module, name, arity)}"
    {push_js, restore_js, split_context} = split(context, callee)
    {jump_js, new_context} = Context.jump(split_context, entry)

    call_js =
      if context.stacktraces? do
        function_js = Context.local_function(context, mfa)

        [
          " if (#{function_js}.entry === p) ",
          jump_js,
          " ",
          args_js,
          "return #{function_js}.entry;"
        ]
      else
        [" ", jump_js]
      end

    {[push_js, call_js, "\n", restore_js], new_context}
  end

  @doc """
  Returns the JS of a call whose target is known only at run time. `target_js` holds the JS of the
  three ways to call it:

    * `:call` - the scheduler's call, like `$.callFun(...)`, which ends the block whether the target
      can pause or not
    * `:entry` - gives the target's entry block, with the args written to `X`, or null when the
      target can't pause or the call is a bad one
    * `:plain` - the call of a plain function

  Raises `ArgumentError` when the call is reached with different frame sizes.
  """
  @spec split_dynamic_call(
          Context.t(),
          %{call: String.t(), entry: String.t(), plain: String.t()},
          String.t()
        ) :: {iodata, Context.t()}
  def split_dynamic_call(context, target_js, callee)

  # An error the plain call raises goes to the function's own JS try, which would find what was
  # pushed for the call still on the stack. So nothing is pushed before the entry block is known, and
  # the plain call goes on in the same block, after the code that pops what was saved.
  def split_dynamic_call(%Context{catches?: true} = context, target_js, callee) do
    {push_js, restore_js, split_context} = split(context, callee)
    {label, label_context} = Context.new_label(split_context)
    {jump_js, new_context} = Context.jump(label_context, label)

    js = [
      "{ const next = #{target_js.entry}; if (next !== null) { ",
      push_js,
      " return next; } }\nx0 = #{target_js.plain};\n",
      jump_js,
      "\n",
      restore_js,
      "\ncase #{Context.label_js(new_context, label)}:"
    ]

    {js, new_context}
  end

  def split_dynamic_call(context, target_js, callee),
    do: split_call(context, target_js.call, callee)

  @doc """
  Returns the JS of a tail call that enters the callee's block. The args must be in `X` already.
  """
  @spec tail_call_js(String.t()) :: String.t()
  def tail_call_js(entry_js), do: "$.dropFrame(); return #{entry_js};"

  @doc """
  Returns the JS that makes the process wait for a message, and then goes on at the given label of
  the function in another block.

  A wait that isn't allowed raises before anything is pushed. Raises `ArgumentError` when the wait
  is reached with different frame sizes.
  """
  @spec wait(Context.t(), pos_integer) :: {iodata, Context.t()}
  def wait(context, loop_label) do
    {saved, saved_context} = saved(context, "the receive")
    {label_js, message_js, new_context} = message_case(saved_context, saved, loop_label)

    js = ["{", wait_js(saved, label_js), "}\n", message_js]

    {js, new_context}
  end

  @doc """
  Returns the JS that makes the process wait for a message until the timeout in the given operand
  passes. With a message it goes on at the given label of the function in another block. When the
  timeout has passed, it goes on at the code that follows, also in another block.

  A bad timeout and a wait that isn't allowed raise before anything is pushed. Raises
  `ArgumentError` when the wait is reached with different frame sizes.
  """
  @spec wait_timeout(Context.t(), pos_integer, term) :: {iodata, Context.t()}
  def wait_timeout(context, loop_label, src) do
    {timeout, timeout_context} = Context.operand(context, src)
    {frame, saved_context} = saved(timeout_context, "the receive")

    # A receive without clauses can have its timeout in an x register. The BEAM doesn't keep it
    # either, but it reads the timeout only on the first wait, and this code reads it on each one.
    kept_timeout = if x_register?(src), do: [timeout], else: []
    saved = frame ++ kept_timeout

    {label_js, message_js, message_context} = message_case(saved_context, saved, loop_label)
    {timeout_label, new_context} = Context.new_label(message_context)
    timeout_label_js = Context.label_js(new_context, timeout_label)

    js = [
      "{const timeout = Interpreter.receiveTimeout(#{timeout});\n",
      wait_js(saved, "#{label_js}, timeout, #{timeout_label_js}"),
      "}\n",
      message_js,
      "\ncase #{timeout_label_js}:",
      restore_js(saved)
    ]

    {js, new_context}
  end

  # The case a waiting function goes on at when a message arrives, which jumps back to the receive,
  # with the JS of its label. The scheduler is given the label itself, as the next block to run. It
  # isn't a resume label, because no callee raises into the function while it waits.
  defp message_case(context, saved, loop_label) do
    {label, label_context} = Context.new_label(context)
    {jump_js, new_context} = Context.jump(label_context, loop_label)
    label_js = Context.label_js(new_context, label)

    {label_js, ["case #{label_js}:", restore_js(saved), "\n", jump_js], new_context}
  end

  # The wait comes before the push, since it raises in code that can't wait. What was pushed would stay
  # on the stack when the function catches the error, and the scheduler would take the function there
  # for a caller that catches errors. When the wait is over at once, it gives the timeout's label, whose
  # case pops what was pushed.
  defp wait_js(saved, args_js) do
    [
      "const next = $.waitForMessage(#{args_js}); S.push(",
      Enum.map(saved, &[&1, ", "]),
      "p); return next;"
    ]
  end

  # The y registers of the stack frame go on the process's stack, under the function itself (p) and
  # the label it goes on at after the call. That block starts at the case after the return, with the
  # result already in x0, which every block declares from X[0], or which a return in the same JS
  # function leaves there when it goes on in place.
  #
  # In a function with a try or a catch, the innermost active handler goes under them. When the
  # callee raises, the scheduler runs the function at the same label with the error, which is thrown
  # again once everything is restored, so the function's catch block treats it like an error of a
  # plain call.
  defp split(context, callee) do
    {label, label_context} = Context.resume_label(context)
    label_js = Context.label_js(label_context, label)

    {saved, saved_context} = saved(label_context, callee)
    rethrow_js = if context.catches?, do: "\nif (thrown !== undefined) throw thrown;", else: []

    {_x0, new_context} = Context.register(saved_context, {:x, 0})

    push_js = ["S.push(", Enum.map(saved, &[&1, ", "]), "p, #{label_js});"]

    {push_js, ["case #{label_js}:", restore_js(saved), rethrow_js], new_context}
  end

  # The JS locals the function needs after it leaves the current block, in the order they're pushed.
  defp saved(context, callee) do
    {registers, new_context} =
      Enum.map_reduce(
        0..(frame_size!(context, callee) - 1)//1,
        context,
        &Context.register(&2, {:y, &1})
      )

    {if(context.catches?, do: ["handler" | registers], else: registers), new_context}
  end

  defp restore_js(saved) do
    saved
    |> Enum.reverse()
    |> Enum.map(&"\n#{&1} = S.pop();")
  end

  # A call the frame size pass doesn't reach never runs.
  defp frame_size!(%Context{frame_size: nil}, _callee), do: 0

  defp frame_size!(%Context{frame_size: :ambiguous} = context, callee) do
    raise ArgumentError,
          "#{callee} in " <>
            "#{Exception.format_mfa(context.module, context.function, context.arity)} " <>
            "is reached with different frame sizes"
  end

  defp frame_size!(%Context{frame_size: size}, _callee), do: size

  defp x_register?({:tr, register, _type}), do: x_register?(register)

  defp x_register?(operand), do: match?({:x, _n}, operand)
end
