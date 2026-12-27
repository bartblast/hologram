defmodule Hologram.WriteBatch.Translation.PastTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.WriteBatch.Translation.Past

  alias Hologram.DB.Codec
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Sync.Cursor
  alias Hologram.Test.Fixtures.Entity.Module14, as: Address
  alias Hologram.Test.Fixtures.Entity.Module2, as: OldVisit
  alias Hologram.Test.Fixtures.Entity.Module3, as: Visit
  alias Hologram.WriteBatch.Record

  @batch %{replica_id: "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e11", seq: 3}

  @started_at ~U[2026-01-01 00:00:00.000000Z]

  # The files are applied an hour apart, the first one an hour after the log starts.
  @hour 3_600

  @create [
    %{op: :create_entity_type, entity_type: Address},
    %{op: :create_entity_type, entity_type: Visit},
    %{op: :add_attribute, entity_type: Visit, name: :city, type: :string, opts: [optional: true]}
  ]

  @fill_label %{
    op: :add_attribute,
    entity_type: Visit,
    name: :label,
    type: :string,
    opts: [optional: true]
  }

  @add_address %{
    op: :add_relationship,
    entity_type: Visit,
    name: :address,
    type: Address,
    opts: []
  }

  @delete_city %{op: :delete_attribute, entity_type: Visit, name: :city}

  # Two files of these leave the model they found, so its digest is at two points.
  @add_note %{
    op: :add_attribute,
    entity_type: Visit,
    name: :note,
    type: :string,
    opts: [optional: true]
  }

  @delete_note %{op: :delete_attribute, entity_type: Visit, name: :note}

  setup do
    [id: Entity.generate_id()]
  end

  defp version(place), do: "2026010#{place + 1}000000000"

  # The time the given number of hours after the log started, the file at place n being applied at n + 1.
  defp at(hours), do: DateTime.add(@started_at, round(hours * @hour))

  defp stamp(hours) do
    hours
    |> at()
    |> DateTime.to_unix(:microsecond)
  end

  # The log and its points for a batch built at the given place of the given files' history, with every
  # model recorded and an entry of another row to start the log.
  defp stand(files, opts \\ []) do
    place = Keyword.get(opts, :place, 0)
    started = Keyword.get(opts, :log_starts, 0)

    migrations =
      for {ops, index} <- Enum.with_index(files), do: %{ops: ops, version: version(index)}

    applied =
      for {_ops, index} <- Enum.with_index(files), into: %{}, do: {version(index), at(index + 1)}

    history = History.build(%{}, migrations, applied)

    for {_version, digests} <- history.digests,
        digest <- digests,
        do: ModelHistory.record_model(digest, Model.empty(), "0.5.0")

    if started, do: insert_oplog_row(%{server_written_at: at(started)})

    [digest] = history.digests[version(place)]
    client_digest = History.client_digest(digest, Enum.map(0..place, &version/1))

    {:ok, points} = History.points_since(client_digest, history)
    {:ok, steps} = History.steps_since(client_digest, history)

    %{history: history, points: points, steps: steps}
  end

  # An entry of the row under the model the file at the given place leaves.
  defp entry(stood, id, place, op, hours, values) do
    [digest] = stood.history.digests[version(place)]

    insert_entry(digest, id, op, hours, values)
  end

  defp insert_entry(digest, id, op, hours, values) do
    defaults = %{
      authority: "rules",
      data_model_id: ModelHistory.model_id(digest),
      entity_id: id,
      entity_type: Visit,
      op: op,
      server_written_at: at(hours),
      written_at: at(hours)
    }

    defaults
    |> Map.merge(values)
    |> insert_oplog_row()
  end

  # What the file at the given place logs of the values it removes, under the model before it.
  defp removal(stood, id, place, old_data) do
    entry(stood, id, place - 1, "update", place + 1, %{
      authority: "migration",
      new_data: %{},
      old_data: old_data
    })
  end

  defp fill(stood, id, place, new_data) do
    entry(stood, id, place, "update", place + 1, %{authority: "migration", new_data: new_data})
  end

  defp past(stood, id, opts \\ []) do
    stood.points
    |> log(stood.steps, @batch)
    |> read(Keyword.get(opts, :type, Visit), Keyword.get(opts, :step, 0), id)
  end

  # An old batch's update of the row's label that landed after the file at place 1, made from the given edits.
  defp late_landing(stood, id, hours, seq, sources, filled_by \\ version(1)) do
    late_edits = [
      %{
        "entity_type" => label(Visit),
        "field" => "label",
        "filled_by" => filled_by,
        "id" => id,
        "sources" => sources
      }
    ]

    Record.claim!(@batch.replica_id, seq, Entity.generate_id(), nil, Model.digest())

    Record.complete!(@batch.replica_id, seq, %{"status" => "confirmed"}, %{
      "late_edits" => late_edits
    })

    entry(stood, id, 1, "update", hours, %{
      new_data: %{label: "late"},
      replica_id: @batch.replica_id,
      write_batch_seq: seq
    })
  end

  # A late edit of a visit's city, which the file at place 1 deletes, or of the field given instead.
  defp city_edit(id, hours, value, overrides \\ %{}) do
    Map.merge(
      %{
        "entity_type" => label(Visit),
        "field" => "city",
        "id" => id,
        "stamp" => stamp(hours),
        "value" => value,
        "version" => version(1)
      },
      overrides
    )
  end

  defp label(entity_type), do: Codec.encode_enum_value(entity_type)

  # A digest no point has, as one of a Hologram that spelled the model another way.
  defp unplaced_digest do
    digest = "00112233445566778899aabbccddeeff"
    ModelHistory.record_model(digest, Model.empty(), "0.5.0")

    digest
  end

  describe "deleted?/3" do
    test "returns whether a step deletes the field, followed through its renames" do
      create = [
        %{op: :create_entity_type, entity_type: OldVisit},
        %{op: :add_attribute, entity_type: OldVisit, name: :town, type: :string, opts: []},
        %{op: :add_attribute, entity_type: OldVisit, name: :label, type: :string, opts: []}
      ]

      renames = [
        %{op: :rename_attribute, entity_type: OldVisit, from: :town, to: :city},
        %{op: :rename_entity_type, from: OldVisit, to: Visit}
      ]

      %{steps: steps} = stand([create, renames, [@delete_city]])

      assert deleted?(steps, OldVisit, "town")
      refute deleted?(steps, OldVisit, "label")
      refute deleted?(steps, OldVisit, "city")
    end
  end

  describe "newest_edit/3" do
    test "returns nothing for a field no entry of the row wrote", %{id: id} do
      stood = stand([@create, [@delete_city]])
      entry(stood, Entity.generate_id(), 0, "update", 1.5, %{new_data: %{city: "Oslo"}})
      entry(stood, id, 0, "update", 1.5, %{new_data: %{other: 1}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The last one written isn't the newest by its writer's time.
    test "returns the highest writer's time of the creates and updates holding the field", %{
      id: id
    } do
      stood = stand([@create, [@delete_city]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: "Rome"}})
      entry(stood, id, 0, "update", 1.7, %{new_data: %{city: "Oslo"}})
      entry(stood, id, 0, "update", 1.4, %{new_data: %{city: "Bonn"}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, stamp(1.7)}
    end

    test "passes over the writes of migrations", %{id: id} do
      stood = stand([@create, [@delete_city]])
      fill(stood, id, 0, %{city: "Oslo"})
      removal(stood, id, 1, %{city: "Oslo"})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The restore's create has the older time, and no city any more.
    test "counts a delete of a row restored since", %{id: id} do
      stood = stand([@create, [@delete_city]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: "Rome"}})
      entry(stood, id, 1, "delete", 2.5, %{old_data: %{}})
      entry(stood, id, 1, "create", 2.2, %{new_data: %{}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, stamp(2.5)}
    end

    test "follows the field and its type through renames before the delete", %{id: id} do
      create = [
        %{op: :create_entity_type, entity_type: OldVisit},
        %{op: :add_attribute, entity_type: OldVisit, name: :town, type: :string, opts: []}
      ]

      stood =
        stand([
          create,
          [
            %{op: :rename_attribute, entity_type: OldVisit, from: :town, to: :city},
            %{op: :rename_entity_type, from: OldVisit, to: Visit}
          ],
          [@delete_city]
        ])

      entry(stood, id, 0, "update", 1.3, %{entity_type: OldVisit, new_data: %{town: "Rome"}})
      entry(stood, id, 1, "update", 2.4, %{new_data: %{city: "Oslo"}})

      # No name the field had there.
      entry(stood, id, 1, "update", 2.6, %{new_data: %{town: "Bonn"}})

      assert newest_edit(past(stood, id, type: OldVisit), "town", stamp(1.2)) == {:ok, stamp(2.4)}
      assert newest_edit(past(stood, id, step: 2), "city", stamp(1.2)) == {:ok, stamp(2.4)}
    end

    test "reads a to-one by its reference field", %{id: id} do
      stood =
        stand([
          Enum.concat(@create, [@add_address]),
          [%{op: :delete_relationship, entity_type: Visit, name: :address}]
        ])

      entry(stood, id, 0, "update", 1.5, %{new_data: %{address_id: Entity.generate_id()}})

      assert newest_edit(past(stood, id), "address_id", stamp(1.2)) == {:ok, stamp(1.5)}
      assert newest_edit(past(stood, id), "address", stamp(1.2)) == :unknown
    end

    test "knows nothing of a to-one widened since, whose links are no entries of it", %{id: id} do
      stood =
        stand([
          Enum.concat(@create, [@add_address]),
          [
            %{
              op: :update_relationship,
              entity_type: Visit,
              name: :address,
              changes: [type: [Address]]
            }
          ],
          [%{op: :delete_relationship, entity_type: Visit, name: :address}]
        ])

      assert newest_edit(past(stood, id), "address_id", stamp(1.2)) == :unknown
    end

    # A writer's clock can run ahead, so one can be newer than an edit of a tab built since.
    test "is unknown when an entry as new as the edit is of a point before the batch's", %{id: id} do
      stood = stand([@create, [@fill_label], [@delete_city]], place: 1)
      entry(stood, id, 0, "update", 2.4, %{new_data: %{city: "Oslo"}})

      assert newest_edit(past(stood, id), "city", stamp(2.2)) == :unknown
      assert newest_edit(past(stood, id), "city", stamp(2.5)) == {:ok, nil}
    end

    test "is unknown when an entry as new as the edit has a digest no point has", %{id: id} do
      stood = stand([@create, [@delete_city]])
      insert_entry(unplaced_digest(), id, "update", 1.5, %{new_data: %{city: "Oslo"}})

      assert newest_edit(past(stood, id), "city", stamp(1.5)) == :unknown
      assert newest_edit(past(stood, id), "city", stamp(1.6)) == {:ok, nil}
    end

    # The second file swaps the two through a temporary name, so both points have one digest.
    test "is unknown when points sharing the entry's digest call the field differently", %{id: id} do
      town = %{
        op: :add_attribute,
        entity_type: Visit,
        name: :town,
        type: :string,
        opts: [optional: true]
      }

      swap =
        for {from, to} <- [city: :middle, town: :city, middle: :town],
            do: %{op: :rename_attribute, entity_type: Visit, from: from, to: to}

      stood =
        stand([
          Enum.concat(@create, [town]),
          swap,
          [%{op: :delete_attribute, entity_type: Visit, name: :town}]
        ])

      entry(stood, id, 0, "update", 1.5, %{new_data: %{city: "Oslo"}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == :unknown
      assert newest_edit(past(stood, id), "city", stamp(1.6)) == {:ok, nil}
    end

    test "skips the entries of the batch itself", %{id: id} do
      stood = stand([@create, [@delete_city]])

      entry(stood, id, 0, "update", 1.5, %{
        new_data: %{city: "Oslo"},
        replica_id: @batch.replica_id,
        write_batch_seq: @batch.seq
      })

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, nil}

      entry(stood, id, 0, "update", 1.4, %{
        new_data: %{city: "Rome"},
        replica_id: @batch.replica_id,
        write_batch_seq: @batch.seq - 1
      })

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, stamp(1.4)}
    end

    test "is unknown when the log starts after the edit", %{id: id} do
      stood = stand([@create, [@delete_city]], log_starts: 1.5)

      # Within the clock allowance, an edit newer than this one can be from before the log.
      assert newest_edit(past(stood, id), "city", stamp(1.55)) == :unknown

      # And so it can within the minute more left for the servers' own times.
      assert newest_edit(past(stood, id), "city", stamp(1.59)) == :unknown
      assert newest_edit(past(stood, id), "city", stamp(1.61)) == {:ok, nil}
    end

    test "is unknown when the log starts after the first later file", %{id: id} do
      stood = stand([@create, [@delete_city]], log_starts: 2.5)

      assert newest_edit(past(stood, id), "city", stamp(3)) == :unknown
    end

    test "is unknown when the files since have no op", %{id: id} do
      stood = stand([@create, []])

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown when the log is empty", %{id: id} do
      stood = stand([@create, [@delete_city]], log_starts: nil)

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == :unknown
    end
  end

  describe "value_at_delete/3" do
    test "returns the value the file deleting the field logged", %{id: id} do
      stood = stand([@create, [@delete_city]])
      removal(stood, id, 1, %{city: "Oslo"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, "Oslo"}
    end

    test "reads it under the name before a file renaming and deleting it two files later", %{
      id: id
    } do
      stood =
        stand([
          @create,
          [%{op: :rename_attribute, entity_type: Visit, from: :city, to: :town}],
          [@fill_label],
          [
            %{op: :rename_attribute, entity_type: Visit, from: :town, to: :place},
            %{op: :delete_attribute, entity_type: Visit, name: :place}
          ]
        ])

      removal(stood, id, 3, %{town: "Oslo"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, "Oslo"}
      assert value_at_delete(past(stood, id, step: 3), "place", stamp(1.2)) == {:ok, "Oslo"}
    end

    test "reads it as the field's type", %{id: id} do
      visited = %{op: :add_attribute, entity_type: Visit, name: :on, type: :date, opts: []}

      stood =
        stand([
          Enum.concat(@create, [visited]),
          [%{op: :delete_attribute, entity_type: Visit, name: :on}]
        ])

      removal(stood, id, 1, %{on: "2026-05-06"})

      assert value_at_delete(past(stood, id), "on", stamp(1.2)) == {:ok, ~D[2026-05-06]}
    end

    test "reads the row a deleted type's file logged as deleted", %{id: id} do
      stood = stand([@create, [%{op: :delete_entity_type, entity_type: Visit}]])

      entry(stood, id, 0, "delete", 2, %{authority: "migration", old_data: %{city: "Oslo"}})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, "Oslo"}
    end

    test "returns nil when the file logged the row without the field", %{id: id} do
      stood = stand([@create, [@delete_city]])
      removal(stood, id, 1, %{other: "x"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The older entry is of a model no point has, which still says the row was there.
    test "returns nil when the file only filled a row that was there before", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      insert_entry(unplaced_digest(), id, "create", 0.5, %{new_data: %{city: nil}})
      fill(stood, id, 1, %{label: "none"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    test "is unknown when nothing says the row was there before the file", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      fill(stood, id, 1, %{label: "none"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown for a row created after the delete", %{id: id} do
      stood = stand([@create, [@delete_city]])
      entry(stood, id, 1, "create", 2.5, %{new_data: %{}})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown when a removal under a digest no point has may be the file's", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: "Oslo"}})

      insert_entry(unplaced_digest(), id, "update", 2, %{
        authority: "migration",
        new_data: %{},
        old_data: %{city: "Oslo"}
      })

      fill(stood, id, 1, %{label: "Oslo"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "returns the value of a row deleted and restored since", %{id: id} do
      stood = stand([@create, [@delete_city]])
      removal(stood, id, 1, %{city: "Oslo"})
      entry(stood, id, 1, "delete", 2.5, %{old_data: %{}})
      entry(stood, id, 1, "create", 2.6, %{new_data: %{}})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, "Oslo"}
    end

    # The third file leaves the model the first one did.
    test "returns nil when the file's entry without the field names a model of two points", %{
      id: id
    } do
      code = %{@add_note | name: :code}
      delete_code = %{@delete_note | name: :code}
      files = [Enum.concat(@create, [code]), [@add_note], [@delete_note]]

      stood = stand(Enum.concat(files, [[@delete_city, delete_code]]))
      removal(stood, id, 3, %{code: "N1"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The second and the fourth file both delete the code.
    test "is unknown when the entry without the field can be of another file's removal", %{id: id} do
      code = %{@add_note | name: :code}
      delete_code = %{@delete_note | name: :code}
      create = Enum.concat(@create, [code])

      stood = stand([create, [delete_code], [code], [@delete_city, delete_code]])
      removal(stood, id, 3, %{code: "N1"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "returns nil when a later file leaves the model of the one that only filled the row", %{
      id: id
    } do
      stood = stand([@create, [@fill_label, @delete_city], [@add_note], [@delete_note]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: nil}})
      fill(stood, id, 1, %{label: "none"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The second file changes the code's type and the third one changes it back.
    test "returns nil when another file at the entry's model only changes a type", %{id: id} do
      code = %{@add_note | name: :code}
      delete_code = %{@delete_note | name: :code}

      retype =
        &%{op: :update_attribute, entity_type: Visit, name: :code, changes: [type: &1]}

      files = [Enum.concat(@create, [code]), [retype.(:integer)], [retype.(:string)]]
      stood = stand(Enum.concat(files, [[@delete_city, delete_code]]))
      removal(stood, id, 3, %{code: "N1"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == {:ok, nil}
    end

    # The row can have been made after the second file, with a label the fourth one only converted.
    test "is unknown when the row's fill can be a later file's type change", %{id: id} do
      retype =
        &%{op: :update_attribute, entity_type: Visit, name: :label, changes: [type: &1]}

      files = [@create, [@fill_label, @delete_city], [retype.(:integer)], [retype.(:string)]]
      stood = stand(files)
      insert_entry(unplaced_digest(), id, "create", 2.5, %{new_data: %{label: "7"}})
      fill(stood, id, 3, %{label: "7"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown for a field no later file deletes", %{id: id} do
      stood = stand([@create, [@fill_label]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: "Oslo"}})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown when the field had another type at the delete", %{id: id} do
      stood =
        stand([
          @create,
          [%{op: :update_attribute, entity_type: Visit, name: :city, changes: [type: :integer]}],
          [@delete_city]
        ])

      removal(stood, id, 2, %{city: 7})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
      assert value_at_delete(past(stood, id, step: 1), "city", stamp(1.2)) == {:ok, 7}
    end

    test "is unknown when the enum values changed before the delete", %{id: id} do
      kind = %{
        op: :add_attribute,
        entity_type: Visit,
        name: :kind,
        type: :enum,
        opts: [values: [:x, :y]]
      }

      delete = %{op: :delete_attribute, entity_type: Visit, name: :kind}

      # The two values swap names, which leaves the attribute the same ones.
      swap =
        for {from, to} <- [x: :z, y: :x, z: :y],
            do: %{
              op: :rename_enum_value,
              entity_type: Visit,
              attribute: :kind,
              from: from,
              to: to
            }

      same_file = stand([Enum.concat(@create, [kind]), Enum.concat(swap, [delete])])
      removal(same_file, id, 1, %{kind: "x"})

      assert value_at_delete(past(same_file, id), "kind", stamp(1.2)) == {:ok, :x}
      assert value_at_delete(past(same_file, id, step: 3), "kind", stamp(1.2)) == :unknown

      add = %{op: :add_enum_value, entity_type: Visit, attribute: :kind, value: :w, opts: []}
      other_id = Entity.generate_id()
      earlier_file = stand([Enum.concat(@create, [kind]), [add], [delete]])
      removal(earlier_file, other_id, 2, %{kind: "x"})

      assert value_at_delete(past(earlier_file, other_id), "kind", stamp(1.2)) == :unknown

      assert value_at_delete(past(earlier_file, other_id, step: 1), "kind", stamp(1.2)) ==
               {:ok, :x}
    end

    test "is unknown when an enum value was deleted and added again before the delete", %{id: id} do
      kind = %{
        op: :add_attribute,
        entity_type: Visit,
        name: :kind,
        type: :enum,
        opts: [values: [:x, :y]]
      }

      value = %{entity_type: Visit, attribute: :kind, value: :x}

      stood =
        stand([
          Enum.concat(@create, [kind]),
          [Map.put(value, :op, :delete_enum_value)],
          [Map.merge(value, %{op: :add_enum_value, opts: []})],
          [%{op: :delete_attribute, entity_type: Visit, name: :kind}]
        ])

      removal(stood, id, 3, %{kind: "x"})

      assert value_at_delete(past(stood, id), "kind", stamp(1.2)) == :unknown
      assert value_at_delete(past(stood, id, step: 2), "kind", stamp(1.2)) == {:ok, :x}
    end

    test "is unknown when the file changed the field before deleting it", %{id: id} do
      require = %{
        op: :update_attribute,
        entity_type: Visit,
        name: :city,
        changes: [optional: false, default: "none"]
      }

      stood = stand([@create, [require, @delete_city]])
      removal(stood, id, 1, %{other: "x"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "is unknown when the log doesn't reach back to the edit or the file", %{id: id} do
      stood = stand([@create, [@delete_city]], log_starts: 1.5)
      removal(stood, id, 1, %{city: "Oslo"})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
      assert value_at_delete(past(stood, id), "city", stamp(1.61)) == {:ok, "Oslo"}
    end
  end

  # The second file renames the row's type and gives its name to another type, a row of which has the
  # same id.
  describe "late_edit/3" do
    setup do
      [edit: %{entity_type: Visit, field: "city", id: "a", stamp: 5, value: {:ok, "Oslo"}}]
    end

    test "names the field as the file deleting it finds it", %{edit: edit} do
      rename = %{op: :rename_attribute, entity_type: Visit, from: :city, to: :town}
      delete = %{op: :delete_attribute, entity_type: Visit, name: :town}
      %{points: points, steps: steps} = stand([@create, [rename], [delete]])

      assert late_edit(log(points, steps, @batch), 0, edit) ==
               {:ok,
                %{
                  "entity_type" => label(Visit),
                  "field" => "town",
                  "id" => "a",
                  "stamp" => 5,
                  "value" => "Oslo",
                  "version" => version(2)
                }}
    end

    test "leaves out a value that isn't known, or that the file would find in another type", %{
      edit: edit
    } do
      retype = %{
        op: :update_attribute,
        entity_type: Visit,
        name: :city,
        changes: [type: :integer]
      }

      %{points: points, steps: steps} = stand([@create, [retype], [@delete_city]])
      log = log(points, steps, @batch)

      assert {:ok, retyped} = late_edit(log, 0, edit)
      refute is_map_key(retyped, "value")

      assert {:ok, unknown} = late_edit(log, 1, %{edit | value: :unknown})
      refute is_map_key(unknown, "value")
    end

    test "has no name for a field the file deleting it added", %{edit: edit} do
      delete = %{op: :delete_attribute, entity_type: Visit, name: :label}
      %{points: points, steps: steps} = stand([@create, [@fill_label, delete]])

      assert late_edit(log(points, steps, @batch), 1, %{edit | field: "label"}) == :error
    end
  end

  describe "late edits" do
    setup %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      removal(stood, id, 1, %{city: "Oslo"})
      fill(stood, id, 1, %{label: "Oslo"})

      [stood: stood]
    end

    test "are those recorded for the field of the row, in the order they landed", %{
      id: id,
      stood: stood
    } do
      [first, second] = [city_edit(id, 1.7, "Moss"), city_edit(id, 1.5, "Voss")]
      late_landing(stood, id, 2.5, 1, [first])
      late_landing(stood, id, 2.6, 2, [second])
      late_landing(stood, Entity.generate_id(), 2.7, 4, [city_edit(id, 1.8, "Bonn")])

      assert late_edits(past(stood, id, step: 1), "label") == [first, second]
      assert late_edits(past(stood, id, step: 1), "city") == []
    end

    test "leave out those that landed after the batch itself did", %{id: id, stood: stood} do
      late_landing(stood, id, 2.5, 1, [city_edit(id, 1.5, "Moss")])
      late_landing(stood, id, 2.6, @batch.seq, [city_edit(id, 1.6, "Voss")])
      late_landing(stood, id, 2.7, 4, [city_edit(id, 1.7, "Bonn")])

      assert late_edits(past(stood, id, step: 1), "label") == [city_edit(id, 1.5, "Moss")]
    end

    test "count as edits of their field alone", %{id: id, stood: stood} do
      newest = fn edits ->
        newest_edit(%{past(stood, id) | late_edits: edits}, "city", stamp(1.2))
      end

      assert newest.([city_edit(id, 1.7, "Moss"), city_edit(id, 1.5, "Voss")]) ==
               {:ok, stamp(1.7)}

      for other <- [
            city_edit(Entity.generate_id(), 1.7, "Moss"),
            city_edit(id, 1.7, "Moss", %{"entity_type" => label(Address)}),
            city_edit(id, 1.7, "Moss", %{"field" => "town"}),
            city_edit(id, 1.7, "Moss", %{"version" => version(2)})
          ] do
        assert newest.([other]) == {:ok, nil}
      end
    end

    test "give the field the value of the newest one", %{id: id, stood: stood} do
      value = fn edits ->
        value_at_delete(%{past(stood, id) | late_edits: edits}, "city", stamp(1.2))
      end

      assert value.([]) == {:ok, "Oslo"}
      assert value.([city_edit(id, 1.7, "Moss"), city_edit(id, 1.5, "Voss")]) == {:ok, "Moss"}
      assert value.([city_edit(id, 1.7, "Moss"), city_edit(id, 1.7, "Voss")]) == {:ok, "Moss"}
      assert value.([city_edit(id, 1.7, nil)]) == {:ok, nil}

      unknown =
        id
        |> city_edit(1.7, nil)
        |> Map.delete("value")

      assert value.([unknown, city_edit(id, 1.5, "Voss")]) == :unknown
    end

    test "leave the field made from them as filled until it's edited", %{id: id, stood: stood} do
      late_landing(stood, id, 2.5, 1, [city_edit(id, 1.5, "Moss")])
      assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))

      entry(stood, id, 1, "update", 2.6, %{new_data: %{label: "mine"}})
      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end
  end

  # The second file filled only the labels the first one left nil.
  test "a late landing by one file's fill doesn't leave the field as another one filled it", %{
    id: id
  } do
    stood = stand([@create, [@fill_label], [@delete_city]])
    fill(stood, id, 1, %{label: nil})
    fill(stood, id, 2, %{label: "none"})
    late_landing(stood, id, 3.5, 1, [city_edit(id, 1.5, "Moss", %{"version" => version(2)})])

    assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    refute as_filled?(past(stood, id, step: 2), "label", stamp(1.2))
  end

  # The label is made from the city, and is deleted once another field is made from it.
  test "a filled field deleted since isn't as filled once a late edit names it", %{id: id} do
    delete = %{op: :delete_attribute, entity_type: Visit, name: :label}
    title = %{@fill_label | name: :title}
    stood = stand([@create, [@fill_label, @delete_city], [title, delete]])
    fill(stood, id, 1, %{label: "Oslo"})
    fill(stood, id, 2, %{title: "Oslo"})

    assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))

    source = city_edit(id, 1.5, nil, %{"field" => "label", "version" => version(2)})
    late_landing(stood, id, 3.5, 1, [source])

    refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
  end

  describe "a type name given to another type" do
    setup do
      note = %{op: :add_attribute, entity_type: Visit, name: :note, type: :string, opts: []}

      stood =
        stand([
          @create,
          [
            %{op: :rename_entity_type, from: Visit, to: OldVisit},
            %{op: :create_entity_type, entity_type: Visit},
            note
          ],
          [
            %{@fill_label | entity_type: OldVisit},
            %{@delete_city | entity_type: OldVisit},
            %{op: :delete_attribute, entity_type: Visit, name: :note}
          ]
        ])

      [stood: stood]
    end

    test "doesn't count a delete of the other type's row as an edit", %{id: id, stood: stood} do
      entry(stood, id, 1, "delete", 2.5, %{old_data: %{}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, nil}

      entry(stood, id, 1, "delete", 2.4, %{entity_type: OldVisit, old_data: %{}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == {:ok, stamp(2.4)}
    end

    test "leaves a delete unknown when its digest can't say which type it is of", %{
      id: id,
      stood: stood
    } do
      insert_entry(unplaced_digest(), id, "delete", 2.5, %{old_data: %{}})

      assert newest_edit(past(stood, id), "city", stamp(1.2)) == :unknown
      assert newest_edit(past(stood, id), "city", stamp(2.6)) == {:ok, nil}
    end

    test "doesn't take what a file removed of the other type's row for the row's own", %{
      id: id,
      stood: stood
    } do
      removal(stood, id, 2, %{note: "x"})
      entry(stood, id, 2, "create", 3.5, %{entity_type: OldVisit, new_data: %{}})

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end

    test "doesn't take an entry that may be of the other type's row for a sign of the row", %{
      id: id,
      stood: stood
    } do
      insert_entry(unplaced_digest(), id, "create", 2.5, %{new_data: %{}})

      entry(stood, id, 2, "update", 3, %{
        authority: "migration",
        entity_type: OldVisit,
        new_data: %{label: "none"}
      })

      assert value_at_delete(past(stood, id), "city", stamp(1.2)) == :unknown
    end
  end

  describe "as_filled?/3" do
    test "is true for a field only a fill wrote", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      entry(stood, id, 0, "create", 1.1, %{new_data: %{city: "Oslo"}})
      fill(stood, id, 1, %{label: "Oslo"})
      entry(stood, id, 1, "update", 2.5, %{new_data: %{other: 1}})

      assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    test "is true for a field renamed since the fill", %{id: id} do
      rename = %{op: :rename_attribute, entity_type: Visit, from: :label, to: :title}
      stood = stand([@create, [@fill_label], [rename]])
      fill(stood, id, 1, %{label: "Oslo"})

      assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))

      entry(stood, id, 2, "update", 3.5, %{new_data: %{title: "mine"}})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    test "is true when a later file leaves the model the filling one did", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city], [@add_note], [@delete_note]])
      fill(stood, id, 1, %{label: "Oslo"})

      assert as_filled?(past(stood, id, step: 1), "label", stamp(1.2))

      entry(stood, id, 3, "update", 4.5, %{new_data: %{label: "mine"}})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    # The third file makes the label optional, and the fourth one required again, which fills it with its
    # default. An `optional: nil` makes it required too.
    test "is false when a later file leaving the same model fills the field too" do
      change = &%{op: :update_attribute, entity_type: Visit, name: :label, changes: &1}
      add = %{@fill_label | opts: [backfill: "none", default: "none"]}

      for optional <- [false, nil] do
        id = Entity.generate_id()
        files = [@create, [add], [change.(optional: true)], [change.(optional: optional)]]
        stood = stand(files)
        fill(stood, id, 1, %{label: "Oslo"})

        refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
      end
    end

    test "is false without a fill entry of the field", %{id: id} do
      stood = stand([@create, [@fill_label]])
      fill(stood, id, 1, %{other: "Oslo"})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    # The edit has an older time than the fill, and the higher seq.
    test "is false for a field written after the fill", %{id: id} do
      stood = stand([@create, [@fill_label]])
      fill(stood, id, 1, %{label: "Oslo"})
      entry(stood, id, 1, "update", 1.5, %{new_data: %{label: "mine"}})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    test "is false after an entry that can't be read", %{id: id} do
      stood = stand([@create, [@fill_label]])
      fill(stood, id, 1, %{label: "Oslo"})
      insert_entry(unplaced_digest(), id, "update", 2.5, %{new_data: %{other: 1}})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    # An app's own value, which the file only converted.
    test "is false for a field a file only changed the type of", %{id: id} do
      retype = %{
        op: :update_attribute,
        entity_type: Visit,
        name: :city,
        changes: [type: :integer]
      }

      stood = stand([@create, [retype]])
      entry(stood, id, 0, "update", 1.5, %{new_data: %{city: "7"}})
      fill(stood, id, 1, %{city: 7})

      refute as_filled?(past(stood, id), "city", stamp(1.2))
    end

    test "is false for a field written between two fills of it", %{id: id} do
      stood = stand([@create, [@fill_label], [@delete_city]])
      fill(stood, id, 1, %{label: "Oslo"})
      entry(stood, id, 1, "update", 2.5, %{new_data: %{label: nil}})
      fill(stood, id, 2, %{label: "none"})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    # The row was made after the first file, so only the second one filled it.
    test "is false for a field another file than the step's filled", %{id: id} do
      stood = stand([@create, [@fill_label], [@delete_city]])
      entry(stood, id, 1, "create", 2.2, %{new_data: %{label: "mine"}})
      entry(stood, id, 1, "update", 2.5, %{new_data: %{label: nil}})
      fill(stood, id, 2, %{label: "none"})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end

    test "is false for a fill of a file the batch was built after", %{id: id} do
      stood = stand([@create, [@fill_label], [@delete_city]], place: 1)
      fill(stood, id, 1, %{label: "Oslo"})

      refute as_filled?(past(stood, id), "label", stamp(2.2))
    end

    test "is false for a field its file filled twice", %{id: id} do
      tighten = %{
        op: :update_attribute,
        entity_type: Visit,
        name: :label,
        changes: [optional: false]
      }

      stood = stand([@create, [@fill_label, tighten]])
      fill(stood, id, 1, %{label: "Oslo"})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
      refute as_filled?(past(stood, id, step: 2), "label", stamp(1.2))
    end

    test "is false when the log starts after the edit", %{id: id} do
      stood = stand([@create, [@fill_label]], log_starts: 1.5)
      fill(stood, id, 1, %{label: "Oslo"})

      refute as_filled?(past(stood, id, step: 1), "label", stamp(1.2))
    end
  end

  describe "left_since?/4" do
    @fill_town %{
      op: :add_attribute,
      entity_type: Address,
      name: :town,
      type: :string,
      opts: [optional: true]
    }

    @old_visit [
      %{op: :create_entity_type, entity_type: Address},
      %{op: :create_entity_type, entity_type: OldVisit},
      %{
        op: :add_relationship,
        entity_type: OldVisit,
        name: :place,
        type: Address,
        opts: [optional: true]
      }
    ]

    @renames [
      %{op: :rename_entity_type, from: OldVisit, to: Visit},
      %{op: :rename_relationship, entity_type: Visit, from: :place, to: :address}
    ]

    defp copy do
      %{server_written_at: at(0.5)}
      |> insert_oplog_row()
      |> Oplog.place()
      |> Cursor.encode(Oplog.sync_tokens_digest(), "0", "0", 0)
    end

    # Of an edit made half an hour after the first file. The address's fill is the last step.
    defp left_since?(stood, id, copy), do: left_by?(stood, id, copy, {Visit, :address})

    defp left_by?(stood, id, copy, reference) do
      stood.points
      |> log(stood.steps, Map.put(@batch, :copy, copy))
      |> left_since?(
        %{place: length(stood.steps) - 1, reference: reference},
        id,
        stamp(1.5)
      )
    end

    # A delete of a row that pointed at the given one, under the model of the file at the given place.
    defp leaving(stood, id, place, hours, type, field) do
      entry(stood, Entity.generate_id(), place, "delete", hours, %{
        entity_type: type,
        old_data: %{field => id}
      })
    end

    test "reads the to-one by the name each entry's model has for it", %{id: id} do
      for {place, type, field, left?} <- [
            {0, OldVisit, "place_id", true},
            {1, Visit, "address_id", true},
            {0, Visit, "address_id", false},
            {1, OldVisit, "place_id", false}
          ] do
        stood = stand([@old_visit, @renames, [@fill_town]])
        copy = copy()
        leaving(stood, id, place, 2.5, type, field)

        assert left_since?(stood, id, copy) == left?
        refute left_since?(stood, Entity.generate_id(), copy)
      end
    end

    test "is false for an entry that landed after the file, whatever its model", %{id: id} do
      stood = stand([@old_visit, @renames, [@fill_town]])
      copy = copy()
      fill(stood, id, 2, %{town: "Oslo"})
      leaving(stood, id, 1, 3.5, Visit, "address_id")

      refute left_since?(stood, id, copy)
    end

    test "reads on past what an earlier file logged under a model a later one leaves again", %{
      id: id
    } do
      create = Enum.concat(@old_visit, [%{@add_note | entity_type: OldVisit}])
      delete_note = %{@delete_note | entity_type: OldVisit}
      delete_town = %{op: :delete_attribute, entity_type: Address, name: :town}

      for {files, removed_by} <- [
            {[create, [delete_note], [%{@add_note | entity_type: OldVisit}], [@fill_town]], 1},
            {[@old_visit, [@fill_town], [delete_town], [@fill_town]], 2}
          ] do
        stood = stand(files)
        copy = copy()
        removal(stood, Entity.generate_id(), removed_by, %{note: "gone"})
        refute left_by?(stood, id, copy, {OldVisit, :place})

        leaving(stood, id, 2, 3.5, OldVisit, "place_id")
        assert left_by?(stood, id, copy, {OldVisit, :place})
      end
    end

    test "is false for a to-one that pointed at another type then", %{id: id} do
      retarget = %{
        op: :update_relationship,
        entity_type: Visit,
        name: :address,
        changes: [type: Address]
      }

      [address, visit, place] = @old_visit

      stood =
        stand([
          [address, visit, Map.put(place, :type, OldVisit)],
          Enum.concat(@renames, [retarget]),
          [@fill_town]
        ])

      copy = copy()
      leaving(stood, id, 0, 1.6, OldVisit, "place_id")
      refute left_since?(stood, id, copy)

      leaving(stood, id, 1, 2.5, Visit, "address_id")
      assert left_since?(stood, id, copy)
    end

    test "is false without a copy that names a place in the log below the entry", %{id: id} do
      stood = stand([@old_visit, @renames, [@fill_town]])
      copy = copy()
      leaving(stood, id, 1, 2.5, Visit, "address_id")

      assert left_since?(stood, id, copy)
      refute left_since?(stood, id, nil)
      refute left_since?(stood, id, "unreadable")
      refute left_since?(stood, id, copy())
    end

    test "is false when the log starts after the edit", %{id: id} do
      stood = stand([@old_visit, @renames, [@fill_town]], log_starts: 1.45)
      copy = copy()
      leaving(stood, id, 1, 2.5, Visit, "address_id")

      refute left_since?(stood, id, copy)
    end
  end

  describe "only_filled_since?/2" do
    defp left?(stood, id, hours) do
      stood
      |> past(id, step: length(stood.steps))
      |> only_filled_since?(stamp(hours))
    end

    test "is true for a row last changed before the stamp", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      fill(stood, id, 1, %{label: "Oslo"})
      entry(stood, id, 0, "update", 1.4, %{new_data: %{city: "Oslo"}})

      assert left?(stood, id, 1.5)
      refute left?(stood, id, 1.4)
      refute left?(stood, id, 1.3)
    end

    test "is false for a row created or deleted since, whatever the model" do
      stood = stand([@create, [@fill_label, @delete_city]])

      for op <- ["create", "delete", "update"], digest <- [unplaced_digest(), Model.digest()] do
        ModelHistory.record_model(digest, Model.empty(), "0.5.0")

        id = Entity.generate_id()
        fill(stood, id, 1, %{label: "Oslo"})
        assert left?(stood, id, 1.3)

        insert_entry(digest, id, op, 1.4, %{})
        refute left?(stood, id, 1.3)
      end
    end

    test "is false without a fill of a file after the batch's point", %{id: id} do
      stood = stand([@create, [@fill_label, @delete_city]])
      refute left?(stood, id, 1.3)

      later = stand([@create, [@fill_label], [@delete_city]], place: 1)
      fill(later, id, 1, %{label: "Oslo"})

      refute left?(later, id, 2.2)
    end

    test "is false for a row a file only changed the type of a field of" do
      retype = %{
        op: :update_attribute,
        entity_type: Visit,
        name: :city,
        changes: [type: :integer]
      }

      stood = stand([@create, [@fill_label, retype]])

      for {new_data, left?} <- [{%{city: 7}, false}, {%{city: 7, label: "Oslo"}, true}] do
        id = Entity.generate_id()
        fill(stood, id, 1, new_data)

        assert left?(stood, id, 1.3) == left?
      end
    end

    # The third file deletes the code and adds an integer one, which the fourth one makes a string, so the
    # second one's model is there again.
    test "is false for a row a file changed the type of a field added again of", %{id: id} do
      code = %{@add_note | name: :code}
      again = [%{@delete_note | name: :code}, %{code | type: :integer}]
      retype = %{op: :update_attribute, entity_type: Visit, name: :code, changes: [type: :string]}

      stood = stand([@create, [code], again, [retype]])
      fill(stood, id, 3, %{code: "7"})

      refute left?(stood, id, 1.3)
    end

    test "follows the row's type through renames", %{id: id} do
      rename = %{op: :rename_entity_type, from: OldVisit, to: Visit}
      [address | visit] = @create
      create = [address | Enum.map(visit, &%{&1 | entity_type: OldVisit})]

      stood = stand([create, [%{@fill_label | entity_type: OldVisit}], [rename]])
      old = %{authority: "migration", entity_type: OldVisit, new_data: %{label: "Oslo"}}
      entry(stood, id, 1, "update", 2, old)

      assert left?(stood, id, 1.3)

      entry(stood, id, 0, "update", 1.4, %{entity_type: OldVisit, new_data: %{city: "Oslo"}})

      refute left?(stood, id, 1.3)
    end

    # An old update of the to-one lands as links, which are no entries of the row.
    test "is false for a row with a to-one widened since", %{id: id} do
      widen = %{
        op: :update_relationship,
        entity_type: Visit,
        name: :address,
        changes: [type: [Address]]
      }

      for {ops, left?} <- [{[@fill_label], true}, {[@fill_label, widen], false}] do
        stood = stand([Enum.concat(@create, [@add_address]), ops])
        fill(stood, id, 1, %{label: "Oslo"})

        assert left?(stood, id, 1.3) == left?
      end
    end

    test "is false when the log doesn't reach back to the stamp", %{id: id} do
      stood = stand([@create, [@fill_label]], log_starts: 1.5)
      fill(stood, id, 1, %{label: "Oslo"})

      refute left?(stood, id, 1.3)
    end
  end
end
