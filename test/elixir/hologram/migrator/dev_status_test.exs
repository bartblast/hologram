defmodule Hologram.Migrator.DevStatusTest do
  # Whether the dev database matches the finalized migrations, the migration draft and the data
  # model.
  #
  # The scratch tier, since the database has to have run the migrations and applied a draft the way
  # the dev database does, which takes sessions of their own.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded. It also stores the status in a persistent term.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import Hologram.Migrator.Dev

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migrator
  alias Hologram.Runtime.Serializer

  @context %{
    otp_app: "hologram",
    env: "test",
    hologram_version: "0.5.0"
  }

  @create %{
    version: "20260813091522000",
    path: "app/migrations/20260813091522000.ex",
    ops: [
      %{op: :create_entity_type, entity_type: MyApp.Task, line: 3},
      %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :title,
        type: :string,
        opts: [optional: true],
        line: 4
      }
    ]
  }

  defp add_attribute(name, line \\ 3) do
    %{
      op: :add_attribute,
      entity_type: MyApp.Task,
      name: name,
      type: :integer,
      opts: [optional: true],
      line: line
    }
  end

  # A required city on MyApp.Task with the given options, filled by its default where no backfill
  # does.
  defp add_city(opts, line \\ 3) do
    %{
      op: :add_attribute,
      entity_type: MyApp.Task,
      name: :city,
      type: :string,
      opts: [default: "Rome"] ++ opts,
      line: line
    }
  end

  # The dev database applying the whole of a draft of the given ops.
  defp apply_draft(ops, model) do
    ops
    |> draft()
    |> Migrator.apply_draft_ops!(ops, model, @context)
  end

  defp draft(ops) do
    %{
      version: :draft,
      path: "app/migrations/draft.ex",
      ops: ops,
      source_code: "defmodule MyApp.Migrations.Draft do\nend\n"
    }
  end

  # A migration compiled from the given body, with the text it compiled from, as the files give.
  defp compiled_migration(version, body) do
    module = compile_migration(version, body)

    source_code = """
    defmodule #{inspect(module)} do
      use Hologram.Migration

    #{body}
    end
    """

    Map.put(module.__hologram_migration__(), :source_code, source_code)
  end

  defp fold(ops_lists) do
    Enum.reduce(ops_lists, Model.empty(), &Model.fold(&2, &1))
  end

  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops}
  end

  # A database the finalized migrations built: MyApp.Task with an optional title.
  # Whether the process is alive and inside :global, as one waiting for a lock is.
  defp waits_in_global?(pid) do
    case Process.info(pid, :current_stacktrace) do
      {:current_stacktrace, stacktrace} ->
        Enum.any?(stacktrace, &match?({:global, _fun, _arity, _location}, &1))

      nil ->
        false
    end
  end

  setup %{scratch: scratch} do
    model = fold([@create.ops])

    route(scratch, fn -> :ok = Migrator.run([@create], model, @context) end)

    on_exit(fn -> :persistent_term.erase({Hologram.Migrator.Dev, :status}) end)

    [model: model]
  end

  describe "status/4" do
    test "is in step when the database ran every finalized migration and there's no draft", %{
      model: model,
      scratch: scratch
    } do
      # A mismatch stored first, so the in-step status has to replace it rather than read as unset.
      uncovered_model = fold([@create.ops, [add_attribute(:rank)]])

      route(scratch, fn ->
        assert status([@create], nil, uncovered_model, @context) == :mismatch
        assert stored_status() == :mismatch

        assert status([@create], nil, model, @context) == :in_step
      end)

      assert stored_status() == :in_step
    end

    test "is in step when the database applied the whole draft, on whatever lines its ops are", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority)]
      ops = [add_attribute(:priority, 7)]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :in_step
      end)
    end

    test "says a rebuild is needed when schema reconciliation manages the database", %{
      model: model,
      scratch: scratch
    } do
      route(scratch, fn ->
        SchemaReconciler.write_marker(%{
          SchemaReconciler.read_marker()
          | managed_by: "reconciliation"
        })

        assert status([@create], nil, model, @context) == :rebuild_needed
      end)

      assert stored_status() == :rebuild_needed
    end

    test "is out of step when the database applied a finalized migration the code doesn't have",
         %{
           scratch: scratch
         } do
      route(scratch, fn ->
        assert status([], nil, Model.empty(), @context) == :out_of_step
      end)

      assert stored_status() == :out_of_step
    end

    test "is out of step when an applied migration's file was edited", %{scratch: scratch} do
      [create_op, _title] = @create.ops
      edited = %{@create | ops: [create_op, add_attribute(:title, 4)]}

      current_model = fold([edited.ops])

      route(scratch, fn ->
        assert status([edited], nil, current_model, @context) == :out_of_step
      end)
    end

    test "is out of step when the database applied a draft and a finalized migration is pending",
         %{
           model: model,
           scratch: scratch
         } do
      applied_ops = [add_attribute(:priority)]
      teammate = migration("20260814080000000", [add_attribute(:rank)])

      current_model = fold([@create.ops, teammate.ops, applied_ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status(
                 [@create, teammate],
                 draft(applied_ops),
                 current_model,
                 @context
               ) == :out_of_step
      end)
    end

    test "is a mismatch when the one pending migration holds the applied draft's ops", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority)]
      finalized = migration("20260814080000000", [add_attribute(:priority, 5)])

      current_model = fold([@create.ops, finalized.ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create, finalized], nil, current_model, @context) ==
                 :mismatch
      end)
    end

    test "is a mismatch when the one pending migration holds the applied draft's ops with a backfill that keeps the rows",
         %{model: model, scratch: scratch} do
      applied_ops = [add_city([])]
      finalized = migration("20260814080000000", [add_city([backfill: "Rome"], 5)])

      current_model = fold([@create.ops, finalized.ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create, finalized], nil, current_model, @context) == :mismatch
      end)
    end

    test "is out of step when two migrations are pending beside the applied draft, one of them holding its ops",
         %{model: model, scratch: scratch} do
      applied_ops = [add_attribute(:priority)]
      finalized = migration("20260814080000000", applied_ops)
      teammate = migration("20260815080000000", [add_attribute(:rank)])
      migrations = [@create, finalized, teammate]

      current_model = fold(Enum.map(migrations, & &1.ops))

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status(migrations, nil, current_model, @context) ==
                 :out_of_step
      end)
    end

    test "is out of step when the draft doesn't begin with the applied draft", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority)]
      ops = [add_attribute(:rank), add_attribute(:priority)]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :out_of_step
      end)
    end

    test "is out of step when an Elixir fn the database applied from the draft was edited", %{
      model: model,
      scratch: scratch
    } do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      applied = compiled_migration("draft", body)
      edited = compiled_migration("draft", String.replace(body, "upcase", "downcase"))

      current_model = fold([@create.ops, applied.ops])

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert status([@create], compiled_migration("draft", body), current_model, @context) ==
                 :in_step

        assert status([@create], edited, current_model, @context) == :out_of_step
      end)
    end

    test "isn't out of step when the draft grew past an applied Elixir fn, a function of the name it calls added",
         %{model: model, scratch: scratch} do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> code(title) end
      end

      defp code(title), do: String.upcase(title)
      """

      grown_body =
        body <>
          """

          update_entity_type MyApp.Task do
            add_attribute :short_code, :string, backfill: fn title -> code(title, 3) end
          end

          defp code(title, length), do: title |> code() |> String.slice(0, length)
          """

      applied = compiled_migration("draft", body)
      current_model = fold([@create.ops, applied.ops])

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert status([@create], compiled_migration("draft", grown_body), current_model, @context) ==
                 :mismatch
      end)
    end

    test "is in step when a constant backfill put on an applied op keeps the rows", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_city([])]
      ops = [add_city(backfill: "Rome")]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :in_step
      end)
    end

    test "is out of step when a constant backfill put on an applied op changes the rows", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_city([])]
      ops = [add_city(backfill: "Paris")]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :out_of_step
      end)
    end

    test "is out of step when the applied ops with a constant backfill edited fail to fold", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_city([])]

      # Refused as it folds: a backfill must carry a value.
      ops = [add_city(backfill: nil)]

      current_model = fold([@create.ops, applied_ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :out_of_step
      end)
    end

    test "is in step when a constant backfill a later applied op overrides is taken off", %{
      model: model,
      scratch: scratch
    } do
      delete_code = %{op: :delete_attribute, entity_type: MyApp.Task, name: :code, line: 4}

      applied_ops = [
        %{add_attribute(:code) | opts: [optional: true, backfill: 7]},
        delete_code
      ]

      ops = [add_attribute(:code), delete_code]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :in_step
      end)
    end

    test "is out of step when an applied Elixir fn was edited beside a constant backfill that keeps the rows",
         %{model: model, scratch: scratch} do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
        add_attribute :city, :string, default: "Rome"
      end
      """

      applied = compiled_migration("draft", body)

      edited =
        compiled_migration(
          "draft",
          body
          |> String.replace("upcase", "downcase")
          |> String.replace(~s(default: "Rome"), ~s(default: "Rome", backfill: "Rome"))
        )

      current_model = fold([@create.ops, applied.ops])

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert status([@create], edited, current_model, @context) == :out_of_step
      end)
    end

    test "takes the one pending migration holding the applied draft's ops for the draft finalized, its Elixir fn rewritten by the formatter",
         %{model: model, scratch: scratch} do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      # As a formatter plugin can rewrite it when finalize formats the file.
      format = &String.replace(&1, "String.upcase(title)", "title |> String.upcase()")

      applied = compiled_migration("draft", body)
      finalized = compiled_migration("20260814080000000", format.(body))
      current_model = fold([@create.ops, applied.ops])
      context = Map.put(@context, :format, format)

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert status([@create, finalized], nil, current_model, context) == :mismatch
      end)
    end

    test "is out of step when the one pending migration holds the applied draft's ops with an Elixir fn edited",
         %{model: model, scratch: scratch} do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      format = &String.replace(&1, "String.upcase(title)", "title |> String.upcase()")

      applied = compiled_migration("draft", body)

      # As another branch's, finalized from a draft of the same ops.
      other = compiled_migration("20260814080000000", String.replace(body, "upcase", "downcase"))

      current_model = fold([@create.ops, applied.ops])
      context = Map.put(@context, :format, format)

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied, applied.ops, model, @context)

        assert status([@create, other], nil, current_model, context) == :out_of_step
      end)
    end

    test "is out of step when the draft is shorter than the applied draft", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority), add_attribute(:rank)]
      ops = [add_attribute(:priority)]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :out_of_step
      end)
    end

    test "is out of step when the database applied a draft and there's none", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority)]

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], nil, model, @context) == :out_of_step
      end)
    end

    test "is a mismatch when a finalized migration is pending and the database applied no draft",
         %{
           scratch: scratch
         } do
      later = migration("20260814080000000", [add_attribute(:rank)])

      current_model = fold([@create.ops, later.ops])

      route(scratch, fn ->
        assert status([@create, later], nil, current_model, @context) ==
                 :mismatch
      end)

      assert stored_status() == :mismatch
    end

    test "is a mismatch when the draft has an unanswered question", %{
      model: model,
      scratch: scratch
    } do
      ops = [%{op: :resolve!, kind: :rename_or_replace, payload: [], line: 3}]

      route(scratch, fn ->
        assert status([@create], draft(ops), model, @context) == :mismatch
      end)
    end

    test "is a mismatch when the draft has ops the database hasn't applied", %{
      model: model,
      scratch: scratch
    } do
      applied_ops = [add_attribute(:priority)]
      ops = [add_attribute(:priority), add_attribute(:rank)]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        apply_draft(applied_ops, model)

        assert status([@create], draft(ops), current_model, @context) == :mismatch
      end)
    end

    test "is a mismatch when the database applied no draft and there's one", %{scratch: scratch} do
      ops = [add_attribute(:priority)]

      current_model = fold([@create.ops, ops])

      route(scratch, fn ->
        assert status([@create], draft(ops), current_model, @context) ==
                 :mismatch
      end)
    end

    test "is a mismatch when the migrations and the draft don't produce the data model", %{
      scratch: scratch
    } do
      current_model = fold([@create.ops, [add_attribute(:rank)]])

      route(scratch, fn ->
        assert status([@create], nil, current_model, @context) ==
                 :mismatch
      end)
    end

    test "is a mismatch when folding the migrations and the draft raises", %{
      model: model,
      scratch: scratch
    } do
      ops = [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}]

      ops_lists = [@create.ops, ops]

      assert catch_error(fold(ops_lists))

      # The database can't apply such ops, so the row says it did, as one a Hologram version
      # folding differently could have written.
      route(scratch, fn ->
        apply_draft([], model)

        {:ok, _result} =
          Connection.query(~s(UPDATE "hologram_system"."draft" SET "ops" = $1::text::jsonb), [
            Serializer.serialize_for_storage!(ops)
          ])

        assert status([@create], draft(ops), model, @context) == :mismatch
      end)
    end
  end

  describe "status/4 beside another status/4" do
    test "stores the status computed last, not one computed before it and stored after it", %{
      model: model,
      scratch: scratch
    } do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :code, :string, backfill: fn title -> String.upcase(title) end
      end
      """

      applied = compiled_migration("draft", body)
      finalized = compiled_migration("20260814080000000", body)
      current_model = fold([@create.ops, applied.ops])
      test_pid = self()

      # Pauses the first status in its computation, once it read the database.
      format = fn text ->
        if !Process.get(:paused?) do
          Process.put(:paused?, true)
          send(test_pid, {:computing, self()})

          receive do
            :go -> :ok
          end
        end

        text
      end

      route(scratch, fn -> Migrator.apply_draft_ops!(applied, applied.ops, model, @context) end)

      first =
        Task.async(fn ->
          route(scratch, fn ->
            status([@create, finalized], nil, current_model, Map.put(@context, :format, format))
          end)
        end)

      assert_receive {:computing, first_pid}

      # Computed after the first: no draft beside the applied one is out of step.
      second =
        Task.async(fn -> route(scratch, fn -> status([@create], nil, model, @context) end) end)

      # Waiting for the status lock the first holds, so it stores after the first.
      wait_until(fn -> waits_in_global?(second.pid) end, 5_000)
      send(first_pid, :go)

      assert Task.await(first) == :mismatch
      assert Task.await(second) == :out_of_step

      assert stored_status() == :out_of_step
    end
  end

  describe "status/4 beside a run" do
    test "reads the applied migrations and the applied draft from one state of the database", %{
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      finalized = migration("20260814080000000", [add_attribute(:rank)])
      draft_ops = [add_attribute(:priority)]
      finalized_model = fold([@create.ops, finalized.ops])
      current_model = fold([@create.ops, finalized.ops, draft_ops])
      test_pid = self()

      # A run recording the finalized migration as applied, then the draft, in one transaction that
      # holds the draft table until the status read the applied migrations and waits for it.
      run =
        Task.async(fn ->
          {:ok, session} = Postgrex.start_link(scratch_opts)

          route(session, fn ->
            Connection.transaction(fn ->
              Connection.query!(
                ~s(LOCK TABLE "#{Mapper.system_schema()}"."draft" IN ACCESS EXCLUSIVE MODE)
              )

              send(test_pid, :locked)

              receive do
                :commit -> :ok
              end

              Migrator.record_applied(
                finalized,
                DateTime.utc_now(:microsecond),
                @context.hologram_version,
                finalized_model
              )

              Migrator.replace_draft_row(draft(draft_ops), current_model, @context)
            end)
          end)
        end)

      assert_receive :locked

      check =
        Task.async(fn ->
          route(scratch, fn ->
            status([@create, finalized], draft(draft_ops), current_model, @context)
          end)
        end)

      wait_for_blocked_sessions(scratch_opts, 1)
      send(run.pid, :commit)
      assert {:ok, :ok} = Task.await(run)

      # The database before the run: the finalized migration pending and no draft applied.
      assert Task.await(check) == :mismatch

      route(scratch, fn ->
        assert status([@create, finalized], draft(draft_ops), current_model, @context) == :in_step
      end)
    end
  end

  describe "stored_status/0" do
    test "is in step when no status was stored" do
      :persistent_term.erase({Hologram.Migrator.Dev, :status})

      assert stored_status() == :in_step
    end
  end
end
