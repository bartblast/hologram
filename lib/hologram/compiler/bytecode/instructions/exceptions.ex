defmodule Hologram.Compiler.Bytecode.Instructions.Exceptions do
  @moduledoc false

  # Exceptions and stack traces (#2282).
  #
  # Try handlers. A function with a try runs its body inside the layout's JS try, whose catch block
  # hands boxed errors to the innermost active handler. Two function locals carry the state:
  # handler, the label of the innermost active handler (undefined when none is), and caught, the
  # error the catch block hands to that label. Entering a try saves the previous handler in the
  # try's catch tag register and makes the try's label the handler, and both leaving the try
  # (try_end) and entering its handler (try_case) restore the saved one. So the catch tag y
  # registers chain the handler stack, as catch tags do on the BEAM, and the BEAM's validator keeps
  # a catch tag register unwritten while its try is active.
  #
  # Catch expressions use the same chain. A catch's label is its catch_end, which both the normal
  # flow (x0 holds the value) and the catch block (caught holds the error) reach, so catch_end
  # turns a caught error into the catch's value only when there is one.
  #
  # Pausable functions. An active handler is kept across a call that returns to the scheduler loop,
  # and an error the callee raises is thrown again inside the JS try (see
  # Hologram.Compiler.Bytecode.Blocks), so the encoding is the same. caught is never set at a call,
  # as the first instruction at a handler's label takes it.
  #
  # Rethrows. A handler's raw stacktrace is the caught error itself, so bif raise and raw_raise
  # raise again with it: the error as it was when its class and reason are unchanged, else a new
  # error carrying its stacktrace.

  alias Hologram.Commons.StringUtils
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  # The raise instructions that take a source term, and the tag of the error reason they raise.
  @raise_tags %{
    badmatch: :badmatch,
    badrecord: :badrecord,
    case_end: :case_clause,
    try_case_end: :try_clause
  }

  # The catch block of a function with a try. Only boxed errors are caught, as in Elixir's try. What
  # the app's JS throws arrives here boxed, as a Hologram.JSError. Anything else isn't an Erlang
  # exception and propagates: a JS error that is a bug of the runtime, an interpreter error, or the
  # exit signal that ends a process. The newlines are normalized so a Windows checkout compiles the
  # same JS.
  @catch_js StringUtils.normalize_newlines("""
            if (handler === undefined || !(error instanceof HologramBoxedError)) throw error;
            caught = Interpreter.catchError(error);
            label = handler;
            continue body;\
            """)

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions,
    do: [
      {:bif, :raise},
      :build_stacktrace,
      :catch,
      :catch_end,
      :if_end,
      :raw_raise,
      :try,
      :try_case,
      :try_end
      | Map.keys(@raise_tags)
    ]

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # Re-raises the reason with the class and stacktrace of the raw stacktrace, which carries its
  # location, so no location is written. It always raises, so dst is never written.
  def encode({:bif, :raise, _fail, [trace, value], _dst}, context) do
    {trace, trace_context} = Context.operand(context, trace)
    {value, new_context} = Context.operand(trace_context, value)
    {"Interpreter.reraise(#{trace}, #{value});", new_context}
  end

  # x0 holds the raw stacktrace try_case put there: the caught error.
  def encode(:build_stacktrace, context) do
    {x0, new_context} = Context.register(context, {:x, 0})
    {"#{x0} = Interpreter.boxStacktrace(#{x0});", new_context}
  end

  def encode({:catch, tag, label}, context), do: encode({:try, tag, label}, context)

  def encode({:catch_end, {:y, _n} = tag}, context) do
    {tag, tag_context} = Context.register(context, tag)
    {x0, new_context} = Context.register(tag_context, {:x, 0})

    {"handler = #{tag}; if (caught !== undefined) {#{x0} = Interpreter.catchValue(caught); " <>
       "caught = undefined;}", new_context}
  end

  def encode({:try, {:y, _n} = tag, {:f, label}}, context) do
    {tag, new_context} = Context.register(context, tag)

    {"#{tag} = handler; handler = #{Context.label_js(new_context, label)};",
     new_context
     |> Context.local("handler")
     |> Context.local("caught")
     |> Context.set_catch(@catch_js)}
  end

  def encode({:try_end, {:y, _n} = tag}, context) do
    {tag, new_context} = Context.register(context, tag)
    {"handler = #{tag};", new_context}
  end

  # The handler gets the class in x0, the reason in x1 and the raw stacktrace in x2, which is the
  # error itself: build_stacktrace boxes its frames, and a rethrow raises it again.
  def encode({:try_case, {:y, _n} = tag}, context) do
    {tag, tag_context} = Context.register(context, tag)

    {registers, new_context} =
      Enum.map_reduce(0..2, tag_context, &Context.register(&2, {:x, &1}))

    [x0, x1, x2] = registers

    {"handler = #{tag}; #{x0} = caught.kind; #{x1} = caught.value; #{x2} = caught; " <>
       "caught = undefined;", new_context}
  end

  # error/1 always throws, so nothing follows the raise. It's called from the function itself, so
  # the error is attributed to it, as on the BEAM, at the line of the last line instruction.
  def encode(:if_end, context) do
    {reason, reason_context} = Context.constant(context, :if_clause)

    {[Context.location_js(context), ~s/Erlang["error\/1"](#{reason});/],
     Context.put_call(reason_context, {:erlang, :error, 1})}
  end

  # Raises x0:x1 with the raw stacktrace in x2. With a class other than error, exit or throw it
  # doesn't raise, and x0 becomes badarg, as erlang:raise/3 returns.
  def encode(:raw_raise, context) do
    {registers, new_context} = Enum.map_reduce(0..2, context, &Context.register(&2, {:x, &1}))
    [x0, x1, x2] = registers
    {"#{x0} = Interpreter.rawRaise(#{x0}, #{x1}, #{x2});", new_context}
  end

  def encode({opcode, src}, context) when is_map_key(@raise_tags, opcode) do
    {tag, tag_context} = Context.constant(context, Map.fetch!(@raise_tags, opcode))
    {src, src_context} = Context.operand(tag_context, src)

    {[Context.location_js(context), ~s/Erlang["error\/1"](Type.tuple([#{tag}, #{src}]));/],
     Context.put_call(src_context, {:erlang, :error, 1})}
  end
end
