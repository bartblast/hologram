defmodule Hologram.Migration.Generator do
  @moduledoc false

  alias Hologram.Commons.FileUtils
  alias Hologram.DB.DDL
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Job
  alias Hologram.Migration
  alias Hologram.Migration.CommentWrapper
  alias Hologram.Migration.Compactor
  alias Hologram.Migration.Diff
  alias Hologram.Migration.Loader
  alias Hologram.Migration.ShadowVerifier
  alias Hologram.Reflection
  alias Hologram.Sync.Lens.StandIn

  @indent "  "

  # The menu's calls are padded to one column so the outcomes line up, and the entity
  # type's module name makes the longest call variable.
  @menu_call_width 42

  # Ops on an entity type itself are flat statements even though they name one - blocks scope
  # member ops, and these scope nothing. set_user_entity_type names an entity type without
  # belonging to it, so a block would file it under the type it points at, or under nil
  # when the user entity type is being removed.
  @flat_entity_type_ops [:delete_entity_type, :rename_entity_type, :set_user_entity_type]

  @kept_tabs "tabs opened before the deploy keep working"

  @old_tabs "Tabs opened before the deploy"

  # An applied migration is frozen, so the option can't be added to it.
  @before_apply "before the migration is applied"

  @doc """
  Writes into the migration draft what takes the given finalized migrations and draft to the given
  model, and returns :nothing_to_do when they already produce it, or {:ok, path, question_lines},
  the lines of the written file's new resolve! calls, in order.

  The draft is `draft.ex` in `:dir`. The new sections go below what it holds, before its module's
  `end`, so its hand-written code and comments stay as they are. The text is written beside the
  draft and renamed over it, so a write that fails leaves the draft whole. A draft.ex holding other
  text than the given draft compiled from, as one saved since, raises and stays as it is, unless
  the draft has no text to compare (see `Hologram.Migration`). Without a draft, a new one is written
  there. The given draft holds no resolve! - the fold refuses one, and its questions are answered
  before new ones are asked.

  What the draft created under a name the finalized migrations don't have never reached production,
  so no tab opened before the deploy reads it: a delete of it asks no question, the rename questions offer no old_clients_get for it, and no note
  about those tabs is written for it. The other questions about it stay, since the dev rows still
  need what they ask for.

  The file isn't compiled - `compile_draft/1` does that once it holds no questions.

  Options:
    * `:dir` - the directory of the draft (required)
    * `:namespace` - the namespace of a new draft's module, unless a migration in `:dir` already
      has one - the newest of those is followed, so a project that renamed it keeps the new one.
      Required while `:dir` holds no migration
    * `:format` - formats what's written, by default with the vocabulary's locals_without_parens
      alone; the generate task passes the project's formatter
    * `:formatter_opts` - the project's formatter options, whose `:line_length` is the width the
      comments written into the draft wrap at, 98 by default
  """
  @spec amend(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, keyword) ::
          :nothing_to_do | {:ok, String.t(), list(pos_integer)}
  def amend(finalized, draft, current_model, opts) do
    finalized_model = Enum.reduce(finalized, Model.empty(), &Model.fold(&2, &1.ops))
    replayed = if draft, do: Model.fold(finalized_model, draft.ops), else: finalized_model
    born = draft_born(draft, finalized_model)

    plan =
      replayed
      |> Diff.diff(current_model)
      |> spare_draft_born(born)
      |> note_old_tabs(replayed, current_model, born)
      |> lift_requirements(replayed, current_model)
      |> put_missing_parts(replayed)
      |> note_kept_ids(replayed, current_model, born)

    if plan.ops == [] and plan.questions == [] do
      :nothing_to_do
    else
      format = Keyword.get(opts, :format, &format/1)

      {path, text, first_line} = draft_text(plan, finalized, draft, format, opts)

      FileUtils.write_atomically!(path, text)

      {:ok, path, resolve_lines(text, first_line)}
    end
  end

  @doc """
  Writes into the migration draft the question asking which values the rows that existed before
  the draft get for one member, when the dev database, which applied the draft run by run, gave
  them other values than the finalized migration, applied whole, would. Returns
  {:ok, path, [question_line]}, the line of the written resolve! call.

  The question is answered with a backfill on a line the dev database applied, which it names by
  what the line says and its number. It goes at the end of the draft, in an update_entity_type
  block of its own, written the way `amend/4` writes its sections, with the same check that
  draft.ex still holds the text the draft compiled from.

  The question is a map with:
    * `:entity_type` - the entity type whose rows differ
    * `:member` - `{:attribute, name}` or `{:relationship, name}`, the member as the draft's end
      names it
    * `:op` - the applied op to put the backfill on, with its `:op`, `:name` and `:line`
    * `:lines` - the numbers of the new lines that make production fill the rows otherwise, at
      least one
    * `:dev` - the backfill that keeps the value the dev database gave the rows, a constant
      other than nil, since a backfill can't be nil
    * `:dev_held` - what the rows hold in the dev database at the draft's end: `{:value, value}`
      when every row holds the value, which differs from `:dev` when a later line cast the
      column, `{:nils, value}` when the rows that were empty hold it and the others keep their
      own values, or `:other` when what they hold depends on the row
    * `:production` - `{:value, value}` when production gives the rows a constant, nil included,
      `:other` when it gives them something else, or `:refused` when it would refuse them. A
      refusal offers no reset, since a dev database holding no such rows lets the draft through,
      and production still refuses it: the other answer is a backfill of another value, then a
      reset
    * `:production_backfill?` - whether a backfill of production's value on the same op leaves
      production's rows as they are, so it can be offered as an answer. Only true with a
      `:production` of `{:value, value}` and a value other than nil. Without it, the other answer
      is resetting the dev database
    * `:refused_elsewhere` - optional, the members, as `{entity_type, name}`, whose rows the
      finalized migration would refuse besides the ones this question is about, a column a later
      line deletes named by its column's name, a string. With any, the question offers no reset,
      which would leave the dev database holding none of the rows production refuses, and names
      them, for a later run to report

  Options: `:dir` and `:format`, as for `amend/4`.
  """
  @spec ask_backfill(%{atom => any}, %{atom => any}, keyword) ::
          {:ok, String.t(), list(pos_integer)}
  def ask_backfill(draft, question, opts) do
    format = Keyword.get(opts, :format, &format/1)
    plan = %{ops: [], questions: [Map.put(question, :kind, :backfill)]}

    {path, text, first_line} = draft_text(plan, [], draft, format, opts)

    FileUtils.write_atomically!(path, text)

    {:ok, path, resolve_lines(text, first_line)}
  end

  @doc """
  Compiles the migration draft at the given path and returns its migration, in the shape
  `Hologram.Migration.Loader.from_modules!/1` gives.

  The draft's module is usually loaded already, from the build, so it's redefined without a
  warning. A failing compile raises and leaves the file in place, with the answers written in it.
  """
  @spec compile_draft(String.t()) :: %{atom => any}
  def compile_draft(path), do: compile_migration_file(path)

  @doc """
  Turns the migration draft, `draft.ex` in `:dir`, into a finalized migration following the given
  finalized ones, and returns that migration, in the shape `Hologram.Migration.Loader.from_modules!/1`
  gives.

  The file is renamed after a version made of the given UTC timestamp down to the millisecond,
  bumped by a millisecond while that version is taken - a file taking it during the verification
  stays, and the finalize fails - and its module's last name segment, `Draft`, becomes
  `V<version>`, its comments and hand-written code kept (see
  `Hologram.Migration.Compactor.rename_module/3`). Before the draft is replaced, the renamed file is
  compiled outside the migrations directory and shadow-verified: the finalized migrations and it,
  applied to a scratch database, must produce the given model's schema (see
  `Hologram.Migration.ShadowVerifier.verify!/2`). A draft holding no ops is refused, since it
  leaves nothing to finalize, and so is a draft the `:applied?` function returns false for. A
  failure on the way leaves the draft as it was, unloads the new module and the modules nested in
  it, and raises, naming the draft in place of the renamed copy.

  Options:
    * `:dir` - the directory of the draft (required)
    * `:format` - formats the renamed module's text, by default with the vocabulary's
      locals_without_parens alone; mix holo.db.finalize passes the project's formatter
    * `:formatter_opts` - the formatter options the renamed module is printed with, by default the
      vocabulary's locals_without_parens alone; mix holo.db.finalize passes the project's. Its
      `:line_length` is the width the starting test file's comments wrap at, 98 by default
    * `:applied?` - a function taking the finalized migration, compiled from the renamed copy, and
      returning whether it holds the draft the dev database applied, checked before the shadow
      verification; by default every one does
    * `:test_dir` - the directory the finalized migration's starting test file is written to, as
      `<version>_test.exs`, once the migration passed the verification. Left out, no test file is
      written. A version a file there holds is taken too. A failure on the way leaves no test file

  The starting test file holds no tests, only the `use Hologram.Test.MigrationCase` line and a
  comment showing `up/2`, `down/2` and, for a migration that should keep everything, like a rename,
  a round trip. The comment's entity type is the first one the migration's ops touch that stands
  both before and after it, so both functions take it; else the first one they touch; else the
  model's first; and `MyApp.SomeType` when the model has none.
  """
  @spec finalize_draft(list(%{atom => any}), %{atom => any}, DateTime.t(), keyword) ::
          %{atom => any}
  def finalize_draft(finalized, current_model, timestamp, opts) do
    dir = Keyword.fetch!(opts, :dir)
    draft_path = Path.join(dir, "draft.ex")
    refuse_stranded_draft!(draft_path)
    source = File.read!(draft_path)

    test_dir = opts[:test_dir]
    version = next_version({dir, test_dir}, after_newest(timestamp, finalized), finalized)

    formatter_opts =
      Keyword.get_lazy(opts, :formatter_opts, fn ->
        [locals_without_parens: Migration.locals_without_parens()]
      end)

    {text, module} =
      case Compactor.rename_module(source, "V#{version}", formatter_opts) do
        {:ok, text, module} -> {Keyword.get(opts, :format, & &1).(text), module}
        :error -> raise "#{draft_path} defines no migration module"
      end

    # The file is compiled and verified in a scratch app/migrations/ directory first, out of the
    # watched source directories: a dev server running beside would otherwise pick up the file in
    # the seconds the verification takes, and record it in the dev database as the draft finalized
    # even when the verification then fails and the draft goes back.
    scratch_dir =
      Path.join([
        Reflection.tmp_dir(),
        "migration_finalize",
        "#{System.unique_integer([:positive])}"
      ])

    scratch_migrations_dir = Path.join([scratch_dir, "app", "migrations"])
    scratch_path = Path.join(scratch_migrations_dir, "#{version}.ex")

    try do
      File.mkdir_p!(scratch_migrations_dir)
      File.write!(scratch_path, text)

      verified = compile_migration_file(scratch_path)

      if verified.ops == [] do
        raise "#{Path.relative_to_cwd(draft_path)} holds no ops, so there's nothing to finalize - " <>
                "delete it"
      end

      if not Keyword.get(opts, :applied?, fn _migration -> true end).(verified) do
        raise "#{Path.relative_to_cwd(draft_path)} isn't the draft the dev database applied, as " <>
                "when it changed since the run - finalize it again"
      end

      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      ShadowVerifier.verify!(finalized ++ [verified], current_model)

      test_path =
        if test_dir do
          write_test_file(test_dir, version, verified, finalized, current_model, opts)
        end

      install_with_test_file(Path.join(dir, "#{version}.ex"), text, draft_path, source, test_path)
    catch
      kind, reason ->
        unload_with_nested(module)
        reraise_naming_draft(kind, reason, __STACKTRACE__, scratch_path, draft_path)
    after
      File.rm_rf(scratch_dir)
    end
  end

  @doc """
  Moves the file at the first path to the second unless a file is there, and returns :ok,
  {:error, :eexist} with both files left, or {:error, reason} with the first file left. It returns
  {:error, {:linked, reason}} when the file is at the second path but the first path failed to go,
  so both paths name the same file and a write to either changes both, and {:error, {:copied,
  reason}} when, on a filesystem without hard links, the file was copied to the second path but the
  first path failed to go, so both paths hold the same text.
  """
  @spec move_where_free(String.t(), String.t()) ::
          :ok | {:error, File.posix() | {:linked, File.posix()} | {:copied, File.posix()}}
  def move_where_free(from, to) do
    # A link, unlike a rename, fails on a file already there.
    case File.ln(from, to) do
      :ok ->
        case File.rm(from) do
          :ok -> :ok
          {:error, reason} -> {:error, {:linked, reason}}
        end

      {:error, :eexist} ->
        {:error, :eexist}

      # A filesystem without hard links, or a directory.
      {:error, _reason} ->
        copy_where_free(from, to)
    end
  end

  @doc """
  Returns where `finalize_draft/4` moves the draft at the given path aside while it puts the
  finalized migration in its place.
  """
  @spec finalizing_path(String.t()) :: String.t()
  def finalizing_path(draft_path), do: draft_path <> ".finalizing"

  @doc """
  Puts the draft moved aside to the given path back at the given draft path, and returns :ok. A
  draft saved at the draft path since it was moved aside is newer than the one put back, so it
  stays and the one aside goes. A draft that fails to go back otherwise stays aside.
  """
  @spec put_back_draft(String.t(), String.t()) :: :ok
  def put_back_draft(aside_path, draft_path) do
    if move_where_free(aside_path, draft_path) == {:error, :eexist} do
      File.rm(aside_path)
    end

    :ok
  end

  # A rename would replace a file put at the destination since, so the text is copied to a file
  # only created where none is. A copy failing midway keeps the file it copies. A directory is
  # renamed, since a rename can't put one in place of a file.
  defp copy_where_free(from, to) do
    with {:ok, text} <- File.read(from),
         :ok <- write_new(to, text) do
      case File.rm(from) do
        :ok -> :ok
        {:error, reason} -> {:error, {:copied, reason}}
      end
    else
      {:error, :eisdir} -> File.rename(from, to)
      error -> error
    end
  end

  @doc """
  Returns the text of the migration module with the given name expressing the given plan,
  formatted with the given function, with the comments it writes wrapped at the given line length.

  Entity type renames come first, so every later line names the type as the current model
  does - then the blocks creating entity types, so a relationship never sits above the type it
  targets, then the other entity type blocks, each group in alphabetical order, then the flat ops.
  The blocks asking for a fill come last, each below the types its suggested backfills create rows
  of and above the ones they read. A question about a delete stands where its op would, and what the plan
  notes about tabs opened before the deploy stands above the op it's about. The default
  formatting writes the vocabulary parens-free, as a project importing Hologram's formatter
  config formats it; the generate task formats with the project's own config, so a fresh
  file is what the project's mix format would write.
  """
  @spec render(%{atom => any}, module, (String.t() -> String.t()), pos_integer) :: String.t()
  def render(plan, module, format \\ &format/1, line_length \\ 98) do
    {delete_questions, questions} = Enum.split_with(plan.questions, &(&1.kind == :delete))
    noted = Map.get(plan, :old_tab_lines, %{})

    # What is written for the ops that aren't written as they are.
    statements =
      noted
      |> Map.new(fn {op, lines} -> {op, render_noted(op, lines)} end)
      |> Map.merge(Map.new(delete_questions, &{&1.op, render_question(&1, [])}))

    sections =
      %{plan | questions: questions}
      |> group_sections()
      |> Enum.map(&render_section(&1, statements))

    body = Enum.join(sections, "\n\n")

    # @moduledoc false because Credo's strict checks read the source, where the module
    # the generator writes would otherwise have none.
    formatted =
      format.("""
      defmodule #{inspect(module)} do
      @moduledoc false

      use Hologram.Migration

      #{body}
      end
      """)

    CommentWrapper.wrap(formatted, line_length)
  end

  # The ops that can express each ambiguity, with what each one does to existing data.
  #
  # TODO: move_attribute belongs in the attribute menu, and in the relationship one if it
  # grows a counterpart - it is reserved vocabulary with no implementation yet, so naming
  # it here would point at an op the loader rejects. Adding it waits on the lens payload
  # that says where the value travels and what happens when several rows converge on one.
  defp api_entries(%{kind: :attributes} = question) do
    Enum.concat([
      [
        "rename_attribute :old, :new                - the column is renamed, its data kept",
        "delete_attribute :name                     - the column and its data are dropped"
      ],
      old_value_entries(question),
      ["add_attribute :name, :type, opts           - a new column, empty for existing rows"]
    ])
  end

  defp api_entries(%{kind: :entity_types} = question) do
    Enum.concat([
      [
        "rename_entity_type MyApp.Old, MyApp.New    - the table is renamed, its rows kept",
        "delete_entity_type MyApp.Old               - the table, its rows and its grants are dropped"
      ],
      old_value_entries(question),
      ["create_entity_type MyApp.New do ... end    - a new table"]
    ])
  end

  defp api_entries(%{kind: :enum_values}) do
    [
      "rename_enum_value :attr, :old, :new        - the rows holding it follow the label",
      "delete_enum_value :attr, :value            - refused while rows still hold it",
      "add_enum_value :attr, :value, opts         - before:/after: place it in the order"
    ]
  end

  defp api_entries(%{kind: :relationships} = question) do
    Enum.concat([
      [
        "rename_relationship :old, :new             - the reference is renamed, its data kept",
        "delete_relationship :name                  - the reference and its data are dropped"
      ],
      old_value_entries(question),
      ["add_relationship :name, Target, opts       - a new reference, empty for existing rows"]
    ])
  end

  defp api_entries(%{kind: :roles, entity_type: _entity_type}) do
    [
      "rename_role :old, :new                     - existing grants follow the label",
      "delete_role :name                          - the grants of that role die with it",
      "add_role :name, opts                       - a new grantable role"
    ]
  end

  # Global roles, which no entity type has.
  defp api_entries(%{kind: :roles}) do
    [
      "rename_role MyApp.Old, MyApp.New           - existing grants follow the label",
      "delete_role MyApp.Old                      - the grants of that role die with it",
      "create_role MyApp.New, opts                - a new grantable role"
    ]
  end

  defp delete_entries(%{op: op, old_clients_get: values}) do
    call = render_op(op)

    entries =
      Enum.map(values, fn value ->
        "#{call}, old_clients_get: #{old_value(op.op, value)}  - those tabs keep working " <>
          old_value_outcome(op.op, value)
      end)

    Enum.concat(entries, ["#{call}  - those tabs ask the user to reload"])
  end

  defp delete_fact(%{op: %{op: :delete_entity_type, entity_type: entity_type}}) do
    "RESOLVE: #{inspect(entity_type)} disappeared from the entity types, and tabs opened before " <>
      "the deploy still run code that reads it."
  end

  defp delete_fact(%{op: op}) do
    "RESOLVE: #{inspect(op.name)} disappeared from #{inspect(op.entity_type)}, and tabs opened " <>
      "before the deploy still run code that reads it."
  end

  defp backfill_lines(call, value, rows) do
    [
      "#{call}, backfill: #{value}  - #{rows} receive it, once, computed from each row when " <>
        "it names the row's fields",
      "#{call}, backfill: fn field -> <query words> end  - the same, in one update",
      "#{call}, backfill: fn field -> <Elixir> end  - the same, run row by row"
    ]
  end

  # The ops a question asks for that can leave old tabs without something.
  defp asked_ops(%{kind: :enum_values} = question),
    do: [%{op: :add_enum_value, entity_type: question.entity_type, attribute: question.attribute}]

  defp asked_ops(%{kind: :fill} = question) do
    for {kind, name, changes} <- question.members,
        do: %{op: kind, entity_type: question.entity_type, name: name, changes: changes}
  end

  defp asked_ops(_question), do: []

  defp block_op?(op) do
    Map.has_key?(op, :entity_type) and op.op not in @flat_entity_type_ops
  end

  # A suggestion to move values, in any question, can be answered with a backfill too.
  defp asks_fill?(questions) do
    Enum.any?(questions, &(&1.kind in [:fill, :move] or Map.has_key?(&1, :moves)))
  end

  defp created?(ops), do: Enum.any?(ops, &(&1.op == :create_entity_type))

  defp entity_of(op), do: Map.get(op, :entity_type)

  defp framework_change?(%{entity_type: entity_type} = op) do
    Reflection.job?(entity_type) and
      (op[:attribute] || op[:name]) in Job.framework_field_names()
  end

  defp framework_change?(_op), do: false

  defp freeing_ops(questions) do
    for %{kind: kind} = question when kind in [:fill, :move] <- questions,
        op <- question.freeing_ops,
        uniq: true,
        do: op
  end

  # The entity type the starting test file's comment shows: the first one the given ops touch that
  # exists on both sides of the migration, so up/2 and down/2 both take it, else the first one they
  # touch, else the first one the model has, else a placeholder. A rename of an entity type names no
  # entity_type, so it counts through the ops after it, which name the new name.
  defp example_type(ops, finalized_model, current_model) do
    touched = Enum.flat_map(ops, &touched_types/1)

    Enum.find(
      touched,
      &(Map.has_key?(finalized_model.entity_types, &1) and
          Map.has_key?(current_model.entity_types, &1))
    ) ||
      List.first(touched) ||
      current_model.entity_types
      |> Map.keys()
      |> Enum.sort()
      |> List.first(MyApp.SomeType)
  end

  # Generated text is formatted text: a long payload wraps here rather than the first
  # time someone runs mix format, so a fresh file is never a pending diff.
  # Written out per attribute with its own name and type, so the answer is an edit of a
  # line rather than a recall of the option's spelling.
  defp fill_entries(members, moves) do
    Enum.flat_map(members, fn
      {kind, name, changes} ->
        name
        |> move_values(moves)
        |> then(&tightening_lines(kind, name, changes, &1))

      {kind, name, type, opts} = member ->
        call = render_call(Atom.to_string(kind), [name, type], opts)

        lines =
          if filled?(member),
            do: ["#{call}  - #{unmoved_outcome(opts)}"],
            else: fill_lines(kind, call, opts)

        name
        |> move_values(moves)
        |> Enum.map(&"#{call}, #{&1}")
        |> Enum.concat(lines)
    end)
  end

  # A member that needs no value is asked about only for the values it could be filled with.
  defp filled?({:add_attribute, _name, _type, opts}) do
    opts[:optional] == true or Keyword.has_key?(opts, :default)
  end

  defp filled?(_member), do: false

  defp fill_fact(question) do
    if Enum.all?(question.members, &filled?/1) do
      links = for move <- question.moves, uniq: true, do: move_link(move)

      "RESOLVE: #{name_list(question.attributes)} appeared on #{inspect(question.entity_type)} " <>
        "as #{name_list(links)} disappeared."
    else
      "RESOLVE: #{name_list(question.attributes)} #{plural_verb(question.attributes)} required, " <>
        "and #{inspect(question.entity_type)} already holds rows - they need a value."
    end
  end

  # A to-one takes no default, since a default id would point every new row at one target.
  defp fill_lines(:add_relationship, call, _opts) do
    call
    |> backfill_lines("<entity or id>", "existing rows")
    |> Enum.concat(["#{call}, optional: true  - existing rows stay empty"])
  end

  # Nor does a unique attribute, since a default is one value for every row that omits it.
  defp fill_lines(_kind, call, opts) do
    default_lines =
      if opts[:unique] == true,
        do: [],
        else: [
          "#{call}, default: <value>  - existing rows receive it, and so does every row " <>
            "created without one from now on"
        ]

    call
    |> backfill_lines("<value or expression>", "existing rows")
    |> Enum.concat(default_lines)
    |> Enum.concat(["#{call}, optional: true  - existing rows stay empty"])
  end

  defp format(text) do
    formatted =
      Code.format_string!(text, locals_without_parens: Migration.locals_without_parens())

    IO.iodata_to_binary([formatted, "\n"])
  end

  # The module is usually loaded already - the draft's from the build, a finalized one from its
  # verification - so it's redefined without a warning.
  defp compile_migration_file(path) do
    previous = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    try do
      path
      |> compile_written()
      |> Enum.filter(&function_exported?(&1, :__hologram_migration__, 0))
      |> draft_migration!(path)
    after
      Code.put_compiler_option(:ignore_module_conflict, previous)
    end
  end

  defp draft_migration!([module], _path) do
    [migration] = Loader.from_modules!([module])

    migration
  end

  defp draft_migration!(_modules, path), do: raise("#{path} defines no migration module")

  # What the given draft created and still holds, under a name no name of the given model of the
  # finalized migrations has, or reaches through the draft's renames: entity types as
  # {:type, entity_type}, attributes and relationships as {:member, entity_type, name}. Tabs opened
  # before the deploy read every such name, whatever else the draft did with it on the way.
  defp draft_born(nil, _finalized_model), do: []

  defp draft_born(draft, finalized_model) do
    finalized_keys = finalized_keys(finalized_model)

    {born, renamed_keys} =
      Enum.reduce(draft.ops, {[], finalized_keys}, fn op, {born, keys} ->
        {trace_born(op, born), rename_keys(op, keys)}
      end)

    Enum.reject(born, &(&1 in finalized_keys or &1 in renamed_keys))
  end

  defp draft_born?(%{entity_type: entity_type} = op, born) do
    {:type, entity_type} in born or {:member, entity_type, op[:attribute] || op[:name]} in born
  end

  defp draft_born?(_op, _born), do: false

  defp finalized_keys(model) do
    for {entity_type, entry} <- model.entity_types,
        key <- [
          {:type, entity_type}
          | Enum.map(
              entry.attributes ++ entry.relationships,
              &{:member, entity_type, elem(&1, 0)}
            )
        ],
        do: key
  end

  defp rename_keys(%{op: kind, entity_type: entity_type, from: from, to: to}, keys)
       when kind in [:rename_attribute, :rename_relationship] do
    Enum.map(keys, fn
      {:member, ^entity_type, ^from} -> {:member, entity_type, to}
      key -> key
    end)
  end

  defp rename_keys(%{op: :rename_entity_type, from: from, to: to}, keys) do
    Enum.map(keys, fn
      {:type, ^from} -> {:type, to}
      {:member, ^from, name} -> {:member, to, name}
      key -> key
    end)
  end

  defp rename_keys(_op, keys), do: keys

  defp trace_born(%{op: :create_entity_type, entity_type: entity_type}, born) do
    [{:type, entity_type} | born]
  end

  defp trace_born(%{op: kind, entity_type: entity_type, name: name}, born)
       when kind in [:add_attribute, :add_relationship] do
    [{:member, entity_type, name} | born]
  end

  defp trace_born(%{op: kind, entity_type: entity_type, name: name}, born)
       when kind in [:delete_attribute, :delete_relationship] do
    List.delete(born, {:member, entity_type, name})
  end

  defp trace_born(%{op: :delete_entity_type, entity_type: entity_type}, born) do
    Enum.reject(born, fn
      {:type, ^entity_type} -> true
      {:member, ^entity_type, _name} -> true
      _key -> false
    end)
  end

  defp trace_born(%{op: kind} = op, born)
       when kind in [:rename_attribute, :rename_entity_type, :rename_relationship] do
    rename_keys(op, born)
  end

  defp trace_born(_op, born), do: born

  # Drops the questions and the old_clients_get choices about what the draft created. An entity
  # types question keeps the types it dropped, so its note can tell them from the user entity type.
  defp spare_draft_born(plan, born) do
    questions =
      for question <- plan.questions,
          not (question.kind == :delete and draft_born?(question.op, born)),
          do: spare_old_clients_get(question, born)

    %{plan | questions: questions}
  end

  defp spare_old_clients_get(%{kind: kind, old_clients_get: entries} = question, born)
       when kind in [:attributes, :entity_types, :relationships] do
    {born_entries, kept_entries} =
      Enum.split_with(entries, fn {key, _values} ->
        if kind == :entity_types,
          do: {:type, key} in born,
          else: draft_born?(%{entity_type: question.entity_type, name: key}, born)
      end)

    cond do
      born_entries == [] ->
        question

      kept_entries == [] ->
        Map.delete(question, :old_clients_get)

      kind == :entity_types ->
        Map.merge(question, %{
          old_clients_get: kept_entries,
          draft_born: Enum.map(born_entries, &elem(&1, 0))
        })

      true ->
        %{question | old_clients_get: kept_entries}
    end
  end

  defp spare_old_clients_get(question, _born), do: question

  # The path to write, the text and the line its new sections start at. A new draft is the
  # rendered module, an existing one gets the rendered sections inserted before its module's end.
  # The module name of a new draft is made once per draft, by a developer's task run.
  # sobelow_skip ["DOS.ModuleConcat"]
  defp draft_text(plan, finalized, nil, format, opts) do
    dir = Keyword.fetch!(opts, :dir)

    module =
      finalized
      |> namespace(opts)
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      |> Module.concat(Draft)

    File.mkdir_p!(dir)

    {Path.join(dir, "draft.ex"), render(plan, module, format, line_length(opts)), 1}
  end

  # The draft's own path was taken relative to the directory it compiled from, which needn't be this
  # one.
  defp draft_text(plan, _finalized, draft, format, opts) do
    dir = Keyword.fetch!(opts, :dir)
    path = Path.join(dir, "draft.ex")
    source = File.read!(path)
    draft_source = Map.get(draft, :source_code)

    # The draft's ops are the ones its caller applied, so sections below another text would sit
    # below ops that didn't run.
    if draft_source != nil and source != draft_source do
      raise "#{Path.relative_to_cwd(path)} changed since it last compiled - wait for the reload, " <>
              "then run again"
    end

    # The draft keeps its CRLF line breaks, which a Windows checkout can give it, for the sections
    # written into it too.
    line_break = if String.contains?(source, "\r\n"), do: "\r\n", else: "\n"

    {above, below} =
      source
      |> String.replace("\r\n", "\n")
      |> split_at_module_end(path, draft.module)

    sections =
      plan
      |> render(draft.module, format, line_length(opts))
      |> section_lines()

    # The use line is always above, so an empty line sets the sections apart.
    kept_lines = gap_above(above)
    text = Enum.join(kept_lines ++ sections ++ below, line_break)

    {path, text, length(kept_lines) + 1}
  end

  # The width the comments written into the draft wrap at.
  defp line_length(opts) do
    opts
    |> Keyword.get(:formatter_opts, [])
    |> Keyword.get(:line_length, 98)
  end

  # The given lines with their trailing blank ones replaced by one.
  defp gap_above(lines) do
    lines
    |> Enum.reverse()
    |> Enum.drop_while(&(String.trim(&1) == ""))
    |> then(&Enum.reverse(["" | &1]))
  end

  # The draft's lines above its module's end and the ones from it on. An end sharing its line with
  # code, as the last statement's, is split off onto a line of its own, so the sections go below
  # that code.
  defp split_at_module_end(source, path, module) do
    {end_line, end_column, module_column} = module_end(source, path, module)

    {above, [line | rest]} =
      source
      |> String.split("\n")
      |> Enum.split(end_line - 1)

    {before_end, from_end} = String.split_at(line, end_column - 1)

    cond do
      String.trim(before_end) == "" ->
        {above, [line | rest]}

      # The column counts what String.split_at/2 may count otherwise, as a character combining
      # with the one before it.
      not String.starts_with?(from_end, "end") ->
        raise "#{Path.relative_to_cwd(path)}:#{end_line}: put the end of #{inspect(module)} on " <>
                "a line of its own, then run again"

      # Indented as the module's defmodule is.
      true ->
        indent = String.duplicate(" ", module_column - 1)
        # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
        {above ++ [String.trim_trailing(before_end)], [indent <> from_end | rest]}
    end
  end

  # The line and column of the draft module's end, and the column of its defmodule, read from the
  # file, which can hold more than the module.
  defp module_end(source, path, module) do
    module_name = inspect(module)

    {_ast, end_position} =
      source
      |> Code.string_to_quoted!(token_metadata: true, columns: true, file: path)
      |> Macro.prewalk(nil, fn
        {:defmodule, meta, [{:__aliases__, _alias_meta, segments}, _body]} = node, nil ->
          end_meta = Keyword.get(meta, :end, [])

          if alias_names?(segments, module) and end_meta[:line] != nil,
            do: {node, {end_meta[:line], end_meta[:column], meta[:column]}},
            else: {node, nil}

        node, end_position ->
          {node, end_position}
      end)

    end_position || raise "#{path} holds no do-end block of #{module_name}"
  end

  # Whether the given alias segments name the module, which a leading Elixir segment spells too.
  defp alias_names?([Elixir | segments], module) when segments != [],
    do: alias_names?(segments, module)

  defp alias_names?(segments, module) do
    Enum.all?(segments, &is_atom/1) and
      Enum.map(segments, &Atom.to_string/1) == Module.split(module)
  end

  # The module body's lines between its use of Hologram.Migration and its end, found by syntax,
  # since the formatter can write the use with parens, or the module over other lines.
  defp section_lines(module_text) do
    {use_line, end_line} = body_bounds(module_text)

    module_text
    |> String.split("\n")
    |> Enum.slice(use_line..(end_line - 2)//1)
    |> Enum.drop_while(&(String.trim(&1) == ""))
  end

  # The last line of the rendered module's use of Hologram.Migration and the line of its end.
  defp body_bounds(module_text) do
    {meta, body} =
      case Code.string_to_quoted!(module_text, token_metadata: true) do
        {:defmodule, meta, [_alias, [do: body]]} -> {meta, body}
        _other -> {[], nil}
      end

    use_node =
      body
      |> List.wrap()
      |> Enum.flat_map(fn
        {:__block__, _meta, statements} -> statements
        statement -> [statement]
      end)
      |> Enum.find(
        &match?({:use, _meta, [{:__aliases__, _alias_meta, [:Hologram, :Migration]} | _rest]}, &1)
      )

    end_line = get_in(meta, [:end, :line])

    if use_node == nil or end_line == nil do
      raise "the rendered migration module holds no use of Hologram.Migration in a do-end block"
    end

    {last_line(use_node), end_line}
  end

  # The last line the given node spans.
  defp last_line(node) do
    {_node, line} =
      Macro.prewalk(node, 0, fn
        {_form, meta, _args} = node, line when is_list(meta) ->
          {node, Enum.max([line, meta[:line] || 0, get_in(meta, [:closing, :line]) || 0])}

        node, line ->
          {node, line}
      end)

    line
  end

  # A resolve! call starts its line, with or without parens, whatever the formatter wraps.
  defp resolve_lines(text, first_line) do
    text
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, index} ->
      index >= first_line and line =~ ~r/^\s*resolve!(\s|\()/
    end)
    |> Enum.map(&elem(&1, 1))
  end

  # Sections in canonical order: the questions demanding attention first, then the
  # renames (the ordering rule - every later line names the current model's spelling), then the
  # entity type blocks, then the flat ops that take no scope. A backfill answering a fill applies
  # apart from the ops around it, so the ops above it have to stand without the ones below: the
  # blocks asking for a fill come after the others. A block a suggested backfill reads an attribute
  # of comes below the one asking, with the fill blocks. A create backfill is refused when it leaves
  # out a member its target requires where it stands, or gives it a nil, and one linking its rows back
  # needs the to-one to have its new target. The target's own block can have to stay below it. So
  # lines relaxing a required member or taking a to-one away, and the ones lift_requirements/3 made
  # for a create, go to a block of their own above the fills, and below the creations, since a
  # to-one changing its target or turning into a to-many can target a created type.
  # What the global roles extend changes above all of it when a question asks about those roles.
  defp group_sections(plan) do
    flat_ops = Enum.reject(plan.ops, &block_op?/1)
    flat_questions = Enum.filter(plan.questions, &(entity_of(&1) == nil))
    {extends_updates, kept_flat_ops} = split_extends_updates(flat_ops, flat_questions)
    {renames, other_flat_ops} = Enum.split_with(kept_flat_ops, &(&1.op == :rename_entity_type))

    {plain_blocks, early_blocks, fill_blocks} = entity_blocks(plan)

    {created_blocks, updated_blocks} =
      Enum.split_with(plain_blocks, fn {:block, _entity_type, ops, _questions} ->
        created?(ops)
      end)

    Enum.map(extends_updates, &{:flat, &1}) ++
      Enum.map(flat_questions, &{:question, note_reads(&1, read_types(plan))}) ++
      Enum.map(renames, &{:flat, &1}) ++
      created_blocks ++
      early_blocks ++
      updated_blocks ++ note_order(fill_blocks) ++ Enum.map(other_flat_ops, &{:flat, &1})
  end

  # The entity type blocks: the ones that neither ask for a fill nor are read by one, what goes
  # above the fills of the others, and the rest of those others, in the order they're written in.
  defp entity_blocks(plan) do
    read_types = read_types(plan)
    lifted_ops = Map.get(plan, :lifted_ops, [])

    ops_by_entity =
      plan.ops
      |> Enum.filter(&block_op?/1)
      |> Enum.group_by(&entity_of/1)

    questions_by_entity =
      plan.questions
      |> Enum.filter(&(entity_of(&1) != nil))
      |> Enum.group_by(&entity_of/1)

    {late_blocks, plain_blocks} =
      ops_by_entity
      |> Map.keys()
      |> Enum.concat(Map.keys(questions_by_entity))
      |> Enum.uniq()
      |> Enum.sort_by(&{not created?(Map.get(ops_by_entity, &1, [])), inspect(&1)})
      |> Enum.map(fn entity_type ->
        {:block, entity_type, Map.get(ops_by_entity, entity_type, []),
         Map.get(questions_by_entity, entity_type, [])}
      end)
      |> Enum.split_with(fn {:block, entity_type, _ops, questions} ->
        asks_fill?(questions) or entity_type in read_types
      end)

    splits = Enum.map(late_blocks, &split_early(&1, lifted_ops))
    early_blocks = for {block, _late} <- splits, not empty_block?(block), do: block
    fill_blocks = for {_early, block} <- splits, not empty_block?(block), do: block

    {plain_blocks, early_blocks, order_blocks(fill_blocks, backfill_reads(plan))}
  end

  # A create backfill gives its target's members, so the target's block comes above. One reading
  # through a to-one needs its target as it was, so the target's block comes below.
  defp order_blocks([], _path_reads), do: []

  # With every block left needing another, the next one is in a cycle that needs none outside it, so
  # only blocks that need each other both ways are out of place.
  defp order_blocks(blocks, backfill_reads) do
    needs = Map.new(blocks, &{elem(&1, 1), needed_types(&1, blocks)})

    next =
      Enum.find(blocks, &(needs[elem(&1, 1)] == [])) ||
        blocks
        |> Enum.find(fn {:block, entity_type, _ops, _questions} ->
          needs
          |> reachable_types(entity_type)
          |> Enum.all?(&(entity_type in reachable_types(needs, &1)))
        end)
        |> make_way(blocks, backfill_reads)

    [next | order_blocks(List.delete(blocks, next), backfill_reads)]
  end

  # The block that goes first in place of the given one, picked from a cycle. A temporary to-one's
  # create is refused when it gives a link back that its target only gets below, so the target's block
  # goes above it when it can, with what has to stand above that one before it. Otherwise the given
  # block stays first. A member the developer has to add to a create counts only for what has to stand
  # above, as moving a block for it alone can get a create refused that works where it is.
  defp make_way({:block, entity_type, _ops, _questions} = block, blocks, backfill_reads) do
    late_links = for block <- blocks, name <- late_links(block), do: {elem(block, 1), name}

    late_values =
      for block <- blocks, name <- late_values(block, backfill_reads), do: {elem(block, 1), name}

    late_members = late_links ++ late_values

    above =
      Map.new(blocks, fn block ->
        {elem(block, 1),
         late_targets(block, late_members, &needed_names/1) ++ readers(block, blocks)}
      end)

    first_type =
      block
      |> late_targets(late_links, &given_names/1)
      |> Enum.find_value(entity_type, &topmost_type(&1, above, entity_type))

    List.keyfind!(blocks, first_type, 1)
  end

  # The type to write first for the given one to stand with its temporary to-ones' creates and the
  # paths reading it working: itself, or one of those that have to stand above it. Nil when they have
  # to stand above each other in a cycle, or below the waiting type.
  defp topmost_type(entity_type, above, waiting_type) do
    reached_types = [entity_type | reachable_types(above, entity_type)]

    if waiting_type not in reached_types and
         Enum.all?(reached_types, &(&1 not in reachable_types(above, &1))),
       do: first_above(entity_type, above)
  end

  defp first_above(entity_type, above) do
    case above[entity_type] do
      [] -> entity_type
      [above_type | _above_types] -> first_above(above_type, above)
    end
  end

  # The types that temporary to-ones' creates in the block make rows of, where the names taken from
  # the create hold one of the late members, each as its type and name.
  defp late_targets({:block, _entity_type, _ops, questions}, late_members, names_fun) do
    for question <- questions,
        %{value: {:create, _pairs}, later_ops: [_op | _ops]} = move <-
          Map.get(question, :moves, []),
        names = names_fun.(move),
        Enum.any?(names, &({move.target, &1} in late_members)),
        do: move.target
  end

  # The members the create gives as it's suggested.
  defp given_names(%{value: {:create, pairs}}), do: Keyword.keys(pairs)

  # The same with the ones the developer has to add to it.
  defp needed_names(move), do: given_names(move) ++ Keyword.get(move.notes, :gives, [])

  # The to-ones that point to their target only in the block itself: the added ones, and those whose
  # change of target waits for an answer. Any other change of target goes above a create giving it,
  # but for a to-many narrowing to a to-one, which is refused wherever it stands.
  defp late_links({:block, _entity_type, ops, questions}) do
    withheld_ops = Enum.flat_map(questions, & &1.withheld_ops)

    added = for %{op: :add_relationship, name: name} <- ops ++ withheld_ops, do: name

    retargeted =
      for %{op: :update_relationship, name: name, changes: changes} <- withheld_ops,
          Keyword.has_key?(changes, :type),
          do: name

    added ++ retargeted
  end

  # The attributes that take what a create gives only in the block itself: the added ones, and those
  # whose new type or enum values can't go above the create, as they wait for an answer or a suggested
  # path reads the attribute.
  defp late_values({:block, entity_type, ops, questions}, backfill_reads) do
    withheld_ops = Enum.flat_map(questions, & &1.withheld_ops)

    added = for %{op: :add_attribute, name: name} <- ops ++ withheld_ops, do: name

    changed =
      for op <- ops ++ withheld_ops,
          name = changed_value(op),
          op in withheld_ops or {entity_type, name} in backfill_reads,
          do: name

    added ++ changed
  end

  defp changed_value(%{op: :add_enum_value, attribute: name}), do: name

  defp changed_value(%{op: :update_attribute, name: name, changes: changes}) do
    if Keyword.has_key?(changes, :type), do: name
  end

  defp changed_value(_op), do: nil

  # The types whose suggested paths read the block's type, among the given ones.
  defp readers({:block, entity_type, _ops, _questions}, blocks) do
    for {:block, other_type, _other_ops, questions} <- blocks,
        other_type != entity_type,
        {:path, entity_type} in all_move_ends(questions),
        do: other_type
  end

  # The types whose blocks, among the given ones, the block comes below.
  defp needed_types({:block, entity_type, _ops, questions}, blocks) do
    for {:block, other_type, _other_ops, other_questions} <- blocks,
        other_type != entity_type,
        {:create, other_type} in all_move_ends(questions) or
          {:path, entity_type} in all_move_ends(other_questions),
        do: other_type
  end

  # The types the suggested backfills read through a to-one.
  defp read_types(plan) do
    for {:path, target} <- all_move_ends(plan.questions), do: target
  end

  defp reachable_types(needs, entity_type), do: reach_types(needs, needs[entity_type], [])

  defp reach_types(_needs, [], reached), do: reached

  defp reach_types(needs, [entity_type | entity_types], reached) do
    if entity_type in reached,
      do: reach_types(needs, entity_types, reached),
      else: reach_types(needs, needs[entity_type] ++ entity_types, [entity_type | reached])
  end

  defp all_move_ends(questions), do: Enum.flat_map(questions, &move_ends/1)

  # The ways a question's suggested backfills reach other types.
  defp move_ends(question) do
    for %{value: value, target: target} <- Map.get(question, :moves, []), uniq: true do
      {elem(value, 0), target}
    end
  end

  defp empty_block?({:block, _entity_type, ops, questions}), do: ops == [] and questions == []

  # The lines of a block that go above the fills, and the rest of it. What relaxes?/1 accepts always
  # goes, and so do the given lifted ops, which lift_requirements/3 made. In a block asking a fill
  # the others stay, since its own backfill can read what a retarget, a delete or a to-one turning
  # into a to-many takes away. In one that's only read no suggested path reads what these take away,
  # as it goes through the asking type's own to-ones, so its relationship deletes and its to-manies
  # go too, with the key deletes they need. A retarget stays unless it's lifted, as a path the
  # developer writes can read through the old target.
  # What a withheld key names waits for the answer deleting the key.
  defp split_early({:block, entity_type, ops, questions}, lifted_ops) do
    {relaxations, kept_ops} = Enum.split_with(ops, &(relaxes?(&1) or &1 in lifted_ops))
    movable_ops = if asks_fill?(questions), do: [], else: movable_ops(kept_ops, questions)
    {moved_ops, late_ops} = split_with_keys(kept_ops, movable_ops)

    {
      {:block, entity_type, relaxations ++ moved_ops, []},
      {:block, entity_type, late_ops, questions}
    }
  end

  defp movable_ops(ops, questions) do
    withheld_fields =
      for question <- questions,
          %{op: :delete_unique, fields: fields} <- question.withheld_ops,
          field <- fields,
          do: field

    Enum.filter(ops, fn op ->
      (op.op == :delete_relationship or widens?(op)) and op.name not in withheld_fields
    end)
  end

  # A change making an attribute optional and nothing else, or a to-one, whatever else it changes
  # but its type. A create above it would have to give the member. An attribute changing something
  # else in the same line stays in its block, unless a suggested create needs it lifted, which
  # lift_requirements/3 finds. The same goes for a retarget, an optional one included, as a backfill
  # can read through the old target.
  defp relaxes?(%{op: :update_attribute, changes: [optional: true]}), do: true

  defp relaxes?(%{op: :update_relationship, changes: changes}) do
    Keyword.get(changes, :optional) == true and not Keyword.has_key?(changes, :type)
  end

  defp relaxes?(_op), do: false

  # An answer about roles can delete one that a surviving role stops extending, and the replay
  # refuses the delete of a role still extended, so the ops changing what a role extends go above
  # the question. They stand there whatever the answer is: a role can extend one that an answer
  # below creates or renames.
  defp split_extends_updates(ops, questions) do
    if Enum.any?(questions, &(&1.kind == :roles)) do
      Enum.split_with(ops, fn op ->
        op.op == :update_role and Keyword.has_key?(op.changes, :extends)
      end)
    else
      {[], ops}
    end
  end

  defp split_with_keys(ops, moved_ops) do
    names = Enum.map(moved_ops, & &1.name)

    Enum.split_with(ops, fn op ->
      op in moved_ops or (op.op == :delete_unique and Enum.any?(op.fields, &(&1 in names)))
    end)
  end

  defp touched_types(%{kind: :entity_types} = question), do: question.deleted ++ question.added

  defp touched_types(op_or_question) do
    op_or_question
    |> entity_of()
    |> List.wrap()
  end

  defp widens?(%{op: :update_relationship, changes: changes}), do: is_list(changes[:type])

  defp widens?(_op), do: false

  # Blocks that need each other both ways can't all stand in place, so the questions say what to
  # move.
  defp note_order(blocks) do
    entity_types = Enum.map(blocks, &elem(&1, 1))

    blocks
    |> Enum.with_index()
    |> Enum.map(fn {{:block, entity_type, ops, questions}, index} ->
      {above, [_own | below]} = Enum.split(entity_types, index)

      {:block, entity_type, ops, Enum.map(questions, &put_order_lines(&1, above, below))}
    end)
  end

  # A create backfill is refused when it leaves out a member its target requires where it stands,
  # or gives it a nil. When the target's block comes below the block asking for the create, what
  # the final model lets the create leave out, or give a nil, is written above it: the whole line,
  # or an added optional: true, with the rest of the change staying in place, so any backfill
  # still reads the old values. The delete of a key goes whole, as the rows the create makes can
  # repeat it, and a nil they hold counts as a value there. What the create gives needs its change
  # above it: a to-one its new target, an attribute its new type, and an enum the values it gains.
  # The ops to go above are put in the plan's :lifted_ops. Lifting can empty a block, which can
  # change the order of the others, and it can make a create below give a nil, so it repeats until
  # there's nothing more to lift. The order can change which links back a create leaves out too, so
  # each turn takes them out of the plan's own creates again, and the last one keeps them so.
  defp lift_requirements(plan, replayed, current_model) do
    models = {replayed, current_model}
    settled = settle_back_links(plan, models)

    lifted_members =
      for %{name: name} = op <- Map.get(plan, :lifted_ops, []), do: {op.entity_type, name}

    nil_members = optional_members_above(settled, replayed)
    backfill_reads = backfill_reads(plan)

    lifts =
      for {{:block, _entity_type, ops, _questions}, creates} <- blocks_below_creates(settled),
          op <- ops,
          lift =
            find_value_lift(op, creates, backfill_reads, replayed) ||
              ({op.entity_type, op[:name]} not in lifted_members &&
                 find_lift(op, creates, nil_members, models)),
          do: lift

    if lifts == [] do
      note_nil_reads(settled, nil_members, models)
    else
      lifts
      |> Enum.reduce(plan, &put_lift(&2, &1, replayed))
      |> lift_requirements(replayed, current_model)
    end
  end

  # Puts in each move with a create standing above its target's block what the create is known to need
  # of that block, for the question to name. It runs after the last lift, as what went up isn't missing.
  defp put_missing_parts(plan, replayed) do
    blocks = fill_blocks(plan)
    context = {backfill_reads(plan), optional_members_above(plan, replayed), replayed}

    questions =
      Enum.map(plan.questions, fn
        %{entity_type: entity_type, moves: moves} = question ->
          [_own | below] = Enum.drop_while(blocks, &(elem(&1, 1) != entity_type))

          put_parts = fn move ->
            block = List.keyfind(below, move.target, 1)

            Map.put(move, :missing_parts, missing_parts({entity_type, move}, block, context))
          end

          %{question | moves: Enum.map(moves, put_parts)}

        question ->
          question
      end)

    %{plan | questions: questions}
  end

  # What frees the place an added member takes comes before it.
  defp missing_parts({_source, %{value: {:create, _pairs}}} = create, block, context)
       when block != nil do
    {reads, _nil_members, replayed} = context

    ops = block_ops(block)
    needed_adds = needed_adds(create, block)
    freeing_ops = Enum.filter(ops, &frees_place?(&1, needed_adds, replayed))

    {needed_renames, other_renames} =
      create
      |> possible_renames(block, context)
      |> Enum.split_with(&(&1.add_op in needed_adds))

    ordered_adds = order_adds(needed_adds, needed_renames, replayed)
    add_renames = drop_late_renames(needed_renames, ordered_adds, replayed)
    freeing_renames = Enum.reject(other_renames, &place_held?(&1, ops, replayed))

    optional_ops = advised_optional_ops(create, block, reads, replayed)

    freeing_parts =
      for op <- freeing_ops,
          do: freeing_part(op, freeing_renames, reads, op in optional_ops)

    optional_parts =
      for %{name: name} <- optional_ops -- freeing_ops,
          do: "an optional: true on #{inspect(name)}, which is still required there"

    add_parts = Enum.map(ordered_adds, &add_part(&1, add_renames))

    change_parts =
      for op <- ops, part = missing_change(op, create, reads, replayed), uniq: true, do: part

    freeing_parts ++ optional_parts ++ add_parts ++ change_parts
  end

  defp missing_parts(_move, _block, _context), do: []

  # The ops of the block, those waiting for an answer included.
  defp block_ops({:block, _entity_type, ops, questions}),
    do: ops ++ Enum.flat_map(questions, & &1.withheld_ops)

  # The ops of the block adding the members the create needs.
  defp needed_adds({_source, move}, block) do
    needed_names = needed_names(move)

    for %{op: kind, name: name} = op <- block_ops(block),
        kind in [:add_attribute, :add_relationship] and name in needed_names,
        do: op
  end

  # The deletes of the block that wait for an answer while the create leaves out the member, which is
  # required, so it has to turn optional above the create. A member giving its place to an added one
  # goes instead, unless a suggested backfill reads it, which it stays for under a spare name.
  defp advised_optional_ops(
         create,
         {:block, entity_type, _ops, questions} = block,
         reads,
         replayed
       ) do
    needed_adds = needed_adds(create, block)

    for %{withheld_ops: withheld_ops} <- questions,
        %{op: kind, name: name} = op <- withheld_ops,
        kind in [:delete_attribute, :delete_relationship] and
          required?(member(replayed, op, name)) and
          ({entity_type, name} in reads or not frees_place?(op, needed_adds, replayed)),
        do: op
  end

  # Whether the op frees the name or the column one of the added members takes. A to-one turning into
  # a to-many leaves its column for a join table.
  defp frees_place?(%{op: kind, name: name} = op, add_ops, replayed)
       when kind in [:delete_attribute, :delete_relationship, :update_relationship] do
    {_name, old_type, _opts} = member(replayed, op, name)

    frees_name? = kind != :update_relationship
    frees_column? = not is_list(old_type) and (frees_name? or is_list(op.changes[:type]))

    Enum.any?(add_ops, fn add_op ->
      (frees_name? and add_op.name == name) or
        (frees_column? and member_column(add_op) == member_column(op))
    end)
  end

  defp frees_place?(_op, _add_ops, _replayed), do: false

  defp member_column(%{op: kind, name: name}) when kind in [:add_attribute, :delete_attribute],
    do: Atom.to_string(name)

  defp member_column(%{name: name}), do: Mapper.reference_column_name(name)

  # The adds with each that can be a rename of a member giving its place away before the one taking the
  # place, as the rename has to come first. Where two members take each other's places, no order fits
  # both renames, so the first add stays first.
  defp order_adds([], _renames, _replayed), do: []

  defp order_adds([first_add | _adds] = adds, renames, replayed) do
    next_add =
      Enum.find(adds, first_add, fn add_op ->
        not Enum.any?(renames, fn rename ->
          rename.add_op != add_op and rename.add_op in adds and
            frees_place?(rename.delete_op, [add_op], replayed)
        end)
      end)

    [next_add | order_adds(adds -- [next_add], renames, replayed)]
  end

  # The renames without those of a member whose place an earlier add takes.
  defp drop_late_renames(renames, ordered_adds, replayed) do
    Enum.reject(renames, fn rename ->
      earlier_adds = Enum.take_while(ordered_adds, &(&1 != rename.add_op))

      frees_place?(rename.delete_op, earlier_adds, replayed)
    end)
  end

  # Whether another member of the block still holds the place the rename takes.
  defp place_held?(%{delete_op: delete_op, add_op: add_op}, ops, replayed) do
    Enum.any?(ops, &(&1 != delete_op and frees_place?(&1, [add_op], replayed)))
  end

  # The renames an answer in the block can make, each with what has to change with it above the
  # create. A rename keeps the member's type, so the values have to be able to follow, and a member a
  # suggested backfill reads has to keep its name.
  defp possible_renames(
         create,
         {:block, entity_type, _ops, questions},
         {reads, nil_members, replayed}
       ) do
    for %{kind: kind, withheld_ops: withheld_ops} <- questions,
        kind in [:attributes, :relationships],
        %{op: delete_kind, name: name} = delete_op <- withheld_ops,
        delete_kind in [:delete_attribute, :delete_relationship] and
          {entity_type, name} not in reads,
        %{op: add_kind} = add_op <- withheld_ops,
        add_kind in [:add_attribute, :add_relationship],
        old_member = member(replayed, delete_op, name),
        renamable?(old_member, add_op) do
      models = renamed_models(old_member, add_op, kind, replayed)

      %{
        delete_op: delete_op,
        add_op: add_op,
        changes: rename_changes(models, create, nil_members)
      }
    end
  end

  # A to-one can't become a to-many by a rename, nor the other way, and its ids stay the old target's.
  defp renamable?({_name, old_type, _opts}, %{op: :add_relationship, type: type}),
    do: type == old_type or (is_list(type) and is_list(old_type))

  defp renamable?({_name, type, _opts}, %{type: type}), do: true

  defp renamable?({old_name, old_type, _opts}, %{entity_type: entity_type} = add_op) do
    old_sql_type = Mapper.attribute_sql_type(entity_type, old_name, old_type)
    sql_type = Mapper.attribute_sql_type(entity_type, add_op.name, add_op.type)

    DDL.cast_class(old_sql_type, sql_type) != :unsupported
  end

  # The model before the file with the member renamed and nothing else on its type, and the same with
  # what the file makes of the member.
  defp renamed_models({_name, old_type, old_opts}, add_op, kind, replayed) do
    %{entity_type: entity_type, name: name, type: type, opts: opts} = add_op

    [old_model, new_model] =
      for renamed <- [{name, old_type, old_opts}, {name, type, opts}] do
        members = Map.put(%{attributes: [], relationships: [], uniques: []}, kind, [renamed])

        update_in(replayed.entity_types[entity_type], &Map.merge(&1, members))
      end

    {old_model, new_model}
  end

  # What the lifts would write above the create for the renamed member.
  defp rename_changes({old_model, new_model} = models, create, nil_members) do
    plan = Diff.diff(old_model, new_model)
    ops = plan.ops ++ Enum.flat_map(plan.questions, & &1.withheld_ops)

    changes =
      for op <- ops,
          {_op, {lifted_op, _rest}, _reason} <- [
            find_value_lift(op, [create], [], old_model) ||
              find_lift(op, [create], nil_members, models)
          ],
          change <- change_names(lifted_op),
          uniq: true,
          do: change

    if changes == [], do: "", else: part_list(changes)
  end

  defp change_names(%{op: :add_enum_value}), do: ["its new values"]

  defp change_names(%{changes: changes}) do
    for {key, value} <- changes,
        name = change_name(key, value),
        do: name
  end

  defp change_name(:type, _type), do: "its new type"

  # The values of an enum come with its type.
  defp change_name(:values, _values), do: nil

  # What makes the member required can stay below the create.
  defp change_name(:optional, false), do: nil

  defp change_name(:default, value) when value != nil, do: "its default"

  # An old default or rule that the new type can't take goes as the option taking it away.
  defp change_name(key, value), do: "#{key}: #{inspect(value)}"

  # What frees the place, which can be a rename to a member the create doesn't need too. A backfill
  # reading the member can stand below the create with no way up, so the member stays for it under
  # another name.
  defp freeing_part(%{op: :update_relationship, name: name}, _renames, _reads, _optional?),
    do: "the change of #{inspect(name)} to a to-many"

  defp freeing_part(%{op: kind, name: name} = delete_op, renames, reads, optional?) do
    targets =
      for %{delete_op: ^delete_op} = rename <- renames,
          do: "to #{inspect(rename.add_op.name)}#{with_changes(rename)}"

    cond do
      {delete_op.entity_type, name} in reads ->
        optional_part = if optional?, do: " with optional: true", else: ""

        "the #{rename_kind(delete_op)} of #{inspect(name)} to a spare name#{optional_part}, for " <>
          "the backfill reading it"

      targets == [] ->
        "the #{kind} of #{inspect(name)}"

      true ->
        "the #{kind} of #{inspect(name)}, or its #{rename_kind(delete_op)} " <>
          Enum.join(targets, " or ")
    end
  end

  # The add, and the renames that can make the member instead, as a delete would drop the values a
  # rename keeps.
  defp add_part(%{op: kind, name: name} = add_op, renames) do
    rename_parts =
      renames
      |> Enum.filter(&(&1.add_op == add_op))
      |> Enum.group_by(&with_changes/1, & &1.delete_op)
      |> Enum.map(fn {with_changes, [delete_op | _delete_ops] = delete_ops} ->
        old_names = Enum.map_join(delete_ops, " or ", &inspect(&1.name))

        "or the #{rename_kind(delete_op)} of #{old_names} to #{inspect(name)}#{with_changes}"
      end)

    if rename_parts == [],
      do: "the #{kind} of #{inspect(name)}",
      else: "the #{kind} of #{inspect(name)}, #{Enum.join(rename_parts, ", ")} instead"
  end

  defp rename_kind(%{op: :delete_attribute}), do: "rename_attribute"

  defp rename_kind(%{op: :delete_relationship}), do: "rename_relationship"

  defp with_changes(%{changes: ""}), do: ""

  defp with_changes(%{changes: changes}), do: " with #{changes}"

  # What a change of a member has to do above the create for it to take what it's given, or nil when
  # the create doesn't need the change.
  defp missing_change(%{op: :add_enum_value} = op, create, reads, replayed) do
    if gives_new_value?(create, op, replayed),
      do: "the new values of #{inspect(op.attribute)}#{below_read(op, op.attribute, reads)}"
  end

  defp missing_change(%{op: :update_attribute, name: name} = op, create, reads, _replayed) do
    if Keyword.has_key?(op.changes, :type) and gives?(create, op),
      do: "the type change of #{inspect(name)}#{below_read(op, name, reads)}"
  end

  # A to-many narrowing to a to-one is refused wherever it stands, so moving it wouldn't help.
  defp missing_change(%{op: :update_relationship, name: name} = op, create, _reads, replayed) do
    {_name, old_type, _opts} = member(replayed, op, name)

    if Keyword.has_key?(op.changes, :type) and not is_list(old_type) and gives?(create, op),
      do: "the new target of #{inspect(name)}"
  end

  defp missing_change(_op, _create, _reads, _replayed), do: nil

  defp below_read(op, name, reads) do
    if {op.entity_type, name} in reads, do: ", below the backfill reading it", else: ""
  end

  # The members the rows made by a create can hold nil in, as a lift makes them optional above it, or
  # the developer does, as its question says.
  defp optional_members_above(plan, replayed) do
    reads = backfill_reads(plan)

    lifted_members =
      for %{changes: changes} = op <- Map.get(plan, :lifted_ops, []),
          changes[:optional] == true,
          do: {op.entity_type, op.name}

    advised_members =
      for {block, creates} <- blocks_below_creates(plan),
          create <- creates,
          op <- advised_optional_ops(create, block, reads, replayed),
          uniq: true,
          do: {op.entity_type, op.name}

    lifted_members ++ advised_members
  end

  # The op with what lifting it makes of it and why, or nil when it stays in place. A key delete gets
  # no reason, as no line is added for it.
  defp find_lift(%{op: :delete_unique}, [], _nil_members, _models), do: nil

  defp find_lift(%{op: :delete_unique} = op, _creates, _nil_members, _models) do
    {op, {op, []}, nil}
  end

  defp find_lift(op, creates, nil_members, models) do
    reason = lift_reason(op, creates, nil_members, models)

    reason && {op, lift(op, models), reason}
  end

  # The lift of what a member needs above a create to take the value it's given: an attribute its new
  # type or the values its enum gains, and a to-one its new target. A suggested path reading
  # the attribute takes its old type and values, and goes above the target's block where it can, so
  # the op stays there then. None goes through a to-one that stays, so a retarget goes up in a block
  # asking a fill too: a backfill the developer writes there is refused where it reads what only the
  # old target has.
  defp find_value_lift(%{op: :update_attribute} = op, creates, backfill_reads, replayed) do
    if Keyword.has_key?(op.changes, :type) and {op.entity_type, op.name} not in backfill_reads and
         Enum.any?(creates, &gives?(&1, op)),
       do: {op, lift_type(op, replayed), :new_type}
  end

  defp find_value_lift(%{op: :add_enum_value} = op, creates, backfill_reads, replayed) do
    if {op.entity_type, op.attribute} not in backfill_reads and
         Enum.any?(creates, &gives_new_value?(&1, op, replayed)),
       do: {op, {op, []}, :new_values}
  end

  # A to-many narrowing to a to-one is refused wherever it stands, and a job's actor is never given.
  defp find_value_lift(%{op: :update_relationship} = op, creates, _path_reads, replayed) do
    {_name, old_type, _opts} = member(replayed, op, op.name)

    if Keyword.has_key?(op.changes, :type) and not is_list(old_type) and
         Enum.any?(creates, &gives?(&1, op)),
       do: {op, {op, []}, :new_target}
  end

  defp find_value_lift(_op, _creates, _backfill_reads, _replayed), do: nil

  # The members the suggested backfills read, each with the type it's on.
  defp backfill_reads(plan) do
    for %{moves: moves} = question <- plan.questions,
        move <- moves,
        read <- move_reads(question.entity_type, move),
        do: read
  end

  defp move_reads(entity_type, %{value: {:create, pairs}}) do
    for {_name, field} <- pairs, field != :id, do: {entity_type, field}
  end

  defp move_reads(entity_type, %{value: {:path, [link, name]}, target: target}) do
    [{entity_type, link}, {target, name}]
  end

  # Each block written with the fills, with the creates suggested above it that add rows of its type,
  # each as the type asking for it and the move.
  defp blocks_below_creates(plan) do
    {blocks, _creates} =
      plan
      |> fill_blocks()
      |> Enum.map_reduce([], fn {:block, entity_type, _ops, questions} = block, creates ->
        own_creates =
          for question <- questions,
              %{value: {:create, _pairs}} = move <- Map.get(question, :moves, []),
              do: {entity_type, move}

        above = Enum.filter(creates, fn {_source, move} -> move.target == entity_type end)

        {{block, above}, own_creates ++ creates}
      end)

    blocks
  end

  # The blocks written with the fills, in their order. A question about a delete is written in place
  # of its op, so it takes no part in the order.
  defp fill_blocks(plan) do
    questions = Enum.reject(plan.questions, &(&1.kind == :delete))
    {_plain_blocks, _early_blocks, fill_blocks} = entity_blocks(%{plan | questions: questions})

    fill_blocks
  end

  # Takes the links back that a create can't give where it stands, or that would make rows of nothing
  # but nils, out of the suggested creates, and says so in their questions. A temporary to-one's
  # create keeps them all, since nothing else ties the rows it makes to the ones they're made from.
  defp settle_back_links(plan, models) do
    blocks = fill_blocks(plan)

    questions =
      Enum.map(plan.questions, fn
        %{entity_type: entity_type, moves: moves} = question ->
          {above, [_own | below]} = Enum.split_while(blocks, &(elem(&1, 1) != entity_type))
          below_types = Enum.map(below, &elem(&1, 1))
          above_questions = Enum.flat_map(above, &elem(&1, 3))
          made_above? = {:create, entity_type} in all_move_ends(above_questions)

          {moves, lines} =
            moves
            |> Enum.map(&settle_move(&1, entity_type, below_types, made_above?, plan, models))
            |> Enum.unzip()

          put_left_out_lines(%{question | moves: moves}, lines)

        question ->
          question
      end)

    %{plan | questions: questions}
  end

  defp put_left_out_lines(question, lines) do
    left_out_lines =
      lines
      |> Enum.concat()
      |> Enum.uniq()

    if left_out_lines == [],
      do: question,
      else: Map.put(question, :order_lines, left_out_lines)
  end

  # The move with the links back its create gives, and a line on each one it leaves out.
  defp settle_move(
         %{value: {:path, _names}} = move,
         _source,
         _below,
         _made_above?,
         _plan,
         _models
       ),
       do: {move, []}

  defp settle_move(
         %{later_ops: [_op | _ops]} = move,
         _source,
         _below,
         made_above?,
         _plan,
         _models
       ),
       do: {Map.put(move, :made_above?, made_above?), []}

  defp settle_move(move, source, below_types, made_above?, plan, models) do
    {:create, pairs} = move.value
    links = for {link, :id} <- pairs, do: link

    missing_links =
      if move.target in below_types,
        do: Enum.reject(links, &link_above?(&1, move.target, source, plan, models)),
        else: []

    given_links = links -- missing_links

    empty_row_links =
      if made_above? and makes_empty_rows?(move, given_links, source, models),
        do: given_links,
        else: []

    missing_lines =
      for link <- missing_links do
        "It leaves out #{inspect(link)} of #{inspect(move.target)}, which points to " <>
          "#{inspect(source)} only below it."
      end

    empty_row_lines =
      for link <- empty_row_links do
        "The create leaves out #{inspect(link)} of #{inspect(move.target)}, as with it each " <>
          "#{inspect(source)} made above, which holds none of the values, would need an empty " <>
          "#{inspect(move.target)}. The rows it makes have no #{inspect(link)}, but " <>
          "#{inspect(move.op.name)} of the #{inspect(source)} they're made from points at them."
      end

    {leave_out_links(move, missing_links ++ empty_row_links), missing_lines ++ empty_row_lines}
  end

  # Whether the target points to the source through the link above a create standing above its block:
  # it did before the file, or the change of its target goes above the create, which one of a to-many
  # doesn't.
  defp link_above?(link, target, source, plan, {replayed, _current_model}) do
    case List.keyfind(replayed.entity_types[target].relationships, link, 0) do
      {_name, ^source, _opts} ->
        true

      {_name, old_type, _opts} when not is_list(old_type) ->
        Enum.any?(
          plan.ops,
          &(match?(%{op: :update_relationship, entity_type: ^target, name: ^link}, &1) and
              &1.changes[:type] == source)
        )

      _none ->
        false
    end
  end

  # Whether the links are all that keeps the create from passing over the rows of its type made above
  # it, as an id is never nil. No create gives those rows what this one reads, as the type loses it,
  # so they hold a nil there unless it has a default. A value the developer has to add makes a row for
  # each of them anyway. A nil the create is refused over doesn't by itself: without the links, only
  # a row holding some of the values is refused, and only a value replacing its nils makes the others.
  defp makes_empty_rows?(%{op: op} = move, links, source, {replayed, current_model}) do
    {:create, pairs} = move.value

    all_nil? =
      Enum.all?(pairs, fn {name, field} ->
        field == :id or is_nil(attribute_opts(replayed, source, name)[:default])
      end)

    all_optional? =
      Enum.all?(links, fn link ->
        {_name, _type, opts} =
          List.keyfind!(current_model.entity_types[move.target].relationships, link, 0)

        opts[:optional] == true
      end)

    op.op == :add_relationship and op.opts[:optional] == true and
      not Keyword.has_key?(move.notes, :gives) and all_nil? and all_optional?
  end

  # A create left with one value can pass over a row holding a nil there, so it isn't refused over it.
  defp leave_out_links(move, links) do
    {:create, pairs} = move.value
    kept_pairs = Enum.reject(pairs, fn {name, field} -> field == :id and name in links end)
    settled = %{move | value: {:create, kept_pairs}}

    if passes_over_nil?(settled),
      do: %{settled | notes: Keyword.delete(settled.notes, :nils_refused)},
      else: settled
  end

  # Why the op's member can't stay required above the op: a create there leaves it out, or can give
  # it a nil. Nil when it can stay, or when it's still required below the op.
  defp lift_reason(%{op: kind} = op, creates, nil_members, {replayed, _current_model} = models)
       when kind in [
              :delete_attribute,
              :delete_relationship,
              :update_attribute,
              :update_relationship
            ] do
    cond do
      framework_change?(op) ->
        nil

      required?(member(replayed, op, op.name)) and omittable_below?(op, models) and
          Enum.any?(creates, &(not gives?(&1, op))) ->
        :left_out

      turns_nilable?(op, models) and
          Enum.any?(creates, &gives_nil?(&1, op.name, nil_members, replayed)) ->
        :given_nil

      true ->
        nil
    end
  end

  defp lift_reason(_op, _creates, _nil_members, _models), do: nil

  # Whether the create gives the member the op changes, on its own or once the developer adds it. A
  # deleted one it never gives: its name can be there for a new member of the other kind.
  defp gives?({_source, move}, %{op: kind, name: name}) do
    kind in [:update_attribute, :update_relationship] and name in needed_names(move)
  end

  # Whether the create can give the op's enum a value it doesn't have before the file. What the
  # developer adds can be any of its values.
  defp gives_new_value?({source, %{value: {:create, pairs}} = move}, op, replayed) do
    name = op.attribute

    if Keyword.has_key?(pairs, name) do
      attribute_opts(replayed, source, name)[:values] --
        attribute_opts(replayed, op.entity_type, name)[:values] != []
    else
      name in needed_names(move)
    end
  end

  # Whether the create can give the attribute a nil. One that passes over the row then doesn't count.
  defp gives_nil?({source, %{value: {:create, pairs}} = move}, name, nil_members, replayed) do
    pairs[name] == name and not passes_over_nil?(move) and
      ({source, name} in nil_members or
         attribute_opts(replayed, source, name)[:optional] == true)
  end

  # Whether a create below the op can leave out the op's member.
  defp omittable_below?(%{op: kind}, _models)
       when kind in [:delete_attribute, :delete_relationship],
       do: true

  defp omittable_below?(op, {_replayed, current_model}),
    do: not required?(member(current_model, op, op.name))

  # Whether the op makes its attribute take a nil. A declared default doesn't step in for a given
  # nil, so one with a default refuses it too. An op with a new type stays only where a suggested path
  # reads the attribute, and the create is refused above it whether the attribute takes a nil or not.
  defp turns_nilable?(%{op: :update_attribute, changes: changes} = op, {replayed, current_model}) do
    {_name, _old_type, old_opts} = member(replayed, op, op.name)
    {_name, _new_type, new_opts} = member(current_model, op, op.name)

    not Keyword.has_key?(changes, :type) and old_opts[:optional] != true and
      new_opts[:optional] == true
  end

  defp turns_nilable?(_op, _models), do: false

  # Whether a create has to give the member.
  defp required?({_name, type, opts}) do
    not is_list(type) and opts[:optional] != true and is_nil(opts[:default])
  end

  defp attribute_opts(model, entity_type, name) do
    {_name, _type, opts} = List.keyfind!(model.entity_types[entity_type].attributes, name, 0)

    opts
  end

  # The op going above the create, and the ones staying in the op's place.
  defp lift(op, models) do
    if lifts_whole?(op, models) do
      {op, []}
    else
      kind =
        if op.op in [:delete_attribute, :update_attribute],
          do: :update_attribute,
          else: :update_relationship

      relaxation = %{
        op: kind,
        entity_type: op.entity_type,
        name: op.name,
        changes: [optional: true]
      }

      {relaxation, lift_rest(op, models)}
    end
  end

  # The type change going above the create, and the value rules staying in its place, since the values
  # the create gives would be checked against them. An old rule or default may not suit the new type,
  # so what takes one away goes with the type, as does the new default. So does a length or
  # min_length of 0, which lets a string be empty, while one with neither option can't be. A rule
  # that changes is taken away above and set below.
  defp lift_type(%{changes: changes} = op, replayed) do
    {rules, type_changes} =
      Enum.split_with(changes, fn {key, value} ->
        key not in [:default, :optional, :type, :values] and
          {key, value} not in [length: 0, min_length: 0] and
          value != Model.neutral_value(key)
      end)

    old_opts = attribute_opts(replayed, op.entity_type, op.name)

    dropped_rules =
      for {key, _value} <- rules,
          Keyword.has_key?(old_opts, key),
          do: {key, Model.neutral_value(key)}

    if rules == [] do
      {op, []}
    else
      {%{op | changes: Enum.sort(type_changes ++ dropped_rules)}, [%{op | changes: rules}]}
    end
  end

  # Whether the op can go above the create as it is, which a change of nothing but :optional and
  # :default can, as it takes away nothing a backfill reads. A value rule, like a max_length, stays
  # below, since the values the create gives would be checked against it. A default the enum gains in
  # this file isn't one of its values yet above.
  defp lifts_whole?(%{op: :update_attribute, changes: changes} = op, {replayed, _current_model}) do
    {_name, type, opts} = member(replayed, op, op.name)

    Keyword.drop(changes, [:default, :optional]) == [] and
      (type != :enum or is_nil(changes[:default]) or changes[:default] in opts[:values])
  end

  defp lifts_whole?(_op, _models), do: false

  # What is left of the op below the added optional: true. A member required in the end is made so
  # again, which fills the rows the create made without it.
  defp lift_rest(%{changes: changes} = op, {_replayed, current_model}) do
    {_name, _type, opts} = member(current_model, op, op.name)

    cond do
      opts[:optional] == true ->
        [%{op | changes: Keyword.delete(changes, :optional)}]

      # A declared default doesn't fill a column changing its type, so a backfill does.
      op.op == :update_attribute and Keyword.has_key?(changes, :type) ->
        [op, %{op | changes: [optional: false, backfill: opts[:default]]}]

      true ->
        [%{op | changes: Enum.sort([{:optional, false} | changes])}]
    end
  end

  defp lift_rest(delete_op, _models), do: [delete_op]

  defp put_lift(plan, {op, {lifted_op, rest}, reason}, replayed) do
    ops =
      Enum.flat_map(plan.ops, fn
        ^op -> [lifted_op | rest]
        other_op -> [other_op]
      end)

    questions =
      Enum.map(plan.questions, fn
        %{freeing_ops: freeing_ops} = question ->
          %{
            question
            | freeing_ops: Enum.flat_map(freeing_ops, &if(&1 == op, do: rest, else: [&1]))
          }

        question ->
          question
      end)

    noted = Map.get(plan, :old_tab_lines, %{})
    lifted_ops = Map.get(plan, :lifted_ops, [])

    old_tab_lines =
      cond do
        # One line covers all the values the enum gains, which go up in their order.
        reason == :new_values ->
          if Enum.any?(lifted_ops, &(noted_change(&1) == noted_change(op))),
            do: noted,
            else: Map.update(noted, op, [lift_line(op, reason)], &[lift_line(op, reason) | &1])

        reason == :new_target ->
          Map.update(noted, op, [lift_line(op, reason)], &[lift_line(op, reason) | &1])

        rest == [] ->
          noted

        true ->
          noted
          |> move_old_tab_lines(op, lifted_op, rest, reason, replayed)
          |> Map.update!(lifted_op, &[lift_line(lifted_op, reason) | &1])
      end

    Map.merge(plan, %{
      ops: ops,
      questions: questions,
      lifted_ops: [lifted_op | lifted_ops],
      old_tab_lines: old_tab_lines
    })
  end

  # Why the lifted line is there. The create can have a pair under the same name for a new member of
  # the other kind, so what it leaves out is named with its kind.
  defp lift_line(%{op: op, name: name}, :left_out) do
    kind = if op == :update_attribute, do: "attribute", else: "to-one"

    "The create(...) suggested below gives no value for the #{kind} #{inspect(name)}, so the " <>
      "#{kind} can't be required above it."
  end

  defp lift_line(%{name: name}, :given_nil) do
    "The create(...) suggested below can give #{inspect(name)} a nil, so #{inspect(name)} can't " <>
      "be required above it."
  end

  defp lift_line(%{name: name}, :new_type) do
    "The create(...) suggested below needs #{inspect(name)} to have its new type, so the " <>
      "type changes above it."
  end

  defp lift_line(%{attribute: attribute}, :new_values) do
    "The create(...) suggested below can give #{inspect(attribute)} values it doesn't have yet, so " <>
      "they're added above it."
  end

  defp lift_line(%{name: name, changes: changes}, :new_target) do
    "The create(...) suggested below needs #{inspect(name)} to point to " <>
      "#{inspect(changes[:type])}, so its target changes above it."
  end

  # The rows a create makes without a member lifted to optional hold nil in it. A backfill of their
  # type runs over them too, and is refused where it reads that nil into a member that requires a
  # value: a create giving the member, or a path through it when it's a to-one. What a path reads at
  # its other end was there before the file. It runs after the last lift, as a create passes over a
  # row when all it reads there is nil.
  defp note_nil_reads(plan, [], _models), do: plan

  defp note_nil_reads(plan, nil_members, models) do
    questions =
      Enum.map(plan.questions, fn
        %{entity_type: entity_type, moves: moves} = question ->
          names = for {^entity_type, name} <- nil_members, do: name
          moves = Enum.map(moves, &note_nil_read(&1, {entity_type, names}, models))

          %{question | moves: moves}

        question ->
          question
      end)

    %{plan | questions: questions}
  end

  defp note_nil_read(%{value: {:path, [link, _name]}, notes: notes} = move, made_rows, _models) do
    {_entity_type, nil_names} = made_rows

    if link in nil_names and move.op.opts[:optional] != true and :nil_refused not in notes,
      do: %{move | notes: [:nil_refused | notes]},
      else: move
  end

  defp note_nil_read(%{value: {:create, pairs}, notes: notes} = move, made_rows, models) do
    {_entity_type, nil_names} = made_rows
    {replayed, current_model} = models

    # An attribute is given under the name it's read by, and a link back reads the id.
    lifted_names =
      for {name, name} <- pairs,
          name in nil_names,
          attribute_opts(current_model, move.target, name)[:optional] != true,
          do: name

    if lifted_names == [] or passes_over_made_rows?(move, made_rows, replayed) do
      move
    else
      refused = Keyword.get(notes, :nils_refused, []) ++ lifted_names
      names = for {name, _field} <- pairs, name in refused, do: name
      other_notes = Keyword.delete(notes, :nils_refused)

      %{move | notes: Enum.concat(other_notes, nils_refused: names)}
    end
  end

  # Whether every value the create on an optional to-one reads is nil in the rows made above. No
  # create gives one, as the type loses what its own creates read. One the developer has to add or
  # replace a nil with makes the row after all.
  defp passes_over_made_rows?(move, {entity_type, nil_names}, replayed) do
    {:create, pairs} = move.value

    all_nil? =
      Enum.all?(pairs, fn {name, field} ->
        field == name and made_nil?(entity_type, name, nil_names, replayed)
      end)

    move.op.op == :add_relationship and move.op.opts[:optional] == true and
      not Keyword.has_key?(move.notes, :gives) and
      not Keyword.has_key?(move.notes, :nils_refused) and all_nil?
  end

  # Whether a row made without the attribute holds nil in it.
  defp made_nil?(entity_type, name, nil_names, replayed) do
    opts = attribute_opts(replayed, entity_type, name)

    is_nil(opts[:default]) and (opts[:optional] == true or name in nil_names)
  end

  # A create on an optional to-one passes over a row whose every given value is nil.
  defp passes_over_nil?(%{value: {:create, pairs}, notes: notes, op: op}) do
    op.op == :add_relationship and op.opts[:optional] == true and match?([_pair], pairs) and
      not Keyword.has_key?(notes, :gives)
  end

  # What the notes say of an op written as a lifted line and the rest. Advice about a new type goes
  # with the type. Beside an added optional: true, advice about nil alone goes with the added line, and
  # any other stays with the change it's about.
  defp move_old_tab_lines(noted, op, lifted_op, [rest_op | _rest_ops], reason, replayed) do
    {lines, other_noted} = Map.pop(noted, op, [])

    {lifted_lines, rest_lines} =
      cond do
        reason == :new_type -> {lines, []}
        lines == [] or not nil_advice?(op, replayed) -> {[], lines}
        op.op == :update_attribute -> {turned_optional_lines(lifted_op), []}
        true -> {lines, []}
      end

    moved = Map.put(other_noted, lifted_op, lifted_lines)

    if rest_lines == [], do: moved, else: Map.put(moved, rest_op, rest_lines)
  end

  # Whether the op's note for old tabs is only about the rows holding nil.
  defp nil_advice?(%{op: :update_attribute, changes: changes} = op, replayed) do
    {_name, type, _opts} = member(replayed, op, op.name)

    changes[:optional] == true and
      (not Keyword.has_key?(changes, :type) or StandIn.cast_back(changes[:type], type) == :exact)
  end

  defp nil_advice?(%{op: :update_relationship, changes: changes}, _replayed) do
    changes[:optional] == true and not is_list(changes[:type])
  end

  defp nil_advice?(_op, _replayed), do: false

  # Puts what old tabs miss beside the ops it's about, and in the questions asking for such an op.
  # One note covers all the values a file adds to an enum. A changed user entity type makes
  # the tabs reload whatever the ops say, and a job's framework fields aren't the app's to answer for.
  # What the given draft created is skipped too, since those tabs never read it.
  defp note_old_tabs(plan, replayed, current_model, born) do
    if Diff.user_entity_type_changes?(replayed, current_model) do
      plan
    else
      models = {replayed, current_model}

      op_lines =
        for op <- Enum.uniq_by(plan.ops, &noted_change/1),
            not framework_change?(op),
            not draft_born?(op, born),
            [_line | _lines] = lines <- [old_tab_lines(op, models)],
            into: %{},
            do: {op, lines}

      questions = Enum.map(plan.questions, &put_old_tab_lines(&1, models, born))

      Map.merge(plan, %{questions: questions, old_tab_lines: op_lines})
    end
  end

  # Puts what a change of target does to the ids the rows hold above the op, and in the questions
  # asking for such an op. The migration refuses the op while a row holds an id the new target lacks.
  # What the given draft created is skipped, since the draft's add takes the new target. A job's
  # actor, which follows the user entity type, gets a note of its own: the jobs keep the user they
  # act as until the app deletes them. A to-many turned to-one is refused whatever the rows hold,
  # which its own refusal says. A retarget lift_requirements/3 lifted says first why it's there, which
  # is all its other lines say, as old tabs miss nothing when the new target was there before.
  defp note_kept_ids(plan, replayed, current_model, born) do
    models = {replayed, current_model}
    lifted_ops = Map.get(plan, :lifted_ops, [])

    op_lines =
      for op <- plan.ops,
          [_line | _lines] = lines <- [kept_id_lines(op, models, born)],
          into: %{},
          do: {op, lines}

    noted =
      Map.merge(op_lines, Map.get(plan, :old_tab_lines, %{}), fn op, kept_lines, old_tab_lines ->
        if op in lifted_ops,
          do: old_tab_lines ++ kept_lines,
          else: kept_lines ++ old_tab_lines
      end)

    questions = Enum.map(plan.questions, &put_kept_id_lines(&1, models, born))

    Map.merge(plan, %{questions: questions, old_tab_lines: noted})
  end

  defp put_kept_id_lines(question, models, born) do
    lines =
      question
      |> asked_ops()
      |> Enum.flat_map(&kept_id_lines(&1, models, born))

    case lines do
      [] -> question
      lines -> Map.put(question, :kept_id_lines, lines)
    end
  end

  defp kept_id_lines(%{op: :update_relationship, changes: changes} = op, models, born) do
    cond do
      not Keyword.has_key?(changes, :type) or draft_born?(op, born) -> []
      framework_change?(op) -> job_actor_lines(op, models)
      true -> retarget_lines(op, models)
    end
  end

  defp kept_id_lines(_op, _models, _born), do: []

  defp job_actor_lines(%{changes: changes} = op, {replayed, current_model}) do
    {_name, old_type, _opts} = member(replayed, op, op.name)
    target = changes[:type]

    note =
      "Jobs keep the user they act as, so this is refused while a #{inspect(op.entity_type)} " <>
        "acts as a #{inspect(old_type)} whose id no #{inspect(target)} has - delete those jobs " <>
        "before this migration runs."

    # A user entity type renamed keeps the jobs' ids pointing at the same rows.
    if not is_map_key(current_model.entity_types, old_type) and
         not is_map_key(replayed.entity_types, target) do
      ["If #{inspect(target)} isn't #{inspect(old_type)} renamed:", note]
    else
      [note]
    end
  end

  defp retarget_lines(%{changes: changes} = op, {replayed, current_model}) do
    {_name, old_type, _old_opts} = member(replayed, op, op.name)
    # Read from the model, as an op lift_requirements/3 split no longer says it.
    {_name, _new_type, new_opts} = member(current_model, op, op.name)
    optional? = new_opts[:optional] == true
    [old_target] = List.wrap(old_type)
    [target] = List.wrap(changes[:type])

    cond do
      target == old_target or (is_list(old_type) and not is_list(changes[:type])) ->
        []

      # A type that disappeared as the other appeared can be the same type, renamed, which the
      # rows' ids still point at.
      not is_map_key(current_model.entity_types, old_target) and
          not is_map_key(replayed.entity_types, target) ->
        [
          "If #{inspect(target)} isn't #{inspect(old_target)} renamed:"
          | kept_id_note(op.name, old_type, changes, optional?)
        ]

      true ->
        kept_id_note(op.name, old_type, changes, optional?)
    end
  end

  defp kept_id_note(name, old_type, changes, optional?) do
    type = changes[:type]
    [target] = List.wrap(type)
    replace = "write delete_relationship #{inspect(name)} and add_relationship #{inspect(name)}"

    way_out =
      cond do
        is_list(old_type) ->
          "To drop the links instead, #{replace}, #{inspect(type)}"

        is_list(type) ->
          "To drop the values instead, #{replace}, #{inspect(type)}"

        optional? ->
          "To drop the values instead, #{replace}, #{inspect(target)}, optional: true"

        true ->
          "To give each row a #{inspect(target)} instead, #{replace}, #{inspect(target)}, " <>
            "backfill: <entity or id>"
      end

    [
      "The rows keep the ids they hold in #{inspect(name)}, so this works only when " <>
        "#{inspect(name)} is empty or each id is also a #{inspect(target)}'s - otherwise the " <>
        "migration is refused.",
      "#{way_out} in place of this line."
    ]
  end

  defp kept_id_note(question), do: Map.get(question, :kept_id_lines, [])

  defp noted_change(%{op: :add_enum_value} = op), do: {op.entity_type, op.attribute}

  defp noted_change(op), do: op

  defp put_old_tab_lines(question, models, born) do
    lines =
      question
      |> asked_ops()
      |> Enum.reject(&(framework_change?(&1) or draft_born?(&1, born)))
      |> Enum.flat_map(&old_tab_lines(&1, models))

    Map.put(question, :old_tab_lines, lines)
  end

  defp put_order_lines(question, above, below) do
    lines =
      question
      |> move_ends()
      |> Enum.flat_map(&order_lines(&1, question, above, below))

    # What settle_back_links/2 says of the creates comes below what they need.
    if lines == [],
      do: question,
      else: Map.update(question, :order_lines, lines, &(lines ++ &1))
  end

  defp order_lines({:create, target}, question, _above, below) do
    missing_parts =
      for %{value: {:create, _pairs}, target: ^target} = move <- question.moves,
          part <- Map.get(move, :missing_parts, []),
          uniq: true,
          do: part

    named_parts = if missing_parts == [], do: "", else: ": #{part_list(missing_parts)}"

    if target in below,
      do: ["Write what the create needs of #{inspect(target)} above it#{named_parts}."],
      else: []
  end

  defp order_lines({:path, target}, _question, above, _below) do
    if target in above,
      do: ["Write what takes away what it reads of #{inspect(target)} below it."],
      else: []
  end

  # A part can hold a comma of its own, which needs another one to close it.
  defp part_list([part]), do: part

  defp part_list(parts) do
    {first_parts, [last_part]} = Enum.split(parts, -1)

    last_separator = if List.last(first_parts) =~ ",", do: ", and ", else: " and "

    Enum.join(first_parts, ", ") <> last_separator <> last_part
  end

  # An answer deleting an entity type a suggested backfill reads can't stand where it's asked.
  defp note_reads(%{kind: :entity_types, deleted: deleted} = question, read_types) do
    case Enum.filter(deleted, &(&1 in read_types)) do
      [] ->
        question

      types ->
        line =
          "A backfill suggested below reads #{name_list(types)} - write a delete_entity_type of it " <>
            "below that backfill."

        Map.put(question, :order_lines, [line])
    end
  end

  defp note_reads(question, _read_types), do: question

  defp indent(text) do
    text
    |> String.split("\n")
    |> Enum.map_join("\n", &"#{@indent}#{&1}")
  end

  # What's left of the change once the member stays optional, which still has to be written.
  defp keep_optional_line(_kind, name, []) do
    "keep optional: true on #{inspect(name)} in the entity type  - no op, the nils stay"
  end

  defp keep_optional_line(kind, name, other_changes) do
    "#{render_call(Atom.to_string(kind), [name], other_changes)}  - keep optional: true on " <>
      "#{inspect(name)} in the entity type, the nils stay"
  end

  # A key naming a member the question asks about is withheld with it, and the two answers
  # treat it differently - said here, because the replay refuses a delete without its line,
  # and refuses the ops below when a renamed key still names what they take away.
  defp key_lines(question, ops) do
    delete_lines =
      for %{op: :delete_unique, fields: fields} <- question.withheld_ops do
        key = inspect(fields)

        "Key #{key} names what disappeared - a rename carries it along, " <>
          "a delete needs delete_unique #{key} first#{taken_fields_note(fields, ops)}"
      end

    add_lines =
      for %{op: :add_unique, fields: fields, opts: opts} <- question.withheld_ops do
        "Key #{inspect(fields)}#{render_key_condition(opts)} names what appeared - the next " <>
          "run adds it to draft.ex if the answer leaves it out"
      end

    delete_lines ++ add_lines
  end

  # What a fill question's suggested backfills move, and what its other answers do with it.
  defp move_notes(question) do
    question
    |> Map.get(:moves, [])
    |> Enum.group_by(&{elem(&1.value, 0), move_link(&1), &1.target})
    |> Enum.sort()
    |> Enum.map(fn
      {{:create, link, target}, [move | _moves]} ->
        rows =
          if move.op.op == :update_relationship,
            do: " of the rows holding no #{inspect(link)}",
            else: ""

        "#{inspect(target)}, which #{inspect(link)} points at, declares the " <>
          "#{name_list(move.attributes)} disappearing here - the create line moves their " <>
          "values#{rows}, any other leaves them, and a deleted attribute takes its values with it."

      {{:path, link, target}, moves} ->
        names = Enum.flat_map(moves, & &1.attributes)

        "#{inspect(target)}, which the disappearing #{inspect(link)} points at, declares " <>
          "#{name_list(names)} too - a line reading through #{inspect(link)} moves the values, " <>
          "any other leaves them out."
    end)
  end

  # A move question's link is optional, so it needs no value, and deleting the line is an answer.
  defp move_facts(%{moves: [%{later_ops: []} | _moves] = moves} = question) do
    links = Enum.map(moves, &move_link/1)

    place =
      case links do
        [link] -> "this in place of the #{inspect(link)} line"
        _links -> "one of these in place of its line"
      end

    [
      "RESOLVE: #{name_list(question.attributes)} disappeared from " <>
        "#{inspect(question.entity_type)} as #{name_list(links)} to " <>
        "#{inspect(question.target)} appeared, which declares the same.",
      "To move their values, write #{place} below, then delete the resolve! line. To drop " <>
        "them, delete the resolve! line alone. API:"
    ]
  end

  defp move_facts(%{moves: [%{value: {:create, pairs}}]} = question) do
    links = for {name, :id} <- pairs, do: name

    [
      "RESOLVE: #{name_list(question.attributes)} disappeared from " <>
        "#{inspect(question.entity_type)} as #{name_list(links)} to it appeared on " <>
        "#{inspect(question.target)}, which declares the same.",
      "To move their values, write both ops here, then delete the resolve! line. To drop " <>
        "them, delete the resolve! line alone. API:"
    ]
  end

  defp move_link(%{value: {:create, _pairs}, op: op}), do: op.name

  defp move_link(%{value: {:path, [link, _name]}}), do: link

  defp move_outcome(%{value: {:create, pairs}, op: op} = move) do
    rows =
      cond do
        op.op == :update_relationship ->
          "each row holding nil"

        # A value to be added by hand makes the row whatever the others hold.
        op.opts[:optional] == true and not List.keymember?(pairs, :id, 1) and
            not Keyword.has_key?(move.notes, :gives) ->
          "each row holding a value"

        move[:made_above?] ->
          "each row, those made above included,"

        true ->
          "each row"
      end

    "#{rows} gets a #{inspect(move.target)} of its own, with what it reads deleted below" <>
      move_needs(move)
  end

  defp move_outcome(%{value: {:path, [link, _name]}} = move) do
    "existing rows receive it, once, read through #{inspect(link)}, which is deleted below" <>
      move_needs(move)
  end

  defp move_needs(move) do
    Enum.map_join(move.notes, fn
      {:gives, names} ->
        ", giving #{name_list(names)} too"

      :nil_refused ->
        ", but a row it's nil in is refused, so give those a value, like " <>
          "coalesce(#{move_value(move.value)}, <value>)"

      {:nils_refused, names} ->
        ", but a row whose #{Enum.map_join(names, " or ", &inspect/1)} is nil is refused, so give " <>
          "it a value, like #{hd(names)}: coalesce(#{hd(names)}, <value>)"

      {:name_taken, name} ->
        ", above the add_attribute of #{inspect(name)} when that's another line"
    end)
  end

  # Only a link back to the row reads its id, and an id goes under the to-one's reference. The name
  # is one the app declares, so it's bounded by the code.
  # sobelow_skip ["DOS.BinToAtom"]
  defp move_key(name, :id) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    :"#{name}_id"
  end

  defp move_key(name, _field), do: name

  defp move_value({:create, pairs}) do
    args =
      Enum.map_join(pairs, ", ", fn {name, field} ->
        "#{Macro.inspect_atom(:key, move_key(name, field))} #{field}"
      end)

    "create(#{args})"
  end

  defp move_value({:path, [link, name]}), do: "#{link}.#{Macro.inspect_atom(:remote_call, name)}"

  # The backfills moving values into the member, each with its outcome.
  defp move_values(name, moves) do
    for %{op: %{name: ^name}} = move <- moves do
      "backfill: #{move_value(move.value)}  - #{move_outcome(move)}"
    end
  end

  defp move_entries(%{moves: moves}) do
    Enum.flat_map(moves, fn move ->
      [
        "#{render_op(move.op)}, backfill: #{move_value(move.value)}  - #{move_outcome(move)}"
        | Enum.map(move.later_ops, &render_op/1)
      ]
    end)
  end

  # The emitted ops a move question's answers replace, which stand below it.
  defp moved_ops(questions) do
    for %{kind: :move, moves: moves} <- questions, %{op: op, later_ops: []} <- moves, do: op
  end

  defp name_list(names) do
    Enum.map_join(names, ", ", &inspect/1)
  end

  # The file compiled is the one this run just wrote into the app's own migrations directory -
  # the same code the next mix compile builds.
  # sobelow_skip ["RCE.Compile"]
  defp compile_written(path) do
    path
    |> Code.compile_file()
    |> Enum.map(&elem(&1, 0))
  end

  defp member(model, op, name) do
    entry = model.entity_types[op.entity_type]

    List.keyfind!(entry.attributes ++ entry.relationships, name, 0)
  end

  defp missing_none_line(name) do
    "#{@old_tabs} expect a value in #{inspect(name)}, so rows with none are missing there."
  end

  # The history spans every app reaching Hologram - an umbrella sibling's or a dependency's
  # migrations among them - so only the migrations in the target directory say which
  # namespace this app's migrations use. The namespace is an existing module's, minus its
  # last segment.
  # sobelow_skip ["DOS.ModuleConcat"]
  defp namespace(migrations, opts) do
    dir =
      opts
      |> Keyword.fetch!(:dir)
      |> Path.expand()

    newest_here =
      migrations
      |> Enum.filter(&(source_dir(&1.module) == dir))
      |> List.last()

    if newest_here do
      segments =
        newest_here.module
        |> Module.split()
        |> Enum.drop(-1)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      Module.concat(segments)
    else
      Keyword.fetch!(opts, :namespace)
    end
  end

  # Writes the verified finalized migration in place of the draft and compiles it there, so its path
  # and source are the file's. A compile failing there puts the draft back. The draft is moved aside
  # before its text is checked against the verified one: a save before the move fails the check,
  # and a save after it lands in a new draft.ex, which stays.
  defp install_finalized(path, text, draft_path, source) do
    aside_path = finalizing_path(draft_path)
    File.rename!(draft_path, aside_path)

    try do
      if File.read!(aside_path) != source do
        raise "#{Path.relative_to_cwd(draft_path)} changed while it was being finalized - " <>
                "finalize it again"
      end

      write_finalized!(path, text, draft_path)
    catch
      kind, reason ->
        put_back_draft(aside_path, draft_path)

        :erlang.raise(kind, reason, __STACKTRACE__)
    end

    migration =
      try do
        compile_migration_file(path)
      catch
        kind, reason ->
          File.rm(path)
          put_back_draft(aside_path, draft_path)

          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    File.rm(aside_path)

    migration
  end

  # The version was free when it was taken, before the verification, but a file can take it since,
  # as one a pull brings, which then stays. The text is written to a file beside the draft first and
  # moved in whole, so a compile or a live reload running beside never reads half of it - unless the
  # filesystem has no hard links, where the move writes the file in place (see move_where_free/2).
  # The written file is removed first, as one a finalize left can still be linked to its migration.
  defp write_finalized!(path, text, draft_path) do
    written_path = draft_path <> ".writing"
    File.rm(written_path)

    case File.write(written_path, text, [:exclusive]) do
      :ok ->
        move_in_finalized!(written_path, path)

      {:error, reason} ->
        if reason != :eexist, do: File.rm(written_path)
        raise File.Error, reason: reason, action: "write to file", path: written_path
    end
  end

  defp move_in_finalized!(written_path, path) do
    case move_where_free(written_path, path) do
      :ok ->
        :ok

      # The finalized file is in place whole, and the written one beside it goes on the next
      # finalize.
      {:error, {kept, _reason}} when kept in [:linked, :copied] ->
        :ok

      {:error, :eexist} ->
        File.rm(written_path)

        raise "#{Path.relative_to_cwd(path)} appeared while the draft was being finalized - " <>
                "finalize it again"

      {:error, reason} ->
        File.rm(written_path)
        raise File.Error, reason: reason, action: "write to file", path: path
    end
  end

  # Writes the text to a new file at the path, failing with :eexist when a file is there. A write
  # failing midway removes what it wrote, unless a file it didn't write is there by then.
  defp write_new(path, text) do
    case File.write(path, text, [:exclusive]) do
      {:error, reason} when reason != :eexist ->
        with {:ok, partial} <- File.read(path),
             true <- String.starts_with?(text, partial) do
          File.rm(path)
        end

        {:error, reason}

      result ->
        result
    end
  end

  # A draft moved aside by a finalize that stopped before putting it back would be overwritten by
  # this one's move.
  defp refuse_stranded_draft!(draft_path) do
    aside_path = finalizing_path(draft_path)

    if File.exists?(aside_path) do
      raise "#{Path.relative_to_cwd(aside_path)} is a draft an earlier finalize moved aside and " <>
              "didn't put back - keep what you need from it, delete it and finalize again"
    end
  end

  # Unloads the module and the modules nested in it, whether a compile loaded them fully, partly or
  # not at all. A purge first drops any old code, so the delete marks the current code old and the
  # last purge drops it.
  defp unload_with_nested(module) do
    prefix = "#{module}."

    nested =
      for {loaded, _file} <- :code.all_loaded(),
          name = Atom.to_string(loaded),
          String.starts_with?(name, prefix),
          do: loaded

    Enum.each([module | nested], fn loaded ->
      :code.purge(loaded)
      :code.delete(loaded)
      :code.purge(loaded)
    end)
  end

  # An error naming the scratch copy of the finalized file, deleted by the time it's read, names the
  # draft instead, whose lines the copy's match.
  defp reraise_naming_draft(:error, reason, stacktrace, scratch_path, draft_path) do
    exception = Exception.normalize(:error, reason, stacktrace)
    message = Exception.message(exception)
    draft_rel_path = Path.relative_to_cwd(draft_path)

    if String.contains?(message, scratch_path) or
         String.contains?(message, Path.relative_to_cwd(scratch_path)) do
      message =
        message
        |> String.replace(scratch_path, draft_rel_path)
        |> String.replace(Path.relative_to_cwd(scratch_path), draft_rel_path)

      reraise RuntimeError, [message: message], stacktrace
    else
      :erlang.raise(:error, reason, stacktrace)
    end
  end

  defp reraise_naming_draft(kind, reason, stacktrace, _scratch_path, _draft_path) do
    :erlang.raise(kind, reason, stacktrace)
  end

  # Written before the finalized migration is installed, so a test file that can't be written leaves
  # the draft as it was, and removed when the install fails, so a draft put back leaves none.
  # Written only where no file is, so a test file a pull brought in at the version since it was
  # picked is never written over, and returns the path, which only a finalize writing it removes.
  defp write_test_file(test_dir, version, migration, finalized, current_model, opts) do
    finalized_model = Enum.reduce(finalized, Model.empty(), &Model.fold(&2, &1.ops))
    entity_type = example_type(migration.ops, finalized_model, current_model)
    format = Keyword.get(opts, :format, &format/1)
    text = render_test_file(migration.module, entity_type, format, line_length(opts))
    path = Path.join(test_dir, "#{version}_test.exs")

    File.mkdir_p!(test_dir)
    File.write!(path, text, [:exclusive])

    path
  end

  # The test file this finalize wrote goes when installing the migration fails, so a draft that goes
  # back leaves no test file behind.
  defp install_with_test_file(path, text, draft_path, source, nil) do
    install_finalized(path, text, draft_path, source)
  end

  defp install_with_test_file(path, text, draft_path, source, test_path) do
    install_finalized(path, text, draft_path, source)
  catch
    kind, reason ->
      _result = File.rm(test_path)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  # The finalized migration sorts after every finalized one, since the dev database applied the draft
  # after them, so a clock behind the newest's version starts a millisecond past it.
  defp after_newest(timestamp, []), do: timestamp

  defp after_newest(timestamp, finalized) do
    <<date::binary-8, time::binary-6, millisecond::binary-3>> = List.last(finalized).version
    {:ok, newest, 0} = DateTime.from_iso8601("#{date}T#{time}.#{millisecond}Z", :basic)

    if DateTime.compare(timestamp, newest) == :gt do
      timestamp
    else
      DateTime.add(newest, 1, :millisecond)
    end
  end

  # Two finalizations given the same millisecond on one machine would mint the same version, so it
  # bumps until free. The milliseconds are taken from the microseconds, since a timestamp of a lower
  # precision formats fewer digits. A version a test file left behind by a deleted migration holds
  # is taken too, so the starting test file never writes over it.
  defp next_version({dir, test_dir} = dirs, timestamp, migrations) do
    {microseconds, _precision} = timestamp.microsecond

    milliseconds =
      microseconds
      |> div(1000)
      |> Integer.to_string()
      |> String.pad_leading(3, "0")

    version = Calendar.strftime(timestamp, "%Y%m%d%H%M%S") <> milliseconds

    taken_paths =
      for {dir, name} <- [{dir, "#{version}.ex"}, {test_dir, "#{version}_test.exs"}],
          dir,
          do: Path.join(dir, name)

    taken? =
      Enum.any?(migrations, &(&1.version == version)) or Enum.any?(taken_paths, &File.exists?/1)

    if taken? do
      next_version(dirs, DateTime.add(timestamp, 1, :millisecond), migrations)
    else
      version
    end
  end

  # What tabs opened before the deploy miss because of the given op, or a question's member given as
  # one, and how old_clients_get: changes it. None when they miss nothing, and none when the option
  # can't help. The cases are the ones `Hologram.Sync.Lens` serves those tabs by.
  defp old_tab_lines(%{op: :add_enum_value} = op, {replayed, current_model}) do
    members = Enum.map([replayed, current_model], &member(&1, op, op.attribute))

    if Enum.all?(members, &sent?/1) do
      [old_values, new_values] =
        Enum.map(members, fn {_name, _type, opts} -> Keyword.get(opts, :values, []) end)

      # The option takes a value the enum still has where the add is written.
      place =
        if Enum.any?(old_values, &(&1 in new_values)),
          do: "",
          else: ", and write it above the delete_enum_value of that value"

      [
        "#{@old_tabs} don't know the values added to #{inspect(op.attribute)}, so rows holding " <>
          "one are missing there.",
        "To show those rows with an older value, give add_enum_value " <>
          "old_clients_get: :older_value #{@before_apply}#{place}."
      ]
    else
      []
    end
  end

  defp old_tab_lines(%{op: kind, changes: changes} = op, {replayed, _current_model} = models)
       when kind in [:update_attribute, :update_relationship] do
    {_name, type, _opts} = old_member = member(replayed, op, op.name)

    cond do
      not sent?(old_member) or changes[:server_only] == true or is_list(type) ->
        []

      Keyword.has_key?(changes, :type) ->
        type_change_lines(op, old_member, models)

      true ->
        turned_optional_lines(op)
    end
  end

  defp old_tab_lines(_op, _models), do: []

  defp old_tab_note(question), do: Map.get(question, :old_tab_lines, [])

  # What the option says: the place a suggested backfill moves the values to, or a value to write.
  defp old_value(_kind, {:path, _names} = path), do: move_value(path)

  defp old_value(_kind, {:most_common, target, link, name}) do
    "fn id -> #{inspect(target)} |> filter(#{link}_id == ^id) |> most_common(#{name}) end"
  end

  defp old_value(kind, :value)
       when kind in [:delete_relationship, :update_relationship, :relationships],
       do: "<entity or id>"

  defp old_value(_kind, :value), do: "<value or expression>"

  defp old_value(_kind, value), do: inspect(value)

  # What the deletes of a rename question can take, with the members whose values a suggested
  # backfill moves spelled out, and the types when it's not for all of them.
  defp old_value_entries(%{kind: :entity_types, deleted: deleted, old_clients_get: types}) do
    names =
      if length(types) == length(deleted),
        do: ["MyApp.Old"],
        else: Enum.map(types, fn {entity_type, _values} -> inspect(entity_type) end)

    Enum.map(
      names,
      &"delete_entity_type #{&1}, old_clients_get: []  - the same, but #{@kept_tabs} and see none"
    )
  end

  defp old_value_entries(%{old_clients_get: members, kind: kind}) do
    verb = if kind == :attributes, do: "delete_attribute", else: "delete_relationship"

    moved_entries =
      for {name, values} <- members, value <- values, is_tuple(value) do
        {"#{inspect(name)}, old_clients_get: #{old_value(kind, value)}",
         "and read it where its values move, once the line moving them is above, with the rows " <>
           "that have none there hidden from them if it was required" <> read_back_limits(value)}
      end

    values = Enum.flat_map(members, &elem(&1, 1))

    entries =
      for {value, outcome} <- [
            {:value,
             "and get this, a constant or an expression over the row's other fields, with the rows " <>
               "it has no value for hidden from them if it was required"},
            {nil, "and see it as empty, for a member that was optional"},
            {[], "and see none, for a to-many"}
          ],
          value in values,
          do: {":name, old_clients_get: #{old_value(kind, value)}", outcome}

    for {args, outcome} <- moved_entries ++ entries,
        do: "#{verb} #{args}  - the same, but #{@kept_tabs} #{outcome}"
  end

  defp old_value_entries(_question), do: []

  # The only deleted type the option isn't for is the user entity type.
  defp old_value_note(%{kind: :entity_types, deleted: deleted, old_clients_get: types} = question) do
    note = "After a delete without old_clients_get, those tabs ask the user to reload."

    case (deleted -- Enum.map(types, &elem(&1, 0))) -- Map.get(question, :draft_born, []) do
      [] ->
        [note]

      [user_entity_type] ->
        [
          note,
          "After a delete of #{inspect(user_entity_type)}, the user entity type, they ask for it " <>
            "too, whatever the other deletes have."
        ]
    end
  end

  defp old_value_note(%{old_clients_get: _members}),
    do: ["After a delete without old_clients_get, those tabs ask the user to reload."]

  defp old_value_note(_question), do: []

  defp old_value_outcome(_kind, :value) do
    "and get this, a constant or an expression over the row's other fields, those added above " <>
      "this line included, with the rows it has no value for hidden from them if it was required"
  end

  defp old_value_outcome(_kind, nil) do
    "and see it as empty, to pick only when the old code can't misread empty as meaning something"
  end

  defp old_value_outcome(:delete_entity_type, []),
    do: "and see none, and what they save to it is refused"

  defp old_value_outcome(_kind, []), do: "and see none, and what they add to it is left out"

  defp old_value_outcome(_kind, moved) do
    "and read it where a line above moves its values, when you write that line, with the rows " <>
      "that have none there hidden from them if it was required" <> read_back_limits(moved)
  end

  defp plural_verb([_one]), do: "is"

  defp plural_verb(_many), do: "are"

  # What reading the moved values from the rows pointing at this one takes, and what it doesn't give:
  # an old save follows them only through a to-one.
  defp read_back_limits({:most_common, target, link, _name}) do
    ", right only when no other #{inspect(target)} rows have their #{link} set, and what those " <>
      "tabs save to it is left out"
  end

  defp read_back_limits(_path), do: ""

  defp render_args(args) do
    Enum.map_join(args, ", ", &render_opt_value/1)
  end

  defp render_hint({:rename, old, new}, %{kind: :enum_values} = question) do
    "rename_enum_value #{inspect(question.attribute)}, #{inspect(old)}, #{inspect(new)}"
  end

  defp render_hint({:rename, old, new}, question) do
    "#{rename_verb(question.kind)} #{inspect(old)}, #{inspect(new)}"
  end

  # An op renders as its verb followed by its arguments, keyword payloads spelled bare -
  # the same statement style the vocabulary macros accept.
  defp render_call(verb, args, opts) do
    rendered_opts = render_opts(opts)
    rendered_args = render_args(args)

    case {rendered_args, rendered_opts} do
      {"", ""} -> "#{verb}"
      {"", _opts} -> "#{verb} #{rendered_opts}"
      {_args, ""} -> "#{verb} #{rendered_args}"
      _both -> "#{verb} #{rendered_args}, #{rendered_opts}"
    end
  end

  defp render_op(%{op: :add_attribute} = op) do
    render_call("add_attribute", [op.name, op.type], op.opts)
  end

  defp render_op(%{op: :add_enum_value} = op) do
    render_call("add_enum_value", [op.attribute, op.value], op.opts)
  end

  defp render_op(%{op: :add_relationship} = op) do
    render_call("add_relationship", [op.name, op.type], op.opts)
  end

  defp render_op(%{op: :add_role} = op) do
    render_call("add_role", [op.name], op.opts)
  end

  defp render_op(%{op: :add_unique} = op) do
    render_call("add_unique", [op.fields], []) <> render_key_condition(op.opts)
  end

  defp render_op(%{op: :create_entity_type} = op) do
    render_call("create_entity_type", [op.entity_type], [])
  end

  defp render_op(%{op: :create_role} = op) do
    render_call("create_role", [op.role], op.opts)
  end

  defp render_op(%{op: :delete_attribute} = op) do
    render_call("delete_attribute", [op.name], [])
  end

  defp render_op(%{op: :delete_entity_type} = op) do
    render_call("delete_entity_type", [op.entity_type], [])
  end

  defp render_op(%{op: :delete_enum_value} = op) do
    render_call("delete_enum_value", [op.attribute, op.value], [])
  end

  defp render_op(%{op: :delete_relationship} = op) do
    render_call("delete_relationship", [op.name], [])
  end

  defp render_op(%{op: :delete_role, entity_type: _entity_type} = op) do
    render_call("delete_role", [op.name], [])
  end

  defp render_op(%{op: :delete_role, role: role}) do
    render_call("delete_role", [role], [])
  end

  defp render_op(%{op: :delete_unique} = op) do
    render_call("delete_unique", [op.fields], [])
  end

  # The one op with parens: a zero-arity call written bare parses as a variable rather
  # than a call, so the vocabulary's parens-free style cannot reach it.
  defp render_op(%{op: :delete_role_grants}), do: "delete_role_grants()"

  defp render_op(%{op: :rename_attribute} = op) do
    render_call("rename_attribute", [op.from, op.to], [])
  end

  defp render_op(%{op: :rename_entity_type} = op) do
    render_call("rename_entity_type", [op.from, op.to], [])
  end

  defp render_op(%{op: :rename_enum_value} = op) do
    render_call("rename_enum_value", [op.attribute, op.from, op.to], [])
  end

  defp render_op(%{op: :rename_relationship} = op) do
    render_call("rename_relationship", [op.from, op.to], [])
  end

  defp render_op(%{op: :rename_role} = op) do
    render_call("rename_role", [op.from, op.to], [])
  end

  # The one op that reads as a refactor and is not one: the declared order of an enum is what
  # ordering by that attribute follows, so a tidied list changes what existing queries return.
  # The reassurance rides with the warning because the rebuild sounds worse than it is - the
  # cast round-trips every label through text, so no row can change or fail it.
  defp render_op(%{op: :reorder_enum_values} = op) do
    call = render_call("reorder_enum_values", [op.attribute, op.values], [])

    Enum.join(
      [
        "# The declared order of #{inspect(op.attribute)} changed - queries ordering by it sort rows differently now.",
        "# No value changes: every row keeps what it holds, and the column is rebuilt to apply the order.",
        call
      ],
      "\n"
    )
  end

  defp render_op(%{op: :set_user_entity_type} = op) do
    render_call("set_user_entity_type", [op.entity_type], [])
  end

  defp render_op(%{op: :update_attribute} = op) do
    render_call("update_attribute", [op.name], op.changes)
  end

  defp render_op(%{op: :update_relationship} = op) do
    render_call("update_relationship", [op.name], op.changes)
  end

  defp render_op(%{op: :update_role, entity_type: _entity_type} = op) do
    render_call("update_role", [op.name], op.changes)
  end

  defp render_op(%{op: :update_role, role: role} = op) do
    render_call("update_role", [role], op.changes)
  end

  defp render_noted(op, lines) do
    lines
    |> Enum.map(&"# #{&1}")
    |> Enum.concat([render_op(op)])
    |> Enum.join("\n")
  end

  # A key's condition is written as the entity type writes it, its names bare: only a name that
  # can be written bare can be in one.
  defp render_key_condition(when: checks) do
    ", when: " <> Enum.map_join(checks, " and ", fn {name, {:!=, nil}} -> "#{name} != nil" end)
  end

  defp render_key_condition([]), do: ""

  defp render_opts([]), do: ""

  defp render_opts(opts) do
    Enum.map_join(opts, ", ", fn
      {:backfill, value} -> render_backfill(value)
      {key, value} -> "#{key}: #{render_opt_value(value)}"
    end)
  end

  # The model keeps a regex as its pattern and flags rather than as a compiled struct, so that
  # two reads of one declaration compare equal - the migration file spells it the way the entity
  # type does. Building the regex back is what turns the flags into the modifiers they were
  # written as.
  # sobelow_skip ["DOS.Regex"]
  defp render_opt_value({:regex, source, regex_opts}) do
    source
    |> Regex.compile!(regex_opts)
    |> inspect()
  end

  # Unlimited, since inspect shortens a long list or string to code that doesn't mean the value -
  # a reorder can list many enum values, and a backfill answer can write a value read from the dev
  # rows. Arguments are written this way too.
  defp render_opt_value(value) do
    inspect(value, limit: :infinity, printable_limit: :infinity)
  end

  # The draft form: the detected facts, the op API that expresses them, what looks
  # likely - and the resolve! line the human deletes once the ops are written. No
  # resolution is ever emitted as code: the lazy path must not be the destructive one.
  defp render_question(%{kind: :delete} = question, _ops) do
    api_lines =
      question
      |> delete_entries()
      |> Enum.map(&"  #{&1}")

    render_comment_block(
      [
        delete_fact(question),
        "Write the op with one of these, then delete the resolve! line. API:"
      ] ++ api_lines,
      question
    )
  end

  defp render_question(%{kind: :fill} = question, _ops) do
    write_line =
      case question.members do
        [_member] ->
          "Write the op with one of these, then delete the resolve! line. API:"

        _members ->
          "Write one op for each member, with one of its lines here, then delete the resolve! " <>
            "line. API:"
      end

    fact_lines = [fill_fact(question) | move_notes(question)] ++ [write_line]

    api_lines =
      question.members
      |> fill_entries(Map.get(question, :moves, []))
      |> Enum.map(&"  #{&1}")

    render_comment_block(
      fact_lines ++
        api_lines ++
        kept_id_note(question) ++
        old_tab_note(question) ++
        freeing_note(question) ++
        answers_note(question) ++
        order_note(question),
      question
    )
  end

  defp render_question(%{kind: :move} = question, _ops) do
    api_lines =
      question
      |> move_entries()
      |> Enum.map(&"  #{&1}")

    render_comment_block(
      move_facts(question) ++
        api_lines ++
        freeing_note(question) ++
        answers_note(question) ++
        order_note(question),
      question
    )
  end

  defp render_question(%{kind: :user_entity_type} = question, _ops) do
    fact_lines = [
      "RESOLVE: #{user_entity_type_summary(question)} - role grants reference " <>
        "#{inspect(question.from)} rows, so they cannot follow it.",
      "Write both ops, then delete the resolve! line. API:"
    ]

    api_lines =
      question
      |> user_entity_type_entries()
      |> Enum.map(&"  #{&1}")

    render_comment_block(fact_lines ++ api_lines, question)
  end

  defp render_question(%{kind: :backfill} = question, _ops) do
    line_name = "#{question.op.op} #{inspect(question.op.name)} line"
    {_kind, member} = question.member
    dev = render_opt_value(question.dev)

    held =
      case question.dev_held do
        {:value, value} ->
          "#{render_opt_value(value)} for #{inspect(member)} in the dev database"

        {:nils, value} ->
          "#{render_opt_value(value)} for #{inspect(member)} in the dev database where it " <>
            "was empty, and their own values otherwise"

        :other ->
          "the values dev's runs gave them for #{inspect(member)} in the dev database"
      end

    production =
      case question.production do
        {:value, nil} -> "leave them empty"
        {:value, value} -> "give them #{render_opt_value(value)}"
        :other -> "give them other values"
        :refused -> "refuse them"
      end

    {noun, applied} =
      if match?([_line], question.lines),
        do: {"line", "it on its own"},
        else: {"lines", "them on their own"}

    fact =
      "RESOLVE: #{inspect(question.entity_type)} rows that existed before this draft hold " <>
        "#{held}, but the finalized migration would #{production}: production applies #{noun} " <>
        "#{line_numbers(question.lines)} together with the #{line_name} " <>
        "(line #{question.op.line}), while the dev database applied #{applied}."

    render_comment_block([fact | backfill_answer_lines(question, line_name, dev)], question)
  end

  defp render_question(question, ops) do
    fact_lines = [
      "RESOLVE: #{name_list(question.deleted)} disappeared from #{subject(question)} - " <>
        "#{name_list(question.added)} appeared.",
      "Write the ops that express what happened, then delete the resolve! line. API:"
    ]

    api_lines =
      question
      |> api_entries()
      |> Enum.map(&"  #{&1}")

    hint_lines = Enum.map(question.hints, &"Looks likely: #{render_hint(&1, question)}")

    move_lines =
      question
      |> Map.put_new(:moves, [])
      |> move_entries()
      |> Enum.map(&"Moving the values: #{&1}")

    render_comment_block(
      fact_lines ++
        api_lines ++
        old_value_note(question) ++
        old_tab_note(question) ++
        hint_lines ++
        move_lines ++
        place_note(question) ++
        key_lines(question, ops) ++
        order_note(question),
      question
    )
  end

  # A refusal offers no reset on its own: a dev database holding no such rows lets the draft
  # through, and production still refuses it. The same goes for a refusal of another member's rows,
  # which a later run asks about only while the dev database holds them.
  defp backfill_answer_lines(
         %{refused_elsewhere: [_member | _members]} = question,
         line_name,
         _dev
       ) do
    refused =
      question.refused_elsewhere
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.map_join(" and ", fn entity_type ->
        names = for {^entity_type, name} <- question.refused_elsewhere, do: refused_name(name)
        "#{inspect(entity_type)} rows over #{Enum.join(names, ", ")}"
      end)

    Enum.concat([
      ["Add this to the #{line_name}, then delete the resolve! line:"],
      aligned_answers([keep_answer(question)]),
      [
        "No reset is offered: the finalized migration would also refuse #{refused}, which a " <>
          "reset would hide. A later run reports it."
      ]
    ])
  end

  defp backfill_answer_lines(%{production: :refused} = question, line_name, dev) do
    [
      "To keep #{dev}: add #{render_backfill(question.dev)} to the #{line_name}, then " <>
        "delete the resolve! line.",
      "To give them another value: add backfill: with that value instead, delete the resolve! " <>
        "line, and run mix holo.db.reset."
    ]
  end

  defp backfill_answer_lines(question, line_name, _dev) do
    keep = keep_answer(question)

    if question.production_backfill? do
      {:value, value} = question.production

      reset =
        {render_backfill(value),
         "then run mix holo.db.reset, so the dev database gives them " <>
           "#{render_opt_value(value)} too"}

      ["Add one of these to the #{line_name}, then delete the resolve! line:"] ++
        aligned_answers([keep, reset])
    else
      Enum.concat([
        ["Add this to the #{line_name}, then delete the resolve! line:"],
        aligned_answers([keep]),
        [
          "Or delete the resolve! line and run mix holo.db.reset, so the dev database gives " <>
            "them what the finalized migration would."
        ]
      ])
    end
  end

  # A column the draft's end holds no member of is named by its column's name, a string.
  defp refused_name(name) when is_binary(name), do: "#{inspect(name)} column"

  defp refused_name(name), do: inspect(name)

  defp keep_answer(question),
    do: {render_backfill(question.dev), "the rows keep what the dev database gave them"}

  # A constant backfill's option. A migration takes a string, number or atom as written, and any
  # other value, as a date or a map, only pinned, as the surrounding code's.
  defp render_backfill(value)
       when is_binary(value) or is_number(value) or is_atom(value),
       do: "backfill: #{render_opt_value(value)}"

  defp render_backfill(value), do: "backfill: ^#{render_opt_value(value)}"

  # The answers of a question, each a call and its outcome, with the outcomes lined up.
  defp aligned_answers(answers) do
    width =
      answers
      |> Enum.map(fn {call, _outcome} -> String.length(call) end)
      |> Enum.max()

    Enum.map(answers, fn {call, outcome} ->
      "  #{String.pad_trailing(call, width)}  - #{outcome}"
    end)
  end

  @doc """
  Returns the given line numbers sorted, without repeats, with each run of consecutive ones written
  as a range, as in "9, 14-15".
  """
  @spec line_numbers(list(pos_integer)) :: String.t()
  def line_numbers(lines) do
    lines
    |> Enum.sort()
    |> Enum.uniq()
    |> Enum.chunk_while(
      [],
      fn
        line, [last | _rest] = run when line == last + 1 -> {:cont, [line | run]}
        line, [] -> {:cont, [line]}
        line, run -> {:cont, Enum.reverse(run), [line]}
      end,
      &{:cont, Enum.reverse(&1), []}
    )
    |> Enum.map_join(", ", fn
      [line] -> "#{line}"
      run -> "#{List.first(run)}-#{List.last(run)}"
    end)
  end

  defp freeing_note(%{freeing_ops: []}), do: []

  defp freeing_note(%{freeing_ops: ops}) do
    [
      "The lines above free a column a fill in this block takes. To fill from what one of " <>
        "them takes away, rename that member there instead, fill from the new name, then " <>
        "write the line below for the new name, renaming the member back after it if it stays:"
      | Enum.map(ops, &"  #{render_op(&1)}")
    ]
  end

  defp answers_note(%{answers_above: true} = question) do
    reads_path? =
      question
      |> move_ends()
      |> Enum.any?(&match?({:path, _target}, &1))

    rename_lines =
      if reads_path?,
        do: ["A backfill reading through a to-one an answer above renames takes its new name."],
        else: []

    [
      "The answers above come first, since one can free a column a fill takes - one taking " <>
        "away what a backfill reads renames the member there and takes it away below, or goes " <>
        "below the fills when it frees no column a fill takes."
      | rename_lines
    ]
  end

  defp answers_note(_question), do: []

  defp order_note(question), do: Map.get(question, :order_lines, [])

  # The question's other ops can take away what the backfill reads, or free what its op takes. One
  # can do both, when what the backfill reads has the column its op takes.
  defp place_note(%{moves: moves}) do
    rename_lines =
      if Enum.any?(moves, &takes_read_column?/1),
        do: [
          "To read what has the column the line takes, rename that member above it, read it by " <>
            "the new name and delete it below."
        ],
        else: []

    [
      "A line moving values goes above the ones taking away what it reads, which it calls by " <>
        "the name it has there, and below the ones freeing the name or column it takes."
      | rename_lines
    ]
  end

  defp place_note(_question), do: []

  defp takes_read_column?(%{op: %{op: :add_relationship, name: name}, value: {:create, pairs}}) do
    column = Mapper.reference_column_name(name)

    Enum.any?(pairs, fn {_target_name, field} -> Atom.to_string(field) == column end)
  end

  defp takes_read_column?(%{
         op: %{op: :add_attribute, name: name},
         value: {:path, [link, _field]}
       }) do
    Atom.to_string(name) == Mapper.reference_column_name(link)
  end

  defp takes_read_column?(_move), do: false

  defp render_comment_block(lines, question) do
    lines
    |> Enum.map(&"# #{&1}")
    |> Enum.concat([render_resolve_op(question)])
    |> Enum.join("\n")
  end

  defp render_resolve_op(%{kind: :delete, op: op} = question) do
    payload =
      case op do
        %{op: :delete_attribute, name: name} -> [attribute: name]
        %{op: :delete_entity_type, entity_type: entity_type} -> [entity_type: entity_type]
        %{op: :delete_relationship, name: name} -> [relationship: name]
      end

    render_call("resolve!", [question.kind], payload)
  end

  defp render_resolve_op(%{kind: :fill} = question) do
    render_call("resolve!", [question.kind], attributes: question.attributes)
  end

  defp render_resolve_op(%{kind: :move} = question) do
    render_call("resolve!", [question.kind],
      attributes: question.attributes,
      to: question.target
    )
  end

  defp render_resolve_op(%{kind: :user_entity_type} = question) do
    render_call("resolve!", [question.kind], from: question.from, to: question.to)
  end

  defp render_resolve_op(%{kind: :backfill, member: {kind, name}}) do
    render_call("resolve!", [:backfill], [{kind, name}])
  end

  defp render_resolve_op(question) do
    payload =
      case question do
        %{attribute: attribute} -> [attribute: attribute]
        _other -> []
      end

    render_call(
      "resolve!",
      [question.kind],
      payload ++ [deleted: question.deleted, added: question.added]
    )
  end

  # An entity type block whose ops include the creation renders as create_entity_type - the
  # creation itself is the header, never a member line. Questions come first inside the
  # block, so what needs a human is what a reader meets - after the keys that leave, though:
  # an answer is written where its question sits, and one that brings a member under a name
  # a leaving key still holds would be refused with the key's delete two lines below it. The
  # changes of what a role extends go above a question about the roles for a like reason. A
  # backfill applies apart from the ops below it, so the fills come last among the questions,
  # below the answers that can take away a member whose column one takes, with the ops freeing
  # such a column right above them. An op a move question's answer replaces comes right below the
  # fills, above the deletes of what the answer reads.
  defp render_section({:block, entity_type, ops, questions}, statements) do
    {creations, member_ops} = Enum.split_with(ops, &(&1.op == :create_entity_type))
    {key_deletes, kept_member_ops} = Enum.split_with(member_ops, &(&1.op == :delete_unique))
    {extends_updates, other_ops} = split_extends_updates(kept_member_ops, questions)
    freed = freeing_ops(questions)
    {freeing_ops, kept_ops} = Enum.split_with(other_ops, &(&1 in freed))
    moved = moved_ops(questions)
    {moved_ops, rest} = Enum.split_with(kept_ops, &(&1 in moved))
    later_ops = moved_ops ++ rest
    {fills, other_questions} = Enum.split_with(questions, &(&1.kind in [:fill, :move]))
    answers_above? = Enum.any?(other_questions, &(&1.kind in [:attributes, :relationships]))
    verb = if creations == [], do: "update_entity_type", else: "create_entity_type"

    body =
      [
        Enum.map(key_deletes, &"#{@indent}#{render_op(&1)}"),
        Enum.map(extends_updates, &indent(render_statement(&1, statements))),
        Enum.map(other_questions, &indent(render_question(&1, freeing_ops ++ later_ops))),
        Enum.map(freeing_ops, &indent(render_statement(&1, statements))),
        Enum.map(fills, fn fill ->
          fill
          |> Map.put(:answers_above, answers_above?)
          |> render_question(later_ops)
          |> indent()
        end),
        Enum.map(later_ops, &indent(render_statement(&1, statements)))
      ]
      |> Enum.concat()
      |> Enum.join("\n")

    "#{verb} #{inspect(entity_type)} do\n#{body}\nend"
  end

  defp render_section({:flat, op}, statements), do: render_statement(op, statements)

  defp render_section({:question, question}, _statements), do: render_question(question, [])

  # Each paragraph of the comment is one line, broken at the line length by the wrap.
  defp render_test_file(module, entity_type, format, line_length) do
    entity_type = inspect(entity_type)

    """
    defmodule #{inspect(module)}Test do
    use Hologram.Test.MigrationCase, migration: #{inspect(module)}

    # Each test gives a row with the fields it needs and compares what comes back. See Hologram.Test.MigrationCase for the shape of a row and what raises.
    #
    # What the migration does to a row, given as the model had it before the migration:
    #
    #     assert up(#{entity_type}, %{...}) == %{...}
    #
    # What a tab opened before the deploy gets for a row the migration left, given as the model has it after the migration:
    #
    #     assert down(#{entity_type}, %{...}) == %{...}
    #
    # For a migration that should keep everything, like a rename, a round trip, the two composed:
    #
    #     row = %{...}
    #
    #     assert up(#{entity_type}, down(#{entity_type}, row)) == row
    end
    """
    |> format.()
    |> CommentWrapper.wrap(line_length)
  end

  # A delete the plan asks about is written as its question, and an op it notes something about
  # below the note.
  defp render_statement(op, statements) do
    case statements do
      %{^op => statement} -> statement
      _statements -> render_op(op)
    end
  end

  defp rename_verb(:attributes), do: "rename_attribute"

  defp rename_verb(:entity_types), do: "rename_entity_type"

  defp rename_verb(:relationships), do: "rename_relationship"

  defp rename_verb(:roles), do: "rename_role"

  # No client is sent a server_only attribute.
  defp sent?({_name, _type, opts}), do: opts[:server_only] != true

  # A beam stripped of its compile info names no source, and no directory holds it.
  defp source_dir(module) do
    source =
      :compile
      |> module.module_info()
      |> Keyword.get(:source)

    if source do
      source
      |> to_string()
      |> Path.dirname()
    end
  end

  defp subject(%{kind: :attributes}), do: "the attributes"

  defp subject(%{kind: :entity_types}), do: "the entity types"

  defp subject(%{kind: :enum_values} = question) do
    "the values of #{inspect(question.attribute)}"
  end

  defp subject(%{kind: :relationships}), do: "the relationships"

  defp subject(%{kind: :roles}), do: "the roles"

  # The fields of a key that the ops written below the question delete, or turn into a
  # to-many: a rename keeps the key, respelled, and those ops then pull a field from under it.
  defp taken_fields_note(fields, ops) do
    taken =
      for %{name: name} = op <- ops, name in fields, takes_key_field?(op), uniq: true, do: name

    if taken == [] do
      ""
    else
      " - the ops below take #{name_list(taken)} from it, so a rename leaves the key " <>
        "needing a delete_unique of its own"
    end
  end

  defp takes_key_field?(%{op: op}) when op in [:delete_attribute, :delete_relationship], do: true

  defp takes_key_field?(%{op: :update_relationship, changes: changes}),
    do: is_list(Keyword.get(changes, :type))

  defp takes_key_field?(_op), do: false

  # A backfill can't sit beside a type change, since it would hold values of the new type while
  # the column has the old one, so that answer is two ops.
  defp tightening_lines(kind, name, changes, move_values) do
    value =
      if kind == :update_relationship, do: "<entity or id>", else: "<value or expression>"

    plain = render_call(Atom.to_string(kind), [name], changes)

    {type_lines, tightening} =
      if Keyword.has_key?(changes, :type) do
        first = render_call(Atom.to_string(kind), [name], Keyword.delete(changes, :optional))

        {["#{first}  - first, as an op of its own, when a backfill follows"],
         render_call(Atom.to_string(kind), [name], optional: false)}
      else
        {[], plain}
      end

    type_lines ++
      Enum.map(move_values, &"#{tightening}, #{&1}") ++
      backfill_lines(tightening, value, "the rows holding nil") ++
      [
        "#{plain}  - every row already holds a value - the apply refuses otherwise",
        keep_optional_line(kind, name, Keyword.delete(changes, :optional))
      ]
  end

  defp turned_optional_lines(%{op: kind, name: name, changes: changes}) do
    if changes[:optional] == true do
      [
        missing_none_line(name),
        "To show one there, give #{kind} old_clients_get: #{old_value(kind, :value)} " <>
          "#{@before_apply}."
      ]
    else
      []
    end
  end

  # A to-one pointing at another type makes those tabs reload whatever the option says. One whose
  # type disappeared as the other appeared can point at the same type, renamed.
  defp type_change_lines(
         %{op: :update_relationship, changes: changes} = op,
         {_name, type, _opts} = old_member,
         {replayed, current_model}
       ) do
    [target] = List.wrap(changes[:type])

    cond do
      target == type ->
        widened_lines(op, old_member)

      is_map_key(current_model.entity_types, type) or is_map_key(replayed.entity_types, target) ->
        []

      true ->
        lines =
          if is_list(changes[:type]),
            do: widened_lines(op, old_member),
            else: turned_optional_lines(op)

        if lines == [],
          do: [],
          else: ["If #{inspect(target)} is #{inspect(type)} renamed:" | lines]
    end
  end

  defp type_change_lines(%{name: name, changes: changes}, {_name, type, opts}, _models) do
    value = "old_clients_get: #{old_value(:update_attribute, :value)}"
    option = "give the type change of #{inspect(name)} #{value} #{@before_apply}"
    read = "#{@old_tabs} read #{inspect(name)} as #{inspect(type)}"
    turned_optional? = changes[:optional] == true

    missing =
      if opts[:optional] == true,
        do: "",
        else: " Rows it has no value for are missing there then."

    case StandIn.cast_back(changes[:type], type) do
      :exact when turned_optional? ->
        # Beside a type change the option would stand for the value of every row.
        [
          missing_none_line(name),
          "To show one there, write optional: true as an op of its own below the type change, " <>
            "with #{value}, #{@before_apply}."
        ]

      :exact ->
        []

      :partial ->
        rows =
          if turned_optional?,
            do: "rows with none or with a value that doesn't fit it",
            else: "rows with a value that doesn't fit it"

        [
          "#{read}, so #{rows} are missing there.",
          "To show another value there, in the rows whose value fits too, #{option}.#{missing}"
        ]

      :none ->
        [
          "#{read}, which #{inspect(changes[:type])} can't be turned back into, so they ask the " <>
            "user to reload.",
          "To keep them working with another value, #{option}.#{missing}"
        ]
    end
  end

  defp unmoved_outcome(opts) do
    if opts[:optional] == true,
      do: "existing rows stay empty",
      else: "existing rows receive the default"
  end

  # The store's fate differs by direction: a move rebuilds its references against the new
  # type, a removal takes the store with it. Both delete every grant first, which is what
  # the question exists to have a human confirm.
  defp user_entity_type_entries(question) do
    outcome =
      if question.to == nil,
        do: "the role grant store is dropped",
        else: "the store's references follow it"

    entries = [
      {"delete_role_grants()", "every grant in the store is deleted"},
      {"set_user_entity_type #{inspect(question.to)}", outcome}
    ]

    Enum.map(entries, fn {call, description} ->
      "#{String.pad_trailing(call, @menu_call_width)} - #{description}"
    end)
  end

  defp user_entity_type_summary(%{to: nil}), do: "the user entity type is being removed"

  defp user_entity_type_summary(question) do
    "the user entity type is changing from #{inspect(question.from)} to " <>
      "#{inspect(question.to)}"
  end

  defp widened_lines(%{name: name}, {_name, _type, opts}) do
    rows = if opts[:optional] == true, do: "several", else: "several or with none"

    [
      "#{@old_tabs} read #{inspect(name)} as a to-one, so rows with #{rows} are missing there.",
      "To show one of several there, give update_relationship " <>
        "old_clients_get: #{old_value(:update_relationship, :value)} #{@before_apply}."
    ]
  end
end
