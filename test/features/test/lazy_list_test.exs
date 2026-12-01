defmodule HologramFeatureTests.LazyListTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  import Hologram.DB.EntityOperations, only: [delete: 2, update: 3]

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias HologramFeatureTests.Entities.Memo
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.ProjectMember
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.LazyListPage

  setup do
    truncate_entity_tables([Memo, Note, ProjectMember, RoleGrant, Shoe, User])
  end

  defp create_shoe(category, name, opts \\ []) do
    %{category: category, name: name, public: Keyword.get(opts, :public, true)}
    |> Shoe.new()
    |> DB.create!()
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  # Opens the running shoes and waits until the session keeps them current: the browser stores the
  # rows a render carried once the session vouched for them, and the query is asked for in the same
  # request. What changes after this is told live, not by the query's first answer.
  defp visit_running_shoes(session, held_shoes) do
    session
    |> visit(LazyListPage, category: "running")
    |> await_local_fill()
    |> await_stored_rows(Shoe, held_shoes)
    |> mark_this_page_load()
  end

  feature "loads only the rows its query reads", %{session: session} do
    create_shoe("hiking", "boot")
    runner = create_shoe("running", "runner")
    sprinter = create_shoe("running", "sprinter")

    session
    |> visit_running_shoes([runner, sprinter])
    |> assert_text(css("#shoes"), ~r/^runner,sprinter$/)
  end

  # The hiking shoe comes first, so a browser sent it would hold it by the time the running shoe
  # shows.
  feature "shows a row created elsewhere that matches and is sent no other", %{session: session} do
    runner = create_shoe("running", "runner")

    session =
      session
      |> visit_running_shoes([runner])
      |> assert_text(css("#shoes"), ~r/^runner$/)

    create_shoe("hiking", "boot")
    racer = create_shoe("running", "racer")

    session
    |> assert_text(css("#shoes"), ~r/^racer,runner$/)
    |> await_stored_rows(Shoe, [racer, runner])
    |> assert_same_page_load()
  end

  feature "shows a change to a row on screen", %{session: session} do
    runner = create_shoe("running", "runner")
    sprinter = create_shoe("running", "sprinter")

    session =
      session
      |> visit_running_shoes([runner, sprinter])
      |> assert_text(css("#shoes"), ~r/^runner,sprinter$/)

    update(Shoe, runner.id, name: "trainer")

    session
    |> assert_text(css("#shoes"), ~r/^sprinter,trainer$/)
    |> assert_same_page_load()
  end

  feature "follows a row that starts or stops matching", %{session: session} do
    boot = create_shoe("hiking", "boot")
    runner = create_shoe("running", "runner")

    session =
      session
      |> visit_running_shoes([runner])
      |> assert_text(css("#shoes"), ~r/^runner$/)

    update(Shoe, boot.id, category: "running")

    assert_text(session, css("#shoes"), ~r/^boot,runner$/)

    update(Shoe, runner.id, category: "hiking")

    session
    |> assert_text(css("#shoes"), ~r/^boot$/)
    |> assert_same_page_load()
  end

  feature "drops a held row that is deleted", %{session: session} do
    runner = create_shoe("running", "runner")
    sprinter = create_shoe("running", "sprinter")

    session =
      session
      |> visit_running_shoes([runner, sprinter])
      |> assert_text(css("#shoes"), ~r/^runner,sprinter$/)

    delete(Shoe, runner.id)

    session
    |> assert_text(css("#shoes"), ~r/^sprinter$/)
    |> await_stored_rows(Shoe, [sprinter])
    |> assert_same_page_load()
  end

  feature "drops a held row whose change takes away read access", %{session: session} do
    runner = create_shoe("running", "runner")
    sprinter = create_shoe("running", "sprinter")

    session =
      session
      |> visit_running_shoes([runner, sprinter])
      |> assert_text(css("#shoes"), ~r/^runner,sprinter$/)

    update(Shoe, runner.id, public: false)

    session
    |> assert_text(css("#shoes"), ~r/^sprinter$/)
    |> await_stored_rows(Shoe, [sprinter])
    |> assert_same_page_load()
  end

  # The grant is what changes here, and the shoe's own row never does.
  feature "drops a held row a revoked role covered and shows it again once granted",
          %{session: session} do
    create_shoe("running", "unseen", public: false)
    prototype = create_shoe("running", "prototype", public: false)
    runner = create_shoe("running", "runner")

    session
    |> visit(LazyListPage, category: "running")
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")

    user = session_user()
    Auth.grant_role(user, :viewer, prototype)

    # A command changes the session and not the page already mounted, so the page is loaded anew.
    session =
      session
      |> visit_running_shoes([prototype, runner])
      |> assert_text(css("#shoes"), ~r/^prototype,runner$/)

    Auth.revoke_role(user, :viewer, prototype)

    session
    |> assert_text(css("#shoes"), ~r/^runner$/)
    |> await_stored_rows(Shoe, [runner])

    Auth.grant_role(user, :viewer, prototype)

    session
    |> assert_text(css("#shoes"), ~r/^prototype,runner$/)
    |> await_stored_rows(Shoe, [prototype, runner])
    |> assert_same_page_load()
  end
end
