defmodule HologramFeatureTests.LazyBackTest do
  # async: false - each test truncates the shared tables.
  use HologramFeatureTests.TestCase, async: false

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyLoadMorePage
  alias HologramFeatureTests.LazyShoePage

  setup do
    truncate_entity_tables([Shoe])
  end

  defp create_shoe(name) do
    %{category: "any", name: name}
    |> Shoe.new()
    |> DB.create!()
  end

  # Blocks until every query named by `note_list_queries/1` was closed by a sync request that was
  # answered.
  defp await_list_queries_closed(session) do
    await_script(session, """
    const {closed, list} = globalThis.__syncOps;
    return list.length > 0 && list.every((key) => closed.has(key));
    """)
  end

  # Names the queries asked for since `record_sync_ops/1` as the list's.
  defp note_list_queries(session) do
    execute_script(session, """
    const ops = globalThis.__syncOps;
    ops.list = [...ops.asked];
    """)
  end

  # Records the queries the sync requests ask for, and the ones the answered requests close.
  defp record_sync_ops(session) do
    execute_script(session, """
    const recorded = {asked: new Set(), closed: new Set(), list: []};
    const originalFetch = globalThis.fetch;

    globalThis.__syncOps = recorded;

    globalThis.fetch = async (...args) => {
      const ops =
        args[0] === "/hologram/sync"
          ? JSON.parse(new TextDecoder().decode(args[1].body)).ops
          : [];

      for (const [op, key] of ops) {
        if (op === "subscribe") {
          recorded.asked.add(key);
        }
      }

      const response = await originalFetch(...args);

      for (const [op, key] of ops) {
        if (op === "release" && response.ok) {
          recorded.closed.add(key);
        }
      }

      return response;
    };
    """)
  end

  # Grows the list, opens a shoe from it and waits until the session was asked to close the list's
  # query, so the server has nothing to tell of it any more.
  defp leave_grown_list(session, shoes) do
    session
    |> visit(LazyLoadMorePage)
    |> await_local_fill()
    |> await_stored_rows(Shoe, Enum.take(shoes, 5))
    |> mark_this_page_load()
    |> record_sync_ops()
    |> click(button("Load more"))
    |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
    |> await_stored_rows(Shoe, Enum.take(shoes, 10))
    |> note_list_queries()
    |> click(link("Open c"))
    |> assert_page(LazyShoePage, id: Enum.at(shoes, 2).id)
    |> assert_text(css("#shoe"), ~r/^c$/)
    |> await_list_queries_closed()
  end

  # The request is held, so nothing the server says can be in what Back shows first.
  feature "shows the grown list at once, not ready, until the server answers again",
          %{session: session} do
    shoes = Enum.map(~w(a b c d e f g h i j k l), &create_shoe/1)
    left = leave_grown_list(session, shoes)

    create_shoe("cc")

    returned =
      left
      |> hold_sync_requests()
      |> watch_shown("body")
      |> go_back()
      |> assert_page(LazyLoadMorePage)
      |> await_held_sync_request()
      |> assert_has(css("#loading"))
      |> assert_text(css("#shoes"), ~r/^a,b,c,d,e,f,g,h,i,j$/)
      |> release_sync_requests()
      |> assert_text(css("#shoes"), ~r/^a,b,c,cc,d,e,f,g,h,i$/)
      |> refute_has(css("#loading"))
      |> assert_same_page_load()

    assert shown(returned) == [
             ["Shoe: c"],
             ["Load more", "Shoes: a,b,c,d,e,f,g,h,i,j", "Loading"],
             ["Load more", "Shoes: a,b,c,cc,d,e,f,g,h,i"]
           ]
  end
end
