defmodule HologramFeatureTests.QueriesTest do
  use HologramFeatureTests.TestCase, async: false

  import Hologram.Query, only: [add_relationship: 3, delete_relationship: 3]

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias HologramFeatureTests.Entities.Booking
  alias HologramFeatureTests.Entities.Channel
  alias HologramFeatureTests.Entities.Label
  alias HologramFeatureTests.Entities.Leg
  alias HologramFeatureTests.Entities.Membership
  alias HologramFeatureTests.Entities.Message
  alias HologramFeatureTests.Entities.Post
  alias HologramFeatureTests.Entities.Product
  alias HologramFeatureTests.Entities.Review
  alias HologramFeatureTests.Entities.Stop
  alias HologramFeatureTests.Entities.Ticket
  alias HologramFeatureTests.Entities.Topic
  alias HologramFeatureTests.Entities.Trip
  alias HologramFeatureTests.Queries.Page1
  alias HologramFeatureTests.Queries.Page10
  alias HologramFeatureTests.Queries.Page11
  alias HologramFeatureTests.Queries.Page12
  alias HologramFeatureTests.Queries.Page13
  alias HologramFeatureTests.Queries.Page14
  alias HologramFeatureTests.Queries.Page15
  alias HologramFeatureTests.Queries.Page16
  alias HologramFeatureTests.Queries.Page3
  alias HologramFeatureTests.Queries.Page4
  alias HologramFeatureTests.Queries.Page5
  alias HologramFeatureTests.Queries.Page6
  alias HologramFeatureTests.Queries.Page7
  alias HologramFeatureTests.Queries.Page8
  alias HologramFeatureTests.Queries.Page9

  # The tables truncate in one statement: the foreign keys between them - a review's to its product, a
  # message's to its channel and the message labels' join table's to both its sides, among others -
  # make Postgres reject truncating a referenced table alone.
  setup do
    entity_tables =
      Enum.map(
        [
          Booking,
          Channel,
          Label,
          Leg,
          Membership,
          Message,
          Post,
          Product,
          Review,
          Stop,
          Ticket,
          Topic,
          Trip
        ],
        &Mapper.table_name/1
      )

    tables =
      entity_tables
      |> Enum.concat([DB.join_table_name(Message, :labels)])
      |> Enum.map_join(", ", &~s("hologram_data"."#{&1}"))

    {:ok, _result} = Connection.query("TRUNCATE #{tables}", [])

    :ok
  end

  feature "renders a query filtering on a field of an entity prop", %{session: session} do
    seed_products_and_reviews()

    session
    |> visit(Page3)
    |> assert_text(css("#field_read"), "aa,bb")
  end

  feature "renders a page whose parent query matched nothing", %{session: session} do
    session
    |> visit(Page3)
    |> assert_has(css("#dynamic_order"))
    |> refute_has(css("#field_read"))
  end

  feature "renders a query whose entity type is a prop", %{session: session} do
    seed_products_and_reviews()

    session
    |> visit(Page3)
    |> assert_text(css("#dynamic_entity"), "bb")
  end

  feature "renders a query whose ordering key is a prop", %{session: session} do
    seed_products_and_reviews()

    session
    |> visit(Page3)
    |> assert_text(css("#dynamic_order"), "aa,cc,bb")
  end

  # The ordering key arrives as a prop, so the build cannot know which attribute it names - what
  # puts these rows in practical order is the key every string attribute carries, not a companion
  # registered for this query.
  feature "orders rows by a dynamic string key in practical order", %{session: session} do
    product =
      %{name: "Widget"}
      |> Product.new()
      |> DB.create!()

    Enum.each(["Zebra", "apple", "Łódź"], fn body ->
      %{body: body, product_id: product.id, rating: 3}
      |> Review.new()
      |> DB.create!()
    end)

    session
    |> visit(Page3)
    |> assert_text(css("#dynamic_string_order"), ~r/^apple,Łódź,Zebra$/)
  end

  feature "renders derived field query results in practical order", %{session: session} do
    %{name: "Zürich"}
    |> Product.new()
    |> DB.create!()

    %{name: "Łódź"}
    |> Product.new()
    |> DB.create!()

    %{name: "apple"}
    |> Product.new()
    |> DB.create!()

    session
    |> visit(Page1)
    |> assert_text(css("#products"), "apple,Łódź,Zürich")
  end

  # Priority descending, then title: high charlie, then medium bravo and echo, with delta skipped by
  # its pinned title, zz by the literal exclusion and low alpha by the pinned bound - two kept.
  feature "renders a filter written as an expression with pinned values", %{session: session} do
    seed_tickets()

    session
    |> visit(Page4)
    |> assert_text(css("#expression_filter"), ~r/^charlie,bravo$/)
  end

  # By title, two per page: alpha and bravo on the first, charlie and delta on the second.
  feature "renders pinned pagination over a pinned ordering", %{session: session} do
    seed_tickets()

    session
    |> visit(Page4)
    |> assert_text(css("#pinned_pagination"), ~r/^charlie,delta$/)
  end

  # Medium or higher except delta, by title. The read runs in the browser, over the rows the page's
  # queries synced, from conditions passed as data. zz is among them although component 11
  # excludes it: the browser holds every ticket the user may read once the fill lands,
  # which is what the click waits for - before it, the client holds only the rows the render
  # carried.
  feature "runs a filter built at runtime over local data", %{session: session} do
    seed_tickets()

    session
    |> visit(Page4)
    |> await_local_fill()
    |> click(button("Read locally"))
    |> assert_text(css("#runtime_filter"), ~r/^bravo,charlie,echo,zz$/)
  end

  # The high tickets but delta, skipped by its pinned title, and the low one, by title.
  feature "renders a filter with alternatives", %{session: session} do
    seed_tickets()

    session
    |> visit(Page5)
    |> assert_text(css("#alternatives_filter"), ~r/^alpha,charlie,zz$/)
  end

  # Alpha by the first alternative, and the high tickets but zz by the second - delta among them,
  # which the rendered list skips, so the answer can only have come from the local rows.
  feature "runs a filter with alternatives over local data", %{session: session} do
    seed_tickets()

    session
    |> visit(Page5)
    |> await_local_fill()
    |> click(button("Read alternatives locally"))
    |> assert_text(css("#local_alternatives"), ~r/^alpha,charlie,delta$/)
  end

  # The bookings checking out before they check in - bravo and delta. The browser renders the
  # list again from its own rows once they land, so the page the server sent is read as well: it
  # carries the answer the database gave.
  feature "renders a filter comparing two attributes", %{session: session} do
    seed_bookings()

    session
    |> visit(Page6)
    |> assert_text(css("#reversed_bookings"), ~r/^bravo,delta$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/6")

    assert html =~ ~r{<strong id="reversed_bookings"><code>bravo,delta</code></strong>}
  end

  # The bookings with as many guests as places or more - bravo over, charlie at capacity. The
  # comparison is one no rendered list makes, so the answer can only have come from the local rows.
  feature "runs a filter comparing two attributes over local data", %{session: session} do
    seed_bookings()

    session
    |> visit(Page6)
    |> await_local_fill()
    |> click(button("Read overbooked locally"))
    |> assert_text(css("#local_overbooked"), ~r/^bravo,charlie$/)
  end

  # The stops whose trip is active - a1 and a2 on alpha, b1 on beta, and not g1 on the archived
  # gamma. The browser renders the list again from its own rows once they land, so the list is
  # read after the fill, on the same page load, and the page the server sent is read as well: it
  # carries the answer the database gave.
  feature "renders a filter through a to-one relationship", %{session: session} do
    seed_stops()

    session
    |> visit(Page7)
    |> mark_this_page_load()
    |> await_local_fill()
    |> assert_text(css("#active_stops"), ~r/^a1,a2,b1$/)
    |> assert_same_page_load()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/7")

    assert html =~ ~r{<strong id="active_stops"><code>a1,a2,b1</code></strong>}
  end

  # The stops on the trip named alpha. No rendered list compares a trip's name, so the answer can
  # only come from the local stops and the trips the query downloaded along its path.
  feature "runs a filter through a to-one relationship over local data", %{session: session} do
    seed_stops()

    session
    |> visit(Page7)
    |> await_local_fill()
    |> click(button("Read alpha stops locally"))
    |> assert_text(css("#local_alpha_stops"), ~r/^a1,a2$/)
  end

  # Archiving alpha changes no stop, and its stops still leave the list - the query reads the trip
  # through the path, so a change to the trip re-evaluates it, on the same page load.
  feature "re-evaluates a filter when a row along its path changes", %{session: session} do
    trips = seed_stops()

    session =
      session
      |> visit(Page7)
      |> assert_text(css("#active_stops"), ~r/^a1,a2,b1$/)
      |> mark_this_page_load()

    DB.update!(Trip, trips["alpha"].id, archived: true)

    session
    |> assert_text(css("#active_stops"), ~r/^b1$/)
    |> assert_same_page_load()
  end

  # The messages and the topic reach the client only through the inverses - no page roots one -
  # general's in position order. Once the page has mounted, what is on screen is the browser's own
  # render, answered from its database, on the same page load, and the page the server sent is read
  # as well.
  feature "renders inverse relationships", %{session: session} do
    seed_channels()

    session
    |> visit(Page8)
    |> mark_this_page_load()
    |> await_page_mount(Page8)
    |> assert_text(css("#channel_messages"), ~r/^general: hi, there \| topic: welcome$/)
    |> assert_text(css("#label_messages"), ~r/^urgent: hi, there$/)
    |> assert_same_page_load()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/8")

    assert html =~
             ~r{<strong id="channel_messages"><code>general: hi, there \| topic: welcome</code></strong>}

    assert html =~ ~r{<strong id="label_messages"><code>urgent: hi, there</code></strong>}
  end

  # Random's message and topic and later's messages, read through the inverses. The render reads
  # only general and urgent, so bye and off-topic can only have come with the stream's fill.
  feature "reads inverse relationships over local data", %{session: session} do
    seed_channels()

    session
    |> visit(Page8)
    |> await_local_fill()
    |> click(button("Read unrendered messages locally"))
    |> assert_text(css("#local_unrendered_messages"), ~r{^bye/off-topic; bye,hi$})

    # The page the server sent carries neither row, rendered or handed over beside the render - a
    # handed-over value is a JSON string, so it is looked for quoted, which no token on the page is,
    # and a message the render read is there in that form.
    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/8")

    assert html =~ ~s("there")
    refute html =~ ~s("bye")
    refute html =~ ~s("off-topic")
  end

  # Each of these changes the database once the client holds its fill, so what moves on screen is
  # what the stream told the browser, on the same page load.
  feature "moves a message into a channel's inverse in position order", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    DB.update!(Message, rows.bye.id, channel_id: rows.general.id)

    session
    |> assert_text(css("#channel_messages"), ~r/^general: hi, bye, there \| topic: welcome$/)
    |> assert_same_page_load()
  end

  feature "moves a message out of a channel's inverse", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    DB.update!(Message, rows.hi.id, channel_id: rows.random.id)

    session
    |> assert_text(css("#channel_messages"), ~r/^general: there \| topic: welcome$/)
    |> assert_same_page_load()
  end

  feature "adds a created message to its channel's inverse in position order", %{
    session: session
  } do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    %{body: "fresh", channel_id: rows.general.id, position: 2}
    |> Message.new()
    |> DB.create!()

    session
    |> assert_text(
      css("#channel_messages"),
      ~r/^general: hi, fresh, there \| topic: welcome$/
    )
    |> assert_same_page_load()
  end

  feature "removes a deleted message from its channel's inverse", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    DB.delete!(Message, rows.there.id)

    session
    |> assert_text(css("#channel_messages"), ~r/^general: hi \| topic: welcome$/)
    |> assert_same_page_load()
  end

  feature "adds a message to a label's inverse when it gains the label", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    rows.bye
    |> add_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> assert_text(css("#label_messages"), ~r/^urgent: bye, hi, there$/)
    |> assert_same_page_load()
  end

  feature "removes a message from a label's inverse when it loses the label", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()

    rows.there
    |> delete_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> assert_text(css("#label_messages"), ~r/^urgent: hi$/)
    |> assert_same_page_load()
  end

  # In the next three the server's build names the inverse differently from the bundle the tab runs,
  # as after a deploy that renames it.
  feature "adds a message to a label's inverse the server renamed", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> rename_label_messages()

    rows.bye
    |> add_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> assert_text(css("#label_messages"), ~r/^urgent: bye, hi, there$/)
    |> await_renamed_label_messages("put_relationship")
    |> assert_same_page_load()
  end

  feature "removes a message from a label's inverse the server renamed", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> rename_label_messages()

    rows.there
    |> delete_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> assert_text(css("#label_messages"), ~r/^urgent: hi$/)
    |> await_renamed_label_messages("unsync_relationship")
    |> assert_same_page_load()
  end

  # Later is deleted and made again, so the tab gets it as a whole row, with its messages.
  feature "reads the messages of a new label whose inverse the server renamed", %{
    session: session
  } do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> rename_label_messages()

    remake_later_with_hi(rows)

    session
    |> await_renamed_label_messages("put_entity")
    |> await_local_read(
      "Read unrendered messages locally",
      "local_unrendered_messages",
      "bye/off-topic; hi"
    )
    |> assert_same_page_load()
  end

  # In the next three the server's build has the inverse reverse another relationship than the bundle
  # the tab runs, as after a deploy that repoints it, so what it says of a label's messages isn't
  # what the tab's inverse holds.
  feature "adds a message to a label's inverse the server repointed", %{session: session} do
    rows = seed_busy_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> repoint_label_messages(rows.again)

    rows.bye
    |> add_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> await_repointed_label_messages("put_relationship")
    |> assert_text(css("#label_messages"), ~r/^urgent: bye, hi, there$/)
    |> assert_same_page_load()
  end

  feature "removes a message from a label's inverse the server repointed", %{session: session} do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> repoint_label_messages(rows.hi)

    rows.there
    |> delete_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    session
    |> await_repointed_label_messages("unsync_relationship")
    |> assert_text(css("#label_messages"), ~r/^urgent: hi$/)
    |> assert_same_page_load()
  end

  # Later is deleted and made again, so the tab gets it as a whole row, with its messages.
  feature "reads the messages of a new label whose inverse the server repointed", %{
    session: session
  } do
    rows = seed_channels()

    session =
      session
      |> visit(Page8)
      |> await_local_fill()
      |> mark_this_page_load()
      |> repoint_label_messages(rows.there)

    remake_later_with_hi(rows)

    session
    |> await_repointed_label_messages("put_entity")
    |> await_local_read(
      "Read unrendered messages locally",
      "local_unrendered_messages",
      "bye/off-topic; hi"
    )
    |> assert_same_page_load()
  end

  # The store is one a build with the inverse repointed left. The page renders none of later's
  # messages, so after the reload the tab has them from the store.
  feature "reads a label's messages from a store whose inverse a deploy repointed", %{
    session: session
  } do
    rows = seed_channels()

    session
    |> visit(Page8)
    |> await_local_fill()
    |> await_durable_writes()
    |> repoint_stored_label_messages(rows.there)
    |> mark_document()
    |> reload()
    |> wait_for_unmarked_document()
    |> await_page_mount(Page8)
    |> await_local_fill()
    |> await_local_read(
      "Read unrendered messages locally",
      "local_unrendered_messages",
      "bye/off-topic; bye,hi"
    )
    |> assert_text(css("#label_messages"), ~r/^urgent: hi, there$/)
  end

  # Chatty is general (there at 3), quiet is the empty channel, and early is later (bye at 2, hi
  # at 1) but not urgent (there at 3). The lists are read once the browser's rows have landed -
  # urgent and the other channels' messages arrive only with the fill - on the same page load, and
  # the page the server sent is read as well.
  feature "renders filters over related rows", %{session: session} do
    seed_channels_and_an_empty_one()

    session
    |> visit(Page9)
    |> mark_this_page_load()
    |> await_local_fill()
    |> assert_text(css("#chatty_channels"), ~r/^general$/)
    |> assert_text(css("#quiet_channels"), ~r/^empty$/)
    |> assert_text(css("#early_labels"), ~r/^later$/)
    |> assert_same_page_load()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/9")

    assert html =~ ~r{<strong id="chatty_channels"><code>general</code></strong>}
    assert html =~ ~r{<strong id="quiet_channels"><code>empty</code></strong>}
    assert html =~ ~r{<strong id="early_labels"><code>later</code></strong>}
  end

  # No rendered list holds random, so the page never carries it - it arrives with the quiet
  # channels' download, which none leaves unnarrowed.
  feature "runs a filter over related rows over local data", %{session: session} do
    seed_channels_and_an_empty_one()

    session
    |> visit(Page9)
    |> await_local_fill()
    |> click(button("Read channels with a bye locally"))
    |> assert_text(css("#local_bye_channels"), ~r/^random$/)
  end

  # A message lands in the empty channel, so the channel joins the chatty ones and leaves the quiet
  # ones, though the channel itself never changed.
  feature "re-evaluates a filter when a related row is created", %{session: session} do
    %{empty: empty} = seed_channels_and_an_empty_one()

    session =
      session
      |> visit(Page9)
      |> await_local_fill()
      |> assert_text(css("#chatty_channels"), ~r/^general$/)
      |> mark_this_page_load()

    %{body: "ping", channel_id: empty.id, position: 5}
    |> Message.new()
    |> DB.create!()

    session
    |> assert_text(css("#chatty_channels"), ~r/^empty,general$/)
    |> assert_text(css("#quiet_channels"), ~r/^\(none\)$/)
    |> assert_same_page_load()
  end

  # General's member saw up to there and random's member only up to hi, so random is unread. A
  # message lands in general past what its member saw, and the count moves on the same page load,
  # though no membership changed. The page the server sent counted one as well.
  feature "re-evaluates a count over related rows when a related row is created", %{
    session: session
  } do
    %{general: general} = seed_memberships()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/10")

    assert html =~ ~r{<strong id="unread_count"><code>1</code></strong>}

    session =
      session
      |> visit(Page10)
      |> await_local_fill()
      |> assert_text(css("#unread_count"), ~r/^1$/)
      |> mark_this_page_load()

    %{body: "news", channel_id: general.id, position: 4}
    |> Message.new()
    |> DB.create!()

    session
    |> assert_text(css("#unread_count"), ~r/^2$/)
    |> assert_same_page_load()
  end

  # The starter is deleted and stays visible while its reply stands. Deleting the reply drops the
  # starter too - a row of the same type as the one that changed, which itself did not change.
  feature "drops a row when the last related row of its own type it rests on is deleted", %{
    session: session
  } do
    %{reply: reply} = seed_posts()

    session =
      session
      |> visit(Page10)
      |> await_local_fill()
      |> assert_text(css("#visible_posts"), ~r/^other,reply,starter$/)
      |> mark_this_page_load()

    :ok = DB.delete!(Post, reply.id)

    session
    |> assert_text(css("#visible_posts"), ~r/^other$/)
    |> assert_same_page_load()
  end

  # José, Joseph and JOSEPHINE start with jose once case and accents are folded. The browser renders
  # the list again from its own rows once they land, so the page the server sent is read as well: it
  # carries the answer the database gave.
  feature "renders a search that ignores case and accents", %{session: session} do
    seed_search_tickets()

    session
    |> visit(Page11)
    |> await_local_fill()
    |> assert_text(css("#loose_search"), ~r/^José,Joseph,JOSEPHINE$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/11")

    assert html =~ ~r{<strong id="loose_search"><code>José,Joseph,JOSEPHINE</code></strong>}
  end

  # Only JOSEPHINE starts with JOSE byte for byte. The page the server sent is read as well.
  feature "renders an exact search", %{session: session} do
    seed_search_tickets()

    session
    |> visit(Page11)
    |> await_local_fill()
    |> assert_text(css("#exact_search"), ~r/^JOSEPHINE$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/11")

    assert html =~ ~r{<strong id="exact_search"><code>JOSEPHINE</code></strong>}
  end

  # The filter is built at run time, on the server for the page it sends and in the browser after it.
  feature "renders an exact search built at run time", %{session: session} do
    seed_search_tickets()

    session
    |> visit(Page11)
    |> await_local_fill()
    |> assert_text(css("#runtime_exact_search"), ~r/^JOSEPHINE$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/11")

    assert html =~ ~r{<strong id="runtime_exact_search"><code>JOSEPHINE</code></strong>}
  end

  # The term changes in the browser, and the answer comes from the rows the client holds - a pinned
  # term doesn't narrow what it downloads, so every ticket is there.
  feature "runs a search over local data as its term changes", %{session: session} do
    seed_search_tickets()

    session
    |> visit(Page11)
    |> await_local_fill()
    |> click(button("Search for zoe"))
    |> assert_text(css("#loose_search"), ~r/^Zoë$/)
  end

  # 500 days would start with 50% too if the % were a wildcard. The page starts with 50% as its
  # term, so the server answers it as well as the browser, and the page it sent is read too.
  feature "reads % in a search term as a plain character", %{session: session} do
    seed_search_tickets()

    session
    |> visit(Page12)
    |> await_local_fill()
    |> assert_text(css("#exact_search"), ~r/^50% off$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/12")

    assert html =~ ~r{<strong id="exact_search"><code>50% off</code></strong>}
  end

  # General holds four messages and random one, so random comes first, and the empty channel holds
  # none, so it is left out. General's recent list drops the draft at 0 and keeps the two latest of
  # the rest, so hi falls out of it. The browser renders the lists again from its own rows once
  # they land, so they are read after the fill, on the same page load, and the page the server sent
  # is read as well.
  feature "renders derived fields", %{session: session} do
    seed_busy_channels()

    session
    |> visit(Page13)
    |> mark_this_page_load()
    |> await_local_fill()
    |> assert_text(css("#busy_channels"), ~r/^random:1,general:4$/)
    |> assert_text(
      css("#recent_messages"),
      ~r{^random=bye\[later\];general=again\[\]/there\[urgent\]$}
    )
    |> assert_text(
      css("#summaries"),
      ~r/^draft in general:3,hi in general:2,bye in random:0,there in general:1,again in general:0$/
    )
    |> assert_same_page_load()

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/13")

    assert html =~ ~r{<strong id="busy_channels"><code>random:1,general:4</code></strong>}

    assert html =~
             ~r{<strong id="recent_messages"><code>random=bye\[later\];general=again\[\]/there\[urgent\]</code></strong>}

    assert html =~
             ~r{<strong id="summaries"><code>draft in general:3,hi in general:2,bye in random:0,there in general:1,again in general:0</code></strong>}
  end

  # The channels with more than one message and the messages with a later one in their channel -
  # bounds no rendered list uses, so the answer can only have come from the local rows.
  feature "answers derived fields over local data", %{session: session} do
    seed_busy_channels()

    session
    |> visit(Page13)
    |> await_local_fill()
    |> click(button("Read derived fields locally"))
    |> assert_text(
      css("#local_answer"),
      ~r{^general=again/there\|draft in general,hi in general,there in general$}
    )
  end

  # The empty channel's first message lets it into the busy channels, ahead of random by name, since
  # both hold one.
  feature "keeps a filter and an order on a derived field current when a message is created", %{
    session: session
  } do
    rows = seed_busy_channels()

    session =
      session
      |> visit(Page13)
      |> await_local_fill()
      |> mark_this_page_load()

    %{body: "first", channel_id: rows.empty.id, position: 6}
    |> Message.new()
    |> DB.create!()

    session
    |> assert_text(css("#busy_channels"), ~r/^empty:1,random:1,general:4$/)
    |> assert_text(
      css("#recent_messages"),
      ~r{^empty=first\[\];random=bye\[later\];general=again\[\]/there\[urgent\]$}
    )
    |> assert_same_page_load()
  end

  # A message created in random gives it two, still fewer than general's four, and leads its recent
  # list, and bye now has a later message in its channel.
  feature "keeps derived fields current when a message is created", %{session: session} do
    rows = seed_busy_channels()

    session =
      session
      |> visit(Page13)
      |> await_local_fill()
      |> mark_this_page_load()

    %{body: "latest", channel_id: rows.random.id, position: 5}
    |> Message.new()
    |> DB.create!()

    session
    |> assert_text(css("#busy_channels"), ~r/^random:2,general:4$/)
    |> assert_text(
      css("#recent_messages"),
      ~r{^random=latest\[\]/bye\[later\];general=again\[\]/there\[urgent\]$}
    )
    |> assert_text(
      css("#summaries"),
      ~r/^draft in general:3,hi in general:2,bye in random:1,there in general:1,again in general:0,latest in random:0$/
    )
    |> assert_same_page_load()
  end

  # Deleting again, general's latest message, leaves it three, brings hi into its recent list and
  # leaves one fewer later message for each earlier message in general.
  feature "keeps derived fields current when a message is deleted", %{session: session} do
    rows = seed_busy_channels()

    session =
      session
      |> visit(Page13)
      |> await_local_fill()
      |> mark_this_page_load()

    :ok = DB.delete!(Message, rows.again.id)

    session
    |> assert_text(css("#busy_channels"), ~r/^random:1,general:3$/)
    |> assert_text(
      css("#recent_messages"),
      ~r{^random=bye\[later\];general=there\[urgent\]/hi\[later\+urgent\]$}
    )
    |> assert_text(
      css("#summaries"),
      ~r/^draft in general:2,hi in general:1,bye in random:0,there in general:0$/
    )
    |> assert_same_page_load()
  end

  # Urgent is on the draft too, which the query word count would count and the label's own count/1
  # doesn't.
  feature "renders derived fields computed by if and by a function named like a query word", %{
    session: session
  } do
    seed_labelled_draft()

    session
    |> visit(Page14)
    |> await_local_fill()
    |> assert_text(css("#sent_counts"), ~r/^later:2,urgent:2$/)
    |> assert_text(css("#statuses"), ~r/^again:sent,bye:sent,draft:draft,hi:sent,there:sent$/)

    %HTTPoison.Response{body: html} = HTTPoison.get!(http_url() <> "/queries/14")

    assert html =~ ~r{<strong id="sent_counts"><code>later:2,urgent:2</code></strong>}

    assert html =~
             ~r{<strong id="statuses"><code>again:sent,bye:sent,draft:draft,hi:sent,there:sent</code></strong>}
  end

  # The write is held in the browser, so the server can't have computed the new values.
  feature "recomputes derived fields in the browser when an action changes what they read", %{
    session: session
  } do
    seed_labelled_draft()

    session
    |> visit(Page14)
    |> await_local_fill()
    |> mark_this_page_load()
    |> hold_write_requests()
    |> click(button("Unsend hi"))
    |> assert_text(css("#sent_counts"), ~r/^later:1,urgent:1$/)
    |> assert_text(css("#statuses"), ~r/^again:sent,bye:sent,draft:draft,hi:draft,there:sent$/)
    |> await_pending_writes(1)
    |> assert_same_page_load()
  end

  # The stream is held back, so what is on screen once the page has mounted is the browser's render
  # over the rows the page came with. The filter reads general's draft, at 0, and the recent list
  # leaves it out - without the draft among those rows the browser finds no message to show. The
  # text is read once, since waiting for it would let the stream bring the draft.
  feature "keeps the first render when a filter and an included derived field read different rows",
          %{session: session} do
    seed_busy_channels()

    session
    |> simulate_slow_sse_attach(5_000)
    |> visit("/queries/15")
    |> await_page_mount(Page15)
    |> assert_script_result(
      "return document.getElementById('messages').textContent;",
      "hi=again/there;there=again/there;again=again/there"
    )
  end

  # The filter reads only the live posts under the reply, and the include asks for all of them, so
  # the deleted one has to come with the page too. It is read before the stream, like above.
  feature "keeps the first render when a filter narrows the rows an include asks for", %{
    session: session
  } do
    seed_post_thread()

    session
    |> simulate_slow_sse_attach(5_000)
    |> visit("/queries/16")
    |> await_page_mount(Page16)
    |> assert_script_result(
      "return document.getElementById('posts').textContent;",
      "reply=gone/live"
    )
  end

  # Waits until the server has told label messages of the other relationship with the given op, so a
  # test can't pass because nothing was repointed.
  defp await_repointed_label_messages(session, op) do
    await_script(session, ~s|return globalThis.__repointedOps.has("#{op}");|)
  end

  # Waits until the server has told label messages under the new name with the given op, so a test
  # can't pass because nothing was renamed.
  defp await_renamed_label_messages(session, op) do
    await_script(session, ~s|return globalThis.__renamedOps.has("#{op}");|)
  end

  # Deletes later and makes it again with hi alone, in one transaction.
  defp remake_later_with_hi(rows) do
    DB.transaction(fn ->
      Enum.each([rows.bye, rows.hi], fn message ->
        message
        |> delete_relationship(:labels, rows.later.id)
        |> DB.update!()
      end)

      DB.delete!(Label, rows.later.id)

      later =
        %{name: "later"}
        |> Label.new()
        |> DB.create!()

      rows.hi
      |> add_relationship(:labels, later.id)
      |> DB.update!()

      :ok
    end)
  end

  # From here on, what the server tells this page of a label's messages comes under a name the
  # page's bundle doesn't know, both as a set in the label's row and as edges.
  defp rename_label_messages(session) do
    execute_script(session, """
    const originalParse = JSON.parse;
    const renamedOps = new Set();

    globalThis.__renamedOps = renamedOps;

    JSON.parse = (...args) => {
      const parsed = originalParse(...args);

      for (const [op, byType] of Object.entries(parsed?.deltas ?? {})) {
        for (const item of byType["#{inspect(Label)}"] ?? []) {
          if (item.relationship === "messages") {
            item.relationship = "renamed_messages";
            renamedOps.add(op);
          } else if (item.messages) {
            item.renamed_messages = item.messages;
            delete item.messages;
            renamedOps.add(op);
          }
        }
      }

      return parsed;
    };
    """)
  end

  # From here on, what the server tells this page of a label's messages is of another relationship of
  # a message, which only the given message has: its sets hold that message alone, its edges name it,
  # and the frame says the inverse reverses that relationship. The meaning is replaced only where the
  # server states one, so the tests fail when it doesn't.
  defp repoint_label_messages(session, message) do
    execute_script(session, """
    const originalParse = JSON.parse;
    const repointedOps = new Set();

    globalThis.__repointedOps = repointedOps;

    JSON.parse = (...args) => {
      const parsed = originalParse(...args);
      const meanings = parsed?.inverses?.["#{inspect(Label)}"];

      if (meanings?.messages) {
        meanings.messages = ["#{inspect(Message)}", "draft_labels"];
      }

      for (const [op, byType] of Object.entries(parsed?.deltas ?? {})) {
        for (const item of byType["#{inspect(Label)}"] ?? []) {
          if (item.relationship === "messages") {
            item.target_id = "#{message.id}";
            repointedOps.add(op);
          } else if (item.messages) {
            item.messages = ["#{message.id}"];
            repointedOps.add(op);
          }
        }
      }

      return parsed;
    };
    """)
  end

  # Makes the messages of the two stored labels the ones of another relationship of a message, which
  # only the given message has, as a tab of a build with the inverse repointed stores them. Only a
  # record that says what the set reverses is changed.
  defp repoint_stored_label_messages(session, message) do
    script = """
    return indexedDB.databases().then((databases) => new Promise((resolve, reject) => {
      const name = databases
        .map((database) => database.name)
        .find((name) => name.startsWith("hologram."));

      const opening = indexedDB.open(name);

      opening.onerror = () => reject(opening.error);

      opening.onsuccess = () => {
        const db = opening.result;
        const transaction = db.transaction("entities", "readwrite");

        let repointed = 0;

        transaction.objectStore("entities").openCursor().onsuccess = (event) => {
          const cursor = event.target.result;

          if (cursor === null) {
            return;
          }

          const record = cursor.value;

          if (record.type === "#{inspect(Label)}" && record.inverses?.messages) {
            record.facts.messages = ["#{message.id}"];
            record.inverses.messages = ["#{inspect(Message)}", "draft_labels"];
            cursor.update(record);
            repointed++;
          }

          cursor.continue();
        };

        transaction.onabort = () => reject(transaction.error);

        transaction.oncomplete = () => {
          db.close();
          resolve(repointed);
        };
      };
    }));
    """

    assert script_result(session, script) == 2, "the store doesn't say what the sets reverse"

    session
  end

  # Two products so the parent's ordering picks a definite one to pass down, and reviews split
  # across both so a query filtering by the passed product reads fewer rows than one that does not.
  defp seed_products_and_reviews do
    alpha =
      %{name: "alpha"}
      |> Product.new()
      |> DB.create!()

    beta =
      %{name: "beta"}
      |> Product.new()
      |> DB.create!()

    %{body: "aa", product_id: alpha.id, rating: 2}
    |> Review.new()
    |> DB.create!()

    %{body: "bb", product_id: alpha.id, rating: 5}
    |> Review.new()
    |> DB.create!()

    %{body: "cc", product_id: beta.id, rating: 3}
    |> Review.new()
    |> DB.create!()

    :ok
  end

  # General's messages are created out of position order, so the order they render in is the
  # inverse's declared one - and random's bye sits between them, so a move into general shows
  # where it lands. Random and later are what the page's render never reads.
  defp seed_channels do
    general =
      %{name: "general"}
      |> Channel.new()
      |> DB.create!()

    random =
      %{name: "random"}
      |> Channel.new()
      |> DB.create!()

    %{channel_id: general.id, title: "welcome"}
    |> Topic.new()
    |> DB.create!()

    %{channel_id: random.id, title: "off-topic"}
    |> Topic.new()
    |> DB.create!()

    there =
      %{body: "there", channel_id: general.id, position: 3}
      |> Message.new()
      |> DB.create!()

    hi =
      %{body: "hi", channel_id: general.id, position: 1}
      |> Message.new()
      |> DB.create!()

    bye =
      %{body: "bye", channel_id: random.id, position: 2}
      |> Message.new()
      |> DB.create!()

    later =
      %{name: "later"}
      |> Label.new()
      |> DB.create!()

    urgent =
      %{name: "urgent"}
      |> Label.new()
      |> DB.create!()

    Enum.each([{bye, later}, {hi, later}, {hi, urgent}, {there, urgent}], fn {message, label} ->
      message
      |> add_relationship(:labels, label.id)
      |> DB.update!()
    end)

    %{
      bye: bye,
      general: general,
      hi: hi,
      later: later,
      random: random,
      there: there,
      urgent: urgent
    }
  end

  # The channels, messages and labels the inverse features seed, a channel with no messages, and
  # two more messages in general - a draft at 0 and again at 4, the latest - so general's recent
  # list has rows to drop at both ends.
  defp seed_busy_channels do
    rows = seed_channels_and_an_empty_one()

    draft =
      %{body: "draft", channel_id: rows.general.id, position: 0}
      |> Message.new()
      |> DB.create!()

    again =
      %{body: "again", channel_id: rows.general.id, position: 4}
      |> Message.new()
      |> DB.create!()

    Map.merge(rows, %{again: again, draft: draft})
  end

  # The channels, messages and labels the inverse features seed, and a channel with no messages.
  defp seed_channels_and_an_empty_one do
    empty =
      %{name: "empty"}
      |> Channel.new()
      |> DB.create!()

    Map.put(seed_channels(), :empty, empty)
  end

  # The busy channels, with urgent on the draft as well.
  defp seed_labelled_draft do
    rows = seed_busy_channels()

    rows.draft
    |> add_relationship(:labels, rows.urgent.id)
    |> DB.update!()

    rows
  end

  # A member of general who saw up to there, at 3, and one of random who saw only up to hi, at 1 -
  # random's bye, at 2, is past it.
  defp seed_memberships do
    rows = seed_channels()

    for {channel, seen_position} <- [{rows.general, 3}, {rows.random, 1}] do
      %{channel_id: channel.id, seen_position: seen_position}
      |> Membership.new()
      |> DB.create!()
    end

    rows
  end

  # A starter with one reply, which has a live and a deleted reply of its own.
  defp seed_post_thread do
    starter =
      %{body: "starter"}
      |> Post.new()
      |> DB.create!()

    reply =
      %{body: "reply", parent_id: starter.id}
      |> Post.new()
      |> DB.create!()

    %{body: "live", parent_id: reply.id}
    |> Post.new()
    |> DB.create!()

    %{body: "gone", deleted: true, parent_id: reply.id}
    |> Post.new()
    |> DB.create!()

    :ok
  end

  # A deleted starter with a standing reply, and a standing post of its own.
  defp seed_posts do
    starter =
      %{body: "starter", deleted: true}
      |> Post.new()
      |> DB.create!()

    reply =
      %{body: "reply", parent_id: starter.id}
      |> Post.new()
      |> DB.create!()

    %{body: "other"}
    |> Post.new()
    |> DB.create!()

    %{reply: reply}
  end

  # Titles a search tells apart only by case, accents or a literal %.
  defp seed_search_tickets do
    Enum.each(
      ["50% off", "500 days", "Johanna", "José", "Joseph", "JOSEPHINE", "Zoë"],
      fn title ->
        %{priority: :low, title: title}
        |> Ticket.new()
        |> DB.create!()
      end
    )
  end

  # Distinct titles, so no ordering leans on the id tiebreaker.
  defp seed_tickets do
    Enum.each(
      [
        {"alpha", :low},
        {"bravo", :medium},
        {"charlie", :high},
        {"delta", :high},
        {"echo", :medium},
        {"zz", :high}
      ],
      fn {title, priority} ->
        %{priority: priority, title: title}
        |> Ticket.new()
        |> DB.create!()
      end
    )
  end
end
