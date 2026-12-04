defmodule Hologram.DB.ModelHistoryTest do
  use Hologram.Test.FixtureDatabaseCase, async: true

  import Hologram.DB.ModelHistory

  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migrator
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module52
  alias Hologram.Test.Fixtures.Role.Module1, as: RoleModule1

  # The suite's own model is recorded when its database is built, so the tests record others.
  defp model, do: Model.from_modules([Module13, Module14, Module2], [RoleModule1])

  defp rows(digest) do
    statement = """
    SELECT "hologram_version", "recorded_at" FROM "hologram_system"."model" WHERE "digest" = $1
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [digest])

    rows
  end

  # The entries of a map as it's stored, by the name each atom key is stored under.
  defp stored_entries(%{"t" => "m", "d" => entries}) do
    Map.new(entries, fn ["a" <> name, value] -> {name, value} end)
  end

  defp stored_keys(stored_map) do
    stored_map
    |> stored_entries()
    |> Map.keys()
    |> Enum.sort()
  end

  defp stored_term(statement, params) do
    {:ok, %{rows: [[json]]}} = Connection.query(statement, params)
    [_format_version, term] = Jason.decode!(json)

    term
  end

  describe "fetch_migrations/0" do
    test "returns the recorded migrations ordered by version" do
      ops = [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}]
      later = %{version: "20260813142237000", ops: [], source: "later"}
      earlier = %{version: "20260813091522000", ops: ops}

      Migrator.record_applied(later, ~U[2026-08-13 14:30:00.000000Z], "0.6.0", model())
      Migrator.record_applied(earlier, ~U[2026-08-13 09:30:00.000000Z], "0.5.0", Model.empty())

      assert fetch_migrations() == [
               %{
                 applied_at: ~U[2026-08-13 09:30:00.000000Z],
                 hologram_version: "0.5.0",
                 model_digest: Model.digest(Model.empty()),
                 ops: ops,
                 source: nil,
                 version: "20260813091522000"
               },
               %{
                 applied_at: ~U[2026-08-13 14:30:00.000000Z],
                 hologram_version: "0.6.0",
                 model_digest: Model.digest(model()),
                 ops: [],
                 source: "later",
                 version: "20260813142237000"
               }
             ]
    end

    test "returns the ops of a compiled migration as it holds them, with a regex as a tuple" do
      module =
        compile_migration("20260813091522000", """
        rename_entity_type Hologram.Test.ModelHistoryGone.Old, Hologram.Test.ModelHistoryGone.New
        delete_entity_type Hologram.Test.ModelHistoryGone.Archive

        update_entity_type Hologram.Test.ModelHistoryGone.New do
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

    test "returns every kind of term an op can hold as it was" do
      ops = [
        nil,
        true,
        :title,
        9_223_372_036_854_775_807,
        10 ** 2_000,
        1,
        1.0,
        1.0e20,
        -0.0,
        "zażółć",
        "a\0b",
        <<255>>,
        <<5::size(3)>>,
        {:a, %{"t" => "m", {1, 2} => []}},
        ~D[2026-08-13],
        ~T[10:11:12.120],
        ~U[2026-08-13 10:11:12Z],
        ~N[2026-08-13 10:11:12],
        &String.upcase/1,
        %{__struct__: Hologram.Test.ModelHistoryMissing, b: [1.0], a: {:x, "y"}}
      ]

      migration = %{version: "20260813091522000", ops: ops}

      Migrator.record_applied(migration, DateTime.utc_now(), "0.5.0", Model.empty())

      assert [%{ops: read_ops}] = fetch_migrations()

      # Unlike ===, the external representation tells -0.0 from 0.0 on every OTP release.
      assert :erlang.term_to_binary(read_ops, [:deterministic, minor_version: 2]) ==
               :erlang.term_to_binary(ops, [:deterministic, minor_version: 2])
    end

    test "returns an empty list for a database with no recorded migration" do
      assert fetch_migrations() == []
    end
  end

  describe "fetch_model/1" do
    test "returns the recorded model with the Hologram version that shaped it" do
      record_model(model(), "0.5.0")

      model_digest = Model.digest(model())

      assert {:ok, %{hologram_version: "0.5.0", model: read_model} = fetched} =
               fetch_model(model_digest)

      assert fetched == %{hologram_version: "0.5.0", model: model()}
      assert Model.digest(read_model) == model_digest
    end

    test "returns a model with options of every kind, its digest the same" do
      defmodule InlineModelFixture do
        use Hologram.Entity

        attribute :code, :string, format: ~r/^[A-Z]+$/i
        attribute :due_on, :date, default: ~D[2026-08-13]
        attribute :kind, :enum, values: [:big, :small], default: :big
        attribute :ratio, :float, default: 1.0e20
        attribute :starts_at, :datetime, default: ~U[2026-08-13 10:11:12.123456Z]
      end

      entity_types = [Module1, Module13, Module14, Module2, Module52, InlineModelFixture]
      model = Model.from_modules(entity_types, [RoleModule1])
      model_digest = Model.digest(model)

      record_model(model, "0.5.0")

      assert {:ok, %{model: read_model}} = fetch_model(model_digest)
      assert read_model == model
      assert Model.digest(read_model) == model_digest
    end

    test "returns a model naming modules that don't exist" do
      missing_model = %{
        Model.empty()
        | entity_types: %{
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
      assert fetch_model("unknown") == :error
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

  describe "record_model/2" do
    test "records the model under its digest" do
      assert record_model(model(), "0.5.0") == :ok

      assert {:ok, %{model: read_model}} = fetch_model(Model.digest(model()))
      assert read_model == model()
    end
  end

  describe "record_model/3" do
    test "records the model under the given digest, with the time" do
      model_digest = Model.digest(model())

      assert record_model(model_digest, model(), "0.5.0") == :ok

      assert [["0.5.0", %DateTime{}]] = rows(model_digest)
    end

    test "leaves a recorded digest as it is" do
      model_digest = Model.digest(model())

      record_model(model_digest, model(), "0.5.0")
      recorded = rows(model_digest)

      assert record_model(model_digest, model(), "0.6.0") == :ok

      assert rows(model_digest) == recorded
      assert {:ok, %{hologram_version: "0.5.0"}} = fetch_model(model_digest)
    end

    test "rolls back with the caller's transaction" do
      model_digest = Model.digest(model())

      assert {:error, :undo} =
               Connection.transaction(fn ->
                 record_model(model_digest, model(), "0.5.0")
                 assert {:ok, _fetched} = fetch_model(model_digest)

                 Connection.rollback(:undo)
               end)

      assert fetch_model(model_digest) == :error
    end
  end

  # What's recorded is read by every later version, so a key renamed in the code alone would leave
  # the rows already there unreadable.
  describe "key names in the database" do
    test "a recorded model and a recorded migration keep theirs" do
      module =
        compile_migration("20260813091522000", """
        create_entity_type MyApp.Task
        create_role MyApp.Admin
        delete_role_grants()
        rename_entity_type MyApp.Old, MyApp.New
        resolve! :user_entity_type, from: MyApp.User, to: MyApp.Account
        set_user_entity_type MyApp.Account
        update_role MyApp.Admin, extends: [MyApp.Member]

        update_entity_type MyApp.Task do
          add_attribute :title, :string
          add_enum_value :status, :done
          add_unique [:title]
          rename_attribute :name, :label
          rename_enum_value :status, :open, :new
          reorder_enum_values :status, [:new, :done]
          update_attribute :label, optional: true
        end
        """)

      Migrator.record_applied(
        module.__hologram_migration__(),
        DateTime.utc_now(),
        "0.5.0",
        model()
      )

      stored_model =
        stored_term(
          ~s'SELECT "term"::text FROM "hologram_system"."model" WHERE "digest" = $1',
          [Model.digest(model())]
        )

      assert stored_keys(stored_model) == [
               "entity_types",
               "role_grant",
               "roles",
               "system_attributes",
               "user_entity_type"
             ]

      %{"entity_types" => %{"t" => "m", "d" => entity_types}, "role_grant" => role_grant} =
        stored_entries(stored_model)

      assert length(entity_types) == 3

      for [_entity_type, entry] <- entity_types do
        assert stored_keys(entry) == ["attributes", "relationships", "roles", "uniques"]
      end

      assert stored_keys(role_grant) == ["attributes", "identity", "relationships"]

      %{"t" => "l", "d" => stored_ops} =
        stored_term(
          ~s'SELECT "ops"::text FROM "hologram_system"."migration" WHERE "version" = $1',
          ["20260813091522000"]
        )

      ops_keys =
        Enum.map(stored_ops, fn op ->
          %{"op" => "a" <> name} = stored_entries(op)
          {name, stored_keys(op) -- ["line", "op"]}
        end)

      assert ops_keys == [
               {"create_entity_type", ["entity_type"]},
               {"create_role", ["opts", "role"]},
               {"delete_role_grants", []},
               {"rename_entity_type", ["from", "to"]},
               {"resolve!", ["kind", "payload"]},
               {"set_user_entity_type", ["entity_type"]},
               {"update_role", ["changes", "role"]},
               {"add_attribute", ["entity_type", "name", "opts", "type"]},
               {"add_enum_value", ["attribute", "entity_type", "opts", "value"]},
               {"add_unique", ["entity_type", "fields"]},
               {"rename_attribute", ["entity_type", "from", "to"]},
               {"rename_enum_value", ["attribute", "entity_type", "from", "to"]},
               {"reorder_enum_values", ["attribute", "entity_type", "values"]},
               {"update_attribute", ["changes", "entity_type", "name"]}
             ]
    end
  end
end
