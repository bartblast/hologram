defmodule Hologram.Migrator.DevRunTest do
  # The generator run: the dev database, the migration draft and the data model brought in step.
  # Also the draft applied after a reset, which runs the generator run's steps up to the amend.
  #
  # The scratch tier, since the run holds the generator key and takes the migration lock on a
  # session of its own, and applies the draft the way the dev database does.
  #
  # async: false - every test of the tier opens raw sessions beside its scratch connection,
  # several in the contention suites, so the tier's modules run one at a time to keep the
  # server's connection count bounded. The run also stores the status in a persistent term, and
  # compiling the draft turns a compiler option on for the whole VM.
  use Hologram.Test.ScratchDatabaseCase, async: false

  import ExUnit.CaptureLog
  import Hologram.Migrator.Dev, except: [apply_draft: 5, finalize: 5, run: 5]

  alias Hologram.DB.Connection
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.Generator
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Value
  alias Hologram.Migrator
  alias Hologram.Migrator.Dev
  alias Hologram.Reflection

  @context %{
    otp_app: "hologram",
    env: "dev",
    hologram_version: "0.5.0"
  }

  # Compiled from a file outside a test's draft directory, as migration/2's are.
  @create %{
    version: "20260813091522000",
    path: "app/migrations/20260813091522000.ex",
    ops: [%{op: :create_entity_type, entity_type: MyApp.Task, line: 3}],
    module: __MODULE__
  }

  # The unique index of unique_slug/1's attribute.
  @slug_index "my_app_task_slug_$uidx"

  # The index plan's for parent_relationship/1's reference.
  @parent_index "my_app_task_parent_id_$idx"

  # Where save_draft_on_fill/1 saves the draft, set by the test using it.
  @saved_draft_key {__MODULE__, :saved_draft}

  # Where trace/2 saves the draft and the text it replaces there, set by the test using it.
  @compile_save_key {__MODULE__, :compile_save}

  # The generator key, frozen in Hologram.Migrator.Dev.
  @generator_lock_key -2_174_484_243_514_013_754

  # Whether a session holds the generator key, in the database the querying session is on.
  @generator_key_taken_sql """
  SELECT EXISTS (
    SELECT 1 FROM pg_locks
    WHERE locktype = 'advisory' AND granted AND objsubid = 1
      AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
      AND ((classid::bigint << 32) | objid::bigint) = $1
  )
  """

  # The migration lock's key, frozen in Hologram.Migrator.
  @migration_lock_key -335_777_576_117_788_795

  @tmp_dir Path.join([Reflection.tmp_dir(), "tests", "migrator", "dev_run"])

  # A backfill function that saves draft.ex while the run applies the draft, as a developer saving
  # it midway would.
  @spec save_draft_on_fill(String.t() | nil) :: String.t()
  def save_draft_on_fill(_title) do
    path = :persistent_term.get(@saved_draft_key)
    File.write!(path, File.read!(path) <> "\n# Saved during the run.\n")

    "filled"
  end

  # A compiler tracer saving draft.ex once as the run compiles the draft it wrote, as a developer
  # saving it right after the run wrote it would. The compile read the file already when the module
  # starts, and the draft's source is read as its compile ends, so it holds the save.
  @spec trace(atom | tuple, Macro.Env.t()) :: :ok
  def trace(:defmodule, env) do
    case :persistent_term.get(@compile_save_key, nil) do
      {path, from, to} ->
        if Path.expand(env.file) == Path.expand(path) do
          :persistent_term.erase(@compile_save_key)
          File.write!(path, String.replace(File.read!(path), from, to))
        end

        :ok

      nil ->
        :ok
    end
  end

  def trace(_event, _env), do: :ok

  defp add_attribute(name, line) do
    %{
      op: :add_attribute,
      entity_type: MyApp.Task,
      name: name,
      type: :string,
      opts: [optional: true],
      line: line
    }
  end

  # The dev database applying the whole of a draft of the given ops.
  defp apply_whole_draft(ops, model) do
    ops
    |> draft()
    |> Migrator.apply_draft_ops!(ops, model, @context)
  end

  # The given draft text with an update_entity_type block on MyApp.Task holding the given line
  # appended to its module.
  defp append_block(text, line) do
    String.replace(
      text,
      ~r/\nend\n\z/,
      normalize_newlines("""

        update_entity_type MyApp.Task do
          #{line}
        end
      end
      """)
    )
  end

  # The draft text of a required city on MyApp.Task, filled by its default.
  defp city_draft_text(opts) do
    normalize_newlines("""
    defmodule #{inspect(opts[:namespace])}.Draft do
      use Hologram.Migration

      update_entity_type MyApp.Task do
        add_attribute :city, :string, default: "Rome"
      end
    end
    """)
  end

  defp cities do
    {:ok, %{rows: rows}} =
      Connection.query(~s|SELECT "city" FROM "hologram_data"."my_app_task"|)

    List.flatten(rows)
  end

  defp zips do
    {:ok, %{rows: rows}} =
      Connection.query(~s|SELECT "zip" FROM "hologram_data"."my_app_task"|)

    List.flatten(rows)
  end

  # A draft of MyApp.Task updated by the given body.
  defp task_draft_text(opts, body) do
    normalize_newlines("""
    defmodule #{inspect(opts[:namespace])}.Draft do
      use Hologram.Migration

      update_entity_type MyApp.Task do
    #{body}
      end
    end
    """)
  end

  # The dev database applying the draft of the given text in a run of its own, past a task that
  # existed before it.
  defp apply_first_run(opts, text, model) do
    insert_task()
    write_draft(opts, text)

    draft =
      opts
      |> draft_path()
      |> Generator.compile_draft()

    Migrator.apply_draft_ops!(draft, draft.ops, model, @context)
  end

  # The run asking which values the rows get for the given attribute, answered with the given
  # default, the value the dev database gave the rows, as the backfill of the attribute's add.
  defp answer_backfill(opts, name, default) do
    path = draft_path(opts)
    draft = Generator.compile_draft(path)
    rows = {cities(), Migrator.draft_row().ops}

    assert {:question, ^path, line} =
             run([@create], draft, model_after(draft.ops), @context, opts)

    lines =
      opts
      |> read_draft()
      |> String.split("\n")

    assert Enum.at(lines, line - 1) =~ "resolve! :backfill, attribute: #{inspect(name)}"
    assert {cities(), Migrator.draft_row().ops} == rows

    answered =
      lines
      |> List.delete_at(line - 1)
      |> Enum.join("\n")
      |> String.replace(
        "add_attribute #{inspect(name)}, :string, default: #{default}\n",
        "add_attribute #{inspect(name)}, :string, default: #{default}, backfill: #{default}\n"
      )

    File.write!(path, answered)
  end

  # The run applying the given second line of a draft past the given first one, which the dev
  # database applied in a run of its own, with no question, since the two leave the rows that
  # existed before the draft as the whole draft does.
  defp assert_second_run_applies(scratch, model, test_dir, first, second) do
    opts = opts!(test_dir)
    path = draft_path(opts)

    route(scratch, fn ->
      apply_first_run(opts, task_draft_text(opts, "    " <> first), model)

      File.write!(path, task_draft_text(opts, "    #{first}\n    #{second}"))
      draft = Generator.compile_draft(path)

      assert run([@create], draft, model_after(draft.ops), @context, opts) == :done
      refute read_draft(opts) =~ "resolve!"
    end)

    assert stored_status() == :in_step
  end

  # A run compacting away the chain holding the draft's first fn backfill, which leaves the second
  # one, and returns the compacted draft's text.
  defp assert_compacts_fn_backfills(scratch, opts) do
    path = draft_path(opts)

    route(scratch, fn ->
      assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
               :done

      text =
        opts
        |> read_draft()
        |> append_block(
          "add_attribute :zone, :string, optional: true, backfill: fn title -> String.trim(title) end"
        )
        |> append_block("delete_attribute :zone")
        |> append_block(
          "add_attribute :label, :string, optional: true, backfill: fn title -> String.upcase(title) end"
        )

      File.write!(path, text)
      draft = Generator.compile_draft(path)
      current_model = model_after([add_attribute(:title, 3), add_attribute(:label, 4)])

      assert run([@create], draft, current_model, @context, opts) == :done
      assert draft_ops() == [:add_attribute, :add_attribute]
      assert stored_status() == :in_step
    end)

    text = read_draft(opts)
    refute text =~ "zone"

    text
  end

  defp column_exists?(column) do
    {:ok, %{rows: [[exists?]]}} =
      Connection.query(
        """
        SELECT EXISTS (
          SELECT 1 FROM information_schema.columns
          WHERE table_schema = 'hologram_data' AND table_name = 'my_app_task'
            AND column_name = $1
        )
        """,
        [column]
      )

    exists?
  end

  # The given draft text with the given code and a raise added to its module body, which run as it
  # compiles.
  defp fail_compile(text, code) do
    String.replace(text, "use Hologram.Migration\n", """
    use Hologram.Migration

      #{code}
      raise "compiling failed"
    """)
  end

  defp index_exists?(index) do
    {:ok, %{rows: [[exists?]]}} =
      Connection.query(
        """
        SELECT EXISTS (
          SELECT 1 FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c."relnamespace"
          WHERE n."nspname" = 'hologram_data' AND c."relname" = $1
        )
        """,
        [index]
      )

    exists?
  end

  # What an index build failing after the draft row committed leaves: the index absent.
  defp drop_index(index) do
    {:ok, _result} = Connection.query(~s(DROP INDEX "hologram_data"."#{index}"))

    :ok
  end

  defp create_note(line) do
    %{op: :create_entity_type, entity_type: MyApp.Note, line: line}
  end

  defp draft(ops) do
    %{
      version: :draft,
      path: "app/migrations/draft.ex",
      ops: ops,
      source_code: "defmodule MyApp.Migrations.Draft do\nend\n"
    }
  end

  defp draft_path(opts), do: Path.join(opts[:dir], "draft.ex")

  # The test file's heredocs hold CRLF line breaks where it's checked out with them, while the
  # generator writes LF ones.
  defp write_draft(opts, text) do
    opts
    |> draft_path()
    |> File.write!(normalize_newlines(text))
  end

  # A draft of the given ops whose file holds the text it compiled from.
  defp saved_draft(opts, ops) do
    draft = draft(ops)
    write_draft(opts, draft.source_code)

    draft
  end

  defp draft_written?(opts) do
    opts
    |> draft_path()
    |> File.exists?()
  end

  defp draft_ops do
    case Migrator.draft_row() do
      nil -> nil
      row -> Enum.map(row.ops, & &1.op)
    end
  end

  # A task with no title, for a backfill to fill.
  defp insert_task do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_task" ("id", "created_at", "server_created_at", | <>
          ~s|"server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", | <>
          ~s|"$revisions") VALUES (gen_random_uuid(), now(), now(), 0, now(), 0, now(), '{}')|
      )

    :ok
  end

  # A task with the given slug.
  defp insert_slug_task(slug) do
    {:ok, _result} =
      Connection.query(
        ~s|INSERT INTO "hologram_data"."my_app_task" ("id", "slug", "created_at", | <>
          ~s|"server_created_at", "server_created_seq", "server_updated_at", | <>
          ~s|"server_updated_seq", "updated_at", "$revisions") | <>
          ~s|VALUES (gen_random_uuid(), $1, now(), now(), 0, now(), 0, now(), '{}')|,
        [slug]
      )

    :ok
  end

  defp grade_attribute(values, line) do
    %{
      op: :add_attribute,
      entity_type: MyApp.Task,
      name: :grade,
      type: :enum,
      opts: [values: values, optional: true],
      line: line
    }
  end

  defp grade_required(line) do
    %{
      op: :update_attribute,
      entity_type: MyApp.Task,
      name: :grade,
      changes: [optional: false, default: :fresh],
      line: line
    }
  end

  defp null_grades do
    {:ok, %{rows: [[count]]}} =
      Connection.query(
        ~s|SELECT COUNT(*) FROM "hologram_data"."my_app_task" WHERE "grade" IS NULL|
      )

    count
  end

  defp parent_relationship(line) do
    %{
      op: :add_relationship,
      entity_type: MyApp.Task,
      name: :parent,
      type: MyApp.Task,
      opts: [optional: true],
      line: line
    }
  end

  defp plan(model) do
    model
    |> Mapper.derive_from_model!()
    |> IndexPlan.framework_plan()
  end

  defp unique_slug(line) do
    %{add_attribute(:slug, line) | opts: [optional: true, unique: true]}
  end

  # The model the given ops leave on top of @create's.
  defp model_after(ops) do
    Model.empty()
    |> Model.fold(@create.ops)
    |> Model.fold(ops)
  end

  # A migration compiled from a file outside a test's draft directory, as the module this one is, so
  # a new draft takes the test's namespace.
  defp migration(version, ops) do
    %{version: version, path: "app/migrations/#{version}.ex", ops: ops, module: __MODULE__}
  end

  # Runs the run on the given model while a live reload pass stores the status for the given newer
  # model, as the run waits for the migration lock past taking the generator key.
  defp run_superseded(model, newer_model, scratch, scratch_opts, opts, migrations \\ [@create]) do
    {:ok, holder} = Postgrex.start_link(scratch_opts)

    %{rows: [[true]]} =
      Postgrex.query!(holder, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])

    running =
      Task.async(fn ->
        route(scratch, fn -> run(migrations, nil, model, @context, opts) end)
      end)

    wait_until(fn -> generator_key_taken?(holder) end)

    route(scratch, fn -> status([@create], nil, newer_model, @context) end)

    Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@migration_lock_key])
    GenServer.stop(holder)

    Task.await(running, 30_000)
  end

  # Whether the process is alive and inside :global, as one waiting for a lock is.
  defp waits_in_global?(pid) do
    case Process.info(pid, :current_stacktrace) do
      {:current_stacktrace, stacktrace} ->
        Enum.any?(stacktrace, &match?({:global, _fun, _arity, _location}, &1))

      nil ->
        false
    end
  end

  # Whether a session holds the generator key, as the given session sees it.
  defp generator_key_taken?(session) do
    %{rows: [[taken?]]} =
      Postgrex.query!(session, @generator_key_taken_sql, [@generator_lock_key])

    taken?
  end

  # Whether a session holds the generator key, as the routed connection sees it.
  defp generator_key_taken? do
    {:ok, %{rows: [[taken?]]}} =
      Connection.query(@generator_key_taken_sql, [@generator_lock_key])

    taken?
  end

  # The run/5, finalize/5 and apply_draft/5 a test calls, once no session holds the generator key:
  # a run's session lets go of it only as PostgreSQL ends the session's backend, which can be after
  # the run returns, so a run right after another could find it still taken.
  defp run(migrations, draft, model, context, opts) do
    wait_until(fn -> not generator_key_taken?() end)
    Dev.run(migrations, draft, model, context, opts)
  end

  defp finalize(migrations, draft, model, context, opts) do
    wait_until(fn -> not generator_key_taken?() end)
    Dev.finalize(migrations, draft, model, context, opts)
  end

  defp apply_draft(migrations, draft, model, context, opts) do
    wait_until(fn -> not generator_key_taken?() end)
    Dev.apply_draft(migrations, draft, model, context, opts)
  end

  defp read_draft(opts) do
    opts
    |> draft_path()
    |> File.read!()
  end

  # The directory a test's draft is written to, and a namespace no other test's modules use.
  defp opts!(test_dir) do
    dir = Path.join([@tmp_dir, test_dir, "app", "migrations"])

    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    [dir: dir, namespace: random_module()]
  end

  # A table in the way of the one creating MyApp.Note creates, so applying that fails.
  defp put_note_table_in_the_way do
    {:ok, _result} =
      Connection.query(~s{CREATE TABLE "hologram_data"."my_app_note" ("id" integer)})

    :ok
  end

  # A dev database the finalized migrations built: MyApp.Task with no members.
  setup %{scratch: scratch} do
    model = model_after([])

    route(scratch, fn -> :in_step = boot([@create], nil, model, @context) end)

    on_exit(fn ->
      :persistent_term.erase({Hologram.Migrator.Dev, :status})
      :persistent_term.erase({Hologram.Migrator.Dev, :plan})
    end)

    [model: model]
  end

  describe "run/5" do
    test "returns :nothing_to_do when the database, the draft and the model are in step", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("nothing_to_do")

      route(scratch, fn ->
        assert run([@create], nil, model, @context, opts) == :nothing_to_do
        assert draft_ops() == nil
      end)

      refute draft_written?(opts)
      assert stored_status() == :in_step
    end

    test "writes a draft taking the migrations to the model and applies it", %{scratch: scratch} do
      opts = opts!("writes_and_applies")
      current_model = model_after([add_attribute(:title, 3)])

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, opts) == :done
        assert draft_ops() == [:add_attribute]
        assert column_exists?("title")
      end)

      assert read_draft(opts) =~ "add_attribute :title, :string"
      assert stored_status() == :in_step
    end

    test "leaves the status a live reload stored for a newer model while the run went", %{
      scratch: scratch
    } do
      title_model = model_after([add_attribute(:title, 3)])
      note_model = model_after([add_attribute(:title, 3), add_attribute(:note, 4)])

      # A save to an entity file while the run writes the draft: the reload pass it triggers
      # stores the status of the model the save makes.
      format = fn text ->
        status([@create], nil, note_model, @context)
        text
      end

      opts =
        "newer_reload_status"
        |> opts!()
        |> Keyword.put(:format, format)

      route(scratch, fn ->
        assert run([@create], nil, title_model, @context, opts) == :done
        assert column_exists?("title")
      end)

      assert stored_status() == :mismatch
    end

    test "appends to the draft what the model added past it and applies only that", %{
      scratch: scratch
    } do
      opts = opts!("appends")
      path = draft_path(opts)

      title_model = model_after([add_attribute(:title, 3)])
      note_model = model_after([add_attribute(:title, 3), add_attribute(:note, 4)])

      route(scratch, fn ->
        assert run([@create], nil, title_model, @context, opts) == :done

        draft = Generator.compile_draft(path)

        assert run([@create], draft, note_model, @context, opts) == :done
        assert draft_ops() == [:add_attribute, :add_attribute]
        assert column_exists?("note")
      end)

      assert stored_status() == :in_step
    end

    test "applies the draft ops past the applied ones, then writes and applies what the model adds",
         %{scratch: scratch} do
      opts = opts!("applies_then_writes")
      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        # A note added to the draft by hand, which the database hasn't applied.
        text =
          opts
          |> read_draft()
          |> String.replace("optional: true\n", """
          optional: true
              add_attribute :note, :string, optional: true
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        assert length(draft.ops) == 2

        current_model =
          model_after([
            add_attribute(:title, 3),
            add_attribute(:note, 4),
            add_attribute(:summary, 5)
          ])

        assert run([@create], draft, current_model, @context, opts) == :done
        assert draft_ops() == [:add_attribute, :add_attribute, :add_attribute]
        assert column_exists?("note")
        assert column_exists?("summary")
      end)

      assert stored_status() == :in_step
    end

    test "fails and touches nothing when draft.ex changed since the draft compiled", %{
      scratch: scratch
    } do
      opts = opts!("changed_since_compiled")
      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        draft = Generator.compile_draft(path)
        File.write!(path, read_draft(opts) <> "\n# Saved since.\n")
        text = read_draft(opts)

        current_model = model_after([add_attribute(:title, 3), add_attribute(:note, 4)])

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ "draft.ex changed since it last compiled"
        assert read_draft(opts) == text
        refute column_exists?("note")
      end)
    end

    test "fails and touches nothing when draft.ex exists but no draft compiled from it", %{
      scratch: scratch
    } do
      opts = opts!("not_compiled")
      path = draft_path(opts)
      text = "defmodule Broken do\n"
      File.write!(path, text)

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)
        assert reason =~ "draft.ex changed since it last compiled"
        refute column_exists?("title")
      end)

      assert read_draft(opts) == text
    end

    test "fails and applies nothing when draft.ex was deleted since the draft compiled", %{
      scratch: scratch
    } do
      opts = opts!("deleted_since_compiled")
      ops = [add_attribute(:title, 3)]

      route(scratch, fn ->
        assert {:failed, reason} = run([@create], draft(ops), model_after(ops), @context, opts)
        assert reason =~ "draft.ex was deleted since it last compiled"
        assert draft_ops() == nil
        refute column_exists?("title")
      end)

      refute draft_written?(opts)
    end

    test "fails and touches nothing when draft.ex changed while the draft is in step", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("changed_in_step")
      ops = [add_attribute(:title, 3)]
      draft = saved_draft(opts, ops)
      text = draft.source_code <> "\n# Saved since.\n"

      route(scratch, fn ->
        apply_whole_draft(ops, model)
        write_draft(opts, text)

        assert {:failed, reason} = run([@create], draft, model_after(ops), @context, opts)
        assert reason =~ "draft.ex changed since it last compiled"
      end)

      assert read_draft(opts) == text
    end

    test "writes nothing when draft.ex is saved while the run applies the draft", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("saved_while_applying")
      title = add_attribute(:title, 3)

      tighten = %{
        op: :update_attribute,
        entity_type: MyApp.Task,
        name: :title,
        changes: [
          optional: false,
          backfill: %Value{
            term: {:function, __MODULE__, :save_draft_on_fill, [:title]},
            args: [:title]
          }
        ],
        line: 4
      }

      draft = saved_draft(opts, [title, tighten])
      :persistent_term.put(@saved_draft_key, draft_path(opts))
      on_exit(fn -> :persistent_term.erase(@saved_draft_key) end)

      current_model = model_after([title, tighten, add_attribute(:note, 5)])

      route(scratch, fn ->
        apply_whole_draft([title], model)
        insert_task()

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ "draft.ex changed since it last compiled"
        assert draft_ops() == [:add_attribute, :update_attribute]
        refute column_exists?("note")
      end)

      assert read_draft(opts) == draft.source_code <> "\n# Saved during the run.\n"
    end

    test "applies and records nothing when draft.ex is saved with an applied fn edited after the run wrote it",
         %{model: model, scratch: scratch} do
      opts = opts!("saved_after_written")
      path = draft_path(opts)

      write_draft(opts, """
      defmodule #{inspect(opts[:namespace])}.Draft do
        use Hologram.Migration

        update_entity_type MyApp.Task do
          add_attribute :code, :string, optional: true, backfill: fn id -> String.upcase(id) end
        end
      end
      """)

      [{module, _bytecode}] = Code.compile_file(path)
      draft = Loader.draft([module])

      tracers = Code.get_compiler_option(:tracers)
      Code.put_compiler_option(:tracers, [__MODULE__ | tracers])
      :persistent_term.put(@compile_save_key, {path, "String.upcase", "String.downcase"})

      on_exit(fn ->
        Code.put_compiler_option(:tracers, tracers)
        :persistent_term.erase(@compile_save_key)
      end)

      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      current_model = model_after(draft.ops ++ [add_attribute(:note, 9)])

      route(scratch, fn ->
        Migrator.apply_draft_ops!(draft, draft.ops, model, @context)

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ "draft.ex no longer begins with the ops the dev database applied"
        assert Migrator.draft_row().source_code == draft.source_code
        refute column_exists?("note")
      end)

      assert read_draft(opts) =~ "String.downcase(id)"
      assert read_draft(opts) =~ "add_attribute :note"
    end

    test "keeps a status a live reload stored for a newer model while it waited", %{
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      opts = opts!("superseded_while_waiting")
      newer_model = model_after([add_attribute(:note, 3)])

      assert run_superseded(model, newer_model, scratch, scratch_opts, opts) == :nothing_to_do
      assert stored_status() == :mismatch
    end

    test "fails and applies nothing when a live reload stored a status for a newer model while it waited",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      opts = opts!("superseded_mismatch")
      current_model = model_after([add_attribute(:title, 3)])
      newer_model = model_after([add_attribute(:note, 3)])

      assert run_superseded(current_model, newer_model, scratch, scratch_opts, opts) ==
               {:failed,
                "the data model changed while the run waited for the dev database - run it again"}

      assert stored_status() == :mismatch
      refute draft_written?(opts)

      route(scratch, fn -> refute column_exists?("title") end)
    end

    # The newer model's code may not hold the migration, as after a branch switch.
    test "applies no pending finalized migration when a live reload stored a status for a newer model while it waited",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      opts = opts!("superseded_pending_finalized")
      add_title = migration("20260814091522000", [add_attribute(:title, 3)])
      current_model = model_after(add_title.ops)
      newer_model = model_after([add_attribute(:note, 3)])

      assert run_superseded(
               current_model,
               newer_model,
               scratch,
               scratch_opts,
               opts,
               [@create, add_title]
             ) ==
               {:failed,
                "the data model changed while the run waited for the dev database - run it again"}

      route(scratch, fn ->
        refute column_exists?("title")
        refute MapSet.member?(Migrator.applied_versions(), add_title.version)
      end)
    end

    # Another process, as a dev server on another node, takes the migration lock between the run's
    # refresh and its repair, and applies a migration the run's files don't have. The test holds the
    # status lock until it took the migration lock, as the run holds it to store its status once the
    # refresh released the migration lock.
    test "returns the status it finds once another process applied a migration while it waited for the migration lock",
         %{model: model, scratch: scratch, scratch_opts: scratch_opts} do
      opts = opts!("moved_on_while_waiting")
      test_pid = self()

      status_lock =
        Task.async(fn ->
          :global.trans({{Hologram.Migrator.Dev, :status}, self()}, fn ->
            send(test_pid, :status_locked)

            receive do
              :release -> :ok
            end
          end)
        end)

      assert_receive :status_locked
      stamp_before = :persistent_term.get({Hologram.Migrator.Dev, :status_stamp})

      running =
        Task.async(fn ->
          route(scratch, fn -> run([@create], nil, model, @context, opts) end)
        end)

      wait_until(fn -> waits_in_global?(running.pid) end, 5_000)

      {:ok, holder} = Postgrex.start_link(scratch_opts)

      wait_until(
        fn ->
          %Postgrex.Result{rows: [[taken?]]} =
            Postgrex.query!(holder, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])

          taken?
        end,
        30_000
      )

      send(status_lock.pid, :release)
      Task.await(status_lock)

      # The run stored its held status, and its repair waits for the migration lock. The status
      # lock's retries back off for up to 8 seconds.
      wait_until(
        fn -> :persistent_term.get({Hologram.Migrator.Dev, :status_stamp}) != stamp_before end,
        30_000
      )

      route(scratch, fn ->
        "20260815091522000"
        |> migration([])
        |> Migrator.record_applied(
          DateTime.utc_now(:microsecond),
          @context.hologram_version,
          model
        )
      end)

      Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@migration_lock_key])
      GenServer.stop(holder)

      assert Task.await(running, 30_000) == :out_of_step
      assert stored_status() == :out_of_step
    end

    test "applies no draft ops when another process applied a migration while it waited for the migration lock",
         %{scratch: scratch, scratch_opts: scratch_opts} do
      opts = opts!("history_changed_while_waiting")
      ops = [add_attribute(:title, 3)]
      current_model = model_after(ops)
      draft = saved_draft(opts, ops)
      test_pid = self()

      status_lock =
        Task.async(fn ->
          :global.trans({{Hologram.Migrator.Dev, :status}, self()}, fn ->
            send(test_pid, :status_locked)

            receive do
              :release -> :ok
            end
          end)
        end)

      assert_receive :status_locked
      stamp_before = :persistent_term.get({Hologram.Migrator.Dev, :status_stamp})

      running =
        Task.async(fn ->
          route(scratch, fn -> run([@create], draft, current_model, @context, opts) end)
        end)

      wait_until(fn -> waits_in_global?(running.pid) end, 5_000)

      {:ok, holder} = Postgrex.start_link(scratch_opts)

      wait_until(
        fn ->
          %Postgrex.Result{rows: [[taken?]]} =
            Postgrex.query!(holder, "SELECT pg_try_advisory_lock($1)", [@migration_lock_key])

          taken?
        end,
        30_000
      )

      send(status_lock.pid, :release)
      Task.await(status_lock)

      # The run stored its held mismatch, and its draft ops wait for the migration lock. The status
      # lock's retries back off for up to 8 seconds.
      wait_until(
        fn -> :persistent_term.get({Hologram.Migrator.Dev, :status_stamp}) != stamp_before end,
        30_000
      )

      route(scratch, fn ->
        "20260815091522000"
        |> migration([])
        |> Migrator.record_applied(
          DateTime.utc_now(:microsecond),
          @context.hologram_version,
          model_after([])
        )
      end)

      Postgrex.query!(holder, "SELECT pg_advisory_unlock($1)", [@migration_lock_key])
      GenServer.stop(holder)

      assert Task.await(running, 30_000) ==
               {:failed, "the dev database changed while the run waited for it - run it again"}

      route(scratch, fn ->
        assert draft_ops() == nil
        refute column_exists?("title")
      end)
    end

    test "takes a draft with no text to compare as it is", %{scratch: scratch} do
      opts = opts!("no_source_code")
      ops = [add_attribute(:title, 3)]
      draft = %{draft(ops) | source_code: nil}

      route(scratch, fn ->
        assert run([@create], draft, model_after(ops), @context, opts) == :done
        assert column_exists?("title")
      end)
    end

    test "fails and touches nothing when draft.ex can't be read", %{scratch: scratch} do
      opts = opts!("unreadable")
      # A directory in its place.
      opts
      |> draft_path()
      |> File.mkdir_p!()

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)
        assert reason =~ "can't read"
        assert reason =~ "draft.ex"
        refute column_exists?("title")
      end)
    end

    test "fails when the draft it wrote fails to compile, and leaves the file", %{
      scratch: scratch
    } do
      opts = opts!("written_fails_to_compile")
      broken_opts = Keyword.put(opts, :format, &(&1 <> "end\n"))
      current_model = model_after([add_attribute(:title, 3)])

      route(scratch, fn ->
        assert {:failed, _reason} = run([@create], nil, current_model, @context, broken_opts)
        assert draft_ops() == nil
        refute column_exists?("title")
      end)

      assert read_draft(opts) =~ "add_attribute :title, :string"
    end

    test "fails when the draft it wrote fails to apply, and applies it on the next run", %{
      scratch: scratch
    } do
      opts = opts!("written_fails_to_apply")
      current_model = model_after([create_note(3)])

      route(scratch, fn ->
        put_note_table_in_the_way()

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)
        assert reason =~ "my_app_note"
        assert draft_ops() == nil
        assert read_draft(opts) =~ "create_entity_type MyApp.Note"

        {:ok, _result} = Connection.query(~s{DROP TABLE "hologram_data"."my_app_note"})

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        assert run([@create], draft, current_model, @context, opts) == :done
        assert draft_ops() == [:create_entity_type]
      end)
    end

    test "returns the first question it writes and applies nothing", %{scratch: scratch} do
      opts = opts!("writes_question")

      required_title = %{add_attribute(:title, 3) | opts: []}

      current_model =
        Model.empty()
        |> Model.fold(@create.ops)
        |> Model.fold([required_title], validate_filled_adds: false)

      route(scratch, fn ->
        assert {:question, path, line} = run([@create], nil, current_model, @context, opts)
        assert path == draft_path(opts)

        lines =
          path
          |> File.read!()
          |> String.split("\n")

        assert Enum.at(lines, line - 1) =~ "resolve!"
        assert draft_ops() == nil
        refute column_exists?("title")
      end)

      assert stored_status() == :mismatch
    end

    test "returns the first question the draft holds without writing to it", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("holds_question")

      draft =
        saved_draft(opts, [
          add_attribute(:title, 3),
          %{op: :resolve!, kind: :delete_attribute, payload: [], line: 5},
          %{op: :resolve!, kind: :delete_attribute, payload: [], line: 8}
        ])

      route(scratch, fn ->
        assert run([@create], draft, model, @context, opts) ==
                 {:question, draft_path(opts), 5}

        assert draft_ops() == nil
      end)

      assert read_draft(opts) == draft.source_code
    end

    test "applies the draft ops answered by hand past the ones the database applied", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("answered_by_hand")
      applied_ops = [add_attribute(:title, 3)]
      ops = [add_attribute(:title, 3), add_attribute(:note, 4)]

      route(scratch, fn ->
        apply_whole_draft(applied_ops, model)

        current_model = model_after(ops)

        draft = saved_draft(opts, ops)

        assert run([@create], draft, current_model, @context, opts) == :done
        assert draft_ops() == [:add_attribute, :add_attribute]
        assert column_exists?("note")
      end)

      assert read_draft(opts) == draft(ops).source_code
      assert stored_status() == :in_step
    end

    test "applies the draft ops past the applied ones once a constant backfill that keeps the rows is put on one of them",
         %{model: model, scratch: scratch} do
      opts = opts!("backfill_keeps_rows")
      path = draft_path(opts)

      write_draft(opts, city_draft_text(opts))

      [{module, _bytecode}] = Code.compile_file(path)
      applied_draft = Loader.draft([module])

      route(scratch, fn ->
        insert_task()
        Migrator.apply_draft_ops!(applied_draft, applied_draft.ops, model, @context)

        text =
          opts
          |> read_draft()
          |> String.replace(~s(default: "Rome"\n), """
          default: "Rome", backfill: "Rome"
              add_attribute :note, :string, optional: true
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)
        current_model = model_after(draft.ops)

        assert run([@create], draft, current_model, @context, opts) == :done
        assert column_exists?("note")
        assert cities() == ["Rome"]
        assert draft_ops() == [:add_attribute, :add_attribute]
      end)

      assert stored_status() == :in_step
    end

    test "asks which values the rows get when a default changed after the run that filled a required add",
         %{scratch: scratch} do
      opts = opts!("asks_backfill")
      path = draft_path(opts)
      rome = %{add_attribute(:city, 3) | opts: [default: "Rome"]}
      paris_model = model_after([%{rome | opts: [default: "Paris"]}])

      route(scratch, fn ->
        insert_task()

        assert run([@create], nil, model_after([rome]), @context, opts) == :done

        draft = Generator.compile_draft(path)

        assert {:question, ^path, line} = run([@create], draft, paris_model, @context, opts)

        text = read_draft(opts)
        lines = String.split(text, "\n")

        assert Enum.at(lines, line - 1) =~ "resolve! :backfill, attribute: :city"
        assert text =~ ~s(update_attribute :city, default: "Paris")
        assert text =~ ~s(#   backfill: "Rome")
        assert draft_ops() == [:add_attribute]
        assert cities() == ["Rome"]

        answered =
          lines
          |> List.delete_at(line - 1)
          |> Enum.join("\n")
          |> String.replace(~s(default: "Rome"\n), ~s(default: "Rome", backfill: "Rome"\n))

        File.write!(path, answered)
        draft = Generator.compile_draft(path)

        assert run([@create], draft, paris_model, @context, opts) == :done
        assert cities() == ["Rome"]

        assert read_draft(opts) =~
                 ~s(add_attribute :city, :string, default: "Paris", backfill: "Rome")
      end)

      assert stored_status() == :in_step
    end

    test "asks which values the rows get for a line written by hand past the applied ones", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("asks_backfill_by_hand")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(opts, city_draft_text(opts), model)

        text =
          opts
          |> read_draft()
          |> String.replace(~s(default: "Rome"\n), """
          default: "Rome"
              update_attribute :city, default: "Paris"
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        assert {:question, ^path, line} =
                 run([@create], draft, model_after(draft.ops), @context, opts)

        lines =
          opts
          |> read_draft()
          |> String.split("\n")

        assert Enum.at(lines, line - 1) =~ "resolve! :backfill, attribute: :city"
        assert length(Migrator.draft_row().ops) == 1
        assert cities() == ["Rome"]
      end)
    end

    test "asks which values the rows get for each of two columns whose defaults changed, one run at a time",
         %{model: model, scratch: scratch} do
      opts = opts!("asks_backfill_two_columns")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(
          opts,
          task_draft_text(opts, """
              add_attribute :city, :string, default: "Rome"
              add_attribute :zip, :string, default: "00100"\
          """),
          model
        )

        File.write!(
          path,
          task_draft_text(opts, """
              add_attribute :city, :string, default: "Rome"
              add_attribute :zip, :string, default: "00100"
              update_attribute :city, default: "Paris"
              update_attribute :zip, default: "20100"\
          """)
        )

        answer_backfill(opts, :city, ~s("Rome"))
        answer_backfill(opts, :zip, ~s("00100"))

        draft = Generator.compile_draft(path)

        assert run([@create], draft, model_after(draft.ops), @context, opts) == :done
        assert cities() == ["Rome"]
        assert zips() == ["00100"]
        assert length(Migrator.draft_row().ops) == 4
      end)

      assert stored_status() == :in_step
    end

    test "asks which values the rows get when production would refuse the rows the runs filled",
         %{model: model, scratch: scratch} do
      opts = opts!("production_refuses_rows")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(opts, city_draft_text(opts), model)

        text =
          task_draft_text(opts, """
              add_attribute :city, :string, default: "Rome"
              update_attribute :city, default: nil\
          """)

        File.write!(path, text)

        draft = Generator.compile_draft(path)

        assert {:question, ^path, line} =
                 run([@create], draft, model_after(draft.ops), @context, opts)

        lines =
          opts
          |> read_draft()
          |> String.split("\n")

        assert Enum.slice(lines, (line - 8)..(line - 1)) == [
                 ~s(    # RESOLVE: MyApp.Task rows that existed before this draft hold "Rome" for :city in the dev),
                 "    # database, but the finalized migration would refuse them: production applies line 6 together",
                 "    # with the add_attribute :city line (line 5), while the dev database applied it on its own.",
                 ~s(    # To keep "Rome": add backfill: "Rome" to the add_attribute :city line, then delete the),
                 "    # resolve! line.",
                 "    # To give them another value: add backfill: with that value instead, delete the resolve! line,",
                 "    # and run mix holo.db.reset.",
                 "    resolve! :backfill, attribute: :city"
               ]

        assert length(Migrator.draft_row().ops) == 1
        assert cities() == ["Rome"]

        # answer_backfill/3 runs the question again.
        File.write!(path, text)
        answer_backfill(opts, :city, ~s("Rome"))
        draft = Generator.compile_draft(path)

        assert run([@create], draft, model_after(draft.ops), @context, opts) == :done
        assert cities() == ["Rome"]

        assert read_draft(opts) =~
                 ~s(add_attribute :city, :string, default: nil, backfill: "Rome")
      end)

      assert stored_status() == :in_step
    end

    test "asks with no reset when production's cast would refuse the constant the rows hold", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("production_refuses_cast_constant")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(
          opts,
          task_draft_text(opts, "    add_attribute :score, :float, default: 2.0"),
          model
        )

        File.write!(
          path,
          task_draft_text(opts, """
              add_attribute :score, :float, default: 2.0
              update_attribute :score, default: 1.5
              rename_attribute :score, :points
              update_attribute :points, type: :integer, default: 3\
          """)
        )

        draft = Generator.compile_draft(path)

        assert {:question, ^path, _line} =
                 run([@create], draft, model_after(draft.ops), @context, opts)

        text = read_draft(opts)

        assert text =~ "but the finalized migration would refuse them"
        refute text =~ "Or delete the resolve! line"
        assert length(Migrator.draft_row().ops) == 1
      end)
    end

    test "offers no reset with the question about one column while production would refuse the rows over another",
         %{model: model, scratch: scratch} do
      opts = opts!("production_refuses_rows_elsewhere")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(
          opts,
          task_draft_text(opts, """
              add_attribute :city, :string, default: "Rome"
              add_attribute :zip, :string, default: "00100"\
          """),
          model
        )

        text =
          task_draft_text(opts, """
              add_attribute :city, :string, default: "Rome"
              add_attribute :zip, :string, default: "00100"
              update_attribute :city, optional: true
              update_attribute :zip, default: nil\
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        assert {:question, ^path, line} =
                 run([@create], draft, model_after(draft.ops), @context, opts)

        lines =
          opts
          |> read_draft()
          |> String.split("\n")

        assert Enum.slice(lines, (line - 9)..(line - 1)) == [
                 ~s(    # RESOLVE: MyApp.Task rows that existed before this draft hold "Rome" for :city in the dev),
                 "    # database, but the finalized migration would leave them empty: production applies lines 7-8",
                 "    # together with the add_attribute :city line (line 5), while the dev database applied them on",
                 "    # their own.",
                 "    # Add this to the add_attribute :city line, then delete the resolve! line:",
                 ~s(    #   backfill: "Rome"  - the rows keep what the dev database gave them),
                 "    # No reset is offered: the finalized migration would also refuse MyApp.Task rows over :zip,",
                 "    # which a reset would hide. A later run reports it.",
                 "    resolve! :backfill, attribute: :city"
               ]

        # answer_backfill/3 runs the question again.
        File.write!(path, text)
        answer_backfill(opts, :city, ~s("Rome"))
        answer_backfill(opts, :zip, ~s("00100"))

        assert read_draft(opts) =~
                 ~s(hold "00100" for :zip in the dev\n) <>
                   "    # database, but the finalized migration would refuse them"

        draft = Generator.compile_draft(path)

        assert run([@create], draft, model_after(draft.ops), @context, opts) == :done
        assert cities() == ["Rome"]
        assert zips() == ["00100"]
      end)

      assert stored_status() == :in_step
    end

    test "fails, saying how to go on, when production would refuse rows no backfill can fill", %{
      scratch: scratch
    } do
      opts = opts!("production_refuses_rows_no_backfill")
      path = draft_path(opts)
      migrations = [@create, migration("20260813091523000", [add_attribute(:code, 3)])]
      model = model_after([add_attribute(:code, 3)])

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)

        apply_first_run(
          opts,
          task_draft_text(opts, "    update_attribute :code, type: :integer"),
          model
        )

        text =
          task_draft_text(opts, """
              update_attribute :code, type: :integer
              update_attribute :code, optional: false, default: 0\
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        assert {:failed, reason} =
                 run(migrations, draft, Model.fold(model, draft.ops), @context, opts)

        assert reason ==
                 "the finalized migration would refuse MyApp.Task rows that existed before the " <>
                   "draft, over the :code values the dev database gave them: production applies " <>
                   "line 6 together with the lines above it, the dev database applied it on its " <>
                   "own. Keep the change for a migration of its own: undo it in the code and take " <>
                   "line 6 out of the draft, run mix holo.db.finalize, then make the change again " <>
                   "and run mix holo.db.migrate"

        assert length(Migrator.draft_row().ops) == 1
        assert read_draft(opts) == text
      end)
    end

    test "fails when production would refuse rows over a column of a table a later line drops",
         %{model: model, scratch: scratch} do
      opts = opts!("production_refuses_rows_dropped")
      path = draft_path(opts)

      route(scratch, fn ->
        apply_first_run(opts, city_draft_text(opts), model)

        text = """
        defmodule #{inspect(opts[:namespace])}.Draft do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            add_attribute :city, :string, default: "Rome"
            update_attribute :city, default: nil
            rename_attribute :city, :town
          end

          delete_entity_type MyApp.Task
        end
        """

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        assert {:failed, reason} =
                 run([@create], draft, model_after(draft.ops), @context, opts)

        assert reason =~
                 "the finalized migration would refuse MyApp.Task rows that existed before the " <>
                   ~s(draft, over the "town" column values the dev database gave them: )

        assert length(Migrator.draft_row().ops) == 1
        assert cities() == ["Rome"]
        assert read_draft(opts) == text
      end)
    end

    test "fails, saying how to go on, when no backfill keeps the rows the runs gave them", %{
      scratch: scratch
    } do
      opts = opts!("no_backfill_keeps_rows")
      path = draft_path(opts)
      code_migration = migration("20260813091523000", [add_attribute(:code, 3)])
      migrations = [@create, code_migration]
      model = model_after([add_attribute(:code, 3)])

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)

        apply_first_run(
          opts,
          task_draft_text(opts, "    update_attribute :code, type: :integer"),
          model
        )

        text =
          task_draft_text(opts, """
              update_attribute :code, type: :integer
              update_attribute :code, type: :string
              add_attribute :note, :string, optional: true\
          """)

        File.write!(path, text)
        draft = Generator.compile_draft(path)
        current_model = Model.fold(model, draft.ops)

        assert {:failed, reason} = run(migrations, draft, current_model, @context, opts)

        assert reason ==
                 "existing MyApp.Task rows would get other :code values in production than " <>
                   "the dev database gave them, and a backfill can't make the two match: " <>
                   "production applies lines 6-7 together with the lines above them, the dev " <>
                   "database applied them on their own. Run mix holo.db.reset to apply the whole " <>
                   "draft again. Or keep the change for a migration of its own: undo it in the " <>
                   "code and take lines 6-7 out of the draft, run mix holo.db.finalize, then make " <>
                   "the change again and run mix holo.db.migrate"

        assert length(Migrator.draft_row().ops) == 1
        assert read_draft(opts) == text
      end)
    end

    test "fails, naming the one line, when no backfill keeps the rows the runs gave them past it",
         %{
           scratch: scratch
         } do
      opts = opts!("no_backfill_keeps_rows_one_line")
      path = draft_path(opts)
      migrations = [@create, migration("20260813091523000", [add_attribute(:code, 3)])]
      model = model_after([add_attribute(:code, 3)])

      route(scratch, fn ->
        :in_step = boot(migrations, nil, model, @context)

        apply_first_run(
          opts,
          task_draft_text(opts, "    update_attribute :code, type: :integer"),
          model
        )

        File.write!(
          path,
          task_draft_text(opts, """
              update_attribute :code, type: :integer
              update_attribute :code, type: :string\
          """)
        )

        draft = Generator.compile_draft(path)

        assert {:failed, reason} =
                 run(migrations, draft, Model.fold(model, draft.ops), @context, opts)

        assert reason =~
                 "production applies line 6 together with the lines above it, the dev database " <>
                   "applied it on its own."

        assert reason =~ "take line 6 out of the draft"
      end)
    end

    test "applies an add past an applied add without asking", %{model: model, scratch: scratch} do
      assert_second_run_applies(
        scratch,
        model,
        "add_past_add",
        ~s(add_attribute :city, :string, default: "Rome"),
        ~s(add_attribute :zip, :string, default: "00100")
      )
    end

    test "applies a tightening past the applied optional add with a default without asking", %{
      model: model,
      scratch: scratch
    } do
      assert_second_run_applies(
        scratch,
        model,
        "tightening_past_add",
        ~s(add_attribute :city, :string, optional: true, default: "Rome"),
        "update_attribute :city, optional: false"
      )
    end

    test "applies a retype past the applied add without asking", %{
      model: model,
      scratch: scratch
    } do
      assert_second_run_applies(
        scratch,
        model,
        "retype_past_add",
        ~s(add_attribute :level, :string, default: "12"),
        "update_attribute :level, type: :integer, default: 12"
      )
    end

    test "applies none of the draft ops past the applied ones when the whole draft is refused", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("whole_draft_refused")

      # The whole draft creates the type without :old, which the backfill fills with, while the
      # delete alone applies to a table with no rows.
      grade = grade_attribute([:fresh, :old], 3)
      applied_ops = [%{grade | opts: Keyword.put(grade.opts, :backfill, :old)}]

      delete_old = %{
        op: :delete_enum_value,
        entity_type: MyApp.Task,
        attribute: :grade,
        value: :old,
        line: 4
      }

      ops = Enum.concat(applied_ops, [delete_old])

      route(scratch, fn ->
        apply_whole_draft(applied_ops, model)

        draft = saved_draft(opts, ops)

        assert {:failed, reason} = run([@create], draft, model_after(ops), @context, opts)
        assert reason =~ ~s{the value "old" filling column "grade"}

        # The comparison of the rows renders the whole draft too, but only after this refusal.
        refute reason =~ "can't compare the values"

        assert length(Migrator.draft_row().ops) == length(applied_ops)
      end)
    end

    test "applies the draft ops past the applied ones using an enum value the draft added",
         %{model: model, scratch: scratch} do
      opts = opts!("whole_draft_added_value")

      # The computed fill cuts the draft, so its whole render adds :fresh to the type with ALTER
      # TYPE, and the default making grade required uses it in the same transaction.
      applied_ops = [
        grade_attribute([:a], 3),
        add_attribute(:title, 4),
        %{
          add_attribute(:copy, 5)
          | opts: [optional: true, backfill: %Value{term: {:name, [:title]}}]
        },
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :grade,
          value: :fresh,
          opts: [],
          line: 6
        }
      ]

      ops = Enum.concat(applied_ops, [grade_required(7)])

      route(scratch, fn ->
        apply_whole_draft(applied_ops, model)
        insert_task()

        draft = saved_draft(opts, ops)

        assert run([@create], draft, model_after(ops), @context, opts) == :done
        assert length(Migrator.draft_row().ops) == length(ops)
        assert null_grades() == 0
      end)
    end

    test "applies the draft ops past the applied ones using an enum value a finalized migration added",
         %{model: model, scratch: scratch} do
      opts = opts!("whole_draft_finalized_value")
      add_grade = migration("20260814091522000", [grade_attribute([:a, :fresh], 3)])
      migrations = [@create, add_grade]
      applied_ops = [add_attribute(:title, 3)]
      ops = [add_attribute(:title, 3), grade_required(4)]

      route(scratch, fn ->
        Migrator.apply_pending([add_grade], model, @context)
        apply_whole_draft(applied_ops, model_after(add_grade.ops))
        insert_task()

        draft = saved_draft(opts, ops)

        assert run(migrations, draft, model_after(add_grade.ops ++ ops), @context, opts) == :done
        assert length(Migrator.draft_row().ops) == length(ops)
        assert null_grades() == 0
      end)
    end

    test "compacts the draft it applied and records the compacted draft as the applied one", %{
      scratch: scratch
    } do
      opts = opts!("compacts")
      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        File.write!(path, append_block(read_draft(opts), "rename_attribute :title, :heading"))
        draft = Generator.compile_draft(path)
        current_model = model_after([add_attribute(:heading, 3)])

        assert run([@create], draft, current_model, @context, opts) == :done
        assert column_exists?("heading")
        assert [%{op: :add_attribute, name: :heading}] = Migrator.draft_row().ops
        assert stored_status() == :in_step

        compacted = Generator.compile_draft(path)

        assert run([@create], compacted, current_model, @context, opts) == :nothing_to_do
      end)

      text = read_draft(opts)

      assert text =~ "add_attribute :heading, :string, optional: true"
      refute text =~ "rename_attribute"
    end

    # The compaction drops the chain holding the draft's first fn, so the fn left compiles to
    # another function: the check that the compacted draft keeps the rows compares fns by code.
    test "compacts a draft whose fn backfills the compaction renumbers", %{scratch: scratch} do
      text = assert_compacts_fn_backfills(scratch, opts!("compacts_fn_backfills"))

      assert text =~ "fn title -> String.upcase(title) end"
    end

    # The project's formatter runs over the compacted text, here rewriting the fn left, so the
    # check reads the draft's fns through it too. Like a real formatter, it writes LF line breaks,
    # also where the library's templates hold CRLF ones.
    test "compacts a draft whose fn backfill the project's formatter rewrites", %{
      scratch: scratch
    } do
      opts =
        "compacts_formatted_fn_backfill"
        |> opts!()
        |> Keyword.put(
          :format,
          &(&1
            |> normalize_newlines()
            |> String.replace("String.upcase(title)", "title |> String.upcase()"))
        )

      text = assert_compacts_fn_backfills(scratch, opts)

      assert text =~ "fn title -> title |> String.upcase() end"
    end

    # The project's formatter runs over the compacted text, here changing the backfill the update
    # gave the rows, so the compacted draft would fill them otherwise than the draft did.
    test "keeps the draft as written when the compacted draft would leave other rows", %{
      scratch: scratch
    } do
      opts =
        "compaction_changes_rows"
        |> opts!()
        |> Keyword.put(
          :format,
          &(&1
            |> normalize_newlines()
            |> String.replace(~s(backfill: "a"), ~s(backfill: "b")))
        )

      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        text =
          opts
          |> read_draft()
          |> append_block("add_attribute :zone, :string, optional: true")
          |> append_block(~s(update_attribute :zone, optional: false, backfill: "a"))

        File.write!(path, text)
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run([@create], draft, model_after(draft.ops), @context, opts) == :done
          end)

        assert log =~ "compacting #{Path.relative_to_cwd(path)} failed, so it stays as written"
        assert log =~ "the compacted draft isn't shown to leave the rows that predate the draft"
        assert read_draft(opts) == text
        assert draft_ops() == [:add_attribute, :add_attribute, :update_attribute]
        assert stored_status() == :in_step
      end)
    end

    test "deletes the applied draft row when compacting leaves the draft no ops", %{
      scratch: scratch
    } do
      opts = opts!("compacts_to_nothing")
      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        File.write!(path, append_block(read_draft(opts), "delete_attribute :title"))
        draft = Generator.compile_draft(path)

        assert run([@create], draft, model_after([]), @context, opts) == :done
        refute column_exists?("title")
        assert Migrator.draft_row() == nil
        assert stored_status() == :in_step
      end)

      refute read_draft(opts) =~ "title"
    end

    test "applies a rename answered for an entity type the applied draft creates", %{
      scratch: scratch
    } do
      opts = opts!("create_then_rename")
      path = draft_path(opts)

      trip_model = model_after([%{op: :create_entity_type, entity_type: MyApp.Trip, line: 3}])

      journey_model =
        model_after([%{op: :create_entity_type, entity_type: MyApp.Journey, line: 3}])

      route(scratch, fn ->
        assert run([@create], nil, trip_model, @context, opts) == :done

        draft = Generator.compile_draft(path)

        assert {:question, ^path, _line} = run([@create], draft, journey_model, @context, opts)

        answered =
          path
          |> File.read!()
          |> String.replace(
            ~r/^ *resolve! .*$/m,
            "  rename_entity_type MyApp.Trip, MyApp.Journey"
          )

        File.write!(path, answered)
        draft = Generator.compile_draft(path)

        assert run([@create], draft, journey_model, @context, opts) == :done
        assert stored_status() == :in_step
      end)

      text = read_draft(opts)

      assert text =~ "create_entity_type MyApp.Journey"
      refute text =~ "MyApp.Trip"
    end

    test "applies a rename answered for an entity type the applied draft updates", %{
      scratch: scratch
    } do
      opts = opts!("update_then_rename")
      path = draft_path(opts)

      title_model = model_after([add_attribute(:title, 3)])

      item_model =
        model_after([
          add_attribute(:title, 3),
          %{op: :rename_entity_type, from: MyApp.Task, to: MyApp.Item, line: 4}
        ])

      route(scratch, fn ->
        assert run([@create], nil, title_model, @context, opts) == :done

        draft = Generator.compile_draft(path)

        assert {:question, ^path, _line} = run([@create], draft, item_model, @context, opts)

        answered =
          path
          |> File.read!()
          |> String.replace(
            ~r/^ *resolve! .*$/m,
            "  rename_entity_type MyApp.Task, MyApp.Item"
          )

        File.write!(path, answered)
        draft = Generator.compile_draft(path)

        assert run([@create], draft, item_model, @context, opts) == :done
        assert stored_status() == :in_step
      end)

      text = read_draft(opts)

      assert text =~ "update_entity_type MyApp.Task do"
      assert text =~ "rename_entity_type MyApp.Task, MyApp.Item"
    end

    test "keeps the draft as written when compacting it fails", %{scratch: scratch} do
      # Formatter options the printing chokes on.
      opts =
        "compaction_fallback"
        |> opts!()
        |> Keyword.put(:formatter_opts, locals_without_parens: :bad)

      path = draft_path(opts)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        text = append_block(read_draft(opts), "rename_attribute :title, :heading")
        File.write!(path, text)
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run(
                     [@create],
                     draft,
                     model_after([add_attribute(:heading, 3)]),
                     @context,
                     opts
                   ) ==
                     :done
          end)

        assert log =~ "compacting #{Path.relative_to_cwd(path)} failed, so it stays as written"
        assert read_draft(opts) == text
        assert draft_ops() == [:add_attribute, :rename_attribute]
        assert column_exists?("heading")
        assert stored_status() == :in_step
      end)
    end

    test "keeps a draft.ex saved before the compacted text is written, uncompacted", %{
      scratch: scratch
    } do
      opts = opts!("saved_before_compacting")
      path = draft_path(opts)
      saved = "# Saved during the run.\n"

      # The save lands as the compacted text is formatted, right before it's written.
      saving_opts =
        Keyword.put(opts, :format, fn text ->
          File.write!(path, saved)
          text
        end)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        File.write!(path, append_block(read_draft(opts), "rename_attribute :title, :heading"))
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run(
                     [@create],
                     draft,
                     model_after([add_attribute(:heading, 3)]),
                     @context,
                     saving_opts
                   ) == :done
          end)

        assert log =~ "#{Path.relative_to_cwd(path)} was saved while the run applied it"
        assert draft_ops() == [:add_attribute, :rename_attribute]
        assert column_exists?("heading")
      end)

      assert read_draft(opts) == saved
      refute File.exists?(path <> ".compacting")
    end

    test "keeps a draft.ex saved before compacting fails", %{scratch: scratch} do
      opts = opts!("saved_before_compacting_fails")
      path = draft_path(opts)
      saved = "# Saved during the run.\n"

      saving_opts =
        Keyword.put(opts, :format, fn _text ->
          File.write!(path, saved)
          raise "formatting failed"
        end)

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        File.write!(path, append_block(read_draft(opts), "rename_attribute :title, :heading"))
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run(
                     [@create],
                     draft,
                     model_after([add_attribute(:heading, 3)]),
                     @context,
                     saving_opts
                   ) == :done
          end)

        assert log =~ "compacting #{Path.relative_to_cwd(path)} failed, so it stays as written"
        assert draft_ops() == [:add_attribute, :rename_attribute]
      end)

      assert read_draft(opts) == saved
    end

    test "puts the draft back when the compacted draft fails to compile", %{scratch: scratch} do
      opts = opts!("compacted_fails_to_compile")
      path = draft_path(opts)

      failing_opts = Keyword.put(opts, :format, &fail_compile(&1, ""))

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        text = append_block(read_draft(opts), "rename_attribute :title, :heading")
        File.write!(path, text)
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run(
                     [@create],
                     draft,
                     model_after([add_attribute(:heading, 3)]),
                     @context,
                     failing_opts
                   ) == :done
          end)

        assert log =~ "compacting #{Path.relative_to_cwd(path)} failed, so it stays as written"
        assert read_draft(opts) == text
        assert draft_ops() == [:add_attribute, :rename_attribute]
      end)

      refute File.exists?(path <> ".compacting")
      refute File.exists?(path <> ".compacted")
    end

    test "keeps a draft.ex saved while the compacted draft compiles", %{scratch: scratch} do
      opts = opts!("saved_while_compacted_compiles")
      path = draft_path(opts)
      saved = "# Saved during the run.\n"

      # The compacted draft's compile saves draft.ex, then fails.
      saving_opts =
        Keyword.put(
          opts,
          :format,
          &fail_compile(&1, "File.write!(__ENV__.file, #{inspect(saved)})")
        )

      route(scratch, fn ->
        assert run([@create], nil, model_after([add_attribute(:title, 3)]), @context, opts) ==
                 :done

        File.write!(path, append_block(read_draft(opts), "rename_attribute :title, :heading"))
        draft = Generator.compile_draft(path)

        log =
          capture_log(fn ->
            assert run(
                     [@create],
                     draft,
                     model_after([add_attribute(:heading, 3)]),
                     @context,
                     saving_opts
                   ) == :done
          end)

        assert log =~ "#{Path.relative_to_cwd(path)} was saved while the run applied it"
        assert draft_ops() == [:add_attribute, :rename_attribute]
      end)

      assert read_draft(opts) == saved
      refute File.exists?(path <> ".compacting")
      refute File.exists?(path <> ".compacted")
    end

    test "fails and touches nothing when a compaction left a draft moved aside", %{
      scratch: scratch
    } do
      opts = opts!("stranded_compacting")
      aside_path = draft_path(opts) <> ".compacting"
      File.write!(aside_path, "# The draft.\n")

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)
        assert reason =~ "#{Path.relative_to_cwd(aside_path)} is a draft a run moved aside"
        assert reason =~ "rename it to draft.ex and run again"
        refute column_exists?("title")
      end)

      refute draft_written?(opts)
      assert File.read!(aside_path) == "# The draft.\n"
    end

    test "fails, saying how to tell which draft to keep, when a compaction left a draft moved aside beside the compacted one",
         %{scratch: scratch} do
      opts = opts!("stranded_compacting_beside_compacted")
      aside_path = draft_path(opts) <> ".compacting"
      File.write!(aside_path, "# The draft.\n")
      write_draft(opts, "# The compacted draft.\n")

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)
        assert reason =~ "#{Path.relative_to_cwd(aside_path)} is the draft a run compacted"
        assert reason =~ "unless the run says the dev database is out of step"
        refute column_exists?("title")
      end)

      assert read_draft(opts) == "# The compacted draft.\n"
      assert File.read!(aside_path) == "# The draft.\n"
    end

    test "fails and touches nothing when a compaction left its compacted file behind", %{
      scratch: scratch
    } do
      opts = opts!("stranded_compacted")
      compacted_path = draft_path(opts) <> ".compacted"
      File.write!(compacted_path, "# A save.\n")

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)

        assert reason =~
                 "#{Path.relative_to_cwd(compacted_path)} is a file a run compacting the draft"

        refute column_exists?("title")
      end)

      refute draft_written?(opts)
      assert File.read!(compacted_path) == "# A save.\n"
    end

    test "fails, naming the draft a finalize moved aside, when there's no draft.ex", %{
      scratch: scratch
    } do
      opts = opts!("stranded_finalizing")
      path = draft_path(opts)
      aside_path = path <> ".finalizing"

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert run([@create], nil, current_model, @context, opts) == :done

        File.rename!(path, aside_path)
        draft_text = File.read!(aside_path)

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)

        assert reason =~
                 "#{Path.relative_to_cwd(aside_path)} is a draft a finalize moved aside and " <>
                   "didn't put back - rename it to draft.ex and run again"

        refute draft_written?(opts)
        assert File.read!(aside_path) == draft_text
      end)
    end

    test "fails and touches nothing when a finalize left a draft moved aside beside draft.ex", %{
      scratch: scratch
    } do
      opts = opts!("stranded_finalizing_beside")
      path = draft_path(opts)
      aside_path = path <> ".finalizing"
      File.write!(aside_path, "# The draft.\n")
      write_draft(opts, "# A newer draft.\n")

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert {:failed, reason} = run([@create], nil, current_model, @context, opts)

        assert reason =~
                 "#{Path.relative_to_cwd(aside_path)} is a draft a finalize moved aside and " <>
                   "didn't put back - keep what you need from it"

        refute column_exists?("title")
      end)

      assert File.read!(path) == "# A newer draft.\n"
      assert File.read!(aside_path) == "# The draft.\n"
    end

    test "applies pending finalized migrations before the draft", %{scratch: scratch} do
      opts = opts!("pending_finalized")
      add_title = migration("20260814091522000", [add_attribute(:title, 3)])
      migrations = [@create, add_title]

      # Renaming the column the finalized migration adds, so the draft applies only after it.
      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :note, line: 3}]
      draft = saved_draft(opts, ops)

      route(scratch, fn ->
        assert run(migrations, draft, model_after(add_title.ops ++ ops), @context, opts) == :done
        assert MapSet.member?(Migrator.applied_versions(), add_title.version)
        assert draft_ops() == [:rename_attribute]
        assert column_exists?("note")
        refute column_exists?("title")
      end)
    end

    test "fails with the database's error when a finalized migration fails to apply", %{
      scratch: scratch
    } do
      opts = opts!("finalized_fails")
      migrations = [@create, migration("20260814091522000", [create_note(3)])]

      route(scratch, fn ->
        put_note_table_in_the_way()

        assert {:failed, reason} =
                 run(migrations, nil, model_after([create_note(3)]), @context, opts)

        assert reason =~ "my_app_note"
        refute reason =~ "no match of right hand side value"
      end)
    end

    test "fails when the draft fails to apply, and applies it on the next run", %{
      scratch: scratch
    } do
      opts = opts!("resumes")
      ops = [create_note(3)]
      current_model = model_after(ops)
      draft = saved_draft(opts, ops)

      route(scratch, fn ->
        put_note_table_in_the_way()

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ "my_app_note"
        assert draft_ops() == nil

        {:ok, _result} = Connection.query(~s{DROP TABLE "hologram_data"."my_app_note"})

        assert run([@create], draft, current_model, @context, opts) == :done
        assert draft_ops() == [:create_entity_type]
      end)
    end

    test "fails when another run holds the dev database", %{
      model: model,
      scratch: scratch,
      scratch_opts: scratch_opts
    } do
      opts = opts!("locked")
      {:ok, session} = Postgrex.start_link(scratch_opts)

      %{rows: [[true]]} =
        Postgrex.query!(session, "SELECT pg_try_advisory_lock($1)", [@generator_lock_key])

      # Dev.run/5 itself, since the wrapper would wait for the key the session holds.
      route(scratch, fn ->
        assert Dev.run([@create], nil, model, @context, opts) ==
                 {:failed, "another run is already working on the dev database"}
      end)

      assert %{rows: [[true]]} =
               Postgrex.query!(session, "SELECT pg_advisory_unlock($1)", [@generator_lock_key])

      GenServer.stop(session)

      route(scratch, fn ->
        assert run([@create], nil, model, @context, opts) == :nothing_to_do
      end)
    end

    test "builds an index the model derives that an earlier apply left unbuilt", %{
      scratch: scratch
    } do
      opts = opts!("repairs_index")
      current_model = model_after([unique_slug(3)])

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, opts) == :done

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        drop_index(@slug_index)

        assert run([@create], draft, current_model, @context, opts) == :nothing_to_do
        assert index_exists?(@slug_index)
      end)
    end

    test "fails when an index it repairs meets rows repeating its key, and builds it once they're fixed",
         %{scratch: scratch} do
      opts = opts!("repair_fails")
      current_model = model_after([unique_slug(3)])

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, opts) == :done

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        drop_index(@slug_index)
        insert_slug_task("taken")
        insert_slug_task("taken")

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ ~s{found 1 duplicate key in "my_app_task" over ("slug")}
        refute index_exists?(@slug_index)
        assert stored_status() == :mismatch

        {:ok, _result} = Connection.query(~s{DELETE FROM "hologram_data"."my_app_task"})

        assert run([@create], draft, current_model, @context, opts) == :nothing_to_do
        assert index_exists?(@slug_index)
        assert stored_status() == :in_step
      end)
    end

    test "stores a mismatch when the index repair after the draft ops it applied fails", %{
      scratch: scratch
    } do
      opts = opts!("repair_fails_after_apply")
      slug_model = model_after([unique_slug(3)])
      current_model = model_after([unique_slug(3), add_attribute(:note, 4)])

      route(scratch, fn ->
        assert run([@create], nil, slug_model, @context, opts) == :done

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        drop_index(@slug_index)
        insert_slug_task("taken")
        insert_slug_task("taken")

        assert {:failed, reason} = run([@create], draft, current_model, @context, opts)
        assert reason =~ ~s{found 1 duplicate key in "my_app_task" over ("slug")}
        assert column_exists?("note")
        assert stored_status() == :mismatch
      end)
    end

    # A cast of "01" and "1" makes them one key, which only the unique index tells: the index an
    # earlier apply left unbuilt is built first, so the cast meets it and refuses.
    test "builds the indexes the applied draft ops derive before it applies the rest", %{
      scratch: scratch
    } do
      opts = opts!("builds_applied_indexes")
      slug_model = model_after([unique_slug(3)])

      integer_model = model_after([%{unique_slug(3) | type: :integer}])

      route(scratch, fn ->
        assert run([@create], nil, slug_model, @context, opts) == :done

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        drop_index(@slug_index)
        insert_slug_task("01")
        insert_slug_task("1")

        assert {:failed, reason} = run([@create], draft, integer_model, @context, opts)
        assert reason =~ ~s{1 key over ("slug") would repeat once converted}

        assert index_exists?(@slug_index)
        assert length(Migrator.draft_row().ops) == length(draft.ops)
      end)
    end

    test "converges the given plan's indexes when it leaves the database in step", %{
      scratch: scratch
    } do
      opts = opts!("converges_plan")
      current_model = model_after([parent_relationship(3)])
      plan_opts = Keyword.put(opts, :plan, fn -> plan(current_model) end)

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, plan_opts) == :done
        assert index_exists?(@parent_index)
      end)
    end

    test "works out the plan once the run applied its ops, not as it starts", %{
      scratch: scratch
    } do
      opts = opts!("plan_worked_out_after_run")
      current_model = model_after([parent_relationship(3)])
      test_pid = self()

      plan_fun = fn ->
        send(test_pid, {:plan_worked_out, column_exists?("parent_id")})
        plan(current_model)
      end

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, Keyword.put(opts, :plan, plan_fun)) ==
                 :done

        assert_received {:plan_worked_out, true}
        refute_received {:plan_worked_out, false}
        assert index_exists?(@parent_index)
      end)
    end

    test "converges the plan it converged before again once a run applied ops", %{
      scratch: scratch
    } do
      opts = opts!("converges_plan_after_ops")
      current_model = model_after([parent_relationship(3)])
      plan_opts = Keyword.put(opts, :plan, fn -> plan(current_model) end)

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, plan_opts) == :done
        assert index_exists?(@parent_index)

        # As if the ops the next run applies replaced the indexed table.
        drop_index(@parent_index)

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        next_model = model_after([parent_relationship(3), add_attribute(:note, 4)])

        assert run([@create], draft, next_model, @context, plan_opts) == :done
        assert column_exists?("note")
        assert index_exists?(@parent_index)
      end)
    end

    test "converges no plan when it stops at a question", %{scratch: scratch} do
      opts = opts!("converges_no_plan")

      required_title = %{add_attribute(:title, 3) | opts: []}

      current_model =
        Model.empty()
        |> Model.fold(@create.ops)
        |> Model.fold([parent_relationship(3), required_title], validate_filled_adds: false)

      plan_opts = Keyword.put(opts, :plan, fn -> plan(current_model) end)

      route(scratch, fn ->
        # The reference's column applied with no plan, so a plan converged at the question would
        # build its index.
        assert run([@create], nil, model_after([parent_relationship(3)]), @context, opts) == :done
        assert column_exists?("parent_id")
        refute index_exists?(@parent_index)

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        assert {:question, _path, _line} =
                 run([@create], draft, current_model, @context, plan_opts)

        refute index_exists?(@parent_index)
      end)
    end

    test "returns :out_of_step when the draft no longer begins with the ops the database applied",
         %{
           model: model,
           scratch: scratch
         } do
      opts = opts!("out_of_step")
      applied_ops = [add_attribute(:title, 3)]
      ops = [add_attribute(:note, 3)]

      route(scratch, fn ->
        apply_whole_draft(applied_ops, model)

        current_model = model_after(ops)

        assert run([@create], saved_draft(opts, ops), current_model, @context, opts) ==
                 :out_of_step

        refute column_exists?("note")
      end)
    end

    test "returns :rebuild_needed when schema reconciliation manages the database", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("rebuild_needed")

      route(scratch, fn ->
        SchemaReconciler.write_marker(%{
          SchemaReconciler.read_marker()
          | managed_by: "reconciliation"
        })

        assert run([@create], nil, model, @context, opts) == :rebuild_needed
      end)
    end
  end

  describe "apply_draft/5" do
    test "applies the pending finalized migrations, then the draft, and writes nothing", %{
      scratch: scratch
    } do
      opts = opts!("apply_draft")
      add_title = migration("20260814091522000", [add_attribute(:title, 3)])

      # Renaming the column the finalized migration adds, so the draft applies only after it.
      ops = [%{op: :rename_attribute, entity_type: MyApp.Task, from: :title, to: :note, line: 3}]
      draft = saved_draft(opts, ops)

      route(scratch, fn ->
        assert apply_draft(
                 [@create, add_title],
                 draft,
                 model_after(add_title.ops ++ ops),
                 @context,
                 opts
               ) ==
                 :done

        assert MapSet.member?(Migrator.applied_versions(), add_title.version)
        assert draft_ops() == [:rename_attribute]
        assert column_exists?("note")
        refute column_exists?("title")
      end)

      assert read_draft(opts) == draft.source_code
      assert stored_status() == :in_step
    end

    test "applies the draft without writing what the model adds past it", %{scratch: scratch} do
      opts = opts!("apply_draft_no_amend")
      ops = [add_attribute(:title, 3)]
      draft = saved_draft(opts, ops)
      current_model = model_after([add_attribute(:title, 3), add_attribute(:note, 4)])

      route(scratch, fn ->
        assert apply_draft([@create], draft, current_model, @context, opts) == :done
        assert draft_ops() == [:add_attribute]
        refute column_exists?("note")
      end)

      assert read_draft(opts) == draft.source_code
      assert stored_status() == :mismatch
    end

    test "converges the given plan's indexes when it leaves the database in step", %{
      scratch: scratch
    } do
      opts = opts!("apply_draft_converges_plan")
      ops = [parent_relationship(3)]
      draft = saved_draft(opts, ops)
      current_model = model_after(ops)
      plan_opts = Keyword.put(opts, :plan, fn -> plan(current_model) end)

      route(scratch, fn ->
        assert apply_draft([@create], draft, current_model, @context, plan_opts) == :done
        assert index_exists?(@parent_index)
      end)
    end

    test "returns :nothing_to_do when there's no draft", %{scratch: scratch} do
      opts = opts!("apply_draft_none")
      current_model = model_after([add_attribute(:title, 3)])

      route(scratch, fn ->
        assert apply_draft([@create], nil, current_model, @context, opts) == :nothing_to_do
        assert draft_ops() == nil
      end)

      refute draft_written?(opts)
    end

    test "returns the first question the draft holds and applies none of its ops", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("apply_draft_question")
      add_title = migration("20260814091522000", [add_attribute(:title, 3)])

      draft =
        saved_draft(opts, [
          add_attribute(:note, 3),
          %{op: :resolve!, kind: :delete_attribute, payload: [], line: 5}
        ])

      route(scratch, fn ->
        assert apply_draft([@create, add_title], draft, model, @context, opts) ==
                 {:question, draft_path(opts), 5}

        assert column_exists?("title")
        assert draft_ops() == nil
        refute column_exists?("note")
      end)

      assert read_draft(opts) == draft.source_code
    end

    test "builds an index the model derives that an earlier apply left unbuilt", %{
      scratch: scratch
    } do
      opts = opts!("apply_draft_repairs_index")
      current_model = model_after([unique_slug(3)])

      route(scratch, fn ->
        assert run([@create], nil, current_model, @context, opts) == :done

        draft =
          opts
          |> draft_path()
          |> Generator.compile_draft()

        drop_index(@slug_index)

        assert apply_draft([@create], draft, current_model, @context, opts) == :nothing_to_do
        assert index_exists?(@slug_index)
      end)
    end

    test "fails with the database's error when the draft fails to apply", %{scratch: scratch} do
      opts = opts!("apply_draft_fails")
      ops = [create_note(3)]
      draft = saved_draft(opts, ops)

      route(scratch, fn ->
        put_note_table_in_the_way()

        assert {:failed, reason} = apply_draft([@create], draft, model_after(ops), @context, opts)
        assert reason =~ "my_app_note"
        assert draft_ops() == nil
      end)
    end
  end

  describe "finalize/5" do
    test "runs, then finalizes the draft and records it as applied from the applied draft", %{
      scratch: scratch
    } do
      opts = opts!("finalize")
      current_model = model_after([add_attribute(:title, 3)])

      route(scratch, fn ->
        assert {:finalized, path} = finalize([@create], nil, current_model, @context, opts)
        assert Path.dirname(path) == opts[:dir]
        assert Path.basename(path) =~ ~r/\A\d{17}\.ex\z/
        assert File.read!(path) =~ "add_attribute :title, :string"
        refute draft_written?(opts)

        assert draft_ops() == nil
        assert column_exists?("title")

        version = Path.basename(path, ".ex")
        assert version in Enum.map(ModelHistory.fetch_migrations(), & &1.version)
      end)

      assert stored_status() == :in_step
    end

    test "fails, naming the draft an earlier finalize moved aside, when there's no draft.ex", %{
      scratch: scratch
    } do
      opts = opts!("finalize_stranded")
      path = draft_path(opts)
      aside_path = path <> ".finalizing"

      route(scratch, fn ->
        current_model = model_after([add_attribute(:title, 3)])

        assert run([@create], nil, current_model, @context, opts) == :done

        File.rename!(path, aside_path)
        draft_text = File.read!(aside_path)

        assert {:failed, reason} = finalize([@create], nil, current_model, @context, opts)
        assert reason =~ "rename it to draft.ex and run again"

        refute draft_written?(opts)
        assert File.read!(aside_path) == draft_text
        assert draft_ops() == [:add_attribute]
      end)
    end

    test "keeps a status a live reload stored for a newer model while it finalized", %{
      scratch: scratch
    } do
      current_model = model_after([add_attribute(:title, 3)])
      newer_model = model_after([add_attribute(:title, 3), add_attribute(:note, 4)])

      # A live reload pass for a newer model, storing its status as the finalized file is written.
      format = fn text ->
        if text =~ ~r/\.V\d{17} do/ do
          refute status([@create], nil, newer_model, @context) == :in_step
        end

        text
      end

      opts =
        "finalize_superseded"
        |> opts!()
        |> Keyword.put(:format, format)

      route(scratch, fn ->
        assert {:finalized, _path} = finalize([@create], nil, current_model, @context, opts)
      end)

      refute stored_status() == :in_step
    end

    test "records the draft it finalized when the formatter rewrites an Elixir fn of it", %{
      model: model,
      scratch: scratch
    } do
      # As a formatter plugin can rewrite an fn.
      format = &String.replace(&1, "String.slice(id, 0, 8)", "id |> String.slice(0, 8)")

      opts =
        "finalize_formatter_rewrite"
        |> opts!()
        |> Keyword.put(:format, format)

      path = draft_path(opts)

      write_draft(opts, """
      defmodule #{inspect(opts[:namespace])}.Draft do
        use Hologram.Migration

        update_entity_type MyApp.Task do
          add_attribute :code, :string, optional: true, backfill: fn id -> String.slice(id, 0, 8) end
        end
      end
      """)

      [{module, _bytecode}] = Code.compile_file(path)
      draft = Loader.draft([module])

      current_model = model_after(draft.ops)

      route(scratch, fn ->
        Migrator.apply_draft_ops!(draft, draft.ops, model, @context)

        assert {:finalized, finalized_path} =
                 finalize([@create], draft, current_model, @context, opts)

        assert File.read!(finalized_path) =~ "id |> String.slice(0, 8)"
        assert draft_ops() == nil

        version = Path.basename(finalized_path, ".ex")
        assert version in Enum.map(ModelHistory.fetch_migrations(), & &1.version)
      end)

      assert stored_status() == :in_step
    end

    test "records the draft it finalized when a constant backfill that keeps the rows was put on an applied op",
         %{model: model, scratch: scratch} do
      opts = opts!("finalize_backfill_keeps_rows")
      path = draft_path(opts)

      write_draft(opts, city_draft_text(opts))

      [{module, _bytecode}] = Code.compile_file(path)
      applied_draft = Loader.draft([module])

      route(scratch, fn ->
        insert_task()
        Migrator.apply_draft_ops!(applied_draft, applied_draft.ops, model, @context)

        text =
          opts
          |> read_draft()
          |> String.replace(~s(default: "Rome"), ~s(default: "Rome", backfill: "Rome"))

        File.write!(path, text)
        draft = Generator.compile_draft(path)
        current_model = model_after(draft.ops)

        assert {:finalized, finalized_path} =
                 finalize([@create], draft, current_model, @context, opts)

        assert File.read!(finalized_path) =~ ~s(backfill: "Rome")
        assert draft_ops() == nil
        assert cities() == ["Rome"]

        version = Path.basename(finalized_path, ".ex")
        assert version in Enum.map(ModelHistory.fetch_migrations(), & &1.version)
      end)

      assert stored_status() == :in_step
    end

    test "finalizes nothing when draft.ex isn't the draft the dev database applied", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("finalize_not_applied")
      path = draft_path(opts)

      write_draft(opts, """
      defmodule #{inspect(opts[:namespace])}.Draft do
        use Hologram.Migration

        update_entity_type MyApp.Task do
          add_attribute :city, :string, optional: true, backfill: "Rome"
        end
      end
      """)

      [{module, _bytecode}] = Code.compile_file(path)
      applied_draft = Loader.draft([module])

      # Saved after the run checked it: the draft given has no text to compare, so the run takes
      # draft.ex as the draft it applied.
      saved =
        opts
        |> read_draft()
        |> String.replace(~s("Rome"), ~s("Paris"))

      write_draft(opts, saved)
      draft = %{applied_draft | source_code: nil}

      route(scratch, fn ->
        Migrator.apply_draft_ops!(applied_draft, applied_draft.ops, model, @context)

        current_model = model_after(applied_draft.ops)

        assert {:failed, reason} = finalize([@create], draft, current_model, @context, opts)
        assert reason =~ "draft.ex isn't the draft the dev database applied"
        assert draft_ops() == [:add_attribute]
      end)

      assert read_draft(opts) == saved
      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end

    test "returns :no_draft when the run has nothing to do and there's no draft", %{
      model: model,
      scratch: scratch
    } do
      opts = opts!("finalize_no_draft")

      route(scratch, fn ->
        assert finalize([@create], nil, model, @context, opts) == :no_draft
      end)

      assert File.ls!(opts[:dir]) == []
    end

    test "returns the run's question and finalizes nothing", %{scratch: scratch} do
      opts = opts!("finalize_question")

      required_title = %{add_attribute(:title, 3) | opts: []}

      current_model =
        Model.empty()
        |> Model.fold(@create.ops)
        |> Model.fold([required_title], validate_filled_adds: false)

      route(scratch, fn ->
        assert {:question, _path, _line} = finalize([@create], nil, current_model, @context, opts)
      end)

      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end
  end
end
