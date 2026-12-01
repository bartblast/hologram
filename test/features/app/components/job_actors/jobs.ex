defmodule HologramFeatureTests.Components.JobActors.Jobs do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.OpenRun

  derived :jobs, [OpenRun], &jobs_query/0
  derived :users, [User], &users_query/0

  # A user may read only their own row, so the users listed are the session's user alone.
  def template do
    ~HOLO"""
    <p>
      Jobs: <strong id="jobs"><code>{Enum.map_join(@jobs, ",", &job_text/1)}</code></strong>
    </p>
    <p>
      User jobs: <strong id="user_jobs"><code>{Enum.map_join(@users, ",", &user_text/1)}</code></strong>
    </p>
    """
  end

  defp actor_text(nil), do: "none"

  defp actor_text(actor), do: actor.email

  defp job_text(job) do
    "#{job.label}:#{job.status}:#{job.actor_kind}:#{actor_text(job.actor)}"
  end

  defp jobs_query do
    OpenRun
    |> sort(label)
    |> include(actor)
  end

  defp user_text(user) do
    "#{user.email}=#{Enum.map_join(user.open_runs, "/", & &1.label)}"
  end

  defp users_query do
    User
    |> sort(email)
    |> include(open_runs)
  end
end
