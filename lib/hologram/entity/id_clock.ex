defmodule Hologram.Entity.IdClock do
  @moduledoc false

  # The millisecond and the 12-bit counter of the ids Hologram.Entity.generate_id/0 makes, one
  # clock per node, the server's twin of #uuidv7Bytes() in assets/js/utils.mjs.
  # The state is one atomics cell holding last_ms * 4096 + counter.

  import Bitwise

  @counter_bits 12
  @counter_max 0xFFF
  @ref_key {__MODULE__, :ref}

  @on_load :init_ref

  @doc """
  Returns the millisecond and the counter of the next id: each call's pair is greater than the last
  call's on this node, whichever process makes it. The given 11-bit seed starts the counter in each
  new millisecond. More than about 2048 ids in one millisecond on the node run the counter out, and
  the clock borrows the next millisecond, so for as long as such a burst lasts the embedded time
  runs ahead of the system clock. The clock never goes back, even when the system clock does.
  """
  @spec next(non_neg_integer) :: {non_neg_integer, non_neg_integer}
  def next(seed) do
    ref = ref()
    next_state = advance(ref, :atomics.get(ref, 1), seed)

    {next_state >>> @counter_bits, next_state &&& @counter_max}
  end

  @doc false
  @spec step(non_neg_integer, non_neg_integer, non_neg_integer) :: non_neg_integer
  def step(last_state, now_ms, seed) do
    last_ms = last_state >>> @counter_bits
    counter = last_state &&& @counter_max

    cond do
      now_ms > last_ms -> (now_ms <<< @counter_bits) + seed
      counter < @counter_max -> last_state + 1
      true -> ((last_ms + 1) <<< @counter_bits) + seed
    end
  end

  # Another process that stored its state between the read and the swap makes the swap fail and
  # return that state, so the step is worked out again from it and a fresh clock reading.
  defp advance(ref, last_state, seed) do
    next_state = step(last_state, System.system_time(:millisecond), seed)

    case :atomics.compare_exchange(ref, 1, last_state, next_state) do
      :ok -> next_state
      current_state -> advance(ref, current_state, seed)
    end
  end

  defp ref, do: :persistent_term.get(@ref_key)

  # Runs once each time the module is loaded, before any process can call into it, so two processes
  # making the first ids at once can't each make a cell and have one overwrite the other. A reload
  # keeps the cell an earlier load made, so the clock doesn't start over.
  defp init_ref do
    if :persistent_term.get(@ref_key, nil) == nil do
      :persistent_term.put(@ref_key, :atomics.new(1, signed: true))
    end

    :ok
  end
end
