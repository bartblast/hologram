defmodule HologramFeatureTests.LazyIdentityTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.Auth
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias HologramFeatureTests.Entities.Memo
  alias HologramFeatureTests.Entities.Note
  alias HologramFeatureTests.Entities.ProjectMember
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.LazyIdentityPage

  # Everyone reads the public shoes, and each user reads one private shoe of each category too, so
  # what a tab lists says whose rows it holds.
  setup do
    truncate_entity_tables([Memo, Note, ProjectMember, RoleGrant, Shoe, User])

    ann = create_user("ann@example.com")
    bob = create_user("bob@example.com")

    %{
      ann_hiking: create_private_shoe(ann, "hiking", "ann_boot"),
      ann_running: create_private_shoe(ann, "running", "ann_runner"),
      bob: bob,
      bob_hiking: create_private_shoe(bob, "hiking", "bob_boot"),
      bob_running: create_private_shoe(bob, "running", "bob_runner"),
      public_running: create_shoe("running", "public_runner", true)
    }
  end

  defp create_shoe(category, name, public?) do
    %{category: category, name: name, public: public?}
    |> Shoe.new()
    |> DB.create!()
  end

  defp create_private_shoe(user, category, name) do
    shoe = create_shoe(category, name, false)
    Auth.grant_role(user, :viewer, shoe)

    shoe
  end

  defp create_user(email) do
    %{email: email}
    |> User.new()
    |> DB.create!()
  end

  # Starts from a page mounted as Ann, whose rows the session vouched for. Past it, nothing reloads the
  # page. The tab follows the login before the reload, so the document mark is what says the reload
  # landed.
  defp visit_as_ann(session, held_shoes) do
    session
    |> visit(LazyIdentityPage)
    |> click(button("Log in as Ann"))
    |> assert_text(css("#result"), "logged_in_as_ann")
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(LazyIdentityPage)
    |> assert_text(css("#shoes"), ~r/^ann_runner,public_runner$/)
    |> await_local_fill()
    |> await_stored_rows(Shoe, held_shoes)
    |> mark_this_page_load()
  end

  feature "replaces the rows and the total with the new user's", %{
    session: session,
    ann_running: ann_running,
    bob: bob,
    bob_running: bob_running,
    public_running: public_running
  } do
    # One more than Ann reads, so the totals differ too.
    bob_racing = create_private_shoe(bob, "running", "bob_racer")

    session
    |> visit_as_ann([ann_running, public_running])
    |> assert_text(css("#total"), ~r/^2$/)
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> assert_text(css("#shoes"), ~r/^bob_racer,bob_runner,public_runner$/)
    |> assert_text(css("#total"), ~r/^3$/)
    |> refute_has(css("#loading"))
    |> await_stored_rows(Shoe, [bob_racing, bob_running, public_running])
    |> assert_same_page_load()
  end

  feature "keeps the new user's list current", %{
    session: session,
    ann_running: ann_running,
    bob: bob,
    bob_running: bob_running,
    public_running: public_running
  } do
    session =
      session
      |> visit_as_ann([ann_running, public_running])
      |> click(button("Log in as Bob"))
      |> assert_text(css("#shoes"), ~r/^bob_runner,public_runner$/)
      |> await_stored_rows(Shoe, [bob_running, public_running])

    new_running = create_private_shoe(bob, "running", "new_runner")

    session
    |> assert_text(css("#shoes"), ~r/^bob_runner,new_runner,public_runner$/)
    |> assert_text(css("#total"), ~r/^3$/)
    |> await_stored_rows(Shoe, [bob_running, new_running, public_running])
    |> assert_same_page_load()
  end

  feature "leaves only the rows everyone reads after a logout", %{
    session: session,
    ann_running: ann_running,
    public_running: public_running
  } do
    session
    |> visit_as_ann([ann_running, public_running])
    |> click(button("Log out"))
    |> assert_text(css("#result"), "logged_out")
    |> assert_text(css("#shoes"), ~r/^public_runner$/)
    |> assert_text(css("#total"), ~r/^1$/)
    |> await_stored_rows(Shoe, [public_running])
    |> assert_same_page_load()
  end

  # Ann's hiking shoes were shown and are among the page's recent queries, so as Ann they would be
  # back at once. The requests are held from before the login, so nothing of Bob's can answer, and
  # what the browser still holds of Ann's is all there is to show. They are let go on the running
  # shoes, since the session can be asked for the recent hiking shoes too before the next render
  # closes them, and what it sends of those stays held.
  feature "keeps none of the old user's queries", %{
    session: session,
    ann_hiking: ann_hiking,
    ann_running: ann_running,
    bob_hiking: bob_hiking,
    bob_running: bob_running,
    public_running: public_running
  } do
    session =
      session
      |> visit_as_ann([ann_running, public_running])
      |> click(button("Show hiking"))
      |> assert_text(css("#shoes"), ~r/^ann_boot$/)
      |> await_stored_rows(Shoe, [ann_hiking, ann_running, public_running])
      |> click(button("Show running"))
      |> assert_text(css("#shoes"), ~r/^ann_runner,public_runner$/)
      |> hold_sync_requests()
      |> click(button("Log in as Bob"))
      |> assert_text(css("#result"), "logged_in_as_bob")
      |> await_held_sync_request()
      |> await_stored_rows(Shoe, [])
      |> assert_has(css("#loading"))
      |> watch_shown("#list")
      |> click(button("Show hiking"))
      |> assert_text(css("#category"), ~r/^hiking$/)
      |> assert_has(css("#loading"))
      |> click(button("Show running"))
      |> assert_text(css("#category"), ~r/^running$/)
      |> assert_has(css("#loading"))
      |> release_sync_requests()
      |> assert_text(css("#shoes"), ~r/^bob_runner,public_runner$/)
      |> click(button("Show hiking"))
      |> assert_text(css("#shoes"), ~r/^bob_boot$/)
      |> refute_has(css("#loading"))
      |> await_stored_rows(Shoe, [bob_hiking, bob_running, public_running])
      |> assert_same_page_load()

    lines_shown =
      session
      |> shown()
      |> List.flatten()

    refute Enum.any?(lines_shown, &String.contains?(&1, "ann_"))
  end

  feature "replaces the rows of a tab when another one changes the user", %{
    session: session,
    ann_running: ann_running,
    bob_running: bob_running,
    public_running: public_running
  } do
    first = visit_as_ann(session, [ann_running, public_running])
    first_handle = tab_handle(first)

    first
    |> open_tab(LazyIdentityPage)
    |> click(button("Log in as Bob"))
    |> assert_text(css("#result"), "logged_in_as_bob")
    |> assert_text(css("#shoes"), ~r/^bob_runner,public_runner$/)
    |> focus_tab(first_handle)
    |> assert_text(css("#shoes"), ~r/^bob_runner,public_runner$/)
    |> await_stored_rows(Shoe, [bob_running, public_running])
    |> assert_same_page_load()
  end
end
