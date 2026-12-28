defmodule Hologram.RealtimeTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Realtime

  alias Hologram.Component.Action
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Realtime.RemovalNotes
  alias Hologram.Realtime.SubscriptionRegistry
  alias Hologram.Realtime.Tombstone
  alias Hologram.Server
  alias Hologram.Server.Broadcast

  setup do
    wait_for_process_cleanup(Hologram.PubSub)
    start_supervised!({Phoenix.PubSub, name: Hologram.PubSub})

    wait_for_process_cleanup(SubscriptionRegistry)
    start_supervised!(SubscriptionRegistry)

    wait_for_process_cleanup(Tombstone)
    start_supervised!(Tombstone)

    :ok
  end

  # Checks that the calls so far left no tombstone, no note and no message on the topics the test
  # process is subscribed to.
  defp assert_nothing_removed_or_sent do
    refute_receive _message, 50

    assert :ets.tab2list(Tombstone.ets_table_name()) == []
    assert RemovalNotes.get({:notifications, "c1"}) == %{}
  end

  # Runs the function in a process of the given instance.
  defp in_instance(instance, fun) do
    fn ->
      Instance.put_current(instance)
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  describe "broadcast_action/2,3" do
    test "broadcasts to the instance channel topic with keyword params" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      broadcast_action(channel, :append_message, text: "hi")

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    test "accepts params as a map" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      broadcast_action(channel, :append_message, %{text: "hi"})

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    test "broadcasts to the session channel topic" do
      session_id = subscribe_to_identity_channel(:session)
      channel = {:session, session_id}

      broadcast_action(channel, :append_message, text: "hi")

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    # The test process has no instance.
    test "broadcasts in a process that is refused the data layer" do
      start_supervised!(Store)
      Store.refuse_unowned()
      session_id = subscribe_to_identity_channel(:session)
      channel = {:session, session_id}

      broadcast_action(channel, :append_message, text: "hi")

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    test "broadcasts to the user channel topic" do
      user_id = subscribe_to_identity_channel(:user)
      channel = {:user, user_id}

      broadcast_action(channel, :show_toast, text: "hi")

      assert_receive {:broadcast_action, ^channel, :show_toast, %{text: "hi"},
                      [{:broadcast, _id}]}
    end

    test "supports the no-params arity" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      broadcast_action(channel, :reload_session)

      assert_receive {:broadcast_action, ^channel, :reload_session, %{}, [{:broadcast, _id}]}
    end

    test "gives each broadcast an id of its own" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      broadcast_action(channel, :ping_1)
      broadcast_action(channel, :ping_2)

      assert_receive {:broadcast_action, ^channel, :ping_1, %{}, [{:broadcast, id_1}]}
      assert_receive {:broadcast_action, ^channel, :ping_2, %{}, [{:broadcast, id_2}]}

      assert is_binary(id_1)
      assert is_binary(id_2)
      assert id_1 != id_2
    end

    test "raises ArgumentError when channel fails validation" do
      assert_raise ArgumentError, fn ->
        "not-a-valid-channel"
        |> wrap_term()
        |> broadcast_action(:ping)
      end
    end
  end

  describe "broadcast_action/2,3, in several instances" do
    setup do
      start_supervised!(Store)

      own = Instance.new("my_db_1")
      Instance.put_current(own)

      [own: own, other: Instance.new("my_db_2")]
    end

    test "reaches a subscriber of the same instance", %{own: own} do
      user_id = subscribe_to_identity_channel(:user)
      channel = {:user, user_id}

      in_instance(own, fn -> broadcast_action(channel, :ping) end)

      assert_receive {:broadcast_action, ^channel, :ping, %{}, [{:broadcast, _id}]}
    end

    test "doesn't reach another instance's subscriber on the same app channel", %{other: other} do
      Phoenix.PubSub.subscribe(Hologram.PubSub, channel_topic({:room, 42}))

      in_instance(other, fn -> broadcast_action({:room, 42}, :ping) end)

      refute_receive {:broadcast_action, _channel, :ping, _params, _excluded}
    end

    test "doesn't reach another instance's subscriber with the same user id", %{other: other} do
      Phoenix.PubSub.subscribe(Hologram.PubSub, identity_topic(:user, 7))

      in_instance(other, fn -> broadcast_action({:user, 7}, :ping) end)

      refute_receive {:broadcast_action, _channel, :ping, _params, _excluded}
    end

    test "doesn't reach another instance's subscriber from the default instance" do
      Phoenix.PubSub.subscribe(Hologram.PubSub, identity_topic(:user, 7))

      in_instance(Instance.default(), fn -> broadcast_action({:user, 7}, :ping) end)

      refute_receive {:broadcast_action, _channel, :ping, _params, _excluded}
    end
  end

  describe "broadcast_action_except/3,4" do
    # Tests here cover only what's unique to broadcast_action_except: the
    # single-tuple-vs-list dispatch. Channel kinds and params handling are
    # exercised in the broadcast_action describe block - both functions share
    # the same envelope construction via the private publish/4 helper.

    test "wraps a single identity tuple into a list in the envelope" do
      instance_id = subscribe_to_identity_channel(:instance)
      excluded_identity = {:user, "user-1"}

      broadcast_action_except(excluded_identity, {:instance, instance_id}, :ping)

      assert_receive {:broadcast_action, _channel, :ping, _params,
                      [{:broadcast, _id}, ^excluded_identity]}
    end

    test "keeps a list of excluded identities unchanged after the broadcast id" do
      instance_id = subscribe_to_identity_channel(:instance)
      excluded = [{:instance, "other"}, {:session, "session-1"}, {:user, "user-1"}]

      broadcast_action_except(excluded, {:instance, instance_id}, :ping, text: "hi")

      assert_receive {:broadcast_action, _channel, :ping, %{text: "hi"},
                      [{:broadcast, _id} | ^excluded]}
    end
  end

  describe "channel_topic/1" do
    test "encodes a bare-atom channel" do
      assert channel_topic(:notifications) == "hologram:channel:notifications"
    end

    test "encodes a 2-tuple application channel" do
      assert channel_topic({:room, 42}) == "hologram:channel:room:42"
    end

    test "encodes a 3+-tuple application channel" do
      assert channel_topic({:doc, "abc", "v2"}) == "hologram:channel:doc:abc:v2"
    end

    test "encodes an identity-shaped tuple consistently with identity_topic/2" do
      assert channel_topic({:instance, "abc"}) == identity_topic(:instance, "abc")
      assert channel_topic({:session, "s1"}) == identity_topic(:session, "s1")
      assert channel_topic({:user, 7}) == identity_topic(:user, 7)
    end

    test "starts with the instance's id for an instance that isn't the default one" do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert channel_topic(:notifications) == "#{instance.id}:hologram:channel:notifications"
      assert channel_topic({:room, 42}) == "#{instance.id}:hologram:channel:room:42"
      assert channel_topic({:user, 7}) == identity_topic(:user, 7)
    end
  end

  describe "flush_broadcasts/1" do
    test "is a no-op for an empty broadcasts list and returns the server unchanged" do
      server = %Server{broadcasts: []}

      assert flush_broadcasts(server) == server
    end

    test "fires queued broadcasts and clears the list" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{
            channel: channel,
            action_name: :append_message,
            params: %{text: "hi"}
          }
        ]
      }

      result = flush_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}, {:instance, ^instance_id}]}

      assert result.broadcasts == []
    end

    test "delivers multiple broadcasts in call order (reverse of the LIFO list)" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      # broadcasts is LIFO: head is the most recent put_broadcast call.
      # Two calls in order :first, :second produce entries in :second, :first order.
      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{channel: channel, action_name: :second, params: %{}},
          %Broadcast{channel: channel, action_name: :first, params: %{}}
        ]
      }

      flush_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :first, _params,
                      [{:broadcast, _id}, {:instance, ^instance_id}]}

      assert_receive {:broadcast_action, ^channel, :second, _params,
                      [{:broadcast, _id}, {:instance, ^instance_id}]}
    end

    test "auto-excludes the originator's instance via excluded_identities" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{channel: channel, action_name: :ping, params: %{}}
        ]
      }

      flush_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :ping, _params,
                      [{:broadcast, _id}, {:instance, ^instance_id}]}
    end

    test "merges dev-supplied except identities with the auto-excluded originator instance" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{
            channel: channel,
            action_name: :ping,
            params: %{},
            except: [{:session, "some-session-id"}]
          }
        ]
      }

      flush_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :ping, _params, [{:broadcast, _id} | excluded]}

      assert Enum.sort(excluded) ==
               Enum.sort([{:instance, instance_id}, {:session, "some-session-id"}])
    end

    test "dedupes auto-excluded originator instance when dev also excluded it explicitly" do
      instance_id = subscribe_to_identity_channel(:instance)
      originator = {:instance, instance_id}
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{
            channel: channel,
            action_name: :ping,
            params: %{},
            except: [originator]
          }
        ]
      }

      flush_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :ping, _params,
                      [{:broadcast, _id}, ^originator]}
    end

    test "fires a queued broadcast on an application channel" do
      topic = channel_topic({:room, 42})
      Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      server = %Server{
        instance_id: "test-instance",
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append_message,
            params: %{text: "hi"}
          }
        ]
      }

      flush_broadcasts(server)

      assert_receive {:broadcast_action, {:room, 42}, :append_message, %{text: "hi"},
                      [{:broadcast, _id}, {:instance, "test-instance"}]}
    end
  end

  describe "flush_terminal_broadcasts/1" do
    test "is a no-op for an empty broadcasts list and returns the server unchanged" do
      server = %Server{broadcasts: []}

      assert flush_terminal_broadcasts(server) == server
    end

    test "fires queued broadcasts and clears the list" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: "other-instance",
        broadcasts: [
          %Broadcast{
            channel: channel,
            action_name: :append_message,
            params: %{text: "hi"}
          }
        ]
      }

      result = flush_terminal_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :append_message, %{text: "hi"},
                      [{:broadcast, _id}]}

      assert result == %{server | broadcasts: []}
    end

    test "delivers multiple broadcasts in call order (reverse of the LIFO list)" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{channel: channel, action_name: :second, params: %{}},
          %Broadcast{channel: channel, action_name: :first, params: %{}}
        ]
      }

      flush_terminal_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, action_name_1, _params, [{:broadcast, _id}]}
      assert_receive {:broadcast_action, ^channel, action_name_2, _params, [{:broadcast, _id}]}

      assert [action_name_1, action_name_2] == [:first, :second]
    end

    test "does not exclude the originator's instance" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{channel: channel, action_name: :ping, params: %{}}
        ]
      }

      flush_terminal_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :ping, _params, [{:broadcast, _id}]}
    end

    test "keeps dev-supplied except identities, the originator's instance included" do
      instance_id = subscribe_to_identity_channel(:instance)
      channel = {:instance, instance_id}

      server = %Server{
        instance_id: instance_id,
        broadcasts: [
          %Broadcast{
            channel: channel,
            action_name: :ping,
            params: %{},
            except: [{:session, "some-session-id"}, {:instance, instance_id}]
          }
        ]
      }

      flush_terminal_broadcasts(server)

      assert_receive {:broadcast_action, ^channel, :ping, _params,
                      [
                        {:broadcast, _id},
                        {:session, "some-session-id"},
                        {:instance, ^instance_id}
                      ]}
    end
  end

  describe "get_self_echoes/2" do
    test "returns [] when broadcasts list is empty" do
      server = %Server{instance_id: "originator", broadcasts: []}

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "emits one Action per matching binding for a broadcast on a subscribed channel" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 42}, "msgs"}, {{:room, 42}, "sidebar"}],
        broadcasts: [
          %Broadcast{channel: {:room, 42}, action_name: :append, params: %{text: "hi"}}
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == [
               %Action{name: :append, params: %{text: "hi"}, target: "msgs"},
               %Action{name: :append, params: %{text: "hi"}, target: "sidebar"}
             ]
    end

    test "emits no Action when the broadcast's channel has no matching binding" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [],
        broadcasts: [
          %Broadcast{channel: {:room, 42}, action_name: :append, params: %{text: "hi"}}
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "emits no Action for an identity-channel broadcast without an explicit subscription" do
      # Identity channels are no longer auto-subscribed; without an explicit
      # put_subscription binding in server.subscriptions there is no self-echo.
      server = %Server{
        instance_id: "originator",
        session_id: "session-1",
        user_id: "user-1",
        subscriptions: [],
        broadcasts: [
          %Broadcast{channel: {:user, "user-1"}, action_name: :ping, params: %{}}
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "emits a self-echo when an identity channel was explicitly subscribed" do
      server = %Server{
        instance_id: "originator",
        session_id: "session-1",
        user_id: "user-1",
        subscriptions: [{{:user, "user-1"}, "layout"}],
        broadcasts: [
          %Broadcast{channel: {:user, "user-1"}, action_name: :ping, params: %{}}
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == [
               %Action{name: :ping, params: %{}, target: "layout"}
             ]
    end

    test "excludes a subscribed broadcast when except covers the originator instance" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append,
            params: %{text: "hi"},
            except: [{:instance, "originator"}]
          }
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "excludes a subscribed broadcast when except covers the originator session" do
      server = %Server{
        instance_id: "originator",
        session_id: "session-1",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append,
            params: %{text: "hi"},
            except: [{:session, "session-1"}]
          }
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "excludes a subscribed broadcast when except covers the originator user" do
      server = %Server{
        instance_id: "originator",
        session_id: "session-1",
        user_id: "user-1",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append,
            params: %{text: "hi"},
            except: [{:user, "user-1"}]
          }
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == []
    end

    test "includes a subscribed broadcast when except covers a non-originator identity only" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append,
            params: %{text: "hi"},
            except: [{:instance, "other-instance"}]
          }
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == [
               %Action{name: :append, params: %{text: "hi"}, target: "msgs"}
             ]
    end

    test "preserves call order across multiple self-echoed broadcasts" do
      # The broadcasts list is LIFO: head is the most recent call. get_self_echoes/2
      # walks it in reverse so the returned list matches call order.
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{channel: {:room, 42}, action_name: :second, params: %{}},
          %Broadcast{channel: {:room, 42}, action_name: :first, params: %{}}
        ]
      }

      assert get_self_echoes(server, server.subscriptions) == [
               %Action{name: :first, params: %{}, target: "msgs"},
               %Action{name: :second, params: %{}, target: "msgs"}
             ]
    end
  end

  describe "get_self_echoes_with_channels/2" do
    test "pairs each self-echo with its broadcast's channel, in call order" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 1}, "msgs"}, {{:room, 2}, "sidebar"}],
        broadcasts: [
          %Broadcast{channel: {:room, 2}, action_name: :second, params: %{}},
          %Broadcast{channel: {:room, 1}, action_name: :first, params: %{}}
        ]
      }

      assert get_self_echoes_with_channels(server, server.subscriptions) == [
               {{:room, 1}, %Action{name: :first, params: %{}, target: "msgs"}},
               {{:room, 2}, %Action{name: :second, params: %{}, target: "sidebar"}}
             ]
    end

    test "leaves out a broadcast whose except covers the originator" do
      server = %Server{
        instance_id: "originator",
        subscriptions: [{{:room, 42}, "msgs"}],
        broadcasts: [
          %Broadcast{
            channel: {:room, 42},
            action_name: :append,
            params: %{},
            except: [{:instance, "originator"}]
          }
        ]
      }

      assert get_self_echoes_with_channels(server, server.subscriptions) == []
    end
  end

  describe "identity_topic/2" do
    test "encodes the kind and the id" do
      assert identity_topic(:user, 7) == "hologram:channel:user:7"
    end

    test "starts with the instance's id for an instance that isn't the default one" do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert identity_topic(:user, 7) == "#{instance.id}:hologram:channel:user:7"
    end
  end

  describe "instance_announce_topic/1" do
    test "encodes the instance id" do
      assert instance_announce_topic("abc-uuid") == "hologram:announce:instance:abc-uuid"
    end

    test "is the same in every database instance" do
      start_supervised!(Store)
      own = Instance.new("my_db")
      Instance.put_current(own)

      assert instance_announce_topic("abc-uuid") == "hologram:announce:instance:abc-uuid"
    end
  end

  describe "maybe_announce_identity_change/3" do
    test "broadcasts on the pre session's announce topic when session_id changes" do
      pre_session_id = setup_session_announce_subscription()
      post_session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      pre = %Server{session_id: pre_session_id, user_id: 7}
      post = %Server{session_id: post_session_id, user_id: 7}

      maybe_announce_identity_change(pre, post, "1.tag")

      assert_receive {:identity_changed, ^post_session_id, 7, "1.tag"}
    end

    test "broadcasts on the pre session's announce topic when user_id changes" do
      session_id = setup_session_announce_subscription()
      pre = %Server{session_id: session_id, user_id: nil}
      post = %Server{session_id: session_id, user_id: 7}

      maybe_announce_identity_change(pre, post, "1.tag")

      assert_receive {:identity_changed, ^session_id, 7, "1.tag"}
    end

    test "broadcasts post identity when both session_id and user_id change" do
      pre_session_id = setup_session_announce_subscription()
      post_session_id = "test-session-#{:erlang.unique_integer([:positive])}"

      pre = %Server{session_id: pre_session_id, user_id: 7}
      post = %Server{session_id: post_session_id, user_id: 8}

      maybe_announce_identity_change(pre, post, "1.tag")

      assert_receive {:identity_changed, ^post_session_id, 8, "1.tag"}
    end

    test "emits no broadcast when nothing changed" do
      session_id = setup_session_announce_subscription()
      server = %Server{session_id: session_id, user_id: 7}

      maybe_announce_identity_change(server, server, "1.tag")

      refute_receive {:identity_changed, _session_id, _user_id, _tag}
    end

    test "emits no broadcast when pre.session_id is nil even if user_id changes" do
      setup_session_announce_subscription()

      pre = %Server{session_id: nil, user_id: nil}
      post = %Server{session_id: nil, user_id: 7}

      maybe_announce_identity_change(pre, post, "1.tag")

      refute_receive {:identity_changed, _session_id, _user_id, _tag}
    end
  end

  test "session_announce_topic/1" do
    assert session_announce_topic(42) == "hologram:announce:session:42"
  end

  describe "close_streams/1" do
    setup do
      start_supervised!(Store)

      :ok
    end

    test "tells the streams of the instance only" do
      instance = Instance.new("my_db")
      other = Instance.new("my_db")
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, streams_topic(instance))

      assert close_streams(other) == :ok
      refute_received {:close, _reason}

      assert close_streams(instance) == :ok
      assert_received {:close, :lease_ended}
    end
  end

  describe "streams_topic/1" do
    test "has the instance's id" do
      start_supervised!(Store)
      instance = Instance.new("my_db")

      assert streams_topic(instance) == "hologram:streams:#{instance.id}"
    end
  end

  describe "subscribe/3" do
    test "publishes the grant on the instance announce topic" do
      topic = instance_announce_topic("instance-1")
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      subscribe({:instance, "instance-1"}, :notifications, "c1")

      assert_receive {:add_subscription, :notifications, "c1"}
    end

    test "publishes the grant on the session announce topic" do
      topic = session_announce_topic("session-1")
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      subscribe({:session, "session-1"}, :notifications, "c1")

      assert_receive {:add_subscription, :notifications, "c1"}
    end

    test "publishes the grant on the user announce topic" do
      topic = user_announce_topic(7)
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      subscribe({:user, 7}, :notifications, "c1")

      assert_receive {:add_subscription, :notifications, "c1"}
    end

    test "publishes nothing on another identity's announce topic" do
      topic = user_announce_topic(999)
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, topic)

      subscribe({:user, 7}, :notifications, "c1")

      refute_receive {:add_subscription, _channel, _cid}
    end

    test "raises ArgumentError on an invalid channel" do
      assert_raise ArgumentError, fn ->
        subscribe({:user, 7}, "string-channel", "c1")
      end
    end

    test "is a no-op when the identity resolves to no live SSE process" do
      assert subscribe({:user, 999}, :notifications, "c1") == :ok

      refute_receive {:add_sub_receipts, _receipts}
      refute_receive {:sub, _channel}
    end

    test "a later-connecting target with the matched identity receives no binding from the no-op subscribe" do
      subscribe({:user, 999}, :notifications, "c1")

      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      SubscriptionRegistry.update_identity("instance-1", self(), "session-1", 999)

      assert SubscriptionRegistry.bindings_of("instance-1") == %{}
    end

    test "gossips both binding-level and channel-wide purges on the tombstone topic for connected targets" do
      :ok = SubscriptionRegistry.register_connection("instance-1", self())
      SubscriptionRegistry.update_identity("instance-1", self(), "session-1", 7)
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      subscribe({:user, 7}, :notifications, "c1")

      assert_receive {:purge, {{:user, 7}, :notifications, "c1"}, _binding_purged_at}
      assert_receive {:purge, {{:user, 7}, :notifications}, _channel_purged_at}
    end

    test "gossips both binding-level and channel-wide purges on the tombstone topic for offline targets" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      subscribe({:user, 999}, :notifications, "c1")

      assert_receive {:purge, {{:user, 999}, :notifications, "c1"}, _binding_purged_at}
      assert_receive {:purge, {{:user, 999}, :notifications}, _channel_purged_at}
    end

    test "tells apart users whose ids differ only in type" do
      for {id, other_id} <- [{7, "7"}, {"7", 7}] do
        own_topic = user_announce_topic(id)
        other_topic = user_announce_topic(other_id)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, other_topic)
        subscribe({:user, id}, :notifications, "c1")
        refute_receive {:add_subscription, _channel, _cid}, 50
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, other_topic)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, own_topic)
        subscribe({:user, id}, :notifications, "c1")
        assert_receive {:add_subscription, :notifications, "c1"}
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, own_topic)
      end
    end

    test "raises Hologram.MisuseError and does nothing on a user id no login can have" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic("7"))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      for user_id <- [:"7", ~c"7", <<255, 254>>] do
        assert_error Hologram.MisuseError,
                     "User ID must be a UTF-8 string or an integer, but received #{inspect(user_id)}",
                     fn -> subscribe({:user, user_id}, :notifications, "c1") end
      end

      assert_nothing_removed_or_sent()
    end

    test "does nothing for a nil user id" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(""))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      assert subscribe({:user, nil}, :notifications, "c1") == :ok

      assert_nothing_removed_or_sent()
    end

    test "raises ArgumentError on an invalid channel for a nil user id" do
      assert_raise ArgumentError, fn ->
        subscribe({:user, nil}, "string-channel", "c1")
      end
    end
  end

  describe "subscribe/3, after unsubscribe/3" do
    test "purges the tombstone that marks an instance's subscription as removed" do
      identity = {:instance, "instance-1"}
      revoked_key = Tombstone.revoked_key({identity, :notifications, "c1"})

      unsubscribe(identity, :notifications, "c1")
      assert :ets.member(Tombstone.ets_table_name(), revoked_key)

      subscribe(identity, :notifications, "c1")
      :sys.get_state(Tombstone)

      refute :ets.member(Tombstone.ets_table_name(), revoked_key)
    end
  end

  describe "subscribe/3, in several instances" do
    setup do
      start_supervised!(Store)

      own = Instance.new("my_db_1")
      Instance.put_current(own)

      [other: Instance.new("my_db_2")]
    end

    test "doesn't reach another instance's stream of the same user", %{other: other} do
      Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))

      in_instance(other, fn -> subscribe({:user, 7}, :notifications, "c1") end)

      refute_receive {:add_subscription, _channel, _cid}
    end

    test "purges the calling process's instance's tombstones only", %{other: other} do
      unsubscribe({:user, 7}, :notifications, "c1")
      unsubscribe_all({:user, 7}, :notifications)

      binding_key = Tombstone.key({{:user, 7}, :notifications, "c1"})
      channel_key = Tombstone.key({{:user, 7}, :notifications})

      in_instance(other, fn -> subscribe({:user, 7}, :notifications, "c1") end)
      :sys.get_state(Tombstone)

      assert [_tombstone] = :ets.lookup(Tombstone.ets_table_name(), binding_key)
      assert [_tombstone] = :ets.lookup(Tombstone.ets_table_name(), channel_key)

      subscribe({:user, 7}, :notifications, "c1")
      :sys.get_state(Tombstone)

      assert :ets.lookup(Tombstone.ets_table_name(), binding_key) == []
      assert :ets.lookup(Tombstone.ets_table_name(), channel_key) == []
    end
  end

  describe "unsubscribe/3" do
    test "writes a binding-level tombstone for the identity/channel/cid key" do
      identity = {:user, 7}

      unsubscribe(identity, :notifications, "c1")

      tombstone_key = {identity, :notifications, "c1"}

      assert [{^tombstone_key, _created_at}] =
               :ets.lookup(Tombstone.ets_table_name(), tombstone_key)
    end

    test "writes a second tombstone, with the same time, that marks an instance's subscription as removed" do
      binding_key = {{:instance, "i-1"}, :notifications, "c1"}
      revoked_key = Tombstone.revoked_key(binding_key)

      unsubscribe({:instance, "i-1"}, :notifications, "c1")

      table = Tombstone.ets_table_name()

      assert [{^binding_key, removed_at}] = :ets.lookup(table, binding_key)
      assert :ets.lookup(table, revoked_key) == [{revoked_key, removed_at}]
    end

    test "writes a single tombstone for a session and a user" do
      unsubscribe({:session, "s-1"}, :notifications, "c1")
      unsubscribe({:user, 7}, :notifications, "c1")

      keys =
        Tombstone.ets_table_name()
        |> :ets.tab2list()
        |> Enum.map(fn {key, _created_at} -> key end)

      assert Enum.sort(keys) == [
               {{:session, "s-1"}, :notifications, "c1"},
               {{:user, 7}, :notifications, "c1"}
             ]
    end

    test "notes the removal while a request runs" do
      sub_key = {:notifications, "c1"}

      unsubscribe({:user, 7}, :notifications, "c1")
      assert RemovalNotes.get(sub_key) == %{}

      RemovalNotes.start()
      unsubscribe({:user, 7}, :notifications, "c1")

      assert RemovalNotes.get(sub_key) == %{
               {{:user, 7}, :notifications, "c1"} => Tombstone.newest(sub_key, user: 7)
             }
    end

    test "broadcasts {:drop_sub_receipts, ...} on the instance announce topic for {:instance, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, instance_announce_topic("i-1"))

      unsubscribe({:instance, "i-1"}, :notifications, "c1")

      assert_receive {:drop_sub_receipts, [{:notifications, "c1"}]}
    end

    test "broadcasts {:drop_sub_receipts, ...} on the session announce topic for {:session, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, session_announce_topic("s-1"))

      unsubscribe({:session, "s-1"}, :notifications, "c1")

      assert_receive {:drop_sub_receipts, [{:notifications, "c1"}]}
    end

    test "broadcasts {:drop_sub_receipts, ...} on the user announce topic for {:user, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))

      unsubscribe({:user, 7}, :notifications, "c1")

      assert_receive {:drop_sub_receipts, [{:notifications, "c1"}]}
    end

    test "raises ArgumentError on an invalid channel" do
      assert_raise ArgumentError, fn ->
        unsubscribe({:user, 7}, "string-channel", "c1")
      end
    end

    test "tells apart users whose ids differ only in type" do
      for {id, other_id} <- [{7, "7"}, {"7", 7}] do
        own_topic = user_announce_topic(id)
        other_topic = user_announce_topic(other_id)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, other_topic)
        unsubscribe({:user, id}, :notifications, "c1")
        refute_receive {:drop_sub_receipts, _sub_keys}, 50
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, other_topic)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, own_topic)
        unsubscribe({:user, id}, :notifications, "c1")
        assert_receive {:drop_sub_receipts, [{:notifications, "c1"}]}
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, own_topic)
      end
    end

    test "raises Hologram.MisuseError and does nothing on a user id no login can have" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic("7"))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      for user_id <- [:"7", ~c"7", <<255, 254>>] do
        assert_error Hologram.MisuseError,
                     "User ID must be a UTF-8 string or an integer, but received #{inspect(user_id)}",
                     fn -> unsubscribe({:user, user_id}, :notifications, "c1") end
      end

      assert_nothing_removed_or_sent()
    end

    test "does nothing for a nil user id" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(""))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      assert unsubscribe({:user, nil}, :notifications, "c1") == :ok

      assert_nothing_removed_or_sent()
    end

    test "raises ArgumentError on an invalid channel for a nil user id" do
      assert_raise ArgumentError, fn ->
        unsubscribe({:user, nil}, "string-channel", "c1")
      end
    end
  end

  describe "unsubscribe/3 and unsubscribe_all/2, in several instances" do
    setup do
      start_supervised!(Store)

      own = Instance.new("my_db_1")
      Instance.put_current(own)

      [other: Instance.new("my_db_2")]
    end

    test "write tombstones for the calling process's instance only", %{other: other} do
      binding_key = {{:user, 7}, :notifications, "c1"}
      channel_key = {{:user, 7}, :notifications}

      unsubscribe({:user, 7}, :notifications, "c1")
      unsubscribe_all({:user, 7}, :notifications)

      table = Tombstone.ets_table_name()

      assert :ets.member(table, Tombstone.key(binding_key))
      assert :ets.member(table, Tombstone.key(channel_key))

      refute :ets.member(table, in_instance(other, fn -> Tombstone.key(binding_key) end))
      refute :ets.member(table, in_instance(other, fn -> Tombstone.key(channel_key) end))

      refute :ets.member(table, binding_key)
      refute :ets.member(table, channel_key)
    end

    test "don't reach another instance's stream of the same user", %{other: other} do
      Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))

      in_instance(other, fn ->
        unsubscribe({:user, 7}, :notifications, "c1")
        unsubscribe_all({:user, 7}, :notifications)
      end)

      refute_receive {:drop_sub_receipts, _sub_keys}
      refute_receive {:drop_channel, _channel}
    end
  end

  describe "unsubscribe_all/2" do
    test "writes a channel-wide tombstone for the identity/channel key" do
      identity = {:user, 7}

      unsubscribe_all(identity, :notifications)

      tombstone_key = {identity, :notifications}

      assert [{^tombstone_key, _created_at}] =
               :ets.lookup(Tombstone.ets_table_name(), tombstone_key)
    end

    test "broadcasts {:drop_channel, channel} on the instance announce topic for {:instance, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, instance_announce_topic("i-1"))

      unsubscribe_all({:instance, "i-1"}, :notifications)

      assert_receive {:drop_channel, :notifications}
    end

    test "broadcasts {:drop_channel, channel} on the session announce topic for {:session, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, session_announce_topic("s-1"))

      unsubscribe_all({:session, "s-1"}, :notifications)

      assert_receive {:drop_channel, :notifications}
    end

    test "broadcasts {:drop_channel, channel} on the user announce topic for {:user, _}" do
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))

      unsubscribe_all({:user, 7}, :notifications)

      assert_receive {:drop_channel, :notifications}
    end

    test "raises ArgumentError on an invalid channel" do
      assert_raise ArgumentError, fn ->
        unsubscribe_all({:user, 7}, "string-channel")
      end
    end

    test "tells apart users whose ids differ only in type" do
      for {id, other_id} <- [{7, "7"}, {"7", 7}] do
        own_topic = user_announce_topic(id)
        other_topic = user_announce_topic(other_id)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, other_topic)
        unsubscribe_all({:user, id}, :notifications)
        refute_receive {:drop_channel, _channel}, 50
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, other_topic)

        :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, own_topic)
        unsubscribe_all({:user, id}, :notifications)
        assert_receive {:drop_channel, :notifications}
        :ok = Phoenix.PubSub.unsubscribe(Hologram.PubSub, own_topic)
      end
    end

    test "raises Hologram.MisuseError and does nothing on a user id no login can have" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(7))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic("7"))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      for user_id <- [:"7", ~c"7", <<255, 254>>] do
        assert_error Hologram.MisuseError,
                     "User ID must be a UTF-8 string or an integer, but received #{inspect(user_id)}",
                     fn -> unsubscribe_all({:user, user_id}, :notifications) end
      end

      assert_nothing_removed_or_sent()
    end

    test "does nothing for a nil user id" do
      RemovalNotes.start()
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, user_announce_topic(""))
      :ok = Phoenix.PubSub.subscribe(Hologram.PubSub, Tombstone.gossip_topic())

      assert unsubscribe_all({:user, nil}, :notifications) == :ok

      assert_nothing_removed_or_sent()
    end

    test "raises ArgumentError on an invalid channel for a nil user id" do
      assert_raise ArgumentError, fn ->
        unsubscribe_all({:user, nil}, "string-channel")
      end
    end
  end

  describe "unsubscribe_all/2, during a request" do
    test "notes the removal" do
      sub_key = {:notifications, "c1"}

      RemovalNotes.start()
      unsubscribe_all({:user, 7}, :notifications)

      removed_at = Tombstone.newest(sub_key, user: 7)

      assert is_integer(removed_at)
      assert RemovalNotes.get(sub_key) == %{{{:user, 7}, :notifications} => removed_at}
    end
  end

  describe "user_announce_topic/1" do
    test "encodes the user id" do
      assert user_announce_topic(7) == "hologram:announce:user:7"
      assert user_announce_topic("abc") == "hologram:announce:user:abc"
    end

    test "gives a string that reads as an integer a topic of its own" do
      assert user_announce_topic("7") == "hologram:announce:user_text:7"
      assert user_announce_topic("-7") == "hologram:announce:user_text:-7"
    end

    test "keeps the plain topic for a string no integer is written as" do
      assert user_announce_topic("007") == "hologram:announce:user:007"
      assert user_announce_topic("+7") == "hologram:announce:user:+7"
      assert user_announce_topic("-0") == "hologram:announce:user:-0"
      assert user_announce_topic("7a") == "hologram:announce:user:7a"
    end

    test "starts with the instance's id for an instance that isn't the default one" do
      start_supervised!(Store)

      instance = Instance.new("my_db")
      Instance.put_current(instance)

      assert user_announce_topic(7) == "#{instance.id}:hologram:announce:user:7"
      assert user_announce_topic("7") == "#{instance.id}:hologram:announce:user_text:7"
    end
  end
end
