defmodule Hologram.Migration.Loader do
  @moduledoc false

  alias Hologram.Reflection

  @doc """
  Returns the migrations the given migration modules define, ordered by version.

  Each migration is a map with :version, :path, :ops, :source_code and :module. The migration
  draft's version is :draft, and it sorts last. Raises naming
  both files when two modules define the same version - one directory holds every migration of an
  app, but an umbrella's apps each have their own.
  """
  @spec from_modules!(list(module)) :: list(%{atom => any})
  def from_modules!(modules) do
    modules
    |> Enum.map(&migration/1)
    |> sort_and_validate!()
  end

  @doc """
  Returns the finalized migrations the project's migration modules define, ordered by version (see
  `from_modules!/1`).

  The migration draft is left out: it isn't part of the history a deployment runs, and a build
  outside dev and test refuses it. `draft/0` returns it.
  """
  @spec list!() :: list(%{atom => any})
  def list! do
    list!(Reflection.list_migrations())
  end

  @doc """
  Returns the finalized migrations among the given migration modules, ordered by version, as
  `list!/0` does for the project's.
  """
  @spec list!(list(module)) :: list(%{atom => any})
  def list!(modules) do
    modules
    |> Enum.map(&migration/1)
    |> Enum.reject(&draft?/1)
    |> sort_and_validate!()
  end

  @doc """
  Returns the migration the project's migration draft, `app/migrations/draft.ex`, defines, in the
  shape `from_modules!/1` gives, with :draft as its version - or nil when the project has no draft.
  Raises when the project has more than one (see `draft/1`).
  """
  @spec draft() :: %{atom => any} | nil
  def draft do
    draft(Reflection.list_migrations())
  end

  @doc """
  Returns the migration draft among the given migration modules, in the shape `from_modules!/1`
  gives - or nil when none of them is a draft.

  A project has at most one draft, but an umbrella's apps each have their own migrations
  directory, so each could hold one. Raises Hologram.CompileError naming every draft's module and
  file then, rather than applying and checking one of them only.
  """
  @spec draft(list(module)) :: %{atom => any} | nil
  def draft(modules) do
    drafts =
      modules
      |> Enum.map(&migration/1)
      |> Enum.filter(&draft?/1)
      |> Enum.sort_by(& &1.path)

    case drafts do
      [] ->
        nil

      [draft] ->
        draft

      drafts ->
        raise Hologram.CompileError,
          message:
            "the project has #{length(drafts)} migration drafts, and it can have one - " <>
              Enum.map_join(drafts, ", ", &"#{inspect(&1.module)} (#{&1.path})") <>
              " - move their ops into one of them and delete the others"
    end
  end

  @doc """
  Returns the absolute path of the project's migrations directory, `app/migrations/` in the
  OTP app's directory.

  Raises unless the project compiles `app/migrations/`, through it or a directory holding
  it, like `app/`: the migration modules there would be left out of the build without a
  word, the history would read as empty, and the generator would write the whole of it
  again. Requires a Mix project context.
  """
  @spec migrations_dir!() :: String.t()
  def migrations_dir! do
    app_dir = Reflection.otp_app_dir()

    if not compiles_migrations_dir?(app_dir, project_elixirc_paths(app_dir)) do
      raise "the project does not compile app/migrations/, where migration modules live - " <>
              "add \"app\" to elixirc_paths in mix.exs"
    end

    migrations_dir(app_dir)
  end

  @doc """
  Validates that the project compiles the migration files the given app directory's
  `app/migrations/` holds - by default, the OTP app's. Returns :ok when it does, or when
  the directory holds no migration file.

  Run by the Hologram compiler on every build, a release's included: a build whose
  elixirc_paths leave the directory out, perhaps for one environment only, would ship
  without its migrations, and the app would then refuse to boot with its model uncovered,
  naming no cause. Raises Hologram.CompileError naming the directory instead. Requires a
  Mix project context.

  Only the OTP app's directory is checked - where the generator writes. An umbrella sibling
  or a dependency holding migrations of its own is checked when its own build runs this.
  """
  @spec validate_migrations_compiled!(String.t()) :: :ok
  def validate_migrations_compiled!(app_dir \\ Reflection.otp_app_dir()) do
    # Read only when there is something to check: in an umbrella, reading the paths enters
    # the app's project, and live reload runs this check on every reload.
    if migration_files?(app_dir) do
      validate_migrations_compiled!(app_dir, project_elixirc_paths(app_dir))
    else
      :ok
    end
  end

  @doc """
  Validates that the given elixirc_paths compile the migration files of the given app
  directory's `app/migrations/` (see `validate_migrations_compiled!/1`).
  """
  @spec validate_migrations_compiled!(String.t(), list(String.t())) :: :ok
  def validate_migrations_compiled!(app_dir, elixirc_paths) do
    if migration_files?(app_dir) and not compiles_migrations_dir?(app_dir, elixirc_paths) do
      raise Hologram.CompileError,
        message:
          "app/migrations/ holds migration files, but this build does not compile the " <>
            "directory, so the app would ship without its migrations - add \"app\" to " <>
            "elixirc_paths in mix.exs, for every environment"
    end

    :ok
  end

  @doc """
  Validates that none of the given migrations is the migration draft, in a build of the given
  environment.

  The draft compiles in dev and test, where the generator writes it and the dev database applies
  it. Any other build is headed for a deployment, which runs finalized migrations only. Returns
  :ok, or raises Hologram.CompileError naming the draft's file.
  """
  @spec validate_no_draft!(list(%{atom => any}), atom) :: :ok
  def validate_no_draft!(migrations, env) do
    draft = Enum.find(migrations, &draft?/1)

    if draft && env not in [:dev, :test] do
      raise Hologram.CompileError,
        message:
          "#{draft.path} is a migration draft - finalize it with mix holo.gen.migration --finalize"
    end

    :ok
  end

  @doc """
  Validates that the project has no migration draft, in a build of the given environment (see
  `validate_no_draft!/2`).

  Reads the compiled migration modules, so it covers a beam the build reuses from another
  environment, as `validate_project_resolved!/1` does. Lists the modules only in a build that
  refuses the draft.
  """
  @spec validate_project_no_draft!(atom) :: :ok
  def validate_project_no_draft!(env) when env in [:dev, :test], do: :ok

  def validate_project_no_draft!(env), do: validate_no_draft!(List.wrap(draft()), env)

  @doc """
  Validates that the project's migration draft, when it has one, is in the OTP app's migrations
  directory (see `validate_draft_in_app!/2`).
  """
  @spec validate_project_draft_in_app!() :: :ok
  def validate_project_draft_in_app!, do: validate_draft_in_app!(draft(), Reflection.otp_app())

  @doc """
  Validates that the given migration draft, when there is one, belongs to the given OTP app, whose
  `app/migrations/` the generator, finalize and the dev reset work on.

  In an umbrella, `draft/0` finds a sibling app's draft too, and a run on the given app's directory
  would find no draft.ex there and take the draft as deleted. Raises naming the draft's file and the
  app that holds it instead. A draft module no loaded app owns passes.
  """
  @spec validate_draft_in_app!(%{atom => any} | nil, atom) :: :ok
  def validate_draft_in_app!(nil, _otp_app), do: :ok

  def validate_draft_in_app!(draft, otp_app) do
    case Application.get_application(draft.module) do
      app when app in [nil, otp_app] ->
        :ok

      app ->
        raise "the migration draft #{app_path(app, draft.path)} is in the #{inspect(app)} app, " <>
                "not in the #{inspect(otp_app)} app this runs on - run it from the " <>
                "#{inspect(app)} app, which holds the draft"
    end
  end

  @doc """
  Validates that none of the given migrations holds a resolve! op, in a build of the given
  environment.

  An unresolved migration compiles in dev and test, so the generator, which compiles the app
  before it reads the history, can still read it and ask for its answers. Any other build is
  headed for a deployment, and an unanswered question must not reach one. Returns :ok, or raises
  Hologram.CompileError naming each resolve! op's file and line.
  """
  @spec validate_resolved!(list(%{atom => any}), atom) :: :ok
  def validate_resolved!(migrations, env) do
    unresolved = unresolved_entries(migrations)

    if unresolved != [] and env not in [:dev, :test] do
      raise Hologram.CompileError,
        message:
          "the migrations have unanswered questions, and a #{env} build refuses them:\n" <>
            unresolved_lines(unresolved) <>
            "\nWrite the ops that express what happened, delete the resolve! lines, " <>
            "then run mix holo.gen.migration."
    end

    :ok
  end

  @doc """
  Validates that none of the project's migrations holds a resolve! op, in a build of the given
  environment (see `validate_resolved!/2`).

  Reads the compiled migration modules, so it covers a beam the build reuses from another
  environment, whose compile never refused it: under `build_per_environment: false` one
  build directory serves every environment. Lists the modules only in a build that refuses
  unresolved migrations.
  """
  @spec validate_project_resolved!(atom) :: :ok
  def validate_project_resolved!(env) when env in [:dev, :test], do: :ok

  def validate_project_resolved!(env), do: validate_resolved!(list!(), env)

  @doc """
  Returns the resolve! ops of the given op list - the unanswered questions that make a
  migration file unresolved.
  """
  @spec unresolved(list(%{atom => any})) :: list(%{atom => any})
  def unresolved(ops) do
    Enum.filter(ops, &(&1.op == :resolve!))
  end

  @doc """
  Returns the lines listing the given unresolved entries (see `unresolved_entries/1`), one
  per op with its location and kind, as the refusals of an unresolved migration print them.
  """
  @spec unresolved_lines(list({String.t(), %{atom => any}})) :: String.t()
  def unresolved_lines(entries) do
    Enum.map_join(entries, "\n", fn {path, op} -> "  #{path}:#{op.line} - #{inspect(op.kind)}" end)
  end

  @doc """
  Returns the resolve! ops of the given migrations, each with the path of its migration,
  in history order.
  """
  @spec unresolved_entries(list(%{atom => any})) :: list({String.t(), %{atom => any}})
  def unresolved_entries(migrations) do
    Enum.flat_map(migrations, fn migration ->
      Enum.map(unresolved(migration.ops), &{migration.path, &1})
    end)
  end

  @doc """
  Validates that no op of the given migration file references an entity type by a name
  the file renamed away before it.

  The ops run in order, so an op before a rename refers to the entity type by the name it
  has at that point, as a draft applied in dev and renamed in a later run does: moving the
  rename first would rewrite what dev already applied. Once a file renames an entity type,
  its old name may not appear in the ops after the rename, so every line cross-references
  the model as it is at that point instead of a name that no longer exists. Once a later op
  creates an entity type by the old name, or renames another one to it, the old name refers
  to that new entity type, so the ops from that point on may use it. Returns :ok, or raises
  naming the offending line and the fix.
  """
  @spec verify_rename_order!(list(%{atom => any}), String.t()) :: :ok
  def verify_rename_order!(ops, path) do
    indexed_ops = Enum.with_index(ops)

    for {%{op: :rename_entity_type} = rename, rename_index} <- indexed_ops do
      reborn_index =
        ops
        |> Enum.drop(rename_index + 1)
        |> Enum.find_index(&names_into_existence?(&1, rename.from))

      for {op, index} <- indexed_ops,
          index > rename_index,
          reborn_index == nil or index <= rename_index + reborn_index do
        verify_rename_reference!(op, rename, path)
      end
    end

    :ok
  end

  # Any compiled directory that is app/migrations or holds it compiles the migrations.
  defp compiles_migrations_dir?(app_dir, elixirc_paths) do
    migrations_dir = migrations_dir(app_dir)

    elixirc_paths
    |> Enum.map(&Path.expand(&1, app_dir))
    |> Enum.any?(&(migrations_dir == &1 or String.starts_with?(migrations_dir, &1 <> "/")))
  end

  defp migrations_dir(app_dir), do: Path.join([app_dir, "app", "migrations"])

  # A migration's path is relative to the directory its app compiled in, an umbrella app's own.
  defp app_path(app, path) do
    case Mix.Project.apps_paths() do
      %{^app => app_path} ->
        app_path
        |> Path.join(path)
        |> Path.relative_to_cwd()

      _apps_paths ->
        path
    end
  end

  defp migration_files?(app_dir) do
    dir = migrations_dir(app_dir)

    case File.ls(dir) do
      {:ok, file_names} -> Enum.any?(file_names, &String.ends_with?(&1, ".ex"))
      {:error, _reason} -> false
    end
  end

  # Mix's own default when a project sets no elixirc_paths. An umbrella's app is read
  # from its own project, the one its config lives in.
  defp project_elixirc_paths(app_dir) do
    config =
      case Mix.Project.apps_paths() do
        nil ->
          Mix.Project.config()

        _apps_paths ->
          Mix.Project.in_project(Reflection.otp_app(), app_dir, fn _module ->
            Mix.Project.config()
          end)
      end

    Keyword.get(config, :elixirc_paths, ["lib"])
  end

  defp references_entity?(op, module) do
    changes = Map.get(op, :changes, [])
    changed_relationship_type = Keyword.get(changes, :type)

    Map.get(op, :entity_type) == module or
      Map.get(op, :from) == module or
      relationship_target?(Map.get(op, :type), module) or
      relationship_target?(changed_relationship_type, module)
  end

  defp relationship_target?(type, module) do
    type == module or type == [module]
  end

  defp draft?(migration), do: migration.version == :draft

  defp migration(module), do: Map.put(module.__hologram_migration__(), :module, module)

  # The draft sorts after every finalized migration, where it lands once finalized.
  defp sort_and_validate!(migrations) do
    migrations = Enum.sort_by(migrations, &{draft?(&1), &1.version})

    migrations
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(&validate_distinct_versions!/1)

    migrations
  end

  defp validate_distinct_versions!([%{version: version} = first, %{version: version} = second]) do
    raise Hologram.CompileError,
      message:
        "migration version #{version} is defined twice - " <>
          "#{inspect(first.module)} (#{first.path}) and " <>
          "#{inspect(second.module)} (#{second.path})"
  end

  defp validate_distinct_versions!(_pair), do: :ok

  defp names_into_existence?(%{op: :create_entity_type, entity_type: module}, module), do: true

  defp names_into_existence?(%{op: :rename_entity_type, to: module}, module), do: true

  defp names_into_existence?(_op, _module), do: false

  defp verify_rename_reference!(op, rename, path) do
    if references_entity?(op, rename.from) do
      raise Hologram.CompileError,
        message:
          "#{path}:#{op.line} references #{inspect(rename.from)}, " <>
            "renamed on line #{rename.line} - " <>
            "use #{inspect(rename.to)}"
    end
  end
end
