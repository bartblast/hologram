defmodule Hologram.DB.ModelHistoryTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.ModelHistory

  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migrator
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Role.Module1, as: RoleModule1

  # The suite's own model is recorded when its database is built, so the tests record others.
  defp model, do: Model.from_modules([Module13, Module14, Module2], [RoleModule1])

  defp rows(digest) do
    statement = """
    SELECT "id", "digest", "recorded_at", "hologram_version"
    FROM "hologram_system"."data_model"
    WHERE "digest" = $1
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [Base.decode16!(digest, case: :lower)])

    rows
  end

  describe "decode_digest/1" do
    test "returns the bytes as lowercase hex" do
      assert decode_digest(<<0, 10, 171, 255>>) == "000aabff"
    end

    test "gives back an encoded digest" do
      digest = Model.digest(model())

      assert digest
             |> encode_digest()
             |> decode_digest() == digest
    end
  end

  describe "decode_version/1" do
    test "returns the digits of the number" do
      assert decode_version(20_260_813_091_522) == "20260813091522"
    end

    test "puts the leading zeros back" do
      assert decode_version(1) == "00000000000001"
    end
  end

  describe "encode_digest/1" do
    test "returns the bytes the hex text stands for" do
      assert encode_digest("000aabff") == <<0, 10, 171, 255>>
    end

    test "raises for text that isn't lowercase hex" do
      assert_raise ArgumentError, fn -> encode_digest("h1") end
      assert_raise ArgumentError, fn -> encode_digest("AB") end
    end
  end

  describe "encode_version/1" do
    test "returns the number the digits make" do
      assert encode_version("20260813091522") == 20_260_813_091_522
    end

    test "drops the leading zeros" do
      assert encode_version("00000000000001") == 1
    end
  end

  describe "fetch_migrations/0" do
    test "returns the recorded migrations ordered by version" do
      ops = [%{op: :create_entity, entity: MyApp.Task, line: 4}]
      later = %{version: "20260813142237", ops: [], source_code: "later"}
      earlier = %{version: "20260813091522", ops: ops}

      Migrator.record_applied(later, ~U[2026-08-13 14:30:00.000000Z], "0.6.0", model())
      Migrator.record_applied(earlier, ~U[2026-08-13 09:30:00.000000Z], "0.5.0", Model.empty())

      assert fetch_migrations() == [
               %{
                 applied_at: ~U[2026-08-13 09:30:00.000000Z],
                 data_model_digest: Model.digest(Model.empty()),
                 hologram_version: "0.5.0",
                 ops: ops,
                 source_code: nil,
                 version: "20260813091522"
               },
               %{
                 applied_at: ~U[2026-08-13 14:30:00.000000Z],
                 data_model_digest: Model.digest(model()),
                 hologram_version: "0.6.0",
                 ops: [],
                 source_code: "later",
                 version: "20260813142237"
               }
             ]
    end

    test "returns the ops of a compiled migration as it holds them, with a regex as a tuple" do
      module =
        compile_migration("20260813091522", """
        rename_entity Hologram.Test.ModelHistoryGone.Old, Hologram.Test.ModelHistoryGone.New
        delete_entity Hologram.Test.ModelHistoryGone.Archive

        modify_entity Hologram.Test.ModelHistoryGone.New do
          rename_attribute :name, :title
          add_attribute :code, :string, optional: true, format: ~r/^[A-Z]+$/i
          add_attribute :due_on, :date, default: ~D[2026-08-13]
          add_attribute :rank, :integer, backfill: 7
          add_attribute :label, :string, backfill: coalesce(title, "none")
          add_attribute :slug, :string, backfill: fn title -> String.downcase(title) end
        end
        """)

      %{ops: ops} = migration = module.__hologram_migration__()

      Migrator.record_applied(migration, DateTime.utc_now(), "0.5.0", Model.empty())

      # A module of its own per compile, so it's gone like the one of a removed file.
      :code.purge(module)
      :code.delete(module)

      assert [%{ops: read_ops}] = fetch_migrations()

      expected_ops =
        Enum.map(ops, fn
          %{name: :code} = op ->
            %{op | opts: [optional: true, format: {:regex, "^[A-Z]+$", [:caseless]}]}

          op ->
            op
        end)

      assert read_ops == expected_ops
      assert Enum.map(read_ops, & &1.line) == [4, 5, 8, 9, 10, 11, 12, 13]

      assert [%{term: {:function, ^module, _name, [:title]}}] =
               for(%{name: :slug, opts: opts} <- read_ops, do: opts[:backfill])
    end

    test "returns a version with its leading zeros" do
      migration = %{version: "00000000000001", ops: []}

      Migrator.record_applied(migration, DateTime.utc_now(), "0.5.0", Model.empty())

      assert [%{version: "00000000000001"}] = fetch_migrations()
    end

    test "returns an empty list for a database with no recorded migration" do
      assert fetch_migrations() == []
    end
  end

  describe "fetch_model/1" do
    test "returns the recorded model with the Hologram version that shaped it" do
      record_model(model(), "0.5.0")

      data_model_digest = Model.digest(model())

      assert {:ok, %{hologram_version: "0.5.0", model: read_model} = fetched} =
               fetch_model(data_model_digest)

      assert fetched == %{hologram_version: "0.5.0", model: model()}
      assert Model.digest(read_model) == data_model_digest
    end

    test "returns a model naming modules that don't exist" do
      missing_model = %{
        Model.empty()
        | entities: %{
            Hologram.Test.ModelHistoryMissing => %{
              attributes: [{:title, :string, [format: {:regex, "@", [:caseless]}]}],
              relationships: [],
              roles: [],
              uniques: []
            }
          }
      }

      record_model(missing_model, "0.5.0")

      assert {:ok, %{model: ^missing_model}} = fetch_model(Model.digest(missing_model))
    end

    test "returns :error for a digest no model is recorded under" do
      assert fetch_model(Model.digest(model())) == :error
    end

    test "raises for a digest that isn't hex" do
      assert_raise ArgumentError, fn -> fetch_model("unknown") end
    end

    test "returns the suite's own model, which building its database recorded" do
      assert fetch_model(Model.digest()) ==
               {:ok,
                %{
                  hologram_version: to_string(Application.spec(:hologram, :vsn)),
                  model: Model.current()
                }}
    end
  end

  describe "model_id/1" do
    test "returns the ID of the model recorded under the digest" do
      data_model_digest = Model.digest(model())
      record_model(data_model_digest, model(), "0.5.0")

      assert [[id, _digest, _recorded_at, _hologram_version]] = rows(data_model_digest)
      assert model_id(data_model_digest) == id
    end

    test "returns nil for a digest no model is recorded under" do
      assert model_id(Model.digest(model())) == nil
    end

    test "raises for a digest that isn't hex" do
      assert_raise ArgumentError, fn -> model_id("unknown") end
    end
  end

  describe "record_model/2" do
    test "records the model under its digest" do
      assert record_model(model(), "0.5.0") == :ok

      assert {:ok, %{model: read_model}} = fetch_model(Model.digest(model()))
      assert read_model == model()
    end
  end

  describe "record_model/3" do
    test "records the model under the bytes of the given digest, with the app server's time" do
      data_model_digest = Model.digest(model())
      digest_bytes = Base.decode16!(data_model_digest, case: :lower)

      before_time = DateTime.utc_now(:microsecond)
      assert record_model(data_model_digest, model(), "0.5.0") == :ok
      after_time = DateTime.utc_now(:microsecond)

      assert [[_id, ^digest_bytes, recorded_at, "0.5.0"]] = rows(data_model_digest)
      assert DateTime.compare(recorded_at, before_time) in [:eq, :gt]
      assert DateTime.compare(recorded_at, after_time) in [:eq, :lt]
    end

    test "leaves a recorded digest as it is" do
      data_model_digest = Model.digest(model())

      record_model(data_model_digest, model(), "0.5.0")
      recorded = rows(data_model_digest)

      assert record_model(data_model_digest, model(), "0.6.0") == :ok

      assert rows(data_model_digest) == recorded
      assert {:ok, %{hologram_version: "0.5.0"}} = fetch_model(data_model_digest)
    end

    test "rolls back with the caller's transaction" do
      data_model_digest = Model.digest(model())

      assert {:error, :undo} =
               Connection.transaction(fn ->
                 record_model(data_model_digest, model(), "0.5.0")
                 assert {:ok, _fetched} = fetch_model(data_model_digest)

                 Connection.rollback(:undo)
               end)

      assert fetch_model(data_model_digest) == :error
    end
  end
end
