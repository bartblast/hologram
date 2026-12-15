defmodule Hologram.Compiler.Bytecode.Instructions.Exceptions do
  @moduledoc false

  # Exceptions and stack traces (#2282).

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context

  # The raise instructions that take a source term, and the tag of the error reason they raise.
  @raise_tags %{
    badmatch: :badmatch,
    badrecord: :badrecord,
    case_end: :case_clause,
    try_case_end: :try_clause
  }

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions, do: [:if_end | Map.keys(@raise_tags)]

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # error/1 always throws, so nothing follows the raise. It's called from the function itself, so
  # the error is attributed to it, as on the BEAM, at the line of the last line instruction.
  def encode(:if_end, context) do
    {reason, new_context} = Context.constant(context, :if_clause)
    {[Context.location_js(context), ~s/Erlang["error\/1"](#{reason});/], new_context}
  end

  def encode({opcode, src}, context) when is_map_key(@raise_tags, opcode) do
    {tag, tag_context} = Context.constant(context, Map.fetch!(@raise_tags, opcode))
    {src, new_context} = Context.operand(tag_context, src)

    {[Context.location_js(context), ~s/Erlang["error\/1"](Type.tuple([#{tag}, #{src}]));/],
     new_context}
  end
end
