defmodule Hologram.Sync.FrameTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.Frame
  import Hologram.Test.Stubs
  import Mox

  alias Hologram.Auth
  alias Hologram.Entity
  alias Hologram.Entity.Metadata
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.WireData
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module3

  @cursor "g8uxAAAAZQ"

  @inverses %{
    "Hologram.Test.Fixtures.Entity.Module2" => %{c: ["MyApp.Post", "authors"]},
    "MyApp.Tag" => %{
      drafts: ["MyApp.Post", "draft_tags"],
      posts: ["MyApp.Post", "tags"]
    }
  }

  @sync_tokens_digest "ffeeddccbbaa99887766554433221100"

  use_module_stub :query_cache

  # A task may be deleted while its board holds no card by the user - read through the task's
  # board, so a task with no board has an empty set, answered without reading the database: yes for
  # a user, and no for a visitor, since the rule asks about the actor.
  defmodule VerdictBoard do
    use Hologram.Entity

    relationship :cards, [__MODULE__.Card], inverse: board

    allow :read

    defmodule Card do
      use Hologram.Entity

      relationship :author, Hologram.Test.Fixtures.Entity.Module14, optional: true
      relationship :board, Hologram.Sync.FrameTest.VerdictBoard, optional: true

      allow :read
    end
  end

  defmodule VerdictTask do
    use Hologram.Entity

    relationship :board, VerdictBoard, optional: true

    allow :read
    allow :delete, when: none(card <- board.cards, card.author_id == user_id())
  end

  defp envelope_data(envelope) do
    [_head, json] = String.split(envelope, "data: ", parts: 2)

    Jason.decode!(json)
  end

  defp delete_key do
    Policy.verdict_key(VerdictTask, :delete)
  end

  # A build with a page checking permissions on the client - the only kind whose rows carry
  # verdicts.
  defp check_permissions do
    stub_with(QueryCacheMock, QueryCacheStub)
    :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: true})

    on_exit(fn -> :persistent_term.erase(QueryCacheStub.persistent_term_key()) end)
  end

  # The running build's client digest, stood in its cache as one of a build with migration files,
  # which differs from the model's own digest.
  @client_digest "0123456789abcdef0123456789abcdef"

  defp stand_client_digest do
    on_exit(&History.reset_cache/0)

    :persistent_term.put({History, :client_digest, Model.digest()}, @client_digest)
  end

  describe "carried_inverses/1" do
    test "says what the inverses the rows state reverse, and no others" do
      rows = %{
        put_entity: %{
          "Hologram.Test.Fixtures.Entity.Module2" => [%{id: "id_1", c: "first"}],
          "Hologram.Test.Fixtures.Entity.Module30" => [
            %{id: "id_2", body: "a"},
            %{id: "id_3", body: "b", followers: []}
          ],
          "Hologram.Test.Fixtures.Entity.Module61" => [%{id: "id_4"}]
        }
      }

      assert carried_inverses(rows) == %{
               "Hologram.Test.Fixtures.Entity.Module30" => %{
                 followers: ["Hologram.Test.Fixtures.Entity.Module30", "follows"]
               }
             }
    end

    test "answers nothing for rows that state no inverse set" do
      rows = %{put_entity: %{"Hologram.Test.Fixtures.Entity.Module30" => [%{id: "id_1"}]}}

      assert carried_inverses(rows) == %{}
    end

    test "answers nothing for no rows, without reading the data model" do
      Model.hold()
      on_exit(&Model.release/0)

      assert carried_inverses(%{}) == %{}
      assert carried_inverses(nil) == %{}
    end
  end

  describe "deltas/4" do
    defp news(overrides) do
      Map.merge(%{appeared: [], edges: [], patched: [], unsynced: []}, overrides)
    end

    test "sends a patch with the verdicts that moved beside the values" do
      row = %{
        Module2.new(a: true, c: "after")
        | __meta__: %Metadata{revisions: %{a: 1, c: 5}}
      }

      assert [%{data: data, op: :patch_entity}] =
               deltas(news(%{patched: [{row, %{c: "after"}, %{"delete:abc" => false}}]}), nil)

      assert data == %{
               "$revisions": %{c: 5},
               "$verdicts": %{"delete:abc" => false},
               c: "after"
             }
    end

    test "names the rows a client may hold that no longer reach it by their digests" do
      id = Entity.generate_id()

      assert deltas(news(%{hidden: [{Module2, "q3Vx", [id]}]}), nil) == [
               unsync_hashed(Module2, "q3Vx", [id])
             ]
    end

    test "sends a patch naming no value for a row whose verdicts alone moved" do
      row = Module2.new(a: true, c: "after")

      assert deltas(news(%{patched: [{row, %{}, %{"delete:abc" => false}}]}), nil) == [
               %{
                 data: %{"$revisions": %{}, "$verdicts": %{"delete:abc" => false}},
                 id: row.id,
                 op: :patch_entity,
                 type: "Hologram.Test.Fixtures.Entity.Module2"
               }
             ]
    end

    test "sends a row that appeared with the user's verdicts" do
      check_permissions()

      row = VerdictTask.new()

      assert [%{data: %{"$verdicts": verdicts}, op: :put_entity}] =
               deltas(news(%{appeared: [row]}), Entity.generate_id())

      assert verdicts == %{delete_key() => true}
    end

    test "sends a row that appeared with the verdicts given for it" do
      check_permissions()

      row = VerdictTask.new()
      given = %{VerdictTask => %{row.id => %{delete_key() => false}}}

      assert [%{data: %{"$verdicts": verdicts}, op: :put_entity}] =
               deltas(news(%{appeared: [row]}), Entity.generate_id(), given)

      assert verdicts == %{delete_key() => false}
    end

    test "works out the verdicts of a row that appeared with none given for it" do
      check_permissions()

      row = VerdictTask.new()
      given = %{VerdictTask => %{Entity.generate_id() => %{delete_key() => false}}}

      assert [%{data: %{"$verdicts": verdicts}, op: :put_entity}] =
               deltas(news(%{appeared: [row]}), Entity.generate_id(), given)

      assert verdicts == %{delete_key() => true}
    end

    test "works out the verdicts of a row that appeared with some given for its id under another type" do
      check_permissions()

      row = VerdictTask.new()
      given = %{VerdictBoard => %{row.id => %{delete_key() => false}}}

      assert [%{data: %{"$verdicts": verdicts}, op: :put_entity}] =
               deltas(news(%{appeared: [row]}), Entity.generate_id(), given)

      assert verdicts == %{delete_key() => true}
    end

    test "sends a row that appeared whole" do
      row = Module2.new(a: true, c: "first")

      assert deltas(news(%{appeared: [row]}), nil) == [
               %{
                 data: WireData.row(row),
                 id: row.id,
                 op: :put_entity,
                 type: "Hologram.Test.Fixtures.Entity.Module2"
               }
             ]
    end

    test "sends a row that changed as the attributes that moved" do
      row = %{
        Module2.new(a: true, c: "after")
        | __meta__: %Metadata{revisions: %{a: 1, c: 5}}
      }

      assert deltas(news(%{patched: [{row, %{c: "after"}, nil}]}), nil) == [
               %{
                 data: %{:c => "after", :"$revisions" => %{c: 5}},
                 id: row.id,
                 op: :patch_entity,
                 type: "Hologram.Test.Fixtures.Entity.Module2"
               }
             ]
    end

    test "carries the revisions of the columns a patch names" do
      row = %{
        Module2.new(a: true, c: "after")
        | __meta__: %Metadata{revisions: %{a: 1, c: 5}}
      }

      assert [%{data: data}] = deltas(news(%{patched: [{row, %{a: true, c: "after"}, nil}]}), nil)
      assert data[:"$revisions"] == %{a: 1, c: 5}
    end

    # The log stopped dropping server-only values, so a change to one reaches the frame - it is
    # gone from the data, and the revisions are taken against the data so that a client is never
    # told a column it may not have has moved.
    test "leaves a server-only attribute out of a patch's revisions" do
      row = %{
        Module14.new(email: "user@test.com")
        | __meta__: %Metadata{revisions: %{email: 3, password_hash: 4}}
      }

      moved = %{email: "user@test.com", password_hash: "hashed_secret_v5"}

      assert [%{data: data}] = deltas(news(%{patched: [{row, moved, nil}]}), nil)
      assert data[:"$revisions"] == %{email: 3}
      refute Map.has_key?(data, :password_hash)
    end

    # Every update moves the stamp, so a patch carrying a value that must be written for the wire
    # is the common case - and a DateTime handed over raw is one JSON refuses outright.
    test "sends the changed values written the way the wire carries them" do
      row = Module2.new(a: true, c: "after")
      moved = %{c: "after", updated_at: ~U[2026-08-16 16:20:00.000000Z]}

      assert [%{data: data}] = deltas(news(%{patched: [{row, moved, nil}]}), nil)

      assert data == %{
               :c => "after",
               :updated_at => "2026-08-16T16:20:00.000000Z",
               :"$revisions" => %{}
             }
    end

    test "sends a row that left as its id, under the type it was held under" do
      id = Entity.generate_id()

      assert deltas(news(%{unsynced: [{id, Module2}]}), nil) == [
               %{id: id, op: :unsync_entity, type: "Hologram.Test.Fixtures.Entity.Module2"}
             ]
    end

    test "sends an edge as the pair it joined, under the type the edge itself names" do
      source_id = Entity.generate_id()
      target_id = Entity.generate_id()

      edge = %{
        entity_id: source_id,
        op: :put_relationship,
        relationship: "a",
        target_id: target_id,
        type: Module3
      }

      assert deltas(news(%{edges: [edge]}), nil) == [
               %{
                 data: %{relationship: "a", target_id: target_id},
                 id: source_id,
                 op: :put_relationship,
                 type: "Hologram.Test.Fixtures.Entity.Module3"
               }
             ]
    end

    test "sends an edge as the pair it parted" do
      edge = %{
        entity_id: Entity.generate_id(),
        op: :unsync_relationship,
        relationship: "a",
        target_id: Entity.generate_id(),
        type: Module2
      }

      assert [%{op: :unsync_relationship}] = deltas(news(%{edges: [edge]}), nil)
    end

    test "takes the type of an arrived row from the row itself" do
      row = Module14.new(email: "user@test.com")

      assert [%{type: "Hologram.Test.Fixtures.Entity.Module14"}] =
               deltas(news(%{appeared: [row]}), nil)
    end

    test "marks a row that appeared as the client's own when its batches created it" do
      own = Module2.new(a: true)
      other = Module2.new(a: false)
      created = %{Module2 => PackedIds.pack([own.id])}

      assert [own_put, other_put] = deltas(news(%{appeared: [own, other]}), nil, %{}, created)

      assert own_put.data ==
               own
               |> WireData.row()
               |> Map.put(:"$own", true)

      assert other_put.data == WireData.row(other)
    end

    test "marks no row of a type whose created rows name its id under another type" do
      row = Module2.new(a: true)
      created = %{Module3 => PackedIds.pack([row.id])}

      assert [put] = deltas(news(%{appeared: [row]}), nil, %{}, created)
      assert put.data == WireData.row(row)
    end

    test "sends nothing for news holding nothing" do
      assert deltas(news(%{}), nil) == []
    end
  end

  # The same vectors test/javascript/drop_digest_test.mjs checks the browser's digest against.
  describe "drop_digest/2" do
    test "hashes a salt and an id the way the browser does" do
      assert drop_digest("salt", "02y1zRviSAYGVwSyzxs4q7") == "cb73f507346fd15a"
    end

    test "hashes nothing at all as SHA-256 does" do
      assert drop_digest("", "") == "e3b0c44298fc1c14"
    end

    test "hashes a short message as SHA-256 does" do
      assert drop_digest("a", "b") == "fb8e20fc2e4c3f24"
    end

    test "hashes a message longer than one block" do
      assert drop_digest(String.duplicate("x", 40), String.duplicate("y", 40)) ==
               "5f23e845240fffa4"
    end

    test "hashes the same id differently under another salt" do
      id = Entity.generate_id()

      refute drop_digest("salt", id) == drop_digest("other", id)
    end
  end

  describe "drop_salt/0" do
    test "answers 16 random bytes in url-safe base64" do
      salt = drop_salt()

      assert {:ok, bytes} = Base.url_decode64(salt, padding: false)
      assert byte_size(bytes) == 16
    end

    test "answers a fresh salt each time" do
      refute drop_salt() == drop_salt()
    end
  end

  describe "encode_deltas_envelope/8" do
    test "spells a put's verdicts as a $verdicts object beside the row's values" do
      row = Module2.new(a: true, c: "first")

      envelope =
        encode_deltas_envelope(
          42,
          @cursor,
          [put_entity(row, %{"delete:abc" => true})],
          nil,
          nil,
          nil,
          nil
        )

      [_event, _id, "data: " <> json, _blank, _end] = String.split(envelope, "\n")

      %{"deltas" => %{"put_entity" => %{"Hologram.Test.Fixtures.Entity.Module2" => [data]}}} =
        Jason.decode!(json)

      assert data["$verdicts"] == %{"delete:abc" => true}
    end

    defp decoded_deltas(envelope) do
      "event: sync_deltas\nid: 42\ndata: " <> json = String.trim_trailing(envelope, "\n")

      Jason.decode!(json)["deltas"]
    end

    defp deltas_inverses(deltas) do
      "event: sync_deltas\nid: 42\ndata: " <> json =
        encode_deltas_envelope(42, @cursor, deltas, nil, nil, nil, nil, @inverses)

      Jason.decode!(json)["inverses"]
    end

    defp tag_delta(op, data), do: %{data: data, id: "id_1", op: op, type: "MyApp.Tag"}

    test "says what the inverses a put row states reverse, and no others" do
      assert deltas_inverses([tag_delta(:put_entity, %{id: "id_1", posts: ["id_2"]})]) == %{
               "MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}
             }
    end

    test "says what an inverse a row states with no rows reverses" do
      assert deltas_inverses([tag_delta(:put_entity, %{id: "id_1", posts: []})]) == %{
               "MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}
             }
    end

    test "says what the inverses a patch states reverse" do
      assert deltas_inverses([tag_delta(:patch_entity, %{"$revisions": %{}, drafts: ["id_2"]})]) ==
               %{"MyApp.Tag" => %{"drafts" => ["MyApp.Post", "draft_tags"]}}
    end

    test "says what the inverse an edge moves reverses, added or removed" do
      for op <- [:put_relationship, :unsync_relationship] do
        assert deltas_inverses([tag_delta(op, %{relationship: "posts", target_id: "id_2"})]) == %{
                 "MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}
               }
      end
    end

    test "says what the inverses of several deltas and types reverse" do
      deltas = [
        tag_delta(:put_entity, %{id: "id_1", posts: []}),
        tag_delta(:put_relationship, %{relationship: "drafts", target_id: "id_2"}),
        put_entity(Module2.new(a: true, c: "first"), %{})
      ]

      assert deltas_inverses(deltas) == %{
               "Hologram.Test.Fixtures.Entity.Module2" => %{"c" => ["MyApp.Post", "authors"]},
               "MyApp.Tag" => %{
                 "drafts" => ["MyApp.Post", "draft_tags"],
                 "posts" => ["MyApp.Post", "tags"]
               }
             }
    end

    test "leaves the inverses out when no delta states one" do
      envelope =
        encode_deltas_envelope(
          42,
          @cursor,
          [
            tag_delta(:put_entity, %{id: "id_1", name: "news"}),
            tag_delta(:put_relationship, %{relationship: "topics", target_id: "id_2"}),
            tag_delta(:unsync_entity, %{posts: []}),
            unsync_entity("id_3", Module2)
          ],
          nil,
          nil,
          nil,
          nil,
          @inverses
        )

      refute envelope =~ "inverses"
    end

    test "carries a hashed drop as its salt and digests, under its type" do
      id = Entity.generate_id()

      envelope =
        encode_deltas_envelope(
          42,
          @cursor,
          [unsync_hashed(Module2, "q3Vx", [id])],
          nil,
          nil,
          nil,
          nil
        )

      assert decoded_deltas(envelope) == %{
               "unsync_hashed" => %{
                 "Hologram.Test.Fixtures.Entity.Module2" => [
                   %{"digests" => [drop_digest("q3Vx", id)], "salt" => "q3Vx"}
                 ]
               }
             }
    end

    test "carries a keep list as its salt and digests, under its type" do
      id = Entity.generate_id()

      envelope =
        encode_deltas_envelope(
          42,
          @cursor,
          [keep_hashed(Module2, "q3Vx", [id])],
          nil,
          nil,
          nil,
          nil
        )

      assert decoded_deltas(envelope) == %{
               "keep_hashed" => %{
                 "Hologram.Test.Fixtures.Entity.Module2" => [
                   %{"digests" => [drop_digest("q3Vx", id)], "salt" => "q3Vx"}
                 ]
               }
             }
    end

    test "wraps the deltas in a sync_deltas SSE event envelope" do
      row = Module2.new(a: true, c: "first")

      payload = %{
        applied_seq: nil,
        cursor: @cursor,
        data_model_digest: Model.digest(),
        deltas: %{put_entity: %{"Hologram.Test.Fixtures.Entity.Module2" => [WireData.row(row)]}},
        final_seq: nil,
        log_seq: nil,
        protocol_version: 2,
        sync_tokens_digest: nil
      }

      encoded = Jason.encode!(payload)

      assert encode_deltas_envelope(42, @cursor, [put_entity(row, %{})], nil, nil, nil, nil) ==
               "event: sync_deltas\nid: 42\ndata: #{encoded}\n\n"
    end

    # The op and the type are spelled once per group, and the row object alone is the delta - on
    # a fill, where a parent arrives with its include-reached children, every row travels exactly
    # once, flat, under its own type, with the to-many fact as the id list on the parent.
    test "groups an appearing parent and child by op and their own types" do
      child = Module2.new(a: true, c: "child")

      parent = Module3.new(c_id: Entity.generate_id())
      embedded_parent = %{parent | a: [child]}

      news = news(%{appeared: [embedded_parent, child]})
      envelope = encode_deltas_envelope(42, @cursor, deltas(news, nil), nil, nil, nil, nil)

      assert decoded_deltas(envelope) == %{
               "put_entity" => %{
                 "Hologram.Test.Fixtures.Entity.Module3" => [
                   %{
                     "$revisions" => %{},
                     "a" => [child.id],
                     "b_id" => nil,
                     "c_id" => parent.c_id,
                     "created_at" => nil,
                     "id" => parent.id,
                     "server_created_at" => nil,
                     "server_created_seq" => nil,
                     "server_updated_at" => nil,
                     "server_updated_seq" => nil,
                     "updated_at" => nil
                   }
                 ],
                 "Hologram.Test.Fixtures.Entity.Module2" => [
                   %{
                     "$revisions" => %{},
                     "a" => true,
                     "b" => nil,
                     "c" => "child",
                     "created_at" => nil,
                     "id" => child.id,
                     "server_created_at" => nil,
                     "server_created_seq" => nil,
                     "server_updated_at" => nil,
                     "server_updated_seq" => nil,
                     "updated_at" => nil
                   }
                 ]
               }
             }
    end

    test "groups every op of a mixed round, ids alone for the rows that left" do
      row = Module2.new(a: true, c: "after")
      gone_id = Entity.generate_id()
      target_id = Entity.generate_id()

      edge = %{
        entity_id: row.id,
        op: :put_relationship,
        relationship: "a",
        target_id: target_id,
        type: Module3
      }

      news =
        news(%{
          edges: [edge],
          patched: [{row, %{c: "after"}, nil}],
          unsynced: [{gone_id, Module2}]
        })

      envelope = encode_deltas_envelope(42, @cursor, deltas(news, nil), nil, nil, nil, nil)

      assert decoded_deltas(envelope) == %{
               "patch_entity" => %{
                 "Hologram.Test.Fixtures.Entity.Module2" => [
                   %{"$revisions" => %{}, "c" => "after", "id" => row.id}
                 ]
               },
               "put_relationship" => %{
                 "Hologram.Test.Fixtures.Entity.Module3" => [
                   %{"id" => row.id, "relationship" => "a", "target_id" => target_id}
                 ]
               },
               "unsync_entity" => %{"Hologram.Test.Fixtures.Entity.Module2" => [gone_id]}
             }
    end

    test "stamps the client digest of the build the values were read under" do
      stand_client_digest()

      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, nil)

      assert envelope_data(envelope)["data_model_digest"] == @client_digest
    end

    test "stamps the protocol version the frame is spelled in" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["protocol_version":#{protocol_version()}])
    end

    test "carries the cursor the client hands back" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["cursor":"#{@cursor}"])
    end

    test "carries no cursor when there is nowhere to resume from" do
      envelope = encode_deltas_envelope(42, nil, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["cursor":null])
    end

    test "carries how far the receiving replica's own batches are applied" do
      envelope = encode_deltas_envelope(42, @cursor, [], 7, nil, nil, nil)

      assert String.contains?(envelope, ~s["applied_seq":7])
    end

    # Nil says nothing rather than nothing-applied, which is what a stream serving no replica has
    # to say - a client reading it as "none of mine have landed" would put its own writes back on
    # top of rows that already hold them.
    test "carries no number for a stream serving no replica" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["applied_seq":null])
    end

    test "carries how far the numbers the client's rows carry are final" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, 9, nil, nil)

      assert envelope_data(envelope)["final_seq"] == 9
    end

    test "carries a final number past what a JavaScript number holds exactly as its text" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, 9_007_199_254_740_993, nil, nil)

      assert envelope_data(envelope)["final_seq"] == "9007199254740993"
    end

    test "carries no final number in a frame that leaves the batch unfinished" do
      envelope = encode_deltas_envelope(42, nil, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["final_seq":null])
    end

    test "names the digest of the sync tokens its numbers were taken under" do
      envelope = encode_deltas_envelope(42, nil, [], nil, nil, @sync_tokens_digest, nil)

      assert envelope_data(envelope)["sync_tokens_digest"] == @sync_tokens_digest
    end

    test "carries how far the log went when the rows were read" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, 11)

      assert envelope_data(envelope)["log_seq"] == 11
    end

    test "carries a log number past what a JavaScript number holds exactly as its text" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, 9_007_199_254_740_993)

      assert envelope_data(envelope)["log_seq"] == "9007199254740993"
    end

    test "carries no log number when there is none" do
      envelope = encode_deltas_envelope(42, @cursor, [], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["log_seq":null])
    end

    test "never carries the value of a server-only attribute" do
      row = Module14.new(email: "user@test.com", password_hash: "hashed_secret_v3")

      envelope = encode_deltas_envelope(42, @cursor, [put_entity(row, %{})], nil, nil, nil, nil)

      assert String.contains?(envelope, ~s["email":"user@test.com"])

      # Under JSON the KEY goes too, not only the value - which is the whole of what the client is
      # told about an attribute it may not have.
      refute String.contains?(envelope, "hashed_secret_v3")
      refute String.contains?(envelope, "password_hash")
    end
  end

  describe "encode_reload_envelope/2" do
    test "wraps the notice in a sync_reload SSE event envelope" do
      payload = %{protocol_version: 2, reason: :data_model_digest}
      encoded = Jason.encode!(payload)

      assert encode_reload_envelope(42, :data_model_digest) ==
               "event: sync_reload\nid: 42\ndata: #{encoded}\n\n"
    end

    # A notice that its bundle is stale and an order to drop what it holds are different things,
    # and a client told the wrong one either reloads for nothing or throws away rows it still has.
    test "is a kind of its own, not the one that says to start over" do
      envelope = encode_reload_envelope(42, :data_model_digest)

      refute String.contains?(envelope, "sync_resync")
    end
  end

  describe "encode_query_envelope/4" do
    defp query_payload(scope, log_seq \\ nil) do
      "event: sync_query\nid: 42\ndata: " <> json = encode_query_envelope(42, scope, log_seq)

      Jason.decode!(json)
    end

    test "says a query is ready" do
      assert query_payload({:ready, "my_key", ["id_2", "id_1"], %{}, 7}) == %{
               "applied_seq" => 7,
               "ids" => ["id_2", "id_1"],
               "key" => "my_key",
               "protocol_version" => 2,
               "scope" => "ready"
             }
    end

    test "says a query is ready with the values of its rows' derived fields" do
      values = %{"MyApp.Box" => %{"id_1" => %{item_count: 3}}}

      assert query_payload({:ready, "my_key", ["id_1"], values, 7}) == %{
               "applied_seq" => 7,
               "ids" => ["id_1"],
               "key" => "my_key",
               "protocol_version" => 2,
               "scope" => "ready",
               "values" => %{"MyApp.Box" => %{"id_1" => %{"item_count" => 3}}}
             }
    end

    test "says what a query counts" do
      assert query_payload({:count, "my_key", 12, nil}) == %{
               "applied_seq" => nil,
               "key" => "my_key",
               "n" => 12,
               "protocol_version" => 2,
               "scope" => "count"
             }
    end

    test "says which presented rows are held" do
      ids_by_label = %{"MyApp.Task" => ["id_1"], "MyApp.Tag" => []}

      assert query_payload({:held, ids_by_label, []}, 11) == %{
               "ids" => ids_by_label,
               "links" => %{},
               "log_seq" => 11,
               "protocol_version" => 2,
               "scope" => "held"
             }
    end

    test "carries a held answer's log number past what a JavaScript number holds as its text" do
      payload = query_payload({:held, %{}, []}, 9_007_199_254_740_993)

      assert payload["log_seq"] == "9007199254740993"
    end

    test "says which links stand among the held rows, by type, relationship and id" do
      links =
        for {type, relationship, id, target_id} <- [
              {"MyApp.Tag", "tasks", "id_2", "id_1"},
              {"MyApp.Task", "blocked_by", "id_1", "id_4"},
              {"MyApp.Task", "tags", "id_1", "id_2"},
              {"MyApp.Task", "tags", "id_1", "id_3"}
            ] do
          %{
            data: %{relationship: relationship, target_id: target_id},
            id: id,
            op: :put_relationship,
            type: type
          }
        end

      assert query_payload({:held, %{}, links})["links"] == %{
               "MyApp.Tag" => %{"tasks" => %{"id_2" => ["id_1"]}},
               "MyApp.Task" => %{
                 "blocked_by" => %{"id_1" => ["id_4"]},
                 "tags" => %{"id_1" => ["id_2", "id_3"]}
               }
             }
    end

    test "says what the inverses the links are of reverse, and no others" do
      links = [
        %{
          data: %{relationship: "posts", target_id: "id_2"},
          id: "id_1",
          op: :put_relationship,
          type: "MyApp.Tag"
        },
        %{
          data: %{relationship: "tags", target_id: "id_1"},
          id: "id_2",
          op: :put_relationship,
          type: "MyApp.Post"
        }
      ]

      "event: sync_query\nid: 42\ndata: " <> json =
        encode_query_envelope(42, {:held, %{}, links}, nil, @inverses)

      assert Jason.decode!(json)["inverses"] == %{
               "MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}
             }
    end

    test "leaves the inverses out of a held answer with no link of one" do
      refute encode_query_envelope(42, {:held, %{}, []}, nil, @inverses) =~ "inverses"
    end

    test "says why a query is refused" do
      assert query_payload({:refused, "my_key", :stale}) == %{
               "key" => "my_key",
               "protocol_version" => 2,
               "reason" => "stale",
               "scope" => "refused"
             }
    end

    test "ends the event" do
      envelope = encode_query_envelope(42, {:ready, "my_key", [], %{}, nil}, nil)

      assert String.ends_with?(envelope, "\n\n")
    end
  end

  describe "encode_resync_envelope/2" do
    test "wraps the discard marker in a sync_resync SSE event envelope" do
      payload = %{protocol_version: 2, reason: :retention}
      encoded = Jason.encode!(payload)

      assert encode_resync_envelope(42, :retention) ==
               "event: sync_resync\nid: 42\ndata: #{encoded}\n\n"
    end

    test "says which door the client came through" do
      envelope = encode_resync_envelope(42, :data_model_digest)

      assert String.contains?(envelope, ~s["reason":"data_model_digest"])
    end

    # A client that already followed the change lets the resync pass.
    test "names the tag of the identity a change of identity's resync is for" do
      "event: sync_resync\nid: 42\ndata: " <> data =
        encode_resync_envelope(42, :identity, "1.tag")

      assert Jason.decode!(data) == %{
               "identity_tag" => "1.tag",
               "protocol_version" => 2,
               "reason" => "identity"
             }
    end

    test "names no tag when it has none" do
      envelope = encode_resync_envelope(42, :identity, nil)

      refute String.contains?(envelope, "identity_tag")
    end
  end

  describe "encode_identity_envelope/6" do
    test "wraps who the session is now in a sync_identity SSE event envelope" do
      user_id = "3rrX7lDxWDEFgiyP0LHGP9"

      assert "event: sync_identity\nid: 42\ndata: " <> data =
               encode_identity_envelope(42, user_id, "1.tag", nil, nil)

      assert Jason.decode!(data) == %{
               "actor_entity_id" => user_id,
               "actor_key" => Auth.actor_key(user_id),
               "identity_tag" => "1.tag",
               "protocol_version" => 2,
               "sync_tokens_digest" => nil
             }
    end

    # The browser keys its store by the owner key, so an id past 2^53 or an integer and the same
    # digits as a string stay different users.
    test "names an integer user by its owner key, with no entity id" do
      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, 7, "1.tag", nil, nil)

      assert %{"actor_entity_id" => nil, "actor_key" => "i7"} = Jason.decode!(data)
    end

    test "names nobody for a session with no user" do
      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, nil, "1.tag", nil, nil)

      assert %{"actor_entity_id" => nil, "actor_key" => nil} = Jason.decode!(data)
    end

    # The tab holds the new user's row before its stream fills it, as a page's first render does.
    test "carries the user's row the way a page carries it" do
      user_id = "3rrX7lDxWDEFgiyP0LHGP9"
      user_rows = %{put_entity: %{"MyApp.User" => [%{id: user_id, email: "a@example.com"}]}}

      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, user_id, "1.tag", user_rows, nil)

      assert Jason.decode!(data)["user_row"] == %{
               "put_entity" => %{"MyApp.User" => [%{"id" => user_id, "email" => "a@example.com"}]}
             }
    end

    test "names the digest of the sync tokens the row's numbers were taken under" do
      user_id = "3rrX7lDxWDEFgiyP0LHGP9"
      user_rows = %{put_entity: %{"MyApp.User" => [%{id: user_id}]}}
      sync_tokens_digest = "0123456789abcdef0123456789abcdef"

      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, user_id, "1.tag", user_rows, sync_tokens_digest)

      assert Jason.decode!(data)["sync_tokens_digest"] == sync_tokens_digest
    end

    test "says what the inverse sets the user's row states reverse" do
      user_id = "3rrX7lDxWDEFgiyP0LHGP9"
      user_rows = %{put_entity: %{"MyApp.Tag" => [%{id: user_id, posts: []}]}}
      inverses = %{"MyApp.Tag" => %{posts: ["MyApp.Post", "tags"]}}

      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, user_id, "1.tag", user_rows, nil, inverses)

      assert Jason.decode!(data)["inverses"] == %{
               "MyApp.Tag" => %{"posts" => ["MyApp.Post", "tags"]}
             }
    end

    test "leaves the inverses out when the user's row states none" do
      user_rows = %{put_entity: %{"MyApp.User" => [%{id: "id_1"}]}}

      refute encode_identity_envelope(42, "id_1", "1.tag", user_rows, nil, %{}) =~ "inverses"
    end

    test "names no row when there's none to carry" do
      "event: sync_identity\nid: 42\ndata: " <> data =
        encode_identity_envelope(42, 7, "1.tag", nil, nil)

      payload = Jason.decode!(data)

      refute Map.has_key?(payload, "user_row")
    end
  end

  describe "encode_rules_envelope/3" do
    # The rules arrive rendered, so they are carried as JSON rather than as a string holding it.
    test "wraps the rules and their digest in a sync_rules SSE event envelope" do
      rules = ~s({"derived":{},"inverses":{},"policies":{}})

      assert "event: sync_rules\nid: 42\ndata: " <> data =
               encode_rules_envelope(42, "0123456789abcdef", rules)

      assert String.ends_with?(data, "\n\n")

      assert Jason.decode!(data) == %{
               "policy_digest" => "0123456789abcdef",
               "protocol_version" => 2,
               "rules" => %{"derived" => %{}, "inverses" => %{}, "policies" => %{}}
             }
    end
  end

  describe "encode_session_envelope/2" do
    test "names the session by its token" do
      encoded = Jason.encode!(%{protocol_version: 2, token: "my_token"})

      assert encode_session_envelope(42, "my_token") ==
               "event: sync_session\nid: 42\ndata: #{encoded}\n\n"
    end
  end

  describe "encode_synced_envelope/5" do
    test "wraps the completeness marker in a synced SSE event envelope" do
      payload = %{
        applied_seq: nil,
        cursor: nil,
        data_model_digest: Model.digest(),
        final_seq: nil,
        protocol_version: 2,
        scope: :types,
        sync_tokens_digest: nil,
        types: ["Hologram.Test.Fixtures.Entity.Module2"]
      }

      encoded = Jason.encode!(payload)

      assert encode_synced_envelope(42, {:types, [Module2], nil}, nil, nil, nil) ==
               "event: synced\nid: 42\ndata: #{encoded}\n\n"
    end

    test "stamps the client digest of the build the server runs" do
      stand_client_digest()

      envelope = encode_synced_envelope(42, :all, nil, nil, nil)

      assert envelope_data(envelope)["data_model_digest"] == @client_digest
    end

    test "names every entity type it says is complete, the way a frame names a row's type" do
      payload = %{
        applied_seq: nil,
        cursor: nil,
        data_model_digest: Model.digest(),
        final_seq: nil,
        protocol_version: 2,
        scope: :types,
        sync_tokens_digest: nil,
        types: ["Hologram.Test.Fixtures.Entity.Module2", "Hologram.Test.Fixtures.Entity.Module3"]
      }

      encoded = Jason.encode!(payload)

      assert encode_synced_envelope(42, {:types, [Module2, Module3], nil}, nil, nil, nil) ==
               "event: synced\nid: 42\ndata: #{encoded}\n\n"
    end

    test "says how far the client's own batches are in the rows of the types it names" do
      payload = %{
        applied_seq: 7,
        cursor: nil,
        data_model_digest: Model.digest(),
        final_seq: nil,
        protocol_version: 2,
        scope: :types,
        sync_tokens_digest: nil,
        types: ["Hologram.Test.Fixtures.Entity.Module2"]
      }

      encoded = Jason.encode!(payload)

      assert encode_synced_envelope(42, {:types, [Module2], 7}, nil, nil, nil) ==
               "event: synced\nid: 42\ndata: #{encoded}\n\n"
    end

    test "says which queries the client may now answer itself" do
      payload = %{
        cursor: nil,
        data_model_digest: Model.digest(),
        final_seq: nil,
        protocol_version: 2,
        scope: :all,
        sync_tokens_digest: nil
      }

      encoded = Jason.encode!(payload)

      assert encode_synced_envelope(42, :all, nil, nil, nil) ==
               "event: synced\nid: 42\ndata: #{encoded}\n\n"
    end

    # The marker is the moment a place becomes a claim the client can honour, and for a client that
    # is filled and then left alone it is the only frame that will ever carry one.
    test "carries how far the numbers the client's rows carry are final" do
      types = encode_synced_envelope(42, {:types, [Module2], nil}, nil, 9, nil)
      all = encode_synced_envelope(42, :all, "Nzc4LjA", 9, nil)

      assert envelope_data(types)["final_seq"] == 9
      assert envelope_data(all)["final_seq"] == 9
    end

    test "carries a final number past what a JavaScript number holds exactly as its text" do
      types =
        encode_synced_envelope(42, {:types, [Module2], nil}, nil, 9_007_199_254_740_993, nil)

      all = encode_synced_envelope(42, :all, "Nzc4LjA", 9_007_199_254_740_993, nil)

      assert envelope_data(types)["final_seq"] == "9007199254740993"
      assert envelope_data(all)["final_seq"] == "9007199254740993"
    end

    test "names the digest of the sync tokens its numbers were taken under" do
      types = encode_synced_envelope(42, {:types, [Module2], nil}, nil, nil, @sync_tokens_digest)
      all = encode_synced_envelope(42, :all, nil, nil, @sync_tokens_digest)

      assert envelope_data(types)["sync_tokens_digest"] == @sync_tokens_digest
      assert envelope_data(all)["sync_tokens_digest"] == @sync_tokens_digest
    end

    test "hands over the place the client may come back from" do
      payload = %{
        cursor: "Nzc4LjA",
        data_model_digest: Model.digest(),
        final_seq: nil,
        protocol_version: 2,
        scope: :all,
        sync_tokens_digest: nil
      }

      encoded = Jason.encode!(payload)

      assert encode_synced_envelope(42, :all, "Nzc4LjA", nil, nil) ==
               "event: synced\nid: 42\ndata: #{encoded}\n\n"
    end
  end

  describe "protocol_version/0" do
    test "returns the version this build speaks" do
      assert protocol_version() == 2
    end
  end

  describe "put_entity/3" do
    test "hands over the whole row, under the type the row itself names" do
      row = Module2.new(a: true, c: "first")

      assert put_entity(row, %{}) == %{
               data: WireData.row(row),
               id: row.id,
               op: :put_entity,
               type: "Hologram.Test.Fixtures.Entity.Module2"
             }
    end

    test "carries the verdicts beside the row's data" do
      row = VerdictTask.new()

      assert put_entity(row, %{"delete:abc" => true}).data ==
               row
               |> WireData.row()
               |> Map.put(:"$verdicts", %{"delete:abc" => true})
    end

    test "carries no verdicts key when there are none" do
      row = Module2.new(a: true)

      assert put_entity(row, %{}).data == WireData.row(row)
    end

    test "marks the row as the client's own beside its verdicts" do
      row = VerdictTask.new()

      assert put_entity(row, %{"delete:abc" => true}, true).data ==
               row
               |> WireData.row()
               |> Map.put(:"$verdicts", %{"delete:abc" => true})
               |> Map.put(:"$own", true)
    end
  end

  describe "reads_verdicts?/1" do
    test "returns true for a type the server sends verdicts on when a client checks permissions" do
      check_permissions()

      assert reads_verdicts?(VerdictTask)
    end

    test "returns false when no client checks permissions" do
      stub_with(QueryCacheMock, QueryCacheStub)
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: false})

      on_exit(fn -> :persistent_term.erase(QueryCacheStub.persistent_term_key()) end)

      refute reads_verdicts?(VerdictTask)
    end

    # As for a row's verdicts, whether a client checks permissions is never asked.
    test "returns false for a type the server sends no verdict on" do
      refute reads_verdicts?(Module2)
    end
  end

  describe "row_verdicts/2" do
    test "answers the row's verdict operations for the user when a client checks permissions" do
      check_permissions()

      assert row_verdicts(Entity.generate_id(), VerdictTask.new()) == %{delete_key() => true}
      assert row_verdicts(nil, VerdictTask.new()) == %{delete_key() => false}
    end

    test "answers nothing when no client checks permissions" do
      stub_with(QueryCacheMock, QueryCacheStub)
      :persistent_term.put(QueryCacheStub.persistent_term_key(), %{permission_checking?: false})

      on_exit(fn -> :persistent_term.erase(QueryCacheStub.persistent_term_key()) end)

      assert row_verdicts(Entity.generate_id(), VerdictTask.new()) == %{}
    end

    # Nothing to answer, so whether a client checks permissions is never asked - the query cache is
    # not stubbed here.
    test "answers nothing for a type the server sends no verdict on" do
      assert row_verdicts(nil, Module2.new(a: true)) == %{}
    end
  end

  describe "unsync_entity/2" do
    test "names a row that left by its id, under the type given for it" do
      id = Entity.generate_id()

      assert unsync_entity(id, Module2) == %{
               id: id,
               op: :unsync_entity,
               type: "Hologram.Test.Fixtures.Entity.Module2"
             }
    end
  end

  describe "keep_hashed/3" do
    test "names the given rows of the given type to keep by their digests under the given salt" do
      id = Entity.generate_id()

      assert keep_hashed(Module2, "q3Vx", [id]) == %{
               data: %{digests: [drop_digest("q3Vx", id)], salt: "q3Vx"},
               op: :keep_hashed,
               type: "Hologram.Test.Fixtures.Entity.Module2"
             }
    end
  end

  describe "unsync_hashed/3" do
    test "names the given rows of the given type by their digests under the given salt" do
      [first, second] = [Entity.generate_id(), Entity.generate_id()]

      assert unsync_hashed(Module2, "q3Vx", [first, second]) == %{
               data: %{
                 digests: [drop_digest("q3Vx", first), drop_digest("q3Vx", second)],
                 salt: "q3Vx"
               },
               op: :unsync_hashed,
               type: "Hologram.Test.Fixtures.Entity.Module2"
             }
    end
  end
end
