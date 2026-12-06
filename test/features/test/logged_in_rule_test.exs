defmodule HologramFeatureTests.LoggedInRuleTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.WikiPage
  alias HologramFeatureTests.LoggedInRulePage

  # A visitor reads only the public wiki pages and updates none, and a logged-in user reads and
  # updates every one.
  #
  # Other tables reference the user table, so every table truncates with it.
  setup do
    truncate_every_entity_table()

    create_wiki_page("alpha", true)
    create_wiki_page("beta", false)

    :ok
  end

  defp create_wiki_page(title, public) do
    %{public: public, title: title}
    |> WikiPage.new()
    |> DB.create!()
  end

  # The reload mounts the page for the logged-in user, so the browser's database is filled with
  # what that user reads. The visitor's page already holds a place, so the fill is awaited only
  # once the reloaded page has replaced it.
  defp log_in(session) do
    session
    |> click(button("Log in"))
    |> assert_text(css("#result"), "logged_in")
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
  end

  # Only the stream brings the row created after the fill, so the lists that hold it are a render
  # of the browser's own database, with can? answered in the browser rather than by the server.
  # The server check tests wait for that row before asking the server, so they compare the
  # browser's answer with the server's rather than the server's render with the server's.
  feature "shows a visitor only the public wiki pages and lets them update none", %{
    session: session
  } do
    session
    |> visit(LoggedInRulePage)
    |> await_local_fill()
    |> mark_this_page_load()

    create_wiki_page("delta", false)
    create_wiki_page("gamma", true)

    session
    |> assert_text(css("#wiki_pages"), ~r/^alpha,gamma$/)
    |> assert_text(css("#updatable_wiki_pages"), ~r/^$/)
    |> assert_same_page_load()
  end

  feature "shows a logged-in user every wiki page and lets them update each", %{
    session: session
  } do
    session
    |> visit(LoggedInRulePage)
    |> log_in()
    |> await_local_fill()
    |> mark_this_page_load()

    create_wiki_page("gamma", false)

    session
    |> assert_text(css("#wiki_pages"), ~r/^alpha,beta,gamma$/)
    |> assert_text(css("#updatable_wiki_pages"), ~r/^alpha,beta,gamma$/)
    |> assert_same_page_load()
  end

  feature "answers a visitor's update check on the server the way the browser does", %{
    session: session
  } do
    session
    |> visit(LoggedInRulePage)
    |> await_local_fill()
    |> mark_this_page_load()

    create_wiki_page("gamma", true)

    session
    |> assert_text(css("#wiki_pages"), ~r/^alpha,gamma$/)
    |> assert_text(css("#updatable_wiki_pages"), ~r/^$/)
    |> click(button("Check on server"))
    |> assert_text(css("#result"), ~r/^server_updatable_$/)
    |> assert_same_page_load()
  end

  feature "answers a logged-in user's update check on the server the way the browser does", %{
    session: session
  } do
    session
    |> visit(LoggedInRulePage)
    |> log_in()
    |> await_local_fill()
    |> mark_this_page_load()

    create_wiki_page("gamma", false)

    session
    |> assert_text(css("#wiki_pages"), ~r/^alpha,beta,gamma$/)
    |> assert_text(css("#updatable_wiki_pages"), ~r/^alpha,beta,gamma$/)
    |> click(button("Check on server"))
    |> assert_text(css("#result"), ~r/^server_updatable_alpha,beta,gamma$/)
    |> assert_same_page_load()
  end
end
