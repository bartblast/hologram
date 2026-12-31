defmodule Hologram.Compiler.Bytecode.Instructions.Receives do
  @moduledoc false

  # Sends and receives (#2587).
  #
  # A receive is a loop over the mailbox. loop_rec reads the message at the process's receive
  # cursor into x0, or jumps to the wait or timeout label when there are no more messages. The match
  # and guard code follows, jumping on a mismatch to loop_rec_end, which moves the cursor to the
  # next message and starts the loop again. A match reaches remove_message, which takes the message
  # out of the mailbox. remove_message and timeout both leave the cursor at the first message, so
  # the next receive starts there. Only match and guard code runs between loop_rec and
  # remove_message, so nothing is awaited there in waiting mode.
  #
  # A receive that matches only messages with a new reference skips the messages that were there before
  # the reference was made, since none of them can have it. recv_marker_reserve marks the end of the
  # mailbox before the reference is made, and recv_marker_bind ties the marker to the reference.
  # recv_marker_use, which comes before the loop, moves the cursor to the marker, and
  # recv_marker_clear drops the marker once no receive needs it. See assets/js/erts/mailbox.mjs.
  #
  # In pausable mode wait ends the block, and the process waits until it gets a message. The cursor
  # stays where it is, so the function goes on at loop_rec with the new message, also when it's a
  # priority one, which goes in before the ordinary ones. The x registers aren't kept, as on the BEAM.
  # wait_timeout does the same, and when the timeout passes first, the function goes on at the code
  # after it, which starts with the timeout instruction. In the other modes both raise when the
  # process would have to wait.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Blocks
  alias Hologram.Compiler.Bytecode.Context

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      :loop_rec,
      :loop_rec_end,
      :recv_marker_bind,
      :recv_marker_clear,
      :recv_marker_reserve,
      :recv_marker_use,
      :remove_message,
      :send,
      :timeout,
      :wait,
      :wait_timeout
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # With no more messages x0 is left undefined. The code at the label never reads it.
  def encode({:loop_rec, {:f, label}, {:x, 0} = dst}, context) do
    {dst, dst_context} = Context.register(context, dst)
    {jump, new_context} = Context.jump(dst_context, label)
    {"#{dst} = Interpreter.receivePeek(); if (#{dst} === undefined) #{jump}", new_context}
  end

  def encode({:loop_rec_end, {:f, label}}, context) do
    {jump, new_context} = Context.jump(context, label)
    {"Interpreter.receiveNext(); #{jump}", new_context}
  end

  # The marker's register holds a JS object, or null when the mailbox was empty. Only a move and
  # recv_marker_bind read it.
  def encode({:recv_marker_reserve, dst}, context) do
    {dst, new_context} = Context.register(context, dst)
    {"#{dst} = Interpreter.receiveMarkerReserve();", new_context}
  end

  def encode({:recv_marker_bind, marker, ref}, context) do
    {marker, marker_context} = Context.operand(context, marker)
    {ref, new_context} = Context.operand(marker_context, ref)
    {"Interpreter.receiveMarkerBind(#{marker}, #{ref});", new_context}
  end

  def encode({:recv_marker_clear, ref}, context) do
    {ref, new_context} = Context.operand(context, ref)
    {"Interpreter.receiveMarkerClear(#{ref});", new_context}
  end

  def encode({:recv_marker_use, ref}, context) do
    {ref, new_context} = Context.operand(context, ref)
    {"Interpreter.receiveMarkerUse(#{ref});", new_context}
  end

  def encode(:remove_message, context), do: {"Interpreter.receiveRemove();", context}

  # P ! M, with the destination in x0 and the message in x1, which is also the result.
  def encode(:send, context) do
    {x0, x0_context} = Context.register(context, {:x, 0})
    {x1, new_context} = Context.register(x0_context, {:x, 1})

    {[Context.location_js(context), ~s/#{x0} = Erlang["send\/2"](#{x0}, #{x1});/],
     Context.put_call(new_context, {:erlang, :send, 2})}
  end

  def encode(:timeout, context), do: {"Interpreter.receiveReset();", context}

  # Process.info/2 can read the stacktrace of a waiting process, so the location is written first.
  def encode({:wait, {:f, label}}, %Context{mode: :pausable} = context) do
    {js, new_context} = Blocks.wait(context, label)
    {[Context.location_js(context), js], new_context}
  end

  # It always throws, so the jump back to the loop isn't written.
  def encode({:wait, {:f, _label}}, context),
    do: {"Interpreter.raiseReceiveWouldWait();", context}

  # A bad timeout raises an error, so the location is written first.
  def encode({:wait_timeout, {:f, label}, src}, %Context{mode: :pausable} = context) do
    {js, new_context} = Blocks.wait_timeout(context, label, src)
    {[Context.location_js(context), js], new_context}
  end

  # It returns only when the timeout is 0, and then the timeout instruction after it runs. Otherwise
  # it throws, so the jump back to the loop isn't written.
  def encode({:wait_timeout, {:f, _label}, src}, context) do
    {timeout, new_context} = Context.operand(context, src)

    {[Context.location_js(context), "Interpreter.receiveWaitTimeout(#{timeout});"], new_context}
  end
end
