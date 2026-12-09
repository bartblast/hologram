defmodule Hologram.Job.Ref do
  @moduledoc false

  # The job whose run/1 the calling process is in, and which attempt of it. The oplog reads it and
  # stamps every effect written meanwhile with it, so each entry says which job's code made its change.
  # The attempt is part of it because a run that lost its lock can still be going when the job's next
  # attempt starts.
  #
  # Process-local and not inherited, like the batch in `Hologram.WriteBatch.Ref`: an effect written by a
  # process the job starts names no job.

  @type t :: %{attempt: pos_integer, id: String.t(), type: module}

  @key {__MODULE__, :ref}

  @doc """
  Returns the job the calling process is running, or nil when it is running none.
  """
  @spec get() :: t | nil
  def get do
    Process.get(@key)
  end

  @doc """
  Runs the given function with the given job set as the calling process' one and returns its result.
  The job set before the call is restored afterwards, raised exceptions included, so nested calls compose.
  """
  @spec with_ref(t, (-> any)) :: any
  def with_ref(ref, fun) do
    previous_ref = Process.get(@key)
    Process.put(@key, ref)

    try do
      fun.()
    after
      restore(previous_ref)
    end
  end

  defp restore(nil), do: Process.delete(@key)

  defp restore(ref), do: Process.put(@key, ref)
end
