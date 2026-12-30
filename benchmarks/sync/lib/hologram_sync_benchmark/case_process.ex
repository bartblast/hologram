defmodule HologramSyncBenchmark.CaseProcess do
  @moduledoc false

  # credo:disable-for-this-file Credo.Check.Refactor.IoPuts

  # Runs a case that leaves something in the database to clean up. Its writers and connections are
  # linked to the process that runs it, so one that fails takes that process down without running an
  # `after`. So the case gets a process of its own, and the caller cleans up once it's gone.

  alias HologramSyncBenchmark.Report

  @doc """
  Runs the given function in a process of its own, then the given cleanup steps, each a title and a
  function, however the process ended, and returns :ok. Exits with the process's reason when it
  failed.

  The steps run after a failure early in the case too, so one has to do no harm when there's nothing
  to clean up.
  """
  @spec run((-> term), [{String.t(), (-> term)}]) :: :ok
  def run(fun, clean_up_steps) do
    {pid, ref} = spawn_monitor(fun)

    reason =
      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> reason
      end

    Enum.each(clean_up_steps, fn {title, step} -> attempt(title, step) end)

    if reason != :normal, do: exit(reason)

    :ok
  end

  # Never raises: a cleanup that fails, like one on a connection that's gone, mustn't hide the error
  # that ended the run, or keep the next step from running.
  defp attempt(title, step) do
    step.()
  catch
    kind, reason -> IO.puts("#{title} failed: #{Report.short_reason(kind, reason)}")
  end
end
