# credo:disable-for-this-file Credo.Check.Refactor.VariableRebinding
defmodule HologramFeatureTests.RealtimeTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Realtime
  alias Hologram.Realtime.SSE
  alias Hologram.Realtime.Tombstone
  alias Hologram.Router
  alias HologramFeatureTests.Realtime.Page1
  alias HologramFeatureTests.Realtime.Page10
  alias HologramFeatureTests.Realtime.Page11
  alias HologramFeatureTests.Realtime.Page12
  alias HologramFeatureTests.Realtime.Page13
  alias HologramFeatureTests.Realtime.Page14
  alias HologramFeatureTests.Realtime.Page15
  alias HologramFeatureTests.Realtime.Page16
  alias HologramFeatureTests.Realtime.Page17
  alias HologramFeatureTests.Realtime.Page18
  alias HologramFeatureTests.Realtime.Page19
  alias HologramFeatureTests.Realtime.Page2
  alias HologramFeatureTests.Realtime.Page20
  alias HologramFeatureTests.Realtime.Page21
  alias HologramFeatureTests.Realtime.Page23
  alias HologramFeatureTests.Realtime.Page24
  alias HologramFeatureTests.Realtime.Page25
  alias HologramFeatureTests.Realtime.Page26
  alias HologramFeatureTests.Realtime.Page27
  alias HologramFeatureTests.Realtime.Page28
  alias HologramFeatureTests.Realtime.Page29
  alias HologramFeatureTests.Realtime.Page3
  alias HologramFeatureTests.Realtime.Page30
  alias HologramFeatureTests.Realtime.Page31
  alias HologramFeatureTests.Realtime.Page32
  alias HologramFeatureTests.Realtime.Page33
  alias HologramFeatureTests.Realtime.Page35
  alias HologramFeatureTests.Realtime.Page36
  alias HologramFeatureTests.Realtime.Page37
  alias HologramFeatureTests.Realtime.Page38
  alias HologramFeatureTests.Realtime.Page4
  alias HologramFeatureTests.Realtime.Page40
  alias HologramFeatureTests.Realtime.Page41
  alias HologramFeatureTests.Realtime.Page5
  alias HologramFeatureTests.Realtime.Page6
  alias HologramFeatureTests.Realtime.Page7
  alias HologramFeatureTests.Realtime.Page8
  alias HologramFeatureTests.Realtime.Page9
  alias Phoenix.PubSub

  @channel_1 {:room, 1}
  @channel_2 {:room, 2}
  @channel_23 {:room, 23}
  @channel_24 {:room, 24}
  @channel_26 {:room, 26}
  @channel_27 {:room, 27}
  @channel_28 {:room, 28}
  @channel_30 {:room, 30}
  @channel_31 {:room, 31}
  @channel_32 {:room, 32}
  @channel_33 {:room, 33}
  @channel_34 {:room, 34}
  @channel_35 {:room, 35}
  @channel_36 {:room, 36}
  @channel_37 {:room, 37}
  @channel_38 {:room, 38}
  @channel_39 {:room, 39}
  @channel_40 {:room, 40}
  @channel_41 {:room, 41}
  @channel_42 {:room, 42}
  @channel_43 {:room, 43}
  @channel_44 {:room, 44}
  @channel_46 {:room, 46}
  @channel_9 {:room, 9}

  # Counts the page requests that were answered.
  @page_fetches_script "return globalThis.__pageFetches.answered;"

  # Counts the requests that switched the tab to the subscriptions of a prefetched page.
  @subscriptions_posts_script """
  return performance
    .getEntriesByType("resource")
    .filter((entry) => new URL(entry.name).pathname === "/hologram/subscriptions")
    .length;
  """

  @stream_closed_script "return globalThis.Hologram?.['sseConnected?'] === false;"
  @stream_open_script "return globalThis.Hologram?.['sseConnected?'] === true;"

  # Waits for the stream the login opens too, so that the next stream to close is a later one.
  defp log_in_and_await_reconnect(session) do
    session
    |> click(button("Log in"))
    |> await_script(@stream_closed_script)
    |> await_script(@stream_open_script)
    |> wait_for_user_id(1)
  end

  # Waits for the stream the logout opens too, so that the next stream to close is a later one.
  defp log_out_and_await_reconnect(session) do
    session
    |> click(button("Log out"))
    |> await_script(@stream_closed_script)
    |> await_script(@stream_open_script)
    |> wait_for_user_id(nil)
  end

  # Presses the link with the given text, which prefetches its page, and waits until the prefetch is
  # answered. The button stays down. The tab must count its page fetches by then, with none answered.
  defp press_link(session, text) do
    session
    |> hover(link(text))
    |> button_down(:left)
    |> await_script_result(@page_fetches_script, 1)
  end

  # Drags off the pressed link before the button is released, so there is no click.
  defp release_off_link(session) do
    session
    |> hover(css("h1"))
    |> button_up(:left)
    |> assert_page(Page28)
  end

  # Opens Page 40 and removes its subscription, while the tab's stream holds the event that tells the
  # tab to drop the receipt.
  defp visit_and_unsubscribe_with_held_drop(session) do
    session =
      session
      |> hold_receipt_events_on_load()
      |> visit(Page40)
      |> wait_for_own_subscription(@channel_46)

    Realtime.unsubscribe({:instance, current_instance_id(session)}, @channel_46, "page")

    session
    |> await_held_receipt_drop()
    |> wait_for_no_subscription(@channel_46)
  end

  # Opens the page, which subscribes to the channel, with a live stream, then holds each later stream
  # for a second before it attaches.
  defp visit_with_slow_reconnects(session, page_module, channel) do
    session
    |> visit(page_module)
    |> wait_for_own_subscription(channel)
    |> await_script(@stream_open_script)
    |> set_cookie(SSE.attach_delay_cookie(), "1000")
  end

  describe "broadcasting" do
    @sessions 2
    feature "from inside a handler", %{sessions: [session_1, session_2]} do
      session_1 = visit(session_1, Page7)
      session_2 = visit(session_2, Page7)

      # Both connections must be subscribed before the broadcast.
      wait_for_subscription(session_2, @channel_1, 2)

      click(session_1, button("Broadcast"))

      assert_text(session_1, css("#received"), "delivered")
      assert_text(session_2, css("#received"), "delivered")
    end

    @sessions 2
    feature "from outside a handler", %{sessions: [session_1, session_2]} do
      session_1 = visit(session_1, Page1)
      session_2 = visit(session_2, Page1)

      # Both connections must be subscribed before the broadcast.
      wait_for_subscription(session_2, @channel_1, 2)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered")

      assert_text(session_1, css("#received"), "delivered")
      assert_text(session_2, css("#received"), "delivered")
    end

    @sessions 2
    feature "reaches only the page subscribed to the channel, not another page subscribed to a different channel",
            %{sessions: [session_1, session_2]} do
      # session_1 (Page1) subscribes to @channel_1 and session_2 (Page18) to
      # @channel_2. A broadcast to @channel_1 reaches session_1 and not session_2:
      # an instance receives a broadcast only when its page subscribed to that
      # channel.
      session_1 = visit(session_1, Page1)
      session_2 = visit(session_2, Page18)

      wait_for_subscription(session_1, @channel_1)
      wait_for_subscription(session_2, @channel_2)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered to subscriber")

      assert_text(session_1, css("#received"), "delivered to subscriber")
      refute_text(session_2, css("#received"), "delivered to subscriber", wait_time: 1_000)
    end

    @sessions 2
    feature "reaches only the component subscribed to the channel, not a same-cid component subscribed to a different channel",
            %{sessions: [session_1, session_2]} do
      # Both sessions render Page19's "widget" component (same cid), but session_1
      # mounts it at room 1 (subscribes @channel_1) and session_2 at room 2
      # (subscribes @channel_2). A broadcast to @channel_1 reaches session_1's
      # widget and not session_2's: even with a shared cid, delivery follows the
      # channel subscription.
      session_1 = visit(session_1, Page19, room: 1)
      session_2 = visit(session_2, Page19, room: 2)

      wait_for_subscription(session_1, @channel_1)
      wait_for_subscription(session_2, @channel_2)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered to widget")

      assert_text(session_1, css("#received-widget"), "delivered to widget")
      refute_text(session_2, css("#received-widget"), "delivered to widget", wait_time: 1_000)
    end

    # Over HTTP/2, which the browser speaks only when HOLOGRAM_FEATURE_TESTS_HTTPS is set, Chrome
    # gives a stream 6 MB of room to send and then grants more as it reads. Waiting for each message
    # to show leaves the stream idle when a grant comes, and it must take the grant then too.
    feature "goes on after the stream sent more than the browser's window", %{session: session} do
      session =
        session
        |> visit(Page1)
        |> wait_for_own_subscription(@channel_1)

      instance_id = current_instance_id(session)
      sse_pid = await_live_sse_pid(instance_id)
      padding = String.duplicate("x", 1_000_000)

      for number <- 1..10 do
        message = "message #{number} of 10"
        Realtime.broadcast_action(@channel_1, :show, message: message, padding: padding)

        assert_text(session, css("#received"), message)
      end

      # A stream that broke off would be replaced by a new one, with a new window.
      assert await_live_sse_pid(instance_id) == sse_pid
    end
  end

  describe "broadcast exclusions" do
    @sessions 3
    feature "an instance, from inside a handler", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A2 is a second tab of A1's session (same session, different instance); B is
      # a separate session. All three on Page7, subscribed to @channel_1.
      session_a1 = visit(session_a1, Page7)
      session_a2 = visit_as_sibling(session_a2, session_a1, Page7)
      session_b = visit(session_b, Page7)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # A1 excludes its own instance, so only A1's tab is skipped: its same-session
      # sibling A2 and the unrelated B both still receive (instance exclusion is
      # per-connection, not per-session).
      session_a1 = click(session_a1, button("Exclude instance"))

      assert_text(session_a2, css("#received"), "delivered to everyone else")
      assert_text(session_b, css("#received"), "delivered to everyone else")

      refute_text(session_a1, css("#received"), "delivered to everyone else", wait_time: 1_000)
    end

    @sessions 3
    feature "an instance, from outside a handler", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A2 is a second tab of A1's session (same session, different instance); B is
      # a separate session.
      session_a1 = visit(session_a1, Page1)
      instance_a1 = current_instance_id(session_a1)

      session_a2 = visit_as_sibling(session_a2, session_a1, Page1)
      session_b = visit(session_b, Page1)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # Excluding A1's instance skips only that one connection: its same-session
      # sibling A2 and the unrelated B both still receive (instance exclusion is
      # per-connection, not per-session).
      Realtime.broadcast_action_except(
        {:instance, instance_a1},
        @channel_1,
        :show,
        message: "delivered to the rest"
      )

      assert_text(session_a2, css("#received"), "delivered to the rest")
      assert_text(session_b, css("#received"), "delivered to the rest")

      refute_text(session_a1, css("#received"), "delivered to the rest", wait_time: 1_000)
    end

    @sessions 3
    feature "a session, from inside a handler", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A2 is a second tab of A1's session (same session, different instance); B is
      # a separate session. All three on Page7, subscribed to @channel_1.
      session_a1 = visit(session_a1, Page7)
      session_a2 = visit_as_sibling(session_a2, session_a1, Page7)
      session_b = visit(session_b, Page7)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # A1 excludes its own session, so every tab of that session is skipped: both
      # A1 and its same-session sibling A2 miss the broadcast, while the unrelated B
      # still receives (session exclusion reaches all connections of the session).
      session_a1 = click(session_a1, button("Exclude session"))

      assert_text(session_b, css("#received"), "delivered to all other sessions")

      refute_text(
        session_a1,
        css("#received"),
        "delivered to all other sessions",
        wait_time: 1_000
      )

      refute_text(
        session_a2,
        css("#received"),
        "delivered to all other sessions",
        wait_time: 1_000
      )
    end

    @sessions 3
    feature "a session, from outside a handler", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A2 is a second tab of A1's session (same session id, different instance); B
      # is a separate Wallaby session (different session id).
      session_a1 = visit(session_a1, Page1)
      session_a1_id = current_session_id(session_a1)

      session_a2 = visit_as_sibling(session_a2, session_a1, Page1)
      session_b = visit(session_b, Page1)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # Excluding A1's session skips every connection of that session: both A1 and
      # its same-session sibling A2 miss the broadcast, while B (a different
      # session) receives (session exclusion reaches all connections of the
      # session).
      Realtime.broadcast_action_except(
        {:session, session_a1_id},
        @channel_1,
        :show,
        message: "delivered to other sessions"
      )

      assert_text(session_b, css("#received"), "delivered to other sessions")

      refute_text(session_a1, css("#received"), "delivered to other sessions", wait_time: 1_000)
      refute_text(session_a2, css("#received"), "delivered to other sessions", wait_time: 1_000)
    end

    @sessions 3
    feature "a user, from inside a handler (anonymous clients still receive)", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A1 and A2 are two independent logins as the same user 1 (separate sessions,
      # not cookie-shared - a shared cookie would share the session and couldn't
      # distinguish user-scope from session-scope). B is anonymous.
      session_a1 = visit(session_a1, Page12, user_id: 1)
      session_a2 = visit(session_a2, Page12, user_id: 1)
      session_b = visit(session_b, Page1)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # A1 excludes its own user, so every session of that user is skipped: both A1
      # and the same-user-different-session A2 miss the broadcast, while the
      # anonymous B (no user identity to match) receives.
      session_a1 = click(session_a1, button("Exclude user"))

      assert_text(session_b, css("#received"), "delivered to all other users")

      refute_text(session_a1, css("#received"), "delivered to all other users", wait_time: 1_000)
      refute_text(session_a2, css("#received"), "delivered to all other users", wait_time: 1_000)
    end

    @sessions 3
    feature "a user, from outside a handler (anonymous clients still receive)", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A1 and A2 are two independent logins as the same user 1 (separate sessions,
      # not cookie-shared - a shared cookie would share the session and couldn't
      # distinguish user-scope from session-scope). B is anonymous. All subscribe
      # to @channel_1.
      session_a1 = visit(session_a1, Page12, user_id: 1)
      session_a2 = visit(session_a2, Page12, user_id: 1)
      session_b = visit(session_b, Page1)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # Excluding user 1 skips every session of that user: both A1 and the
      # same-user-different-session A2 miss the broadcast, while the anonymous B
      # (no user identity to match) receives.
      Realtime.broadcast_action_except(
        {:user, 1},
        @channel_1,
        :show,
        message: "delivered to anonymous clients"
      )

      assert_text(session_b, css("#received"), "delivered to anonymous clients")

      refute_text(
        session_a1,
        css("#received"),
        "delivered to anonymous clients",
        wait_time: 1_000
      )

      refute_text(
        session_a2,
        css("#received"),
        "delivered to anonymous clients",
        wait_time: 1_000
      )
    end

    @sessions 3
    feature "a user, from inside a handler (other users still receive)", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A1 and A2 are two independent logins as the same user 1 (separate sessions,
      # not cookie-shared - a shared cookie would share the session and couldn't
      # distinguish user-scope from session-scope). B is logged in as user 2.
      session_a1 = visit(session_a1, Page12, user_id: 1)
      session_a2 = visit(session_a2, Page12, user_id: 1)
      session_b = visit(session_b, Page12, user_id: 2)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # A1 excludes its own user, so every session of that user is skipped: both A1
      # and the same-user-different-session A2 miss the broadcast, while user 2's B
      # still receives (user exclusion reaches all of a user's connections).
      session_a1 = click(session_a1, button("Exclude user"))

      assert_text(session_b, css("#received"), "delivered to all other users")

      refute_text(session_a1, css("#received"), "delivered to all other users", wait_time: 1_000)
      refute_text(session_a2, css("#received"), "delivered to all other users", wait_time: 1_000)
    end

    @sessions 3
    feature "a user, from outside a handler (other users still receive)", %{
      sessions: [session_a1, session_a2, session_b]
    } do
      # A1 and A2 are two independent logins as the same user 1 (separate sessions,
      # not cookie-shared - a shared cookie would share the session and couldn't
      # distinguish user-scope from session-scope). B is user 2. All subscribe to
      # @channel_1.
      session_a1 = visit(session_a1, Page12, user_id: 1)
      session_a2 = visit(session_a2, Page12, user_id: 1)
      session_b = visit(session_b, Page12, user_id: 2)

      # All three must be subscribed first, else the refute below could pass
      # without the exclusion ever being exercised.
      wait_for_subscription(session_b, @channel_1, 3)

      # Excluding user 1 skips every session of that user: both A1 and the
      # same-user-different-session A2 miss the broadcast, while B (a different
      # user) receives.
      Realtime.broadcast_action_except(
        {:user, 1},
        @channel_1,
        :show,
        message: "delivered to other users"
      )

      assert_text(session_b, css("#received"), "delivered to other users")

      refute_text(session_a1, css("#received"), "delivered to other users", wait_time: 1_000)
      refute_text(session_a2, css("#received"), "delivered to other users", wait_time: 1_000)
    end
  end

  describe "granting subscriptions" do
    feature "from inside a handler", %{session: session} do
      # Page11 declares no subscription in init, so the client starts unbound. A
      # command handler then subscribes the connection to @channel_1 via
      # put_subscription; gate on this connection receiving it before broadcasting.
      session =
        session
        |> visit(Page11)
        |> click(button("Subscribe"))
        |> wait_for_own_subscription(@channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after subscribing")

      assert_text(session, css("#received"), "delivered after subscribing")
    end

    feature "from outside a handler", %{session: session} do
      # Page11 declares no subscription in init, so the live client starts with no
      # binding on @channel_1.
      session = visit(session, Page11)

      # The server grants a {@channel_1, "page"} binding to the live connection;
      # gate on this connection receiving it before broadcasting.
      Realtime.subscribe({:instance, current_instance_id(session)}, @channel_1, "page")
      session = wait_for_own_subscription(session, @channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered on granted subscription")

      assert_text(session, css("#received"), "delivered on granted subscription")
    end

    feature "from a command issued during page boot", %{session: session} do
      # Page23's init/3 queues an action that issues a subscribing command. Holding the
      # attach open puts that command on the wire while the instance still has no registry
      # entry, which is the race the subscription has to survive - and one this is a
      # first-ever connect for, so the stream goes on to succeed and never reconnects to
      # replay the receipt. Gate on the registry reflecting the binding.
      session =
        session
        |> simulate_slow_sse_attach(1_000)
        |> visit(Page23)
        |> wait_for_subscription(@channel_23)

      Realtime.broadcast_action(@channel_23, :show, message: "delivered after boot subscribe")

      assert_text(session, css("#received"), "delivered after boot subscribe")
    end

    # The other session's broadcast arrives over the stream, so it shows that the server took the
    # subscription in. The sender's own broadcast comes back only as a self echo, which the server
    # builds from the receipts the tab sends, so it shows that the client took them in.
    @sessions 2
    feature "from middleware that ends the command with a 204", %{
      sessions: [session_1, session_2]
    } do
      session_2 = visit(session_2, Page33)

      session_1 =
        session_1
        |> visit(Page33)
        |> click(button("Subscribe with 204"))
        |> wait_for_own_subscription(@channel_36)

      click(session_2, button("Broadcast"))

      session_1
      |> assert_text(css("#deliveries"), "deliveries: 1")
      |> click(button("Broadcast"))
      |> assert_text(css("#deliveries"), "deliveries: 2")
    end

    @sessions 2
    feature "from middleware that ends the command with a 403", %{
      sessions: [session_1, session_2]
    } do
      session_1 = visit(session_1, Page33)
      session_2 = visit(session_2, Page33)

      assert_js_error(session_1, "command failed: 403", fn ->
        click(session_1, button("Subscribe with 403"))
      end)

      wait_for_own_subscription(session_1, @channel_36)

      click(session_2, button("Broadcast"))

      session_1
      |> assert_text(css("#deliveries"), "deliveries: 1")
      |> click(button("Broadcast"))
      |> assert_text(css("#deliveries"), "deliveries: 2")
    end
  end

  describe "dropping subscriptions" do
    feature "from inside a handler (the same cid still receives on another channel)", %{
      session: session
    } do
      # Page2's page cid subscribes to @channel_1 and @channel_2. The command
      # deletes its @channel_1 binding, then broadcasts on both: @channel_2 (the
      # same cid on another channel) still delivers while @channel_1 does not.
      session = visit(session, Page2)

      # Both bindings must exist before the drop, or "received-1 = none" is vacuous.
      wait_for_subscription(session, @channel_1)
      wait_for_subscription(session, @channel_2)

      session
      |> click(button("Unsubscribe and broadcast"))
      |> assert_text(css("#received-2"), "delivered")
      |> refute_text(css("#received-1"), "delivered", wait_time: 1_000)
    end

    feature "from outside a handler (the same cid still receives on another channel)", %{
      session: session
    } do
      # Same shape as the inside case, driven via Realtime.unsubscribe: dropping
      # the page cid's @channel_1 binding leaves its @channel_2 binding intact.
      session = visit(session, Page2)

      # Both bindings must exist before the drop, or "received-1 = none" is vacuous.
      wait_for_subscription(session, @channel_1)
      wait_for_subscription(session, @channel_2)

      # unsubscribe is async (announce-topic broadcast), so gate on the drop
      # landing before broadcasting.
      Realtime.unsubscribe({:instance, current_instance_id(session)}, @channel_1, "page")
      session = wait_for_no_subscription(session, @channel_1)

      Realtime.broadcast_action(@channel_1, :show_1, message: "blocked")
      Realtime.broadcast_action(@channel_2, :show_2, message: "delivered to other channel")

      session
      |> assert_text(css("#received-2"), "delivered to other channel")
      |> refute_text(css("#received-1"), "blocked", wait_time: 1_000)
    end

    feature "from inside a handler (a sibling cid on the same channel still receives)", %{
      session: session
    } do
      # Page13 hosts two components on @channel_1 (cids "component_1" and
      # "component_3"). Component 3's command deletes its own {@channel_1, cid}
      # binding, then broadcasts on @channel_1: the sibling component 1 still
      # receives while component 3 does not.
      session = visit(session, Page13)

      # Both cid bindings must exist before the drop; they share one connection, so
      # gate each cid (a connection count can't tell them apart).
      wait_for_subscription(session, @channel_1, 1, "component_1")
      wait_for_subscription(session, @channel_1, 1, "component_3")

      session
      |> click(button("Unsubscribe and broadcast"))
      |> assert_text(css("#received-component-1"), "delivered to sibling cid")
      |> refute_text(css("#received-component-3"), "delivered to sibling cid", wait_time: 1_000)
    end

    feature "from outside a handler (a sibling cid on the same channel still receives)", %{
      session: session
    } do
      # Page8 binds two components to @channel_1 (cids "component_1" and
      # "component_2"). A per-binding unsubscribe targets only "component_1", so a
      # subsequent broadcast still reaches the sibling "component_2" binding on the
      # same channel and the page's @channel_2 binding.
      session = visit(session, Page8)

      # All three bindings must exist before the drop; gate each cid since they
      # share one connection.
      wait_for_subscription(session, @channel_1, 1, "component_1")
      wait_for_subscription(session, @channel_1, 1, "component_2")
      wait_for_subscription(session, @channel_2)

      # unsubscribe is async, so gate on component_1's binding being gone before
      # broadcasting.
      Realtime.unsubscribe({:instance, current_instance_id(session)}, @channel_1, "component_1")
      session = wait_for_no_subscription(session, @channel_1, "component_1")

      session
      |> click(button("Broadcast"))
      |> assert_text(css("#received-page"), "delivered")
      |> refute_text(css("#received-component-1"), "delivered", wait_time: 1_000)
      |> assert_text(css("#received-component-2"), "delivered")
    end

    feature "from outside a handler (unsubscribe_all drops every cid binding)", %{
      session: session
    } do
      session = visit(session, Page8)

      # All bindings must exist before the drop; gate each cid (shared connection).
      wait_for_subscription(session, @channel_1, 1, "component_1")
      wait_for_subscription(session, @channel_1, 1, "component_2")
      wait_for_subscription(session, @channel_2)

      # unsubscribe_all is async, so gate on @channel_1 being cleared before
      # broadcasting.
      Realtime.unsubscribe_all({:instance, current_instance_id(session)}, @channel_1)
      session = wait_for_no_subscription(session, @channel_1)

      session
      |> click(button("Broadcast"))
      |> assert_text(css("#received-page"), "delivered")
      |> refute_text(css("#received-component-1"), "delivered", wait_time: 1_000)
      |> refute_text(css("#received-component-2"), "delivered", wait_time: 1_000)
    end

    feature "from outside a handler (a user id of another type leaves the subscription alone)", %{
      session: session
    } do
      # Page37 logs in as user 1 and subscribes to @channel_42 under that user. User "1" is
      # another user, so only the removal for 1 drops the subscription.
      session
      |> visit(Page37)
      |> click(button("Log in"))
      |> wait_for_user_id(1)
      |> click(button("Subscribe"))
      |> wait_for_own_subscription(@channel_42)

      # There's no drop to wait for here. One sent by mistake would reach the connection before
      # the broadcast does, since both come from this process.
      Realtime.unsubscribe_all({:user, "1"}, @channel_42)
      Realtime.broadcast_action(@channel_42, :count, message: "kept")

      assert_text(session, css("#counts"), "[kept: 1]")

      Realtime.unsubscribe_all({:user, 1}, @channel_42)
      wait_for_no_subscription(session, @channel_42)

      Realtime.broadcast_action(@channel_42, :count, message: "blocked")

      # The page still gets broadcasts, so the earlier one would have shown by the time this does.
      Realtime.broadcast_action(@channel_41, :count, message: "later")

      session
      |> assert_text(css("#counts"), "[later: 1]")
      |> refute_text(css("#counts"), "blocked")
    end
  end

  describe "subscriptions across navigation" do
    feature "dropped when navigating to a different page", %{session: session} do
      session =
        session
        |> visit(Page3)
        |> click(link("Go to Page 4"))
        |> assert_page(Page4)

      # Page 4 is subscribed to @channel_2, and Page 3's @channel_1 binding must be
      # dropped, before broadcasting - else "received-1 = none" is vacuous.
      wait_for_subscription(session, @channel_2)
      session = wait_for_no_subscription(session, @channel_1)

      session
      |> click(button("Broadcast"))
      |> assert_text(css("#received-2"), "delivered")
      |> refute_text(css("#received-1"), "delivered", wait_time: 1_000)
    end

    feature "shared layout subscription persists", %{session: session} do
      session =
        session
        |> visit(Page5)
        |> click(link("Go to Page 6"))
        |> assert_page(Page6)

      # The shared layout's @channel_9 binding must persist across the navigation
      # before broadcasting.
      wait_for_subscription(session, @channel_9)

      session
      |> click(button("Broadcast"))
      |> assert_text(css("#received-shared"), "delivered")
    end

    # The command's reply lands after the navigation, and the self echo in it belongs to the
    # layout's subscription, which Page 25 re-declares, not to the page that was left.
    feature "shared layout subscription receives the sender's own late echo",
            %{session: session} do
      session
      |> visit(Page24)
      |> wait_for_own_subscription(@channel_24)
      |> click(button("Broadcast slowly"))
      |> click(link("Go to Page 25"))
      |> assert_page(Page25)
      |> assert_text(css("#received-echo"), "echoed")
    end

    # The session runs Chrome with the back/forward cache turned off, so Back loads a new document,
    # which restores the page's snapshot.
    @sessions [[capabilities: capabilities_without_back_forward_cache()]]
    feature "survive history back from an external page, in a new document", %{
      session: session
    } do
      session = visit(session, Page1)

      instance_id = current_instance_id(session)
      wait_for_connection(instance_id)
      wait_for_subscription(session, @channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered before leaving")

      session =
        session
        |> assert_text(css("#received"), "delivered before leaving")
        |> mark_document()
        |> visit("/external")
        |> assert_text("External Page")

      # Leaving the page closes its stream, so what follows shows the stream reopened on
      # the way back, not one that stayed open all along.
      wait_for_no_connection(instance_id, 5_000)

      session =
        session
        |> go_back()
        |> assert_page(Page1)
        |> wait_for_unmarked_document()
        |> assert_text(css("#received"), "delivered before leaving")

      # The snapshot brings back the instance id the page had, so the stream reopens under it
      # instead of the id the new document came with.
      wait_for_connection(instance_id)
      wait_for_subscription(session, @channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after back navigation")

      assert_text(session, css("#received"), "delivered after back navigation")
    end

    feature "kept when a link is pressed but not clicked", %{session: session} do
      session
      |> visit(Page28)
      |> count_page_fetches()
      |> wait_for_own_subscription(@channel_30)
      |> press_link("Go to Page 29")
      |> release_off_link()

      Realtime.broadcast_action(@channel_30, :show, message: "delivered after the press")

      assert_text(session, css("#received"), "delivered after the press")
    end

    feature "of a page whose link is pressed but not clicked don't reach the page on screen",
            %{session: session} do
      session
      |> visit(Page28)
      |> count_page_fetches()
      |> wait_for_own_subscription(@channel_30)
      |> press_link("Go to Page 29")
      |> release_off_link()

      Realtime.broadcast_action(@channel_32, :show, message: "for the next page")

      refute_text(session, css("#received"), "for the next page", wait_time: 1_000)

      # The refute above would also pass on a stream that delivers nothing.
      Realtime.broadcast_action(@channel_30, :show, message: "for the page on screen")

      assert_text(session, css("#received"), "for the page on screen")
    end

    # Page 29 subscribes to the channel too, so a press that switched the tab to its subscriptions
    # would leave the channel bound and have the command's unsubscribe refused.
    feature "dropped by a command that was running when a link was pressed but not clicked",
            %{session: session} do
      session
      |> visit(Page28)
      |> count_page_fetches()
      |> wait_for_own_subscription(@channel_31)
      |> click(button("Unsubscribe slowly"))
      |> press_link("Go to Page 29")
      |> assert_text(css("#result"), "none")
      |> release_off_link()
      |> assert_text(css("#result"), "unsubscribed")
      |> wait_for_no_subscription(@channel_31)

      Realtime.broadcast_action(@channel_31, :show, message: "blocked")

      refute_text(session, css("#received"), "blocked", wait_time: 1_000)
    end

    feature "switched when a prefetched page is shown", %{session: session} do
      session
      |> visit(Page28)
      |> count_page_fetches()
      |> wait_for_own_subscription(@channel_30)
      |> press_link("Go to Page 29")
      |> button_up(:left)
      |> assert_page(Page29)
      |> wait_for_own_subscription(@channel_32)
      |> wait_for_no_subscription(@channel_30)
      |> assert_script_result(@page_fetches_script, 1)

      Realtime.broadcast_action(@channel_32, :show, message: "for the new page")

      assert_text(session, css("#received"), "for the new page")

      Realtime.broadcast_action(@channel_30, :show, message: "for the left page")

      refute_text(session, css("#received"), "for the left page", wait_time: 1_000)
    end

    # The page's own subscription shows that the switch to its subscriptions is over, so one the
    # command added before the switch would be gone by then.
    feature "added by a command a prefetched page sends as it mounts", %{session: session} do
      session
      |> visit(Page28)
      |> count_page_fetches()
      |> wait_for_own_subscription(@channel_30)
      |> press_link("Go to Page 29")
      |> button_up(:left)
      |> assert_page(Page29)
      |> wait_for_own_subscription(@channel_32)
      |> wait_for_own_subscription(@channel_33)

      Realtime.broadcast_action(@channel_33, :show,
        message: "delivered on the added subscription"
      )

      assert_text(session, css("#received"), "delivered on the added subscription")
    end

    # Page 31 is slow to answer, so its request, sent first, is handled after Page 32's. The server
    # switches the subscriptions before it answers, so once both requests are answered the late
    # switch is on its way.
    feature "stay the shown page's when the request of a page left meanwhile is handled late",
            %{session: session} do
      session
      |> visit(Page30)
      |> count_page_fetches()
      |> click(button("Put Page 31"))
      |> click(button("Put Page 32"))
      |> assert_page(Page32)
      |> wait_for_own_subscription(@channel_35)
      |> await_script_result(@page_fetches_script, 2)

      Realtime.broadcast_action(@channel_34, :show, message: "for the left page")

      refute_text(session, css("#received"), "for the left page", wait_time: 1_000)

      Realtime.broadcast_action(@channel_35, :show, message: "for the shown page")

      assert_text(session, css("#received"), "for the shown page")
    end

    # The same, but Page 32 is prefetched, so the newer switch is the one its mount asks for.
    feature "stay the shown prefetched page's when the request of a page left meanwhile is handled late",
            %{session: session} do
      session
      |> visit(Page30)
      |> count_page_fetches()
      |> click(button("Put Page 31"))
      |> press_link("Go to Page 32")
      |> button_up(:left)
      |> assert_page(Page32)
      |> wait_for_own_subscription(@channel_35)
      |> await_script_result(@subscriptions_posts_script, 1)
      |> await_script_result(@page_fetches_script, 2)

      Realtime.broadcast_action(@channel_34, :show, message: "for the left page")

      refute_text(session, css("#received"), "for the left page", wait_time: 1_000)

      Realtime.broadcast_action(@channel_35, :show, message: "for the shown page")

      assert_text(session, css("#received"), "for the shown page")
    end

    # Clicks made by a script have no press before them, so nothing is prefetched and each link's page
    # is fetched by its click. The second click on Page 31's link sends no request of its own, so the
    # page's request is older than Page 32's.
    feature "are the shown page's when a click went back to it while its request was under way",
            %{session: session} do
      session
      |> visit(Page30)
      |> execute_script("""
      const page31Link = document.querySelector("a[href='/realtime/31']");
      const page32Link = document.querySelector("a[href='/realtime/32']");

      page31Link.click();
      page32Link.click();
      page31Link.click();
      """)
      |> assert_page(Page31)
      |> wait_for_own_subscription(@channel_34)

      Realtime.broadcast_action(@channel_35, :show, message: "for the left page")

      refute_text(session, css("#received"), "for the left page", wait_time: 1_000)

      Realtime.broadcast_action(@channel_34, :show, message: "for the shown page")

      assert_text(session, css("#received"), "for the shown page")
    end

    # The page's own subscription shows that the switch to its subscriptions is over.
    feature "include one made from outside a handler while the page's request was under way",
            %{session: session} do
      session = visit(session, Page30)

      session
      |> current_instance_id()
      |> wait_for_connection()

      session
      |> click(button("Put Page 35"))
      |> assert_page(Page35)
      |> wait_for_own_subscription(@channel_37)

      Realtime.broadcast_action(@channel_40, :show, message: "for the subscribed tab")

      assert_text(session, css("#received"), "for the subscribed tab")
    end

    feature "include one made from outside a handler while a page that redirects was asked for",
            %{session: session} do
      session = visit(session, Page30)

      session
      |> current_instance_id()
      |> wait_for_connection()

      session
      |> click(button("Put Page 34"))
      |> assert_page(Page32)
      |> wait_for_own_subscription(@channel_35)

      Realtime.broadcast_action(@channel_38, :show, message: "for the subscribed tab")

      assert_text(session, css("#received"), "for the subscribed tab")
    end

    # The first broadcast shows that the browser has heard of the subscription before it leaves.
    feature "don't include one made from outside a handler before the navigation",
            %{session: session} do
      session = visit(session, Page30)
      instance_id = current_instance_id(session)

      wait_for_connection(instance_id)
      Realtime.subscribe({:instance, instance_id}, @channel_39, "page")
      wait_for_own_subscription(session, @channel_39)

      Realtime.broadcast_action(@channel_39, :show, message: "for the left page")

      session
      |> assert_text(css("#received"), "for the left page")
      |> click(button("Put Page 32"))
      |> assert_page(Page32)
      |> wait_for_own_subscription(@channel_35)

      Realtime.broadcast_action(@channel_39, :show, message: "for the left page")

      refute_text(session, css("#received"), "for the left page", wait_time: 1_000)

      Realtime.broadcast_action(@channel_35, :show, message: "for the shown page")

      assert_text(session, css("#received"), "for the shown page")
    end

    # Page 36 subscribes to both channels and is then slow to answer, so the removal lands while its
    # request runs. The subscription to the other channel shows that the switch to the page's
    # subscriptions is over.
    feature "don't include one removed with unsubscribe_all while the page's request was under way",
            %{session: session} do
      PubSub.subscribe(Hologram.PubSub, "page_36")

      session = visit(session, Page30)
      instance_id = current_instance_id(session)

      wait_for_connection(instance_id)
      click(session, button("Put Page 36"))

      assert_receive {:page_36_subscribed, ^instance_id, request_pid}, 5_000
      Realtime.unsubscribe_all({:instance, instance_id}, @channel_41)
      send(request_pid, :continue_page_36)

      session
      |> assert_page(Page36)
      |> wait_for_own_subscription(@channel_42)

      Realtime.broadcast_action(@channel_41, :show, message: "for the removed subscription")
      Realtime.broadcast_action(@channel_42, :show, message: "for the kept subscription")

      # The page keeps every message, and the first one would have come before the second.
      session
      |> assert_text(css("#received"), "for the kept subscription")
      |> refute_text(css("#received"), "for the removed subscription")
    end

    feature "don't include one removed with unsubscribe while the page's request was under way",
            %{session: session} do
      PubSub.subscribe(Hologram.PubSub, "page_36")

      session = visit(session, Page30)
      instance_id = current_instance_id(session)

      wait_for_connection(instance_id)
      click(session, button("Put Page 36"))

      assert_receive {:page_36_subscribed, ^instance_id, request_pid}, 5_000
      Realtime.unsubscribe({:instance, instance_id}, @channel_41, "page")
      send(request_pid, :continue_page_36)

      session
      |> assert_page(Page36)
      |> wait_for_own_subscription(@channel_42)

      Realtime.broadcast_action(@channel_41, :show, message: "for the removed subscription")
      Realtime.broadcast_action(@channel_42, :show, message: "for the kept subscription")

      # The page keeps every message, and the first one would have come before the second.
      session
      |> assert_text(css("#received"), "for the kept subscription")
      |> refute_text(css("#received"), "for the removed subscription")
    end

    feature "include one the page makes after a removal that came before its request",
            %{session: session} do
      PubSub.subscribe(Hologram.PubSub, "page_36")

      session = visit(session, Page30)
      instance_id = current_instance_id(session)

      wait_for_connection(instance_id)
      Realtime.unsubscribe_all({:instance, instance_id}, @channel_41)
      click(session, button("Put Page 36"))

      assert_receive {:page_36_subscribed, ^instance_id, request_pid}, 5_000
      send(request_pid, :continue_page_36)

      session
      |> assert_page(Page36)
      |> wait_for_own_subscription(@channel_41)

      Realtime.broadcast_action(@channel_41, :show, message: "for the shown page")

      assert_text(session, css("#received"), "for the shown page")
    end
  end

  # The tab hears of a removal only after it has subscribed again. A command's own broadcast reaches
  # the tab only when the tab holds a receipt for the subscription. The broadcast from the test comes
  # over the stream, so once it shows, the stream has sent every event the new subscription causes.
  describe "late removal messages" do
    feature "a late removal doesn't end a subscription a command made again", %{session: session} do
      session =
        session
        |> visit_and_unsubscribe_with_held_drop()
        |> click(button("Resubscribe"))
        |> assert_text(css("#resubscribed"), "true")
        |> wait_for_own_subscription(@channel_46)

      Realtime.broadcast_action(@channel_46, :show, message: "from the test")

      session
      |> assert_text(css("#received"), "from the test")
      |> release_receipt_events()
      |> click(button("Broadcast"))
      |> assert_text(css("#received"), "from the tab's own command")
    end

    feature "a late removal doesn't end a subscription the page the tab moved to made again",
            %{session: session} do
      session = visit_and_unsubscribe_with_held_drop(session)
      instance_id = current_instance_id(session)

      session =
        session
        |> click(link("Go to Page 41"))
        |> assert_page(Page41)
        |> wait_for_own_subscription(@channel_46)

      # The same instance id proves that no new document was loaded, so the stream is the same too.
      assert current_instance_id(session) == instance_id

      Realtime.broadcast_action(@channel_46, :show, message: "from the test")

      session
      |> assert_text(css("#received"), "from the test")
      |> release_receipt_events()
      |> click(button("Broadcast"))
      |> assert_text(css("#received"), "from the tab's own command")
    end
  end

  # Page 26 sends a slow command, the tab moves to Page 27 while it runs, and its reply lands
  # there. Both pages share a layout whose #landed shows that the late reply has landed.
  describe "late command replies" do
    feature "a late subscription doesn't bind the page the tab moved to", %{session: session} do
      session
      |> visit(Page26)
      |> wait_for_own_subscription(@channel_26)
      |> click(button("Subscribe slowly"))
      |> click(link("Go to Page 27"))
      |> assert_page(Page27)
      |> assert_text(css("#landed"), "landed")

      Realtime.broadcast_action(@channel_27, :show_put, message: "delivered")

      refute_text(session, css("#received-put"), "delivered", wait_time: 1_000)
    end

    feature "a late unsubscribe doesn't drop a subscription the page the tab moved to declares",
            %{session: session} do
      session
      |> visit(Page26)
      |> wait_for_own_subscription(@channel_26)
      |> wait_for_own_subscription(@channel_28)
      |> click(button("Unsubscribe slowly"))
      |> click(link("Go to Page 27"))
      |> assert_page(Page27)
      |> assert_text(css("#landed"), "landed")

      Realtime.broadcast_action(@channel_28, :show_delete, message: "delivered")

      assert_text(session, css("#received-delete"), "delivered")
    end

    feature "a late self echo doesn't reach a component of the page the tab moved to that isn't subscribed",
            %{session: session} do
      session
      |> visit(Page26)
      |> wait_for_own_subscription(@channel_26)
      |> click(button("Broadcast slowly"))
      |> click(link("Go to Page 27"))
      |> assert_page(Page27)
      |> assert_text(css("#landed"), "landed")
      |> refute_text(css("#page-echo"), "echoed", wait_time: 1_000)
    end

    feature "a late subscription doesn't let the page the tab moved to echo its own broadcast",
            %{session: session} do
      session
      |> visit(Page26)
      |> wait_for_own_subscription(@channel_26)
      |> click(button("Subscribe slowly"))
      |> click(link("Go to Page 27"))
      |> assert_page(Page27)
      |> assert_text(css("#landed"), "landed")
      |> click(button("Broadcast"))
      |> assert_text(css("#landed"), "sent")
      |> refute_text(css("#received-put"), "echoed", wait_time: 1_000)
    end
  end

  describe "subscriptions across reconnect" do
    # Over HTTP/1.1 the kill closes the socket and the browser reconnects at once. Over HTTP/2
    # on Bandit the browser learns nothing, and only the client's heartbeat watchdog brings
    # the reconnect, two intervals after the last heartbeat. 1 s keeps that inside the wait
    # budget: anything above the heartbeat's local delivery jitter (milliseconds) and well
    # below the 30 s wait behaves the same.
    feature "restored after SSE reconnect with stored receipts", %{session: session} do
      session =
        session
        |> simulate_fast_sse_heartbeat(1_000)
        |> visit(Page1)

      simulate_sse_disconnect(current_instance_id(session))

      session =
        session
        |> wait_for_no_subscription(@channel_1)
        |> wait_for_subscription(@channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after reconnect")

      assert_text(session, css("#received"), "delivered after reconnect")
    end

    feature "unsubscribe_all on an offline client takes effect on reconnect", %{
      session: session
    } do
      # Page2 subscribes to both @channel_1 and @channel_2 in init/3. We tombstone
      # only @channel_1 while the SSE is dead and assert that on reconnect the
      # @channel_1 receipt is rejected (no binding restored) while the @channel_2
      # receipt validates normally.
      session =
        session
        |> simulate_fast_sse_heartbeat(1_000)
        |> visit(Page2)

      instance_id = current_instance_id(session)
      simulate_sse_disconnect(instance_id)

      # Wait for the registry GC so the subsequent wait_for_subscription/2 below
      # doesn't match the stale pre-kill entry (which still carries both
      # bindings) and return before the JS-driven reconnect has even started.
      # The tombstone write itself doesn't need the GC - it just needs to land
      # before the reconnect POSTs the handshake (~250ms backoff is ample).
      session = wait_for_no_subscription(session, @channel_1)
      Realtime.unsubscribe_all({:instance, instance_id}, @channel_1)

      # On reconnect only the @channel_2 binding restores in the new entry; the
      # tombstoned @channel_1 receipt is rejected at handshake verification.
      session = wait_for_subscription(session, @channel_2)

      Realtime.broadcast_action(@channel_1, :show_1, message: "blocked")
      Realtime.broadcast_action(@channel_2, :show_2, message: "delivered")

      session
      |> refute_text(css("#received-1"), "blocked", wait_time: 1_000)
      |> assert_text(css("#received-2"), "delivered")
    end

    feature "removal the tab's server missed holds once the receipts are refreshed", %{
      session: session
    } do
      session =
        session
        |> simulate_fast_sse_heartbeat(1_000)
        |> visit(Page2)
        |> wait_for_own_subscription(@channel_1)
        |> wait_for_own_subscription(@channel_2)

      instance_id = current_instance_id(session)
      session_id = current_session_id(session)

      # The tombstones alone are what a removal leaves on a server that missed its message. They're
      # 1 ms old, so that the subscribe below can't share their millisecond. The one of @channel_2
      # is the session's, since a subscribe for the instance purges the instance's own.
      removed_at = System.system_time(:millisecond) - 1

      {{:instance, instance_id}, @channel_1}
      |> Tombstone.key()
      |> Tombstone.insert(removed_at)

      {{:session, session_id}, @channel_2}
      |> Tombstone.key()
      |> Tombstone.insert(removed_at)

      # Reaches the stream before the refresh does, since both come from this process.
      Realtime.subscribe({:instance, instance_id}, @channel_2, "page")

      instance_id
      |> await_live_sse_pid()
      |> send(:refresh_receipts)

      session = wait_for_no_subscription(session, @channel_1)

      simulate_sse_disconnect(instance_id)

      # The first wait is for the registry to forget the killed stream, so that the second one
      # can't match its entry.
      session =
        session
        |> wait_for_no_subscription(@channel_2)
        |> wait_for_own_subscription(@channel_2)

      # The same instance id proves the tab reconnected in place, with the receipts it holds.
      assert current_instance_id(session) == instance_id

      Realtime.broadcast_action(@channel_1, :show_1, message: "blocked")
      Realtime.broadcast_action(@channel_2, :show_2, message: "delivered")

      session
      |> assert_text(css("#received-2"), "delivered")
      |> refute_text(css("#received-1"), "blocked", wait_time: 1_000)
    end

    feature "reload fail-safe re-establishes the session when no receipt validates", %{
      session: session
    } do
      # Page1 subscribes to a single channel. Tombstoning that channel while the
      # SSE is dead leaves the client holding a receipt that no longer validates,
      # so the reconnect handshake returns no bindings at all. With receipts on
      # hand but none honored, the client gives up the in-place reconnect and does
      # a full page reload - re-mounting under a fresh instance id and
      # re-subscribing from scratch (contrast the offline unsubscribe_all case
      # above, where a surviving channel keeps the in-place reconnect alive).
      session =
        session
        |> simulate_fast_sse_heartbeat(1_000)
        |> visit(Page1)

      instance_id = current_instance_id(session)
      simulate_sse_disconnect(instance_id)

      session = wait_for_no_subscription(session, @channel_1)
      Realtime.unsubscribe_all({:instance, instance_id}, @channel_1)

      session = wait_for_subscription(session, @channel_1)

      # The fresh instance id proves the page reloaded rather than reconnecting in
      # place, and the channel re-subscribes cleanly so broadcasts dispatch again.
      assert current_instance_id(session) != instance_id

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after reload")

      assert_text(session, css("#received"), "delivered after reload")
    end
  end

  describe "subscriptions of a closed tab" do
    feature "forgotten on the server as soon as the tab closes", %{session: session} do
      session = visit(session, Page1)

      instance_id = current_instance_id(session)
      wait_for_connection(instance_id)

      # A second tab keeps the browser up, and over HTTP/2 the connection it shares with
      # this tab, so closing this tab ends only its own stream.
      [original_tab] = window_handles(session)
      execute_script(session, "window.open('/external', '_blank')")
      [other_tab] = window_handles(session) -- [original_tab]

      session
      |> focus_window(original_tab)
      |> close_window()
      |> focus_window(other_tab)

      # Without a way to notice the tab closing, only the stream's first heartbeat does,
      # 15 s after the stream attached. 5 s is policy: far above the milliseconds noticing
      # takes, far below that first heartbeat.
      wait_for_no_connection(instance_id, 5_000)
    end
  end

  describe "subscriptions of a left page" do
    # Chrome keeps the stream of a page left by a full page load open unless the page closes
    # it. Over HTTP/1.1 six such streams use up the connections it allows per origin, over
    # HTTP/2 they pile up on the server.
    feature "forgotten on the server as soon as the page is left by a full page load", %{
      session: session
    } do
      session = visit(session, Page1)

      instance_id = current_instance_id(session)
      wait_for_connection(instance_id)

      session
      |> visit("/external")
      |> assert_text("External Page")

      # 5 s is policy: far above the milliseconds closing the stream takes. A stream the
      # page left open stays registered for good, since heartbeat writes to it keep succeeding.
      wait_for_no_connection(instance_id, 5_000)
    end
  end

  describe "subscriptions across identity changes" do
    feature "logout drops user-authorized subscriptions in place", %{session: session} do
      # Page9 subscribes to @channel_1 while logged in, so the binding is
      # authorized under that user. Logging out (server.user_id -> nil in the
      # command handler) makes the SSE process drop that binding in place via the
      # identity-change announce - no full page reload.
      session = visit(session, Page9)

      # Gate on the subscription before the first broadcast.
      session = wait_for_subscription(session, @channel_1)

      instance_id = current_instance_id(session)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered while authed")
      session = assert_text(session, css("#received"), "delivered while authed")

      session =
        session
        |> click(button("Log out"))
        |> wait_for_no_subscription(@channel_1)

      # Same instance id confirms no full page reload happened.
      assert current_instance_id(session) == instance_id

      # The dropped binding means this broadcast must never reach the client.
      # Give it time to (not) arrive before refuting that it ever showed up.
      Realtime.broadcast_action(@channel_1, :show, message: "blocked after logout")

      refute_text(session, css("#received"), "blocked after logout", wait_time: 1_000)
    end

    @sessions 2
    feature "logout drops user-authorized subscriptions across tabs in the session", %{
      sessions: [tab_a, tab_b]
    } do
      # Tab A establishes the session (logged in as user 1, subscribed to
      # @channel_1 under that user).
      tab_a = visit(tab_a, Page9)

      # Tab B joins the SAME session by reusing tab A's signed session cookie, so
      # both SSE connections sit under one session_id and share its announce
      # topic. Wallaby sessions otherwise have isolated cookie jars; a cookie can
      # only be set once the browser is on the domain, hence the priming visit.
      %{"value" => session_cookie} =
        tab_a
        |> cookies()
        |> Enum.find(&(&1["name"] == "phoenix_session"))

      tab_b =
        tab_b
        |> visit("/external")
        |> set_cookie("phoenix_session", session_cookie)
        |> visit(Page9)

      # Both tabs must be subscribed before the first broadcast.
      wait_for_subscription(tab_b, @channel_1, 2)

      # Both tabs are subscribed, so the broadcast reaches both.
      Realtime.broadcast_action(@channel_1, :show, message: "delivered while authed")
      tab_a = assert_text(tab_a, css("#received"), "delivered while authed")
      tab_b = assert_text(tab_b, css("#received"), "delivered while authed")

      # Tab A logs out. The identity-change announce on the shared session topic
      # reaches both SSE processes, dropping the user-1 binding on each.
      tab_a = click(tab_a, button("Log out"))
      wait_for_no_subscription(tab_a, @channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "blocked after logout")

      # Both tabs converge: the post-logout broadcast dispatches on neither, and
      # neither reloaded (each still shows its pre-logout value, not "none").
      refute_text(tab_a, css("#received"), "blocked after logout", wait_time: 1_000)
      assert_text(tab_a, css("#received"), "delivered while authed")
      refute_text(tab_b, css("#received"), "blocked after logout")
      assert_text(tab_b, css("#received"), "delivered while authed")
    end

    @sessions 2
    feature "logout via terminal middleware drops user-authorized subscriptions across the session",
            %{sessions: [tab_a, tab_b]} do
      # Tab A establishes the session logged in as user 1, subscribed to
      # @channel_1 under that user. Tab B joins the SAME session, so both SSE
      # connections share the session announce topic.
      tab_a = visit(tab_a, Page9)
      tab_b = visit_as_sibling(tab_b, tab_a, Page9)

      # Both tabs must be subscribed before the logout.
      wait_for_subscription(tab_b, @channel_1, 2)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered while authed")
      tab_b = assert_text(tab_b, css("#received"), "delivered while authed")

      # Tab A navigates to a page whose middleware logs out (user_id -> nil) and
      # redirects to the sign-in page. The terminal (redirect) path still
      # announces the identity change on the shared session topic, so tab B's
      # still-live connection drops its user-1 binding even though the command
      # never ran.
      tab_a
      |> visit(Router.Helpers.page_path(Page20))
      |> assert_text("Please sign in")

      wait_for_no_subscription(tab_b, @channel_1)

      # The dropped binding means the post-logout broadcast never reaches tab B,
      # and tab B did not reload (it still shows its pre-logout value, not "none").
      Realtime.broadcast_action(@channel_1, :show, message: "blocked after logout")

      refute_text(tab_b, css("#received"), "blocked after logout", wait_time: 1_000)
      assert_text(tab_b, css("#received"), "delivered while authed")
    end

    @sessions 2
    feature "re-auth via terminal middleware moves the session's connections to the new user identity",
            %{sessions: [tab_a, tab_b]} do
      # Tab A is the stationary connection under test; both tabs share a session
      # logged in as user 1, subscribed to @channel_1 under that user.
      tab_a = visit(tab_a, Page9)
      tab_b = visit_as_sibling(tab_b, tab_a, Page9)

      wait_for_subscription(tab_b, @channel_1, 2)

      # Tab B navigates to a page whose middleware re-authenticates as user 2 and
      # redirects out of the app, so its connection goes away and tab A is left as
      # the session's lone connection. The terminal (redirect) path announces the
      # identity change on the shared session topic, moving stationary tab A to
      # user 2 (and dropping its user-1 binding on the way).
      tab_b =
        tab_b
        |> visit(Router.Helpers.page_path(Page21))
        |> assert_text("External Page")

      # A browser's tabs share the cookie the re-auth set, but Wallaby's don't, so it's carried
      # over. Tab A checks the identity the change names against its cookie before following it.
      share_session_cookie(tab_a, tab_b)

      # Tab A drops its user-1 binding (tab B's connection is gone too), leaving it
      # the lone connection. Gate on the identity update landing before granting a
      # user-2 sub - the SSE drops the old binding before recording the new user,
      # so the drop alone does not guarantee the identity has flipped yet.
      wait_for_no_subscription(tab_a, @channel_1)
      wait_for_user_id(tab_a, 2)

      # A user-2-scoped grant on a fresh channel reaches tab A only because its
      # identity moved to user 2, and the broadcast is then delivered to it.
      Realtime.subscribe({:user, 2}, @channel_2, "page")
      tab_a = wait_for_subscription(tab_a, @channel_2)

      Realtime.broadcast_action(@channel_2, :show, message: "delivered to user 2")

      assert_text(tab_a, css("#received"), "delivered to user 2")
    end

    feature "anonymous subscription survives login and logout", %{session: session} do
      # Page10 subscribes while anonymous, so the binding is authorized under no
      # user. By the elevation rule such a binding is never dropped on an identity
      # change, so it stays live across a login and a later logout. Each broadcast
      # is gated behind wait_for_user_id so it fires only after the identity change
      # has propagated - otherwise it would race ahead and not exercise survival.
      session = visit(session, Page10)

      # Gate on the subscription before the first broadcast.
      session = wait_for_subscription(session, @channel_1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered while anonymous")
      session = assert_text(session, css("#received"), "delivered while anonymous")

      session =
        session
        |> click(button("Log in"))
        |> wait_for_user_id(1)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after login")
      session = assert_text(session, css("#received"), "delivered after login")

      session =
        session
        |> click(button("Log out"))
        |> wait_for_user_id(nil)

      Realtime.broadcast_action(@channel_1, :show, message: "delivered after logout")
      assert_text(session, css("#received"), "delivered after logout")
    end

    # Page 38 subscribes to both channels while anonymous. Only the first one is subscribed again after
    # the login, so the second one shows that a subscription nobody made again stays.
    feature "anonymous subscription a command makes again after login ends at the logout", %{
      session: session
    } do
      session =
        session
        |> visit_with_slow_reconnects(Page38, @channel_44)
        |> log_in_and_await_reconnect()
        |> click(button("Resubscribe"))
        |> assert_text(css("#resubscribed"), "true")

      instance_id = current_instance_id(session)

      Realtime.broadcast_action(@channel_43, :show_43, message: "delivered after login")

      session =
        session
        |> assert_text(css("#received-43"), "delivered after login")
        |> log_out_and_await_reconnect()
        |> wait_for_no_subscription(@channel_43)
        |> wait_for_own_subscription(@channel_44)

      # Same instance id confirms no full page reload happened.
      assert current_instance_id(session) == instance_id

      Realtime.broadcast_action(@channel_43, :show_43, message: "blocked after logout")
      Realtime.broadcast_action(@channel_44, :show_44, message: "delivered after logout")

      session
      |> assert_text(css("#received-44"), "delivered after logout")
      |> refute_text(css("#received-43"), "blocked after logout", wait_time: 1_000)
    end

    feature "anonymous subscription made again from outside a handler after login ends at the logout",
            %{session: session} do
      session =
        session
        |> visit_with_slow_reconnects(Page38, @channel_44)
        |> log_in_and_await_reconnect()

      instance_id = current_instance_id(session)

      # The stream handles the subscribe before the broadcast, since both come from this process.
      Realtime.subscribe({:instance, instance_id}, @channel_43, "page")
      Realtime.broadcast_action(@channel_43, :show_43, message: "delivered after login")

      session =
        session
        |> assert_text(css("#received-43"), "delivered after login")
        |> log_out_and_await_reconnect()
        |> wait_for_no_subscription(@channel_43)
        |> wait_for_own_subscription(@channel_44)

      # Same instance id confirms no full page reload happened.
      assert current_instance_id(session) == instance_id

      Realtime.broadcast_action(@channel_43, :show_43, message: "blocked after logout")
      Realtime.broadcast_action(@channel_44, :show_44, message: "delivered after logout")

      session
      |> assert_text(css("#received-44"), "delivered after logout")
      |> refute_text(css("#received-43"), "blocked after logout", wait_time: 1_000)
    end

    feature "anonymous subscription made again after login doesn't come back with a reconnect after the logout",
            %{session: session} do
      session =
        session
        |> simulate_fast_sse_heartbeat(1_000)
        |> visit_with_slow_reconnects(Page38, @channel_44)
        |> log_in_and_await_reconnect()
        |> click(button("Resubscribe"))
        |> assert_text(css("#resubscribed"), "true")
        |> log_out_and_await_reconnect()

      instance_id = current_instance_id(session)
      simulate_sse_disconnect(instance_id)

      # The first wait is for the registry to forget the killed stream, so that the second one
      # can't match its entry.
      session =
        session
        |> wait_for_no_subscription(@channel_44)
        |> wait_for_own_subscription(@channel_44)

      # The same instance id proves the tab reconnected in place, with the receipts it holds.
      assert current_instance_id(session) == instance_id

      Realtime.broadcast_action(@channel_43, :show_43, message: "blocked after reconnect")
      Realtime.broadcast_action(@channel_44, :show_44, message: "delivered after reconnect")

      session
      |> assert_text(css("#received-44"), "delivered after reconnect")
      |> refute_text(css("#received-43"), "blocked after reconnect", wait_time: 1_000)
    end

    # A login and a logout each make the tab open a new stream. These tests hold that stream from
    # attaching for a second and broadcast meanwhile. They wait on the client's own state, since
    # the registry shows the new user only around the time the new stream attaches.
    feature "broadcast sent during a login is delivered once", %{session: session} do
      session
      |> visit_with_slow_reconnects(Page37, @channel_41)
      |> click(button("Log in"))
      |> await_script(@stream_closed_script)

      Realtime.broadcast_action(@channel_41, :count, message: "during")

      session
      |> await_script(@stream_open_script)
      |> assert_text(css("#counts"), "[during: 1]")

      # A second copy of the first broadcast would have come before this one.
      Realtime.broadcast_action(@channel_41, :count, message: "later")

      session
      |> assert_text(css("#counts"), "[later: 1]")
      |> assert_text(css("#counts"), "[during: 1]")
    end

    feature "broadcast sent during a logout is delivered once", %{session: session} do
      session
      |> visit_with_slow_reconnects(Page37, @channel_41)
      |> log_in_and_await_reconnect()
      |> click(button("Log out"))
      |> await_script(@stream_closed_script)

      Realtime.broadcast_action(@channel_41, :count, message: "during")

      session
      |> await_script(@stream_open_script)
      |> assert_text(css("#counts"), "[during: 1]")

      # A second copy of the first broadcast would have come before this one.
      Realtime.broadcast_action(@channel_41, :count, message: "later")

      session
      |> assert_text(css("#counts"), "[later: 1]")
      |> assert_text(css("#counts"), "[during: 1]")
    end

    feature "broadcast sent during a logout isn't delivered on a user-authorized subscription",
            %{session: session} do
      session
      |> visit_with_slow_reconnects(Page37, @channel_41)
      |> log_in_and_await_reconnect()
      |> click(button("Subscribe"))
      |> wait_for_own_subscription(@channel_42)

      Realtime.broadcast_action(@channel_42, :count, message: "before")

      session
      |> assert_text(css("#counts"), "[before: 1]")
      |> click(button("Log out"))
      |> await_script(@stream_closed_script)

      Realtime.broadcast_action(@channel_42, :count, message: "during")

      await_script(session, @stream_open_script)

      # The page still gets broadcasts, so the earlier one would have shown by the time this does.
      Realtime.broadcast_action(@channel_41, :count, message: "later")

      session
      |> assert_text(css("#counts"), "[later: 1]")
      |> refute_text(css("#counts"), "during")
    end
  end

  describe "server struct fields at handler entry" do
    feature "broadcasts and subscriptions are empty at the start of a page's init/3", %{
      session: session
    } do
      session
      |> visit(Page14)
      |> assert_text(css("#broadcasts-page"), "[]")
      |> assert_text(css("#subscriptions-page"), "[]")
    end

    feature "broadcasts and subscriptions are empty at the start of a component's init/3", %{
      session: session
    } do
      session
      |> visit(Page16)
      |> assert_text(css("#broadcasts-component"), "[]")
      |> assert_text(css("#subscriptions-component"), "[]")
    end

    feature "broadcasts is empty and subscriptions holds the page's bindings at the start of a page's command/3",
            %{session: session} do
      session
      |> visit(Page15)
      # The init subscription must be registered before the command reads it.
      |> wait_for_subscription({:room, 15})
      |> click(button("Report"))
      |> assert_text(css("#broadcasts-page"), "[]")
      |> assert_text(css("#subscriptions-page"), ~s([{{:room, 15}, "page"}]))
    end

    feature "broadcasts is empty and subscriptions holds only the component's own bindings at the start of a component's command/3",
            %{session: session} do
      session
      |> visit(Page17)
      # Both the page's and the component's subscriptions must be registered before
      # the command, so a scoping regression would surface the page's binding too.
      |> wait_for_subscription({:room, 17})
      |> wait_for_subscription({:room, 18})
      |> click(button("Report"))
      |> assert_text(css("#broadcasts-component"), "[]")
      |> assert_text(css("#subscriptions-component"), ~s([{{:room, 18}, "component_5"}]))
    end
  end
end
