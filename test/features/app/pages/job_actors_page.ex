defmodule HologramFeatureTests.JobActorsPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Components.JobActors.Jobs
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.Jobs.OpenRun

  route "/job-actors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  # No label may be a substring of another - Wallaby matches a button by substring.
  def template do
    ~HOLO"""
    <p>
      <button $click={action: :create_job}> Create job </button>
      <button $click={action: :delete_job}> Delete job </button>
      <button $click={command: :log_in}> Log in </button>
    </p>
    <Jobs cid="jobs" />
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # Runs in the browser, which shows the job before the server has it.
  def action(:create_job, _params, component) do
    job = Job.create!(OpenRun, label: "a")

    put_state(component, :result, "created_#{job.actor_kind}")
  end

  # Runs in the browser, on the row it holds, so the delete is based on the revisions that row has.
  def action(:delete_job, _params, component) do
    OpenRun
    |> one()
    |> DB.read()
    |> DB.delete()

    put_state(component, :result, "deleted")
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:log_in, _params, server) do
    user =
      %{email: "session@example.com"}
      |> User.new()
      |> trust()
      |> DB.create!()

    put_action(%{server | user_id: user.id}, :show_result, result: "logged_in")
  end
end
