defmodule HologramFeatureTests.LazyDerivedCountTest do
  use HologramFeatureTests.TestCase, async: true

  import Hologram.DB.EntityOperations, only: [update: 3]

  alias Hologram.Auth
  alias Hologram.DB
  alias HologramFeatureTests.Entities.Lounge
  alias HologramFeatureTests.Entities.Remark
  alias HologramFeatureTests.Entities.User
  alias HologramFeatureTests.LazyLoungePage
  alias HologramFeatureTests.LazyLoungesPage
  alias HologramFeatureTests.LazyThreadPage

  # The counted rows are of a lazy type, which the browser holds only in part, so it can't count them
  # itself: the server sends the count, and none of the counted rows.

  defp create_lounge(name) do
    %{name: name}
    |> Lounge.new()
    |> DB.create!()
  end

  defp create_remark(lounge, body, opts \\ []) do
    %{
      body: body,
      lounge_id: lounge.id,
      parent_id: Keyword.get(opts, :parent_id),
      public: Keyword.get(opts, :public, true)
    }
    |> Remark.new()
    |> DB.create!()
  end

  defp create_remarks(lounge, bodies), do: Enum.map(bodies, &create_remark(lounge, &1))

  defp replica_id(session) do
    script_result(session, "return globalThis.Hologram.durability.replicaId();")
  end

  defp session_user do
    User
    |> DB.read()
    |> Enum.find(&(&1.email == "session@example.com"))
  end

  feature "shows the count on the first load", %{session: session} do
    lounge = create_lounge("blue")
    remarks = create_remarks(lounge, ~w(a b c d e))

    "green"
    |> create_lounge()
    |> create_remarks(~w(f g h))

    session
    |> visit(LazyLoungePage, id: lounge.id)
    |> assert_text(css("#count"), ~r/^2 of 5$/)
    |> await_local_fill()
    |> await_stored_rows(Remark, Enum.take(remarks, 2))
    |> assert_text(css("#remarks"), ~r/^a,b$/)
    |> assert_text(css("#count"), ~r/^2 of 5$/)
  end

  feature "shows the count after a navigation in the browser", %{session: session} do
    lounge = create_lounge("blue")
    remarks = create_remarks(lounge, ~w(a b c d e f))

    "green"
    |> create_lounge()
    |> create_remarks(~w(g h i))

    session
    |> visit(LazyLoungesPage)
    |> await_local_fill()
    |> await_stored_rows(Remark, [])
    |> mark_this_page_load()
    |> click(link("Open blue"))
    |> assert_page(LazyLoungePage, id: lounge.id)
    |> assert_text(css("#count"), ~r/^2 of 6$/)
    |> await_stored_rows(Remark, Enum.take(remarks, 2))
    |> assert_text(css("#remarks"), ~r/^a,b$/)
    |> assert_text(css("#count"), ~r/^2 of 6$/)
    |> assert_same_page_load()
  end

  # The new remark comes after the ones on screen, so only the count tells of it.
  feature "counts a row another session adds", %{session: session} do
    lounge = create_lounge("blue")
    remarks = create_remarks(lounge, ~w(a b c d e f g))
    held_remarks = Enum.take(remarks, 2)

    session =
      session
      |> visit(LazyLoungePage, id: lounge.id)
      |> await_local_fill()
      |> await_stored_rows(Remark, held_remarks)
      |> assert_text(css("#count"), ~r/^2 of 7$/)
      |> mark_this_page_load()
      |> record_sent_rows()

    create_remark(lounge, "h")

    session
    |> assert_text(css("#count"), ~r/^2 of 8$/)
    |> assert_text(css("#remarks"), ~r/^a,b$/)

    # Told after whatever the create sent.
    held_remark = List.last(held_remarks)
    :ok = update(Remark, held_remark.id, body: "bb")

    session
    |> assert_text(css("#remarks"), ~r/^a,bb$/)
    |> await_stored_rows(Remark, held_remarks)
    |> assert_same_page_load()

    assert sent_row_ids(session, Remark) == []
  end

  # The requests are held, so nothing the server says can be in what Back shows first.
  feature "shows the count after Back, also before the server answers again",
          %{session: session} do
    lounge = create_lounge("blue")
    remarks = create_remarks(lounge, ~w(a b c d e f g h i))
    held_remarks = Enum.take(remarks, 2)

    left =
      session
      |> visit(LazyLoungePage, id: lounge.id)
      |> await_local_fill()
      |> await_stored_rows(Remark, held_remarks)
      |> mark_this_page_load()
      |> click(link("All lounges"))
      |> assert_page(LazyLoungesPage)
      |> assert_text(css("#lounges"), ~r/^blue$/)

    # The server has nothing to tell of the lounge's queries any more.
    left
    |> replica_id()
    |> await_open_queries(0)

    create_remark(lounge, "j")

    left
    |> hold_sync_requests()
    |> go_back()
    |> assert_page(LazyLoungePage, id: lounge.id)
    |> await_held_sync_request()
    |> assert_text(css("#count"), ~r/^2 of 9$/)
    |> assert_text(css("#remarks"), ~r/^a,b$/)
    |> release_sync_requests()
    |> assert_text(css("#count"), ~r/^2 of 10$/)
    |> assert_text(css("#remarks"), ~r/^a,b$/)
    |> await_stored_rows(Remark, held_remarks)
    |> assert_same_page_load()
  end

  # The role is held on the lounge, not on the replies, so granting it changes none of their rows.
  feature "counts the rows a role lets the user read", %{session: session} do
    lounge = create_lounge("blue")
    thread = create_remark(lounge, "thread")
    create_remark(lounge, "a", parent_id: thread.id)
    Enum.each(~w(b c d), &create_remark(lounge, &1, parent_id: thread.id, public: false))

    session =
      session
      |> visit(LazyThreadPage, id: thread.id)
      |> click(button("Log in"))
      |> assert_text(css("#result"), "logged_in")
      |> visit(LazyThreadPage, id: thread.id)
      |> await_local_fill()
      |> await_stored_rows(Remark, [thread])
      |> assert_text(css("#reply_count"), ~r/^1$/)
      |> mark_this_page_load()

    Auth.grant_role(session_user(), :member, lounge)

    assert_text(session, css("#reply_count"), ~r/^4$/)

    create_remark(lounge, "e", parent_id: thread.id, public: false)

    session
    |> assert_text(css("#reply_count"), ~r/^5$/)
    |> await_stored_rows(Remark, [thread])
    |> assert_same_page_load()
    |> visit(LazyThreadPage, id: thread.id)
    |> assert_text(css("#reply_count"), ~r/^5$/)
    |> await_stored_rows(Remark, [thread])
  end
end
