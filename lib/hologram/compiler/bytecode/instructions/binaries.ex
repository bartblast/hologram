defmodule Hologram.Compiler.Bytecode.Instructions.Binaries do
  @moduledoc false

  # Binary construction (#2281) and matching (#2425, UTF matching #2473). A match context is a
  # mutable runtime object that lives only in registers and local call args, and a match position
  # is a plain JS number, so neither is a term.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.UnsupportedError

  # The BEAM's integers hold magnitudes below 2^4194240.
  @max_integer_bits 4_194_240

  @doc """
  Returns the instruction keys this family encodes.
  """
  @spec instructions() :: [atom | {atom, atom}]
  def instructions do
    [
      :bs_create_bin,
      {:test, :bs_get_binary2},
      {:test, :bs_get_float2},
      {:test, :bs_get_integer2},
      :bs_get_position,
      :bs_get_tail,
      {:test, :bs_get_utf16},
      {:test, :bs_get_utf32},
      {:test, :bs_get_utf8},
      :bs_init_writable,
      :bs_match,
      {:test, :bs_match_string},
      :bs_set_position,
      {:test, :bs_skip_bits2},
      {:test, :bs_skip_utf16},
      {:test, :bs_skip_utf32},
      {:test, :bs_skip_utf8},
      {:test, :bs_start_match3},
      :bs_start_match4,
      {:gc_bif, :bit_size},
      {:gc_bif, :byte_size}
    ]
  end

  @doc """
  Returns the JS of the given instruction.
  """
  @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
  def encode(instruction, context)

  # The writable binary is a plain empty one: Bitstring.build/1 grows the accumulator in place
  # while nothing has been appended past its end.
  def encode(:bs_init_writable, context) do
    {x0, new_context} = Context.register(context, {:x, 0})
    {~s/#{x0} = Type.bitstring("");/, new_context}
  end

  # The segments come flat, 6 items each. The allocation, the live count and the instruction's
  # unit only matter to the BEAM's memory management.
  def encode({:bs_create_bin, fail, _alloc, _live, _unit, dst, {:list, items}}, context) do
    {segments, segments_context} =
      items
      |> Enum.chunk_every(6)
      |> Enum.map_reduce(context, &segment(&2, &1))

    {dst, dst_context} = Context.operand(segments_context, dst)

    construction(dst_context, fail, dst, "[#{Enum.join(segments, ", ")}]")
  end

  # Matching never raises, so no matching instruction writes the location. erlc never emits a
  # start match without a fail label, so label 0 is unsupported.
  def encode({:test, :bs_start_match3, {:f, label} = fail, _live, [src], dst}, context)
      when label != 0 do
    start_match(context, fail, src, dst)
  end

  # The no_fail and resume modes get a bitstring or a match context, so they never fail.
  def encode({:bs_start_match4, {:atom, mode}, _live, src, dst}, context)
      when mode in [:no_fail, :resume] do
    {src, src_context} = Context.operand(context, src)
    {dst, new_context} = Context.operand(src_context, dst)
    {"#{dst} = Bitstring.startMatch(#{src});", new_context}
  end

  def encode({:bs_start_match4, {:f, label} = fail, _live, src, dst}, context)
      when label != 0 do
    start_match(context, fail, src, dst)
  end

  def encode({:bs_get_position, match_context, dst, _live}, context) do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {dst, new_context} = Context.operand(match_context_context, dst)
    {"#{dst} = #{match_context}.offset;", new_context}
  end

  # The position always comes from a register a bs_get_position wrote.
  def encode({:bs_set_position, match_context, {kind, _n} = position}, context)
      when kind in [:x, :y] do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {position, new_context} = Context.operand(match_context_context, position)
    {"#{match_context}.offset = #{position};", new_context}
  end

  def encode({:bs_get_tail, match_context, dst, _live}, context) do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {dst, new_context} = Context.operand(match_context_context, dst)
    {"#{dst} = Bitstring.matchTail(#{match_context});", new_context}
  end

  # Every bs_match starts with a check, so it always has a fail label. The commands run in order,
  # each check measured from the position the commands before it left. Only the last command may
  # write the match context's register.
  def encode(
        {:bs_match, {:f, label}, match_context, {:commands, commands}} = instruction,
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {jump, jump_context} = Context.jump(match_context_context, label)

    {js, new_context} =
      Enum.map_reduce(commands, jump_context, fn command, acc ->
        command(acc, command, match_context, jump, instruction)
      end)

    {Enum.intersperse(js, "\n"), new_context}
  end

  # A variable-size get. Like every matching test, it writes Dst only on success, after every
  # check: the size can come from Dst's register, and the fail label can be the func_info label.
  # A size that isn't a non-negative integer, or needs more bits than are left, fails.
  def encode(
        {:test, :bs_get_integer2, {:f, label}, _live,
         [match_context, size, unit, {:field_flags, flag_list} = flags], dst},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {size, size_context} = Context.operand(match_context_context, size)
    {dst, dst_context} = Context.operand(size_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)

    {"{const n = Bitstring.matchSize(#{match_context}, #{size}, #{unit}); " <>
       "const v = n < 0 ? null : Bitstring.matchIntegerChecked(#{match_context}, n, " <>
       "#{:signed in flag_list}, #{little?(flags)}); if (v === null) #{jump} #{dst} = v;}",
     new_context}
  end

  # A float of 0 bits matches and gives 0.0. One of 16, 32 or 64 bits matches unless it is an
  # infinity or NaN, and any other size fails.
  def encode(
        {:test, :bs_get_float2, {:f, label}, _live, [match_context, size, unit, flags], dst},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {size, size_context} = Context.operand(match_context_context, size)
    {dst, dst_context} = Context.operand(size_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)

    {"{const n = Bitstring.matchSize(#{match_context}, #{size}, #{unit}); " <>
       "const v = n < 0 ? null : Bitstring.matchFloat(#{match_context}, n, #{little?(flags)}); " <>
       "if (v === null) #{jump} #{dst} = v;}", new_context}
  end

  # Size all takes the rest, and fails unless its bit count is a multiple of the unit.
  def encode(
        {:test, :bs_get_binary2, {:f, label}, _live, [match_context, {:atom, :all}, unit, _flags],
         dst},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {dst, dst_context} = Context.operand(match_context_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)

    {"{const n = #{match_context}.bitCount - #{match_context}.offset; " <>
       "if (n % #{unit} !== 0) #{jump} #{dst} = Bitstring.matchBitstring(#{match_context}, n);}",
     new_context}
  end

  def encode(
        {:test, :bs_get_binary2, {:f, label}, _live, [match_context, size, unit, _flags], dst},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {size, size_context} = Context.operand(match_context_context, size)
    {dst, dst_context} = Context.operand(size_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)

    {"{const n = Bitstring.matchSize(#{match_context}, #{size}, #{unit}); " <>
       "if (n < 0) #{jump} #{dst} = Bitstring.matchBitstring(#{match_context}, n);}", new_context}
  end

  def encode(
        {:test, :bs_skip_bits2, {:f, label}, [match_context, {:atom, :all}, unit, _flags]},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {jump, new_context} = Context.jump(match_context_context, label)

    {"if ((#{match_context}.bitCount - #{match_context}.offset) % #{unit} !== 0) #{jump} " <>
       "#{match_context}.offset = #{match_context}.bitCount;", new_context}
  end

  def encode(
        {:test, :bs_skip_bits2, {:f, label}, [match_context, size, unit, _flags]},
        context
      )
      when label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {size, size_context} = Context.operand(match_context_context, size)
    {jump, new_context} = Context.jump(size_context, label)

    {"{const n = Bitstring.matchSize(#{match_context}, #{size}, #{unit}); " <>
       "if (n < 0) #{jump} #{match_context}.offset += n;}", new_context}
  end

  # The string is a binary constant padded with zero bits when the bit count isn't a multiple of 8.
  # A match that fails leaves the position.
  def encode(
        {:test, :bs_match_string, {:f, label}, [match_context, bits, {:string, string}]},
        context
      )
      when label != 0 and is_integer(bits) do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {string, string_context} = Context.constant(match_context_context, string)
    {jump, new_context} = Context.jump(string_context, label)

    {"if (!Bitstring.matchString(#{match_context}, #{bits}, #{string})) #{jump}", new_context}
  end

  # A UTF get or skip moves the position only on success. The get writes Dst after the check,
  # since Dst can be the match context's register and the fail label the func_info label.
  def encode({:test, op, {:f, label}, [match_context, _live, flags, dst]}, context)
      when op in [:bs_get_utf8, :bs_get_utf16, :bs_get_utf32] and label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {dst, dst_context} = Context.operand(match_context_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)

    {"{const v = #{utf_match_js(op, match_context, flags)}; if (v === null) #{jump} #{dst} = v;}",
     new_context}
  end

  def encode({:test, op, {:f, label}, [match_context, _live, flags]}, context)
      when op in [:bs_skip_utf8, :bs_skip_utf16, :bs_skip_utf32] and label != 0 do
    {match_context, match_context_context} = Context.operand(context, match_context)
    {jump, new_context} = Context.jump(match_context_context, label)
    {"if (#{utf_match_js(op, match_context, flags)} === null) #{jump}", new_context}
  end

  # byte_size and bit_size are the only BIFs that can take a match context, and they give its
  # remaining size. Any other term goes through Calls, with the BIF's errors, location and fail
  # label. A match context can't make them fail, so its branch needs no location or jump.
  def encode({:gc_bif, name, _fail, _live, [src], dst} = instruction, context)
      when name in [:bit_size, :byte_size] do
    {src, src_context} = Context.operand(context, src)
    {dst, dst_context} = Context.operand(src_context, dst)
    {calls_js, new_context} = Calls.encode(instruction, dst_context)
    method = if name == :bit_size, do: "matchContextBitSize", else: "matchContextByteSize"

    {[
       "if (Bitstring.isMatchContext(#{src})) { #{dst} = Bitstring.#{method}(#{src}); } else { ",
       calls_js,
       " }"
     ], new_context}
  end

  def encode(instruction, context), do: unsupported!(instruction, context)

  defp command(context, {:ensure_at_least, bits, 1}, match_context, jump, _instruction)
       when is_integer(bits) do
    {"if (#{match_context}.bitCount - #{match_context}.offset < #{bits}) #{jump}", context}
  end

  defp command(context, {:ensure_at_least, bits, unit}, match_context, jump, _instruction)
       when is_integer(bits) and is_integer(unit) and unit > 1 do
    {"{const r = #{match_context}.bitCount - #{match_context}.offset - #{bits}; " <>
       "if (r < 0 || r % #{unit} !== 0) #{jump}}", context}
  end

  defp command(context, {:ensure_exactly, bits}, match_context, jump, _instruction)
       when is_integer(bits) do
    {"if (#{match_context}.bitCount - #{match_context}.offset !== #{bits}) #{jump}", context}
  end

  # Only a read of more bits than the BEAM's integers hold can give a value that is too big, and
  # then the match fails, like a variable-size get. The BEAM itself crashes on such a value here.
  defp command(
         context,
         {:integer, _live, {:literal, flags} = literal, size, unit, dst},
         match_context,
         jump,
         _instruction
       )
       when is_integer(size) and is_integer(unit) and size * unit > @max_integer_bits do
    {dst, new_context} = Context.operand(context, dst)

    {"{const v = Bitstring.matchIntegerChecked(#{match_context}, #{size * unit}, " <>
       "#{:signed in flags}, #{little?(literal)}); if (v === null) #{jump} #{dst} = v;}",
     new_context}
  end

  defp command(
         context,
         {:integer, _live, {:literal, flags} = literal, size, unit, dst},
         match_context,
         _jump,
         _instruction
       )
       when is_integer(size) and is_integer(unit) do
    {dst, new_context} = Context.operand(context, dst)

    {"#{dst} = Bitstring.matchInteger(#{match_context}, #{size * unit}, " <>
       "#{:signed in flags}, #{little?(literal)});", new_context}
  end

  defp command(
         context,
         {:binary, _live, {:literal, _flags}, size, unit, dst},
         match_context,
         _jump,
         _instruction
       )
       when is_integer(size) and is_integer(unit) do
    {dst, new_context} = Context.operand(context, dst)
    {"#{dst} = Bitstring.matchBitstring(#{match_context}, #{size * unit});", new_context}
  end

  defp command(context, {:skip, bits}, match_context, _jump, _instruction)
       when is_integer(bits) do
    {"#{match_context}.offset += #{bits};", context}
  end

  # An earlier check already covered the tail's unit.
  defp command(context, {:get_tail, _live, _unit, dst}, match_context, _jump, _instruction) do
    {dst, new_context} = Context.operand(context, dst)
    {"#{dst} = Bitstring.matchTail(#{match_context});", new_context}
  end

  # erlc splits a longer comparison into pieces of at most 31 bits, which fit a JS number read
  # exactly.
  defp command(context, {:"=:=", nil, bits, value}, match_context, jump, _instruction)
       when is_integer(bits) and bits <= 31 and is_integer(value) do
    {"if (!Bitstring.matchEquals(#{match_context}, #{bits}, #{value})) #{jump}", context}
  end

  defp command(context, _command, _match_context, _jump, instruction),
    do: unsupported!(instruction, context)

  defp unsupported!(instruction, context) do
    raise UnsupportedError,
      message:
        "the bytecode compiler can't compile #{inspect(instruction)}, " <>
          "in #{Exception.format_mfa(context.module, context.function, context.arity)}"
  end

  # Dst is written only on success: Src and Dst can be the same register, and the fail label can
  # be the func_info label, whose FunctionClauseError reads the argument registers.
  defp start_match(context, {:f, label}, src, dst) do
    {src, src_context} = Context.operand(context, src)
    {dst, dst_context} = Context.operand(src_context, dst)
    {jump, new_context} = Context.jump(dst_context, label)
    {"{const c = Bitstring.startMatch(#{src}); if (c === null) #{jump} #{dst} = c;}", new_context}
  end

  # UTF-8 has no byte order.
  defp utf_match_js(op, match_context, _flags) when op in [:bs_get_utf8, :bs_skip_utf8],
    do: "Bitstring.matchUtf8(#{match_context})"

  defp utf_match_js(op, match_context, flags) when op in [:bs_get_utf16, :bs_skip_utf16],
    do: "Bitstring.matchUtf16(#{match_context}, #{little?(flags)})"

  defp utf_match_js(op, match_context, flags) when op in [:bs_get_utf32, :bs_skip_utf32],
    do: "Bitstring.matchUtf32(#{match_context}, #{little?(flags)})"

  defp construction(context, {:f, 0}, dst, segments),
    do: {[Context.location_js(context), "#{dst} = Bitstring.build(#{segments});"], context}

  # Bitstring.buildInGuard/1 gives null where Bitstring.build/1 raises, a too-large segment's
  # system_limit included, without building the error. Any other JS error keeps propagating: a
  # bug, or segments that each fit but together need more memory than the browser allocates.
  # Nothing escapes, so no location is written. Dst is written only on success, since the fail
  # label can be the func_info label, whose FunctionClauseError reads the argument registers.
  defp construction(context, {:f, label}, dst, segments) do
    {jump, new_context} = Context.jump(context, label)

    {"{const b = Bitstring.buildInGuard(#{segments}); if (b === null) #{jump} #{dst} = b;}",
     new_context}
  end

  # A string segment holds a binary constant, which Bitstring.build/1 takes whole.
  defp segment(context, [{:atom, :string}, index, unit, flags, {:string, bin}, _size]) do
    {value, new_context} = Context.constant(context, bin)
    {segment_js("string", index, unit, flags, value, "null"), new_context}
  end

  # Bitstring.build/1 grows an append segment's bitstring in place when nothing has been appended
  # past its end, and copies it otherwise, like the BEAM.
  defp segment(context, [{:atom, type}, index, unit, flags, src, size]) do
    {value, value_context} = Context.operand(context, src)
    {size, new_context} = size(value_context, size)
    {segment_js(build_type(type), index, unit, flags, value, size), new_context}
  end

  defp build_type(type) when type in [:append, :private_append], do: "append"
  defp build_type(type), do: Atom.to_string(type)

  # A binary or append segment taking the whole value has size all, a utf segment undefined.
  defp size(context, {:atom, all}) when all in [:all, :undefined], do: {"null", context}
  defp size(context, size), do: Context.operand(context, size)

  defp segment_js(type, index, unit, flags, value, size),
    do: ~s/["#{type}", #{index}, #{unit}, #{little?(flags)}, #{value}, #{size}]/

  # Native order is little-endian on every machine Hologram runs on.
  defp little?(nil), do: false
  defp little?({:literal, flags}), do: :little in flags or :native in flags
  defp little?({:field_flags, flags}), do: :little in flags or :native in flags
end
