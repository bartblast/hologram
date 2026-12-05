# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose run/1 does whatever its outcome attribute names, so that one fixture covers
# every answer the runner has to classify and both halves of the authority rule. It declares
# allow :read and no allow :create, which is what makes a create under an acting user a denial
# rather than the teaching refusal a type declaring nothing gets.
defmodule Hologram.Test.Fixtures.Job.Module3 do
  use Hologram.Job

  import Hologram.Query, only: [trust: 1]

  alias Hologram.Auth
  alias Hologram.Auth.Context
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Mapper
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2
  alias Hologram.Test.Fixtures.Job.Module1
  alias Hologram.Test.Fixtures.Policy.Module9, as: PolicyModule9

  attribute :outcome, :enum,
    values: [
      :cancelled_error,
      :cancelled_ok,
      :create_allowed_row,
      :create_granting_row,
      :create_next,
      :create_row,
      :delete_self,
      :error,
      :exit,
      :garbage,
      :hang,
      :make_due,
      :ok,
      :ok_tuple,
      :postpone,
      :postpone_then_make_due,
      :raise,
      :record_actor,
      :recreated,
      :rescheduled,
      :superseded,
      :swept,
      :throw
    ]

  allow :read

  # Cancels its own row and then fails, standing for a job cancelled while it runs.
  @impl Hologram.Job
  def run(%{outcome: :cancelled_error} = job) do
    :ok = EntityOperations.update(__MODULE__, job.id, %{status: :cancelled})

    {:error, :too_late}
  end

  # Cancels its own row and then ends well, like the one above.
  def run(%{outcome: :cancelled_ok} = job) do
    :ok = EntityOperations.update(__MODULE__, job.id, %{status: :cancelled})

    :ok
  end

  # Creates a row any user may create, so a run as its user lands it under the rules.
  def run(%{outcome: :create_allowed_row}) do
    Hologram.DB.create!(PolicyModule9.new())

    :ok
  end

  # Creates a row whose creator is granted a role on it, so a run as its user writes the grant too.
  def run(%{outcome: :create_granting_row}) do
    %{title: "by job"}
    |> Module13.new()
    |> trust()
    |> Hologram.DB.create!()

    :ok
  end

  def run(%{outcome: :create_next}) do
    Hologram.Job.create!(Module1, [], trust: true)

    :ok
  end

  def run(%{outcome: :create_row}) do
    %{c: "by job"}
    |> Entity2.new()
    |> Hologram.DB.create!()

    :ok
  end

  # Takes its own row away, so recording the outcome has no row to write to.
  def run(%{outcome: :delete_self} = job) do
    :ok = EntityOperations.delete(__MODULE__, job.id)

    :ok
  end

  def run(%{outcome: :error}), do: {:error, :smtp_down}

  def run(%{outcome: :exit}), do: exit(:boom)

  def run(%{outcome: :garbage}), do: nil

  def run(%{outcome: :hang}), do: Process.sleep(:infinity)

  # Makes every queued job of its type due, standing for the retry time of a failed one coming while
  # other jobs run.
  def run(%{outcome: :make_due}), do: schedule_queued(DateTime.utc_now())

  def run(%{outcome: :ok}), do: :ok

  def run(%{outcome: :ok_tuple}), do: {:ok, :sent}

  # Makes every queued job of its type wait, after another worker's look may have listed them.
  def run(%{outcome: :postpone}) do
    DateTime.utc_now()
    |> DateTime.add(1, :hour)
    |> schedule_queued()
  end

  # Makes every queued job of its type wait, and has another job make them due again.
  def run(%{outcome: :postpone_then_make_due} = job) do
    :ok = run(%{job | outcome: :postpone})

    Hologram.Job.create!(__MODULE__, [outcome: :make_due], trust: true)

    :ok
  end

  def run(%{outcome: :raise}), do: raise("boom")

  def run(%{outcome: :record_actor}) do
    Process.put(:ran_as, Auth.user_id())
    Process.put(:ran_in_session?, Context.session?())

    :ok
  end

  # Replaces its row with a new one under the same id, running the same attempt number, and then
  # fails - standing for a run that lost its lock while its job was deleted and created again.
  def run(%{outcome: :recreated} = job) do
    :ok = EntityOperations.delete(__MODULE__, job.id)

    Hologram.Job.create!(__MODULE__, [id: job.id, outcome: :ok], trust: true)

    :ok = EntityOperations.update(__MODULE__, job.id, %{attempt: job.attempt, status: :running})

    # The clock behind this time can be coarse (Windows ticks it about every 16 ms), and the two
    # creates can land on one tick here, as they couldn't with a run that had lost its lock in
    # between.
    {:ok, _result} =
      Connection.query(
        ~s|UPDATE "hologram_data"."#{Mapper.table_name(__MODULE__)}" | <>
          ~s|SET "server_created_at" = "server_created_at" + interval '1 second' WHERE "id" = $1|,
        [Codec.encode(job.id, :id)]
      )

    {:error, :too_late}
  end

  # Moves its own due time, standing for server code rescheduling the job while it runs.
  def run(%{outcome: :rescheduled} = job) do
    later = DateTime.add(DateTime.utc_now(), 1, :hour)

    :ok = EntityOperations.update(__MODULE__, job.id, %{scheduled_at: later})

    :ok
  end

  # Moves its row on to the next attempt and then fails, standing for a run that lost its lock, was
  # swept back into the queue and claimed again by another worker while it was still going.
  def run(%{outcome: :superseded} = job) do
    :ok = EntityOperations.update(__MODULE__, job.id, %{attempt: job.attempt + 1})

    {:error, :too_late}
  end

  # Fails its own row, standing for a sweep on another node that found the run's lock gone.
  def run(%{outcome: :swept} = job) do
    :ok = EntityOperations.update(__MODULE__, job.id, %{error: "swept", status: :failed})

    :ok
  end

  def run(%{outcome: :throw}), do: throw(:boom)

  defp schedule_queued(scheduled_at) do
    for %{id: id, status: :queued} <- Hologram.DB.read(__MODULE__) do
      :ok = EntityOperations.update(__MODULE__, id, %{scheduled_at: scheduled_at})
    end

    :ok
  end
end
