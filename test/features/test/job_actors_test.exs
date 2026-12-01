defmodule HologramFeatureTests.JobActorsTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.JobActorsPage
  alias HologramFeatureTests.Jobs.OpenRun

  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()
  end

  # The new visit's document is one the server knows to be the user's from the start.
  defp log_in(session) do
    session
    |> visit(JobActorsPage)
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")
    |> visit(JobActorsPage)
    |> assert_text(css("#user_jobs"), ~r/^session@example\.com=$/)
  end

  # The job's status reads done only once the worker ran it, so the text is the server's row, not
  # the one the browser showed first.
  feature "shows the user who created a job as its actor", %{session: session} do
    session
    |> log_in()
    |> click(button("Create job"))
    |> assert_text(css("#result"), "created_user")
    |> assert_text(css("#jobs"), ~r/^a:done:user:session@example\.com$/)
    |> assert_text(css("#user_jobs"), ~r/^session@example\.com=a$/)

    assert [%User{id: user_id}] = DB.read(User)

    assert [%OpenRun{actor_id: ^user_id, actor_kind: :user, status: :done}] = DB.read(OpenRun)
  end

  feature "shows no actor for a job a visitor created", %{session: session} do
    session
    |> visit(JobActorsPage)
    |> click(button("Create job"))
    |> assert_text(css("#result"), "created_visitor")
    |> assert_text(css("#jobs"), ~r/^a:done:visitor:none$/)

    assert [%OpenRun{actor_id: nil, actor_kind: :visitor, status: :done}] = DB.read(OpenRun)
  end

  # The browser shows the delete before the server has it, so the server's rows are checked only
  # once a job created later has run. That job also shows that the write queue goes on.
  feature "deletes a job that ran", %{session: session} do
    session
    |> visit(JobActorsPage)
    |> click(button("Create job"))
    |> assert_text(css("#jobs"), ~r/^a:done:visitor:none$/)

    assert [%OpenRun{id: deleted_id}] = DB.read(OpenRun)

    session
    |> click(button("Delete job"))
    |> assert_text(css("#result"), "deleted")
    |> assert_text(css("#jobs"), ~r/^$/)
    |> click(button("Create job"))
    |> assert_text(css("#result"), "created_visitor")
    |> assert_text(css("#jobs"), ~r/^a:done:visitor:none$/)

    assert [%OpenRun{id: id, status: :done}] = DB.read(OpenRun)

    assert id != deleted_id
  end
end
