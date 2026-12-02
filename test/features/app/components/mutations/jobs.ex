defmodule HologramFeatureTests.Components.Mutations.Jobs do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.FlakyRun
  alias HologramFeatureTests.Jobs.HoldRun
  alias HologramFeatureTests.Jobs.KillRun
  alias HologramFeatureTests.Jobs.RestockItem
  alias HologramFeatureTests.Jobs.SlowRun

  prop :current_user, User, from_context: {Hologram, :user}

  # The jobs reach this list through the ordinary read path - a derived query over the rows the
  # sync stream keeps current - so a job the worker moved to done shows here without the page being fetched again.
  derived :jobs, [RestockItem], &jobs_query/0

  derived :killed_jobs, [KillRun], &killed_jobs_query/0

  derived :held_jobs, [HoldRun], &held_jobs_query/0

  derived :flaky_jobs, [FlakyRun], &flaky_jobs_query/0

  derived :slow_jobs, [SlowRun], &slow_jobs_query/0

  # The check of who may cancel runs while rendering, so the browser answers it too. The buttons stay
  # once a job has ended, as the rules don't read its status.
  def template do
    ~HOLO"""
    <p>
      Jobs: <strong id="jobs"><code>{Enum.map_join(@jobs, ",", &"#{&1.amount}:#{&1.status}")}</code></strong>
    </p>
    <p>
      Killed jobs: <strong id="killed_jobs"><code>{Enum.map_join(@killed_jobs, ",", &"#{&1.label}:#{&1.status}")}</code></strong>
    </p>
    <p>
      Held jobs: <strong id="held_jobs"><code>{Enum.map_join(@held_jobs, ",", &"#{&1.label}:#{&1.status}")}</code></strong>
    </p>
    <p>
      {%for job <- cancellable(@current_user, @held_jobs)}
        <button $click={action: :cancel_job, target: "page", params: %{id: job.id, kind: "held"}}> Cancel held {job.label} in action </button>
        <button $click={command: :cancel_job, target: "page", params: %{id: job.id, kind: "held"}}> Cancel held {job.label} in command </button>
      {/for}
    </p>
    <p>
      Flaky jobs: <strong id="flaky_jobs"><code>{Enum.map_join(@flaky_jobs, ",", &"#{&1.label}:#{&1.status}:#{&1.attempt}")}</code></strong>
    </p>
    <p>
      {%for job <- cancellable(@current_user, @flaky_jobs)}
        <button $click={action: :cancel_job, target: "page", params: %{id: job.id, kind: "flaky"}}> Cancel flaky {job.label} in action </button>
        <button $click={command: :cancel_job, target: "page", params: %{id: job.id, kind: "flaky"}}> Cancel flaky {job.label} in command </button>
      {/for}
    </p>
    <p>
      Slow jobs: <strong id="slow_jobs"><code>{Enum.map_join(@slow_jobs, ",", &"#{&1.label}:#{&1.status}")}</code></strong>
    </p>
    """
  end

  defp cancellable(user, jobs) do
    Enum.filter(jobs, &can?(user, :cancel, &1))
  end

  defp jobs_query do
    sort(RestockItem, amount)
  end

  defp killed_jobs_query do
    sort(KillRun, label)
  end

  defp held_jobs_query do
    sort(HoldRun, label)
  end

  defp flaky_jobs_query do
    sort(FlakyRun, label)
  end

  defp slow_jobs_query do
    sort(SlowRun, label)
  end
end
