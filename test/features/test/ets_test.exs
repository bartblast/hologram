defmodule HologramFeatureTests.EtsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.Ets.Page1
  alias HologramFeatureTests.Ets.Page2

  feature "tables of each type give the same objects as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Use tables"))
    |> assert_text(css("#result"), inspect(Page1.use_tables()))
  end

  feature "match specs give the same results as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Test match specs"))
    |> assert_text(css("#result"), inspect(Page1.test_match_specs()))
  end

  feature "malformed match specs give the same errors as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Test match spec errors"))
    |> assert_text(css("#result"), inspect(Page1.test_match_spec_errors()))
  end

  # The client's inspect has no limit, so the long results need the limit lifted on the server.
  feature "walking a table gives the same keys and objects as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Walk tables"))
    |> assert_text(css("#result"), inspect(Page1.walk_tables(), limit: :infinity))
  end

  feature "single object functions give the same results as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Use single objects"))
    |> assert_text(css("#result"), inspect(Page1.use_single_objects(), limit: :infinity))
  end

  feature "selecting objects gives the same results as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Select objects"))
    |> assert_text(css("#result"), inspect(Page1.select_objects(), limit: :infinity))
  end

  feature "selecting objects raises the same errors as on the server", %{session: session} do
    # The browser shows repeated spaces as one.
    expected =
      Page1.test_select_errors()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Test select errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "matching objects gives the same results as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Match objects"))
    |> assert_text(css("#result"), inspect(Page1.match_objects(), limit: :infinity))
  end

  feature "matching objects raises the same errors as on the server", %{session: session} do
    # The browser shows repeated spaces as one.
    expected =
      Page1.test_match_errors()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Test match errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "selecting in batches gives the same results as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Select in batches"))
    |> assert_text(css("#result"), inspect(Page1.select_in_batches(), limit: :infinity))
  end

  feature "selecting in batches raises the same errors as on the server", %{session: session} do
    # The browser shows repeated spaces as one.
    expected =
      Page1.test_batch_errors()
      |> inspect(limit: :infinity)
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Test batch errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "deleting and replacing objects gives the same results as on the server", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> click(button("Delete and replace objects"))
    |> assert_text(css("#result"), inspect(Page1.delete_and_replace_objects(), limit: :infinity))
  end

  feature "deleting and replacing objects raises the same errors as on the server", %{
    session: session
  } do
    # The browser shows repeated spaces as one.
    expected =
      Page1.test_delete_and_replace_errors()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Test delete and replace errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "a named table can be found and renamed as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Use table names"))
    |> assert_text(css("#result"), inspect(Page1.use_table_names()))
  end

  feature "table info and settings are the same as on the server", %{session: session} do
    session
    |> visit(Page1)
    |> click(button("Use table settings"))
    |> assert_text(css("#result"), inspect(Page1.use_table_settings(), limit: :infinity))
  end

  feature "giving away a table raises the same errors as on the server", %{session: session} do
    # The browser shows repeated spaces as one.
    expected =
      Page1.test_give_away_errors()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Test give away errors"))
    |> assert_text(css("#result"), expected)
  end

  feature "a counter with a missing key raises the same error as on the server", %{
    session: session
  } do
    # The browser shows repeated spaces as one.
    expected =
      Page1.missing_counter_message()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Update missing counter"))
    |> assert_text(css("#result"), expected)
  end

  feature "a missing table raises the same error as on the server", %{session: session} do
    # The browser shows repeated spaces as one.
    expected =
      Page1.missing_table_message()
      |> inspect()
      |> String.replace("  ", " ")

    session
    |> visit(Page1)
    |> click(button("Look up in missing table"))
    |> assert_text(css("#result"), expected)
  end

  feature "a named table stays through an in-app navigation and goes on a full page load", %{
    session: session
  } do
    session
    |> visit(Page1)
    |> click(button("Create named table"))
    |> assert_text(css("#result"), ":feature_test_table")
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> click(button("Look up in named table"))
    |> assert_text(css("#result"), ~s([my_key: "my value"]))
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> assert_page(Page2)
    |> click(button("Look up in named table"))
    |> assert_text(css("#result"), "the table identifier does not refer to an existing ETS table")
  end
end
