defmodule Hologram.Migration do
  @moduledoc """
  The migration vocabulary.

  A migration is a module that uses `Hologram.Migration`, compiled with the app, with
  statement-style migration ops in its body, one per line:

      defmodule MyApp.Migrations.V20260813091500945 do
        @moduledoc false

        use Hologram.Migration

        update_entity_type MyApp.Trip do
          add_attribute :city, :string
        end
      end

  Its file lives in the app's `app/migrations/` directory and is named after its version,
  the UTC time it was made at down to the millisecond, as 17 digits like
  `20260813091500945.ex`, and the module name ends in `V` followed by the same digits. The
  build refuses a migration module that breaks any of these, or whose digits aren't a real
  date and time. The one exception is the migration draft, `app/migrations/draft.ex`, whose
  module name ends in `Draft`: the generator writes it and the dev database applies it, so it
  compiles in dev and test only, and finalizing it gives it a version and a module name ending in
  `V` and the same digits.

  The module's `__hologram_migration__/0` returns the version, the file path, the file's text -
  nil when the build couldn't read it as text a database can hold - and the ops as a plain list
  of op maps: each flat op produces one map, and each entity type block one map per member op.
  Every op map carries :op, :line, and the op's payload. Entity types are referenced by
  fully-qualified module name as spelled at that point in history - the name stays a valid
  reference after the module is renamed or deleted.

  Once a database has run a migration, its file stays as it is: that database never runs it
  again, so an edit would reach only the databases that haven't run it yet. The database keeps
  the ops and the file's text, and each boot warns of an applied migration whose file no longer
  matches them or is gone. Comments, docs, specs and types may change, and so may the layout,
  as `mix format` changes it.

  Ops are declarations, recorded where they are written: aliases in an op resolve at that line,
  and an op cannot read the module body's variables - a field is named by its atom, like
  `delete_attribute :status`, and a bare name where an op takes one is refused. Ops go at the
  top level of the module body or in an entity type block, and one inside an `if`, a `case`, a
  comprehension or other control flow is refused, since it would run whatever that says. Op
  arguments may call the module's own functions and guards, though not its other macros, and may
  read its attributes, an attribute read giving the value it holds at the op's line. In
  `backfill:` such a call or read is pinned, like `^my_fun()` or `^@x`, since a bare name there
  is a field of the row.

  A migration's functions and ops may call only its own functions and the standard
  library's functions that compute on the values they are given - most of Kernel, String,
  Enum, Map, Date and their like - so what it does to rows never changes once it is
  applied. The build refuses a call to any other function, the app's and those reading the
  clock, the environment, a random source or the time zone database among them, and a call
  to a module chosen at runtime, like `apply/3` or `mod.fun()`. Field access on a value,
  like `row.name`, reads only a map or struct: given a module, it raises rather than calling
  the module's function. The module body, which runs once per build, is checked by the
  modules it uses: the build refuses one outside the standard libraries, and the standard
  ones that read the environment, like System, File and Application.

  One op declares nothing an entity type declares of itself: `set_user_entity_type`
  records which entity type is the app's user, the one that declares `use Hologram.Entity,
  user: true` in the model. It rides the history like any other fact, so a replay
  knows which type the role grant store referenced at that point rather than resolving it
  against the modules as they are spelled today.

  One op changes rows rather than the model: `delete_role_grants` empties the role grant
  store. A migration that changes the user entity type to another one or removes it must
  carry it, because grants reference that type's rows and cannot follow to another type's.
  Requiring the line rather than deleting the grants silently keeps the destruction in the
  file, where a reviewer sees it. `delete_role` and `delete_entity_type` change both: the role
  or the entity type leaves the model, and its grants are deleted.

  An op's options are the ones its declaration takes, with two additions:
  `old_clients_get:`, described at the end, and `backfill:`, what the rows that predate the
  change receive. `add_attribute` and `add_relationship` (to-one) take it, and so do
  `update_attribute` and `update_relationship` (to-one) turning an optional member required
  with no type change, which fill only the rows holding nil. It is a one-time transition
  value rather than a declaration, so it never enters the model and never needs repeating in
  a later file - once applied, the column reads as though it had always been declared that
  way.

  A backfill is a constant, or an expression computed from each row:

      add_attribute :tier, :string, backfill: "standard"
      add_attribute :tier, :string, backfill: ^@default_tier
      add_attribute :city, :string, backfill: destination |> split(", ") |> at(0)
      add_attribute :title, :string, backfill: "Trip to " <> destination
      add_attribute :name, :string, backfill: coalesce(nickname, first_name <> " " <> last_name)
      add_attribute :tag_count, :integer, backfill: count(tags)
      add_attribute :main_tag, :string, backfill: tags |> most_common(name)
      add_attribute :currency, :string, backfill: trip.currency

  A bare name is a field of the row, and a dot chain reads through to-one relationships,
  giving nil when a reference is nil. Anything from the surrounding Elixir code is pinned
  with `^`, an attribute or a sigil included. The words are:

    * `a <> b` joins strings, giving nil when any of them is nil. In a `fn`, a body whose
      outermost part is `<>` is Elixir, which raises on nil, so write it as `query(a <> b)`
    * `split(text, separator)` splits as `String.split/2`, with a non-empty string separator,
      giving nil for nil, and is read through `at`, since a list can't be stored
    * `at(split(...), n)` picks a part, with `n` from 0 up to 1_000_000, giving nil past the end
    * `coalesce(a, b, ...)` gives the first value that isn't nil
    * `count(set)` counts the rows of a to-many relationship, giving 0 for none
    * `most_common(set, attribute)` gives the attribute's most frequent value among the
      set's rows, skipping nil, a tie going to the smallest in `sort` order, and nil when no
      row holds a value. It doesn't take a `:float` attribute: `0.0` and `-0.0` count as one
      value, so which of them it gives isn't defined

  A `fn` has one clause, and names the row's fields and relationships it reads as its arguments,
  each a bare name written once, with no pattern or guard. Its body is a query
  when its outermost part is one of these words other than `<>`, when it's only a field or a path,
  or when it's wrapped in `query(...)`, and then it runs as one `UPDATE`:

      add_attribute :city, :string, backfill: fn destination ->
        destination |> split(", ") |> at(0)
      end
      add_attribute :label, :string, backfill: fn title, city ->
        query(title <> " in " <> city)
      end
      add_attribute :stop_count, :integer, backfill: fn id ->
        Offgrid.Stop |> filter(trip_id == ^id) |> count()
      end
      add_attribute :currency, :string, backfill: fn id ->
        Offgrid.Stop |> filter(trip_id == ^id) |> most_common(currency)
      end

  Inside a query, a module attribute is pinned (`^@x`). When the outermost call is to a function the
  file imports or the module defines, the body is Elixir and the call is that function rather than
  a word of the same name. A word inside a query stays the word, whatever the file imports above
  the op. An import below the op that takes a word's name is refused, unless the body is wrapped in
  `query(...)`, which always marks a query, since a module can't define `query/1` beside a body
  using it.

  Any other body is Elixir, and runs row by row:

      add_attribute :slug, :string, backfill: fn title ->
        title |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")
      end

  A field holding nil is handled in the body, since the `fn` has no other clause:

      add_attribute :slug, :string, backfill: fn title ->
        case title do
          nil -> "untitled"
          title -> String.downcase(title)
        end
      end

  Its arguments are the row's own fields, and the body is pure: the standard library's value
  functions and the migration's own functions. A module attribute is plain `@x` there, read where
  the op is written. It can't call a query word, so an operator beside one, like
  `coalesce(a, b) <> "!"`, needs `query(...)` around the whole body.

  Where this departs from an entity's derived field: a query reaches the rows pointing at this one
  by `Type |> filter(<ref>_id == ^id)`, since a migration's history records no declared inverse,
  and it takes only the words above, with no `if` and no comparison outside that filter. In an
  entity, a function the module defines or imports wins over a query stage of the same name, as the
  body or in a stage's source, unless the body is wrapped in `query(...)`. A word in a stage's other
  arguments stays the word.

  A to-one relationship takes an entity of its target, or the id of one:

      add_relationship :owner, Offgrid.User, backfill: creator
      add_relationship :owner, Offgrid.User, backfill: trip.owner
      add_relationship :owner, Offgrid.User, backfill: creator_id
      add_relationship :owner, Offgrid.User, backfill: ^@admin_id
      add_relationship :owner, Offgrid.User, backfill: coalesce(creator_id, ^@admin_id)

  Here `creator` is a to-one relationship to `Offgrid.User`, and so is the `owner` of a trip. An
  entity is always the whole backfill, as a to-one or a path ending in one. The words take and give
  only ids, so it's `creator_id` inside `coalesce`. An id is a reference to a type only through a
  relationship to it, so a `:uuid` attribute holding one doesn't fit.

  An id no row of the target holds is refused, naming the id and the type. Adding a required
  to-one to a type that already exists needs a `backfill:` or `optional: true`, since a
  relationship takes no `default:`.

  A to-one also takes `create(...)`, which makes a row of the target from each row and points the
  row at it. It moves attributes into an entity type of their own:

      create_entity_type Offgrid.Address do
        add_attribute :street, :string
        add_attribute :city, :string, optional: true
      end

      update_entity_type Offgrid.Trip do
        add_relationship :address, Offgrid.Address, backfill: create(street: street, city: city)

        delete_attribute :street, old_clients_get: address.street
        delete_attribute :city, old_clients_get: address.city
      end

  Each key is an attribute or a to-one of the target. Each value is a constant or an expression read
  on the row being moved, in the words above. Two rows holding the same values get a row each.

  A to-one goes under its own name with an entity, or under `<name>_id` with an id:

      create(street: street, owner: creator)
      create(street: street, owner: trip.owner)
      create(street: street, owner_id: creator_id)
      create(street: street, owner_id: ^@admin_id)
      create(street: street, owner_id: coalesce(creator_id, ^@admin_id))

  The entity is a to-one or a path ending in one, and the id can be any expression giving one. Giving
  both `owner:` and `owner_id:` is refused.

    * `create` is the whole backfill, written bare. It can't be part of another value, sit in a
      `fn`, or take a `Type |> filter(...)` query, which needs a `fn`
    * it goes on a to-one `add_relationship`, or on an `update_relationship` turning a to-one
      required, where it makes rows only for the rows pointing at none
    * the target is another entity type, standing at the op. It can hold rows already
    * every required to-one of the target is given, and so is every required attribute without
      a `default:`. A declared default fills an attribute that isn't given, optional or not.
      Anything else not given is nil, so `k: nil` is refused
    * a given value that comes out nil stays nil. In a required member it refuses with the count
      of rows
    * a value breaking the target's rules is refused, and so are an id no row holds and
      a unique key that would repeat, among the rows made or with the target's own

  A required to-one makes a row for every row it fills. An optional one makes none where every given
  value is nil, and the reference stays nil there. Declared defaults don't count as given.
  Giving a value that's never nil makes a row every time, like the `id` in `trip_id: id` below.

  The rows made are new ones, as if server code with no logged-in user ran `DB.create!` for each.
  Each has its own id and serial, and its times are when the migration ran. None of it is copied from
  the row moved, other than when each value last changed, see below. They get no role grants, and no
  access rule is asked. The row that points at each keeps its `updated_at`, while its
  `server_updated_at` and its serial are new. So is the revision of a reference that was there before.
  One the op adds has the row's `created_at`, other than where every given value is nil and no row is
  made. There it has the newest of the values' times, counted as for any other backfill, see below.

  A tab open on the older code keeps working, with what `old_clients_get:` says in place of the
  attributes moved, as in the deletes of `street` and `city` above. A row it creates
  gets a row of the target too, made from the values it sends, where the rules above make one and the
  create rule of the target allows the user to make it.

  The log gets an entry for each row made and one for each row that points at it, holding what the
  file leaves. An entity type or a link the file drops again gets none, and a link it widens to a
  to-many is logged as its pairs. So is every other pair the rows made hold in a to-many the file
  leaves. A row whose link is dropped or widened keeps its `server_updated_at`, serial and revisions.

  An entity type stops counting as empty at the first `create` into it, even in the file that
  creates it and even when no row is there to move. A required attribute or to-one added to it
  below that op needs a value, or the file is refused.

  When the target stores the reference, so that Address has a `trip`, a temporary to-one makes the
  rows and the same file deletes it:

      create_entity_type Offgrid.Address do
        add_attribute :street, :string, optional: true
        add_attribute :city, :string, optional: true
        add_relationship :trip, Offgrid.Trip
      end

      update_entity_type Offgrid.Trip do
        add_relationship :tmp_address, Offgrid.Address,
          optional: true,
          backfill: create(street: street, city: city, trip_id: id)

        delete_relationship :tmp_address

        delete_attribute :street,
          old_clients_get: fn id ->
            Offgrid.Address |> filter(trip_id == ^id) |> most_common(street)
          end

        delete_attribute :city,
          old_clients_get: fn id ->
            Offgrid.Address |> filter(trip_id == ^id) |> most_common(city)
          end
      end

  Moving the attributes back reads them through the to-one, above the deletes:

      update_entity_type Offgrid.Trip do
        add_attribute :street, :string, backfill: address.street
        add_attribute :city, :string, optional: true, backfill: address.city

        delete_relationship :address
      end

      delete_entity_type Offgrid.Address

  A trip with no address gets nil there, which a required attribute refuses with the count of
  rows. `coalesce(address.street, "none")` gives it a value.

  When Address has the `trip`, they're read from the rows pointing at this one:

      update_entity_type Offgrid.Trip do
        add_attribute :street, :string,
          backfill: fn id ->
            Offgrid.Address |> filter(trip_id == ^id) |> most_common(street)
          end
      end

      delete_entity_type Offgrid.Address

  Here too a trip no address points at gets nil.

  Every backfill reads the rows as the ops above it left them, so deleting a field it reads
  goes below it. Types are strict: the expression's type must be the member's. A required
  member an expression leaves nil refuses with the count of rows, the filled values are
  checked against the member's rules, and a `default:` never fills what a backfill
  left nil. A fill leaves `updated_at` and `server_updated_at` alone, other than what a `create`
  writes.

  A filled value keeps the time its field last changed, which is the row's `created_at` when nothing
  changed it since. So of two edits of a field made before the migration the newer one wins, also when
  the older one arrives after it. A value made from several fields has the newest of their times. Only
  the row's own fields and references count, so `address.city` has the time of `address`, and a
  constant, `count(users)` or `updated_at` counts as unchanged since the row was created. That way the
  fill alone doesn't make the row look changed to a delete made before the migration and arriving after
  it. A backfill that's only a `most_common` over the rows pointing at this one has the newest of their
  times. A member that only has its nils filled keeps the time it had.

  In a row a `create` makes, the fields a path leads to count too, and a constant, a `count`, a
  `most_common` over a to-many and a value made from `updated_at` count as changed when the migration
  ran.

  A string default that fills rows as an attribute turns required, or fills a row a `create` makes,
  is refused when it's longer than a unique key holding it is sure to carry. This holds even where
  PostgreSQL could compress it to fit, and in files with no `create` too.

  A backfill must carry a value. `backfill: nil` is refused, because nil is the absence a
  backfill exists to fill. Adding a required attribute to a table that already holds rows
  needs one of these: a `backfill:`, a `default:` on the declaration (not for a unique
  attribute, which can't declare one), or making the attribute optional. Without any of them
  the apply refuses, naming the table and how many rows would have been left without a value.

  Tabs opened before a deploy still run the code of the older model. `old_clients_get:` is the value
  those old clients get where the model no longer has the one they know, worked out from the row as
  it is now:

      add_enum_value :status, :in_review, old_clients_get: :in_progress
      delete_attribute :title, old_clients_get: area <> ": " <> name
      delete_attribute :archived_at, old_clients_get: nil
      delete_relationship :owner, old_clients_get: creator
      delete_relationship :tags, old_clients_get: []
      update_attribute :rating, type: :integer, old_clients_get: "n/a"

      delete_entity_type Offgrid.Comment, old_clients_get: []

  It goes on `delete_attribute`, `delete_relationship`, `delete_entity_type`, `update_attribute`,
  `update_relationship` and `add_enum_value`, and on no op of an entity type the same file creates,
  which no old client has. It's never required, but after a delete without it those tabs ask the user
  to reload, so `mix holo.db.migrate` asks about the deletes it finds. Like a backfill it never
  enters the model, and it changes no row. Once the migration is applied, it can't be added.

  It's a constant or an expression in the words a backfill takes, a `fn` included, but not
  `create(...)`. A to-one takes an entity or an id, as in a backfill: `creator` or `creator_id`,
  `trip.owner` or `trip.owner_id`. Unlike a backfill it can be `nil`, written as the whole value:
  old clients see the member as empty, which only a member that was optional can be. `[]` is for a
  deleted to-many relationship or entity type: old clients see none. When an expression gives a row
  no value for a member that was required, old clients don't get that row.

  The value is of the type the member had before the op, and reads what the row has after it. So an
  attribute it needs is added above the delete, and the deleted member itself can't be read. It reads
  no `server_only` attribute, and none stands in for one, since no client is sent it. An added enum
  value takes no expression, only a value the enum has at that point, so one the file deletes is
  deleted below the add. On `update_attribute` and `update_relationship` it goes
  beside a change of an attribute's type, `optional: true` on a required member, or a to-one turned
  into a to-many of the same entity type.

  A key declared with `unique` is a member of its entity type like any other: `add_unique`
  and `delete_unique` take the key's fields in declared order. A key follows a rename of a
  field it names, and stands in the way of deleting one - the file deletes the key first.
  A key that leaves out the entities holding nil in some of its fields carries the condition
  its entity type declares, written the same way, with bare names:
  `add_unique [:workspace, :employee_number], when: employee_number != nil`. `delete_unique`
  names a key by its fields alone, and a changed condition is a `delete_unique` followed by an
  `add_unique`.
  """

  alias Hologram.Entity.Expression, as: EntityExpression
  alias Hologram.Migration.CallCheck
  alias Hologram.Migration.FieldAccess
  alias Hologram.Migration.FieldAccess.Definitions
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Value
  alias Hologram.Query.Expression
  alias Hologram.Runtime.Serializer

  # The migration draft's file name: the draft has no version until it is finalized.
  @draft_file_name "draft.ex"

  # A migration module's file name is its version - 17 digits of a UTC time, nothing else: the
  # year, month, day, hour, minute, second and millisecond.
  @file_name_regex ~r/^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{3})\.ex$/

  # The arguments of each member op that name a field, by position, and the ops whose first
  # argument is a list of field names.
  @field_name_positions %{
    add_attribute: [0],
    add_enum_value: [0],
    add_relationship: [0],
    delete_attribute: [0],
    delete_enum_value: [0],
    delete_relationship: [0],
    rename_attribute: [0, 1],
    rename_enum_value: [0],
    rename_relationship: [0, 1],
    reorder_enum_values: [0],
    update_attribute: [0],
    update_relationship: [0]
  }

  @field_list_ops [:add_unique, :delete_unique]

  @ops_attribute :__hologram_migration_ops__

  @snapshots_attribute :__hologram_migration_snapshots__

  @fn_backfills_attribute :__hologram_migration_fn_backfills__

  @op_imports_attribute :__hologram_migration_op_imports__

  @op_run_calls_attribute :__hologram_migration_op_run_calls__

  # The alias each op leaves in the module body, with the op's line (see validate_no_control_flow!/1).
  @scope_marks_attribute :__hologram_migration_scope_marks__

  # The refusals of ops naming a field by a bare name or holding an unquote, held until the module body
  # is done (see register/2).
  @refusals_attribute :__hologram_migration_refusals__

  # The module, name and arguments of each function an Elixir backfill fn runs as, so a backfill
  # can name no other function (see Value.validate_ops!/4). Hologram sets it once the module body
  # is done, and refuses a body that sets it or makes it accumulate.
  @backfill_functions_attribute :__hologram_migration_backfill_functions__

  @locals_without_parens [
    add_attribute: 2,
    add_attribute: 3,
    add_enum_value: 2,
    add_enum_value: 3,
    add_relationship: 2,
    add_relationship: 3,
    add_role: 1,
    add_role: 2,
    add_unique: 1,
    add_unique: 2,
    create_entity_type: 1,
    create_role: 1,
    create_role: 2,
    delete_attribute: 1,
    delete_attribute: 2,
    delete_entity_type: 1,
    delete_entity_type: 2,
    delete_enum_value: 2,
    delete_relationship: 1,
    delete_relationship: 2,
    delete_role: 1,
    delete_unique: 1,
    rename_attribute: 2,
    rename_entity_type: 2,
    rename_enum_value: 3,
    rename_relationship: 2,
    rename_role: 2,
    reorder_enum_values: 2,
    resolve!: 1,
    resolve!: 2,
    set_user_entity_type: 1,
    update_attribute: 2,
    update_relationship: 2,
    update_role: 2
  ]

  # Every op by name, the ones of an entity type block and the top-level ones. Two are written with
  # parentheses or a block, so the formatter's list lacks them.
  @op_names @locals_without_parens
            |> Keyword.keys()
            |> Enum.concat([:delete_role_grants, :update_entity_type])
            |> Enum.uniq()

  # The forms whose code may not run, or may run more than once. Of an operator's sides only the
  # right one is such code.
  @control_flow_forms [:&, :case, :cond, :fn, :for, :if, :receive, :try, :unless, :with]

  @control_flow_operators [:&&, :and, :or, :||]

  @doc """
  Returns the vocabulary's parens-free calls, as the formatter's locals_without_parens
  option takes them - the generator's default formatting uses it, and the framework
  exports the same list so a project importing Hologram's formatter config writes migration
  files parens-free too.
  """
  @spec locals_without_parens() :: keyword(pos_integer)
  def locals_without_parens, do: @locals_without_parens

  defmacro __using__(_opts) do
    if __CALLER__.module == nil do
      raise Hologram.CompileError,
        message:
          "use Hologram.Migration goes in a migration module - " <>
            "#{Path.relative_to_cwd(__CALLER__.file)}:#{__CALLER__.line}"
    end

    validate_location!(__CALLER__)

    # Registered here, at expansion time, rather than in the quote below: the whole module
    # body expands before any of it runs, so the op macros store their ops before a
    # registration in the quote would run.
    Module.register_attribute(__CALLER__.module, @ops_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @snapshots_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @fn_backfills_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @op_imports_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @op_run_calls_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @scope_marks_attribute, accumulate: true)
    Module.register_attribute(__CALLER__.module, @refusals_attribute, accumulate: true)
    Definitions.register_guards(__CALLER__.module)

    quote do
      import Hologram.Migration,
        only: [
          create_entity_type: 1,
          create_entity_type: 2,
          create_role: 1,
          create_role: 2,
          delete_entity_type: 1,
          delete_entity_type: 2,
          delete_role: 1,
          delete_role_grants: 0,
          rename_entity_type: 2,
          rename_role: 2,
          resolve!: 1,
          resolve!: 2,
          set_user_entity_type: 1,
          update_entity_type: 2,
          update_role: 2
        ]

      # Field access on a value compiles into a strict map read (see
      # Hologram.Migration.FieldAccess.Definitions).
      import Kernel,
        except: [
          def: 1,
          def: 2,
          defguard: 1,
          defguardp: 1,
          defmacro: 1,
          defmacro: 2,
          defmacrop: 1,
          defmacrop: 2,
          defp: 1,
          defp: 2
        ]

      import Hologram.Migration.FieldAccess.Definitions,
        only: [
          def: 1,
          def: 2,
          defguard: 1,
          defguardp: 1,
          defmacro: 1,
          defmacro: 2,
          defmacrop: 1,
          defmacrop: 2,
          defp: 1,
          defp: 2
        ]

      # The call check reads the module's debug info - kept for migration modules even where
      # the project compiles without it, as a test run does.
      @compile {:debug_info, true}

      @before_compile Hologram.Migration
      @after_compile Hologram.Migration
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    validate_no_control_flow!(env)
    validate_no_refusals!(env)
    validate_snapshots_taken!(env)
    validate_op_imports!(env)
    validate_no_op_macros!(env)
    validate_backfill_functions_unset!(env)

    {settled_ops, backfills} =
      env.module
      |> Module.get_attribute(@ops_attribute)
      |> Enum.reverse()
      |> settle_fn_backfills(env)

    {signatures, functions} =
      backfills
      |> Enum.reverse()
      |> Enum.unzip()

    Module.put_attribute(env.module, @backfill_functions_attribute, signatures)

    ops = FieldAccess.rewrite(settled_ops, env)

    version = file_version(env.file)
    path = Path.relative_to_cwd(env.file)
    source_code = read_source_code(env.file)

    quote do
      unquote_splicing(functions)

      @doc false
      def __hologram_migration__ do
        %{
          version: unquote(version),
          path: unquote(path),
          ops: List.flatten(unquote(ops)),
          source_code: unquote(source_code)
        }
      end
    end
  end

  # Runs once the module is compiled and callable, so a migration whose ops cannot be
  # evaluated, or that breaks a rule of the format, fails the build rather than the boot.
  # The calls are checked first: evaluating the ops runs the code they call.
  @doc false
  @spec __after_compile__(Macro.Env.t(), binary) :: :ok
  def __after_compile__(env, bytecode) do
    CallCheck.validate!(env, bytecode)

    migration = env.module.__hologram_migration__()

    backfill_functions = Module.get_attribute(env.module, @backfill_functions_attribute)

    Value.validate_ops!(migration.ops, migration.path, env.module, backfill_functions)
    validate_storable!(migration.ops, migration.path)
    Loader.verify_rename_order!(migration.ops, migration.path)
    Loader.validate_no_draft!([migration], build_env())
    Loader.validate_resolved!([migration], build_env())
  end

  @doc """
  Records that the given entity type came into existence.
  """
  defmacro create_entity_type(entity_type) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :create_entity_type, entity_type: unquote(entity_type), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records that the given entity type came into existence, followed by the member ops of
  the given do-block, each scoped to it.
  """
  defmacro create_entity_type(entity_type, do: block) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    create_op =
      quote do
        %{op: :create_entity_type, entity_type: unquote(entity_type), line: unquote(line)}
      end

    register([create_op | member_ops(block, entity_type, __CALLER__)], __CALLER__)
  end

  @doc """
  Records that the given global role module came into existence.

  A role of an entity type is added with `add_role` inside an entity type block.
  """
  defmacro create_role(role, opts \\ []) do
    validate_placement!(__CALLER__)
    line = __CALLER__.line
    statement = {:create_role, [], [role, opts]}

    op =
      hold_unquote_error(statement, nil, fn ->
        validate_global_role_args!([role], :create_role, __CALLER__)
        refuse_old_clients_get!(statement, __CALLER__)

        quote do
          %{op: :create_role, role: unquote(role), opts: unquote(opts), line: unquote(line)}
        end
      end)

    register(op, __CALLER__)
  end

  @doc """
  Records that the given entity type was deleted, its table dropped with its data.

  The grants held on the entity type are deleted too, of every role, both those on one entity and
  those on the whole entity type. Global grants stay.
  """
  defmacro delete_entity_type(entity_type) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :delete_entity_type, entity_type: unquote(entity_type), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records that the given entity type was deleted, as `delete_entity_type/1` does, with what old
  clients get of it: `old_clients_get: []`, none of its rows.
  """
  defmacro delete_entity_type(entity_type, opts) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      hold_unquote_error({:delete_entity_type, [], [entity_type, opts]}, nil, fn ->
        quote do
          %{
            op: :delete_entity_type,
            entity_type: unquote(entity_type),
            opts: unquote(lower_delete_options(:delete_entity_type, opts, __CALLER__)),
            line: unquote(line)
          }
        end
      end)

    register(op, __CALLER__)
  end

  @doc """
  Records that the given global role module was deleted, every grant of it deleted too.

  A role of an entity type is deleted with `delete_role` inside an entity type block, which
  deletes the grants of the role held on that entity type. Grants of a role another entity type
  declares under the same name stay.
  """
  defmacro delete_role(role) do
    validate_placement!(__CALLER__)
    validate_global_role_args!([role], :delete_role, __CALLER__)
    line = __CALLER__.line

    op =
      quote do
        %{op: :delete_role, role: unquote(role), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records the op deleting every grant in the role grant store.

  Required in a migration that changes the user entity type to another one or removes it:
  grants reference that type's rows, so they cannot follow the change. The deletion runs in
  the same transaction as the change it accompanies.
  """
  defmacro delete_role_grants do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :delete_role_grants, line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records that the first given entity type was renamed to the second, its table and every
  derived physical name following, existing data preserved.
  """
  defmacro rename_entity_type(old, new) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :rename_entity_type, from: unquote(old), to: unquote(new), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records that the first given global role module was renamed to the second, existing
  grants following the label.
  """
  defmacro rename_role(old, new) do
    validate_placement!(__CALLER__)
    line = __CALLER__.line

    op =
      hold_unquote_error({:rename_role, [], [old, new]}, nil, fn ->
        validate_global_role_args!([old, new], :rename_role, __CALLER__)

        quote do
          %{op: :rename_role, from: unquote(old), to: unquote(new), line: unquote(line)}
        end
      end)

    register(op, __CALLER__)
  end

  @doc """
  Records the placeholder op demanding human resolution of the given kind of detected
  change, with the detected facts as its payload.

  A migration file containing a resolve! op is unresolved - verification, the check task,
  and the applier all refuse it until the line is replaced by the ops that express
  what happened.
  """
  defmacro resolve!(kind, payload \\ []) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :resolve!, kind: unquote(kind), payload: unquote(payload), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records that the given entity type became the user entity type - the one the role grant
  store references and the policy layer resolves the acting user against. `nil` records that
  the app has none anymore.
  """
  defmacro set_user_entity_type(entity_type) do
    validate_placement!(__CALLER__)

    line = __CALLER__.line

    op =
      quote do
        %{op: :set_user_entity_type, entity_type: unquote(entity_type), line: unquote(line)}
      end

    register(op, __CALLER__)
  end

  @doc """
  Records the member ops of the given do-block, each op recording a change scoped to
  the given existing entity type.

  Member ops are legal only inside entity type blocks - the block injects its entity type
  into each of them.
  """
  defmacro update_entity_type(entity_type, do: block) do
    validate_placement!(__CALLER__)

    block
    |> member_ops(entity_type, __CALLER__)
    |> register(__CALLER__)
  end

  @doc """
  Records that the given global role module's options changed, the changes as deltas.

  Roles of an entity type change inside entity type blocks - this flat form takes a role module.
  """
  defmacro update_role(role, changes) do
    validate_placement!(__CALLER__)
    line = __CALLER__.line
    statement = {:update_role, [], [role, changes]}

    op =
      hold_unquote_error(statement, nil, fn ->
        validate_global_role_args!([role], :update_role, __CALLER__)
        refuse_old_clients_get!(statement, __CALLER__)

        quote do
          %{op: :update_role, role: unquote(role), changes: unquote(changes), line: unquote(line)}
        end
      end)

    register(op, __CALLER__)
  end

  defp block_statements(nil), do: []

  defp block_statements({:__block__, _meta, statements}), do: statements

  defp block_statements(single_statement), do: [single_statement]

  # An op can't read the module body's variables, so a bare name where it takes a field name is
  # always the field's atom written without its colon - refused with the atom, rather than left to
  # Elixir's undefined variable error. Located at the bare name. Returns the refusal of the first
  # one, or nil when there's none.
  defp bare_name_refusal({op, _meta, args}, caller) when is_list(args) do
    names =
      cond do
        op in @field_list_ops and match?([fields | _opts] when is_list(fields), args) ->
          hd(args)

        Map.has_key?(@field_name_positions, op) ->
          @field_name_positions
          |> Map.fetch!(op)
          |> Enum.flat_map(&Enum.slice(args, &1, 1))

        true ->
          []
      end

    Enum.find_value(names, fn
      {name, meta, context} when is_atom(name) and is_atom(context) ->
        if not special_form_name?(name) do
          %Hologram.CompileError{
            message: "#{op} names a field with an atom, got: #{name} - write #{inspect(name)}",
            file: caller.file,
            line: statement_line(meta, caller)
          }
        end

      _name ->
        nil
    end)
  end

  defp bare_name_refusal(_statement, _caller), do: nil

  # The environment the build is for. Mix knows it during compilation; HOLOGRAM_ENV may name
  # a different one, so it is the fallback only, and an exported HOLOGRAM_ENV=dev cannot let
  # a MIX_ENV=prod build through.
  defp build_env do
    if Code.ensure_loaded?(Mix) and Process.whereis(Mix.State) do
      # credo:disable-for-next-line Credo.Check.Warning.MixEnv
      Mix.env()
    else
      Hologram.env()
    end
  end

  # The lines of the ops in the given code that sit in control flow, which the code itself may be in.
  # An op isn't searched for more, so one with a block is listed by its own line only.
  defp control_flow_op_lines({name, meta, args}, in_control_flow, caller)
       when name in @op_names and is_list(args) do
    if in_control_flow, do: [statement_line(meta, caller)], else: []
  end

  # A captured op is named without arguments.
  defp control_flow_op_lines(
         {:&, _meta, [{:/, _slash_meta, [{name, meta, context}, _arity]}]},
         _in_control_flow,
         caller
       )
       when name in @op_names and is_atom(context) do
    [statement_line(meta, caller)]
  end

  defp control_flow_op_lines({form, _meta, [left, right]}, in_control_flow, caller)
       when form in @control_flow_operators do
    control_flow_op_lines(left, in_control_flow, caller) ++
      control_flow_op_lines(right, true, caller)
  end

  defp control_flow_op_lines({form, _meta, args}, in_control_flow, caller) do
    control_flow_op_lines(form, in_control_flow, caller) ++
      control_flow_op_lines(args, in_control_flow or form in @control_flow_forms, caller)
  end

  defp control_flow_op_lines({left, right}, in_control_flow, caller) do
    control_flow_op_lines([left, right], in_control_flow, caller)
  end

  defp control_flow_op_lines(list, in_control_flow, caller) when is_list(list) do
    Enum.flat_map(list, &control_flow_op_lines(&1, in_control_flow, caller))
  end

  defp control_flow_op_lines(_other, _in_control_flow, _caller), do: []

  # The side of a fn that didn't run read its attributes into snapshots nothing reads, which the
  # compiler would warn about.
  defp drop_snapshots(quoted, module) do
    snapshots =
      module
      |> Module.get_attribute(@snapshots_attribute)
      |> MapSet.new(fn {snapshot, _name, _line} -> snapshot end)

    Macro.prewalk(quoted, fn
      {:@, _meta, [{name, _name_meta, nil}]} = node ->
        if MapSet.member?(snapshots, name), do: Module.delete_attribute(module, name)

        node

      node ->
        node
    end)
  end

  # Aliases are expanded where the op is written: the op's code is placed in a function
  # defined at the end of the module, where an alias the module defines later would
  # otherwise change what an earlier op names. The expansion runs as though inside that
  # function, so naming an entity type is a runtime reference, as it would be written there,
  # rather than a compile-time dependency that recompiles the migration whenever the entity
  # module changes. A quote's code is data, so an alias in it stays as written, and carries what
  # it names where the op is written, as a quote there would mark it (see
  # Value.map_reduce_quote/5).
  defp expand_aliases(quoted, caller) do
    expand_code_aliases(quoted, %{caller | function: {:__hologram_migration__, 0}}, true)
  end

  # One headed by an attribute is left to the compiler: the head reads a snapshot that isn't set
  # while the op expands.
  defp expand_code_aliases(
         {:__aliases__, _meta, [{:@, _attribute_meta, _args} | _rest]} = ast,
         _env,
         _splicing
       ),
       do: ast

  # Every alias in the op names what it names where the op is written, so one the op's own code
  # declares would apply too late, where Elixir runs the code.
  defp expand_code_aliases({form, _meta, args} = node, env, splicing)
       when form in [:alias, :require] and is_list(args) do
    refuse_alias_declaration!(node, env)

    expand_call_aliases(node, env, splicing)
  end

  defp expand_code_aliases({:__aliases__, _meta, _segments} = alias_ast, env, _splicing) do
    Macro.expand(alias_ast, env)
  end

  defp expand_code_aliases({form, _meta, _args} = node, env, splicing)
       when form in [:quote, :|>] or is_tuple(form) do
    expand_code = fn code, nil, runs, code_splicing ->
      {expand_quote_code(code, env, runs, code_splicing), nil}
    end

    # A pipe on a pipe's right side is the stages after its left side, which can quote it.
    with ^node <- Value.regroup_pipe(node, env),
         :error <- Value.map_reduce_quote(node, env, splicing, nil, expand_code) do
      expand_call_aliases(node, env, splicing)
    else
      {:ok, node, nil} -> mark_aliases(node, env)
      regrouped -> expand_code_aliases(regrouped, env, splicing)
    end
  end

  defp expand_code_aliases({_form, _meta, _args} = node, env, splicing) do
    expand_call_aliases(node, env, splicing)
  end

  defp expand_code_aliases({left, right}, env, splicing) do
    {expand_code_aliases(left, env, splicing), expand_code_aliases(right, env, splicing)}
  end

  defp expand_code_aliases(list, env, splicing) when is_list(list) do
    Enum.map(list, &expand_code_aliases(&1, env, splicing))
  end

  defp expand_code_aliases(other, _env, _splicing), do: other

  defp expand_call_aliases({form, meta, args}, env, splicing) do
    {expand_code_aliases(form, env, splicing), meta, expand_code_aliases(args, env, splicing)}
  end

  # Code only the compiler can tell runs gets its aliases marked, which holds whether it's code
  # or data, and an alias it declares refused, since it may run.
  defp expand_quote_code(code, env, true, splicing), do: expand_code_aliases(code, env, splicing)

  defp expand_quote_code(code, env, :unknown, _splicing) do
    Macro.prewalk(code, &refuse_alias_declaration!(&1, env))

    mark_aliases(code, env)
  end

  # A require's options that aren't written out may hold as:.
  defp refuse_alias_declaration!({form, _meta, args} = node, env)
       when form in [:alias, :require] and is_list(args) do
    declares? =
      case {form, args} do
        {:alias, _args} -> true
        {:require, [_module, opts]} -> not Keyword.keyword?(opts) or Keyword.has_key?(opts, :as)
        {:require, _args} -> false
      end

    if declares? do
      Expression.compile_error!(
        "an op can't declare an alias inside its code - put the #{form} at the top of the module",
        node,
        env
      )
    end

    node
  end

  defp refuse_alias_declaration!(node, _env), do: node

  # Marks each alias in the given code with what it names in the given environment, as a quote
  # marks the aliases it holds: false when no alias of the environment applies. One marked
  # already, like by a quote of a macro writing the op, keeps its mark.
  defp mark_aliases(code, env) do
    Macro.prewalk(code, fn
      {:__aliases__, meta, [head | _rest] = segments} = alias_ast
      when is_atom(head) and head != Elixir ->
        mark =
          cond do
            Keyword.has_key?(meta, :alias) -> meta[:alias]
            Macro.Env.fetch_alias(env, head) == :error -> false
            true -> Macro.expand(alias_ast, env)
          end

        {:__aliases__, Keyword.put(meta, :alias, mark), segments}

      node ->
        node
    end)
  end

  # One function per fn, so its clause never lands apart from itself. The name is built from a
  # per-module counter, bounded by the source.
  # sobelow_skip ["DOS.BinToAtom"]
  defp hoist_fn_backfill(reading, index, body, env, functions) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    name = :"__#{reading.option}_#{index}__"

    if Module.defines?(env.module, {name, length(reading.args)}) do
      raise Hologram.CompileError,
        message:
          "#{name}/#{length(reading.args)} is the name " <>
            "#{Value.subject(reading.option)} fn runs under - rename the function",
        file: env.file,
        line: reading.env.line
    end

    definition = FieldAccess.define(:def, env, {name, [], reading.arg_asts}, do: body)

    function =
      quote do
        @doc false
        unquote(definition)
      end

    signature = {env.module, name, reading.args}

    {Value.function_value(reading, env.module, name), [{signature, function} | functions]}
  end

  # Reads an op with the given function. An error raised for a statement holding an unquote becomes the
  # op's refusal, as the unquote may be of a comprehension's variable (see register/2). Any other error
  # is the op's own, and is raised right away.
  defp hold_unquote_error(statement, entity_type, read_op) do
    read_op.()
  rescue
    error in Hologram.CompileError ->
      if unquotes?(statement) do
        {:__hologram_refusal__, [], [entity_type, error]}
      else
        reraise error, __STACKTRACE__
      end
  end

  defp imports_at(code, caller) do
    code
    |> Value.local_calls(caller)
    |> Map.new(&{&1, Macro.Env.lookup_import(caller, &1)})
  end

  defp lower_delete_options(op, opts, caller) do
    if is_list(opts), do: Value.validate_delete_options!(op, opts, caller.file, caller.line)

    lower_options(opts, [:old_clients_get], caller)
  end

  # Options written as a list in place. Ones from a variable or a call are evaluated with the
  # op, and validate_ops!/4 checks a computed value they hold.
  defp lower_options(opts, lowered, caller) when is_list(opts) do
    Enum.map(opts, fn
      {option, value} = pair ->
        if option in lowered, do: {option, lower_value(value, option, caller)}, else: pair

      other ->
        other
    end)
  end

  defp lower_options(opts, _lowered, _caller), do: opts

  defp lower_value({:fn, _meta, _clauses} = value, option, caller) do
    read_value_fn(value, option, caller)
  end

  defp lower_value(value, option, caller), do: Value.lower(value, caller, option)

  # Role ops with module args are global - pattern-specific, so these must precede the
  # generic role clauses below (a module arg would otherwise build an op on a role of the
  # entity type).
  defp member_op(
         {:add_role, meta, [{:__aliases__, _alias_meta, _segments} | _rest]},
         _entity_type,
         caller
       ) do
    raise Hologram.CompileError,
      message:
        "add_role with a role module is not an op - a global role is created with " <>
          "create_role, outside the entity type block (line #{statement_line(meta, caller)})"
  end

  defp member_op(
         {name, meta, [{:__aliases__, _alias_meta, _segments} | _rest]},
         _entity_type,
         caller
       )
       when name in [:create_role, :delete_role, :rename_role, :update_role] do
    raise Hologram.CompileError,
      message:
        "#{name} with a role module is a flat top-level statement - " <>
          "move it out of the entity type block (line #{statement_line(meta, caller)})"
  end

  defp member_op({:add_attribute, meta, [name, type]}, entity_type, caller) do
    member_op({:add_attribute, meta, [name, type, []]}, entity_type, caller)
  end

  defp member_op({:add_attribute, meta, [name, type, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :add_attribute,
        entity_type: unquote(entity_type),
        name: unquote(name),
        type: unquote(type),
        opts: unquote(lower_options(opts, [:backfill], %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:add_enum_value, meta, [attribute, value]}, entity_type, caller) do
    member_op({:add_enum_value, meta, [attribute, value, []]}, entity_type, caller)
  end

  defp member_op({:add_enum_value, meta, [attribute, value, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :add_enum_value,
        entity_type: unquote(entity_type),
        attribute: unquote(attribute),
        value: unquote(value),
        opts: unquote(lower_options(opts, [:old_clients_get], %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:add_relationship, meta, [name, type]}, entity_type, caller) do
    member_op({:add_relationship, meta, [name, type, []]}, entity_type, caller)
  end

  defp member_op({:add_relationship, meta, [name, type, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :add_relationship,
        entity_type: unquote(entity_type),
        name: unquote(name),
        type: unquote(type),
        opts: unquote(lower_options(opts, [:backfill], %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:add_role, meta, [name]}, entity_type, caller) do
    member_op({:add_role, meta, [name, []]}, entity_type, caller)
  end

  defp member_op({:add_role, meta, [name, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :add_role,
        entity_type: unquote(entity_type),
        name: unquote(name),
        opts: unquote(opts),
        line: unquote(line)
      }
    end
  end

  defp member_op({:add_unique, meta, [fields]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :add_unique,
        entity_type: unquote(entity_type),
        fields: unquote(fields),
        opts: [],
        line: unquote(line)
      }
    end
  end

  # The condition is lowered as written, with the bare names an entity type's key takes, and
  # nothing of it evaluated.
  defp member_op({:add_unique, meta, [fields, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)
    lowered = EntityExpression.unique_opts(opts, fields, :add_unique, %{caller | line: line})

    quote do
      %{
        op: :add_unique,
        entity_type: unquote(entity_type),
        fields: unquote(fields),
        opts: unquote(lowered),
        line: unquote(line)
      }
    end
  end

  defp member_op({:create_role, meta, [name | _rest]}, _entity_type, caller) when is_atom(name) do
    raise_create_role_name!(name, statement_line(meta, caller))
  end

  defp member_op({:delete_attribute, meta, [name]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_attribute,
        entity_type: unquote(entity_type),
        name: unquote(name),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_attribute, meta, [name, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_attribute,
        entity_type: unquote(entity_type),
        name: unquote(name),
        opts: unquote(lower_delete_options(:delete_attribute, opts, %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_enum_value, meta, [attribute, value]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_enum_value,
        entity_type: unquote(entity_type),
        attribute: unquote(attribute),
        value: unquote(value),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_relationship, meta, [name]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_relationship,
        entity_type: unquote(entity_type),
        name: unquote(name),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_relationship, meta, [name, opts]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_relationship,
        entity_type: unquote(entity_type),
        name: unquote(name),
        opts: unquote(lower_delete_options(:delete_relationship, opts, %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_role, meta, [name]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_role,
        entity_type: unquote(entity_type),
        name: unquote(name),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_unique, meta, [fields]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :delete_unique,
        entity_type: unquote(entity_type),
        fields: unquote(fields),
        line: unquote(line)
      }
    end
  end

  defp member_op({:delete_unique, meta, [_fields, opts]}, _entity_type, caller) do
    Expression.compile_error!(
      "delete_unique takes no options - it names a key by its fields alone, and the key's condition goes with it, like delete_unique [:workspace, :number], got: #{Macro.to_string(opts)}",
      opts,
      %{caller | line: statement_line(meta, caller)}
    )
  end

  defp member_op({:rename_attribute, meta, [old, new]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :rename_attribute,
        entity_type: unquote(entity_type),
        from: unquote(old),
        to: unquote(new),
        line: unquote(line)
      }
    end
  end

  defp member_op({:rename_enum_value, meta, [attribute, old, new]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :rename_enum_value,
        entity_type: unquote(entity_type),
        attribute: unquote(attribute),
        from: unquote(old),
        to: unquote(new),
        line: unquote(line)
      }
    end
  end

  defp member_op({:rename_relationship, meta, [old, new]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :rename_relationship,
        entity_type: unquote(entity_type),
        from: unquote(old),
        to: unquote(new),
        line: unquote(line)
      }
    end
  end

  defp member_op({:rename_role, meta, [old, new]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :rename_role,
        entity_type: unquote(entity_type),
        from: unquote(old),
        to: unquote(new),
        line: unquote(line)
      }
    end
  end

  defp member_op({:reorder_enum_values, meta, [attribute, values]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :reorder_enum_values,
        entity_type: unquote(entity_type),
        attribute: unquote(attribute),
        values: unquote(values),
        line: unquote(line)
      }
    end
  end

  defp member_op({:resolve!, meta, [kind]}, entity_type, caller) do
    member_op({:resolve!, meta, [kind, []]}, entity_type, caller)
  end

  defp member_op({:resolve!, meta, [kind, payload]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :resolve!,
        entity_type: unquote(entity_type),
        kind: unquote(kind),
        payload: unquote(payload),
        line: unquote(line)
      }
    end
  end

  defp member_op({:update_attribute, meta, [name, changes]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :update_attribute,
        entity_type: unquote(entity_type),
        name: unquote(name),
        changes:
          unquote(lower_options(changes, [:backfill, :old_clients_get], %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:update_relationship, meta, [name, changes]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :update_relationship,
        entity_type: unquote(entity_type),
        name: unquote(name),
        changes:
          unquote(lower_options(changes, [:backfill, :old_clients_get], %{caller | line: line})),
        line: unquote(line)
      }
    end
  end

  defp member_op({:update_role, meta, [name, changes]}, entity_type, caller) do
    line = statement_line(meta, caller)

    quote do
      %{
        op: :update_role,
        entity_type: unquote(entity_type),
        name: unquote(name),
        changes: unquote(changes),
        line: unquote(line)
      }
    end
  end

  defp member_op({name, meta, args} = statement, _entity_type, caller)
       when is_atom(name) and is_list(args) do
    refuse_ops_in_control_flow!(statement, caller)

    raise Hologram.CompileError,
      message:
        "unknown migration op #{name}/#{length(args)} at line #{statement_line(meta, caller)} - " <>
          "see Hologram.Migration for the vocabulary"
  end

  defp member_op(statement, _entity_type, caller) do
    refuse_ops_in_control_flow!(statement, caller)

    raise Hologram.CompileError,
      message:
        "invalid statement in a migration entity type block starting at line #{caller.line} - " <>
          "entity type blocks contain only member ops"
  end

  # The options an op doesn't lower reach the compiler as written, which would tell of an undefined
  # variable rather than of the option. Ones from a call are judged evaluated (see
  # Value.validate_ops!/4). A key's options are judged by its own op, which names what a key takes.
  defp refuse_old_clients_get!({op, _meta, [_fields, _opts]} = statement, _caller)
       when op in @field_list_ops do
    statement
  end

  defp refuse_old_clients_get!({op, meta, [_first | _rest] = args} = statement, caller)
       when is_atom(op) do
    opts = List.last(args)

    if is_list(opts) and List.keymember?(opts, :old_clients_get, 0) do
      Value.validate_old_clients_get_op!(op, caller.file, statement_line(meta, caller))
    end

    statement
  end

  defp refuse_old_clients_get!(statement, _caller), do: statement

  # A statement of an entity type block that is no op may hold ops in control flow, as an if or a
  # comprehension does. Any other statement is left to its own error, like one holding an op in
  # parentheses, or one named as an op but not taken in the block.
  defp refuse_ops_in_control_flow!(statement, caller) do
    lines = control_flow_op_lines(statement, false, caller)

    if lines != [], do: raise_control_flow!(lines, caller.file)
  end

  defp special_form_name?(name) do
    name_string = Atom.to_string(name)
    String.starts_with?(name_string, "__") and String.ends_with?(name_string, "__")
  end

  defp member_ops(block, entity_type, caller) do
    block
    |> block_statements()
    |> read_statements(entity_type, caller)
  end

  defp module_body?(caller) do
    caller.module != nil and caller.function == nil
  end

  defp raise_control_flow!(lines, file) do
    relative_file = Path.relative_to_cwd(file)

    locations =
      lines
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map_join("\n", &"  #{relative_file}:#{&1}")

    raise Hologram.CompileError,
      message:
        "migration ops inside an if, a case, a comprehension or other control flow would run " <>
          "whatever it says - write them at the top level of the migration, or right inside the " <>
          "block of an entity type op like update_entity_type:\n" <> locations
  end

  defp raise_create_role_name!(name, line) do
    raise Hologram.CompileError,
      message:
        "create_role #{inspect(name)} names a role of an entity type - it is added with " <>
          "add_role in a create_entity_type or update_entity_type block (line #{line})"
  end

  # Whether a fn is a query can hang on a function defined below the op, which only
  # __before_compile__ can see, so the op holds a placeholder until then. The query reading and the
  # body ride in it, so their attributes and aliases are read where the op is written, like any
  # op's, even though an Elixir body is emitted at the end of the module.
  defp read_value_fn(ast, option, caller) do
    reading = Value.read_fn(ast, caller, option)
    index = length(Module.get_attribute(caller.module, @fn_backfills_attribute))

    Module.put_attribute(caller.module, @fn_backfills_attribute, {index, reading})

    {:__hologram_fn_backfill__, [], [index, Value.fn_value(reading), reading.body]}
  end

  # Reads the statements of an entity type block into ops, up to the first one refused while it's read,
  # which leaves its refusal in its place for register/2. The ones after it aren't read, as an error of
  # theirs would be raised before the refusal. Within one statement the errors come in the order of the
  # checks, not the order written: a bare name is refused before an unquote written ahead of it.
  defp read_statements([], _entity_type, _caller), do: []

  defp read_statements([statement | rest], entity_type, caller) do
    case read_statement(statement, entity_type, caller) do
      {:__hologram_refusal__, _meta, _args} = refusal -> [refusal]
      op -> [op | read_statements(rest, entity_type, caller)]
    end
  end

  defp read_statement(statement, entity_type, caller) do
    if refusal = bare_name_refusal(statement, caller) do
      {:__hologram_refusal__, [], [entity_type, refusal]}
    else
      hold_unquote_error(statement, entity_type, fn ->
        statement
        |> refuse_old_clients_get!(caller)
        |> member_op(entity_type, caller)
      end)
    end
  end

  # The text of the migration's file, which the database keeps once the migration is applied. A
  # compile of code that is in no file has none. A NUL, which Elixir takes in a literal, PostgreSQL
  # refuses in text, so the deploy would fail on it.
  defp read_source_code(file) do
    with {:ok, text} <- File.read(file),
         true <- String.valid?(text) and not String.contains?(text, <<0>>) do
      text
    else
      _unreadable -> nil
    end
  end

  # Whether the given digits of a file name, split into the parts of a date and time, name one
  # that exists.
  defp real_time?(digits) do
    [year, month, day, hour, minute, second, millisecond] = Enum.map(digits, &String.to_integer/1)
    microsecond = {millisecond * 1000, 3}

    match?(
      {:ok, _time},
      NaiveDateTime.new(year, month, day, hour, minute, second, microsecond)
    )
  end

  # Stores the op and what the checks at the end of the module body need of it, and returns the
  # assignments of the snapshots it reads, last one first.
  defp record_op(quoted, caller) do
    {quoted, snapshots} = snapshot_attribute_reads(quoted, caller, true, [])

    Module.put_attribute(caller.module, @ops_attribute, expand_aliases(quoted, caller))

    code = without_fn_bodies(quoted)

    Module.put_attribute(
      caller.module,
      @op_imports_attribute,
      {imports_at(code, caller), caller.line}
    )

    Module.put_attribute(
      caller.module,
      @op_run_calls_attribute,
      {Value.may_run_calls(code, caller), caller.line}
    )

    snapshots
  end

  # An op is stored in the migration module's body, and the module's __hologram_migration__/0
  # returns the stored ops (see validate_placement!/1). What the op leaves in the body are the
  # snapshots of the attributes it reads (see snapshot_attribute_reads/4) and its scope mark (see
  # scope_mark/1), with nil last, as the op has no value. An op refused for a bare field name
  # or while it holds an unquote isn't stored, only its first refusal is, to be raised once the module
  # body is done: in a comprehension whose variable the op names or unquotes, the comprehension is what
  # to fix, and whether the op is in one is known only then.
  defp register(quoted, caller) do
    snapshots =
      try do
        record_op(quoted, caller)
      catch
        {:refused_op, refusal} ->
          Module.put_attribute(caller.module, @refusals_attribute, refusal)

          []
      end

    {:__block__, [], Enum.reverse(snapshots, [scope_mark(caller), nil])}
  end

  # An op isn't told what surrounds it, but an alias reaches only the code of the scope it's declared
  # in, so each op declares one of its own, which tells at the end of the body where the op sits (see
  # validate_no_control_flow!/1). The name is built from a per-module counter, bounded by the source.
  # sobelow_skip ["DOS.BinToAtom"]
  defp scope_mark(caller) do
    index =
      caller.module
      |> Module.get_attribute(@scope_marks_attribute)
      |> length()

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    mark = :"HologramMigrationOp#{index}"

    Module.put_attribute(caller.module, @scope_marks_attribute, {mark, caller.line})

    {:alias, [], [__MODULE__, [as: {:__aliases__, [], [mark]}, warn: false]]}
  end

  # Returns the ops with each fn settled, and the functions the Elixir ones run as, each with
  # the module, name and arguments a backfill names it by.
  defp settle_fn_backfills(ops, env) do
    readings =
      env.module
      |> Module.get_attribute(@fn_backfills_attribute)
      |> Map.new()

    Macro.prewalk(ops, [], fn
      {:__hologram_fn_backfill__, _meta, [index, value, body]}, functions ->
        reading = Map.fetch!(readings, index)

        case Value.choose_fn!(reading, env) do
          :query ->
            drop_snapshots(body, env.module)

            {value, functions}

          :elixir ->
            drop_snapshots(value, env.module)

            hoist_fn_backfill(reading, index, body, env, functions)
        end

      node, functions ->
        {node, functions}
    end)
  end

  # An attribute an op reads is read where the op is written: the op's code is placed in a
  # function defined at the end of the module, where @name would read the value the body
  # assigned last. Each read becomes a read of a snapshot attribute of its own, set at the
  # op's line by an assignment the op leaves in the body. Snapshots are numbered per module,
  # so a recompile names them alike, and carry the attribute's name, which an error about
  # the value then shows. A quote's code is data, so only what it runs is snapshot, and the
  # splicing says whether the function splices in an unquote there (see
  # Value.map_reduce_quote/5), which is refused (see throw_spliced_unquote/3).
  defp snapshot_attribute_reads(ast, caller, splicing, snapshots)

  # A block's entity type is written before the statement refused, so an unquote in it is refused first.
  defp snapshot_attribute_reads(
         {:__hologram_refusal__, _meta, [entity_type, refusal]},
         caller,
         splicing,
         snapshots
       ) do
    snapshot_attribute_reads(entity_type, caller, splicing, snapshots)

    throw({:refused_op, refusal})
  end

  defp snapshot_attribute_reads({form, meta, [_value]}, caller, splicing, _snapshots)
       when form in [:unquote, :unquote_splicing] and splicing != false do
    throw_spliced_unquote(form, meta, caller)
  end

  defp snapshot_attribute_reads(
         {{:., _dot_meta, [_receiver, :unquote]}, meta, [_value]},
         caller,
         splicing,
         _snapshots
       )
       when splicing != false do
    throw_spliced_unquote(:unquote, meta, caller)
  end

  defp snapshot_attribute_reads({form, _meta, _args} = node, caller, splicing, snapshots)
       when form in [:quote, :|>] or is_tuple(form) do
    snapshot_code = &snapshot_quote_code(&1, caller, &2, &3, &4)

    # A pipe on a pipe's right side is the stages after its left side, which can quote it.
    with ^node <- Value.regroup_pipe(node, caller),
         :error <- Value.map_reduce_quote(node, caller, splicing, snapshots, snapshot_code) do
      snapshot_call_attribute_reads(node, caller, splicing, snapshots)
    else
      {:ok, node, all_snapshots} -> {node, all_snapshots}
      regrouped -> snapshot_attribute_reads(regrouped, caller, splicing, snapshots)
    end
  end

  # The atom is built at compile time from an attribute name the migration's source spells and a
  # per-module counter - bounded by the source, never by anything a request carries.
  # sobelow_skip ["DOS.BinToAtom"]
  defp snapshot_attribute_reads(
         {:@, meta, [{name, _name_meta, context}]} = read,
         caller,
         _splicing,
         snapshots
       )
       when is_atom(name) and (is_atom(context) or context == []) do
    taken = Module.get_attribute(caller.module, @snapshots_attribute)

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    snapshot = :"__hologram_migration_#{name}_#{length(taken)}__"

    Module.put_attribute(caller.module, @snapshots_attribute, {snapshot, name, meta[:line]})

    assignment = {:@, meta, [{snapshot, meta, [read]}]}

    {{:@, meta, [{snapshot, meta, nil}]}, [assignment | snapshots]}
  end

  defp snapshot_attribute_reads({_form, _meta, _args} = node, caller, splicing, snapshots) do
    snapshot_call_attribute_reads(node, caller, splicing, snapshots)
  end

  defp snapshot_attribute_reads({left, right}, caller, splicing, snapshots) do
    {[left, right], all_snapshots} =
      snapshot_attribute_reads([left, right], caller, splicing, snapshots)

    {{left, right}, all_snapshots}
  end

  defp snapshot_attribute_reads(list, caller, splicing, snapshots) when is_list(list) do
    Enum.map_reduce(list, snapshots, &snapshot_attribute_reads(&1, caller, splicing, &2))
  end

  defp snapshot_attribute_reads(other, _caller, _splicing, snapshots), do: {other, snapshots}

  defp snapshot_call_attribute_reads({form, meta, args}, caller, splicing, snapshots) do
    {[form, args], all_snapshots} =
      snapshot_attribute_reads([form, args], caller, splicing, snapshots)

    {{form, meta, args}, all_snapshots}
  end

  # Whether a quote unquotes its body can be up to options only the compiler reads, and then an
  # attribute the body unquotes may or may not be read, so it's refused.
  defp snapshot_quote_code(code, caller, snapshots, true, splicing) do
    snapshot_attribute_reads(code, caller, splicing, snapshots)
  end

  defp snapshot_quote_code(code, caller, snapshots, :unknown, splicing) do
    case snapshot_attribute_reads(code, caller, splicing, []) do
      {_code, []} ->
        {code, snapshots}

      {_code, unknown} ->
        {:@, meta,
         [{_snapshot, _snapshot_meta, [{:@, _read_meta, [{name, _name_meta, _context}]}]}]} =
          List.last(unknown)

        raise Hologram.CompileError,
          message:
            "an op can't unquote @#{name} in a quote whose options only the compiler can read, " <>
              "like an attribute (line #{statement_line(meta, caller)}) - write the options out, or " <>
              "don't unquote the attribute"
    end
  end

  defp statement_line(meta, caller) do
    Keyword.get(meta, :line, caller.line)
  end

  # The function an op is compiled into splices in the code an unquote outside a quote returns, so
  # quoted code in what it returns runs there, and an attribute it reads gets the value the module
  # body assigned last. Where whether the function splices is up to its other unquotes, which
  # another op can add, the unquote is refused too, even where on its own it would be a piped
  # quote's own. Thrown to register/2, as the refusal waits for the end of the module body.
  @spec throw_spliced_unquote(atom, keyword, Macro.Env.t()) :: no_return
  defp throw_spliced_unquote(form, meta, caller) do
    message =
      "an op can't #{form} where the function it's compiled into may splice the code in, " <>
        "like outside a quote, in a body piped into one or in a quote's separate options " <>
        "(line #{statement_line(meta, caller)}) - write @x for a value of the file, or put a " <>
        "quote's body in its parentheses"

    throw({:refused_op, %Hologram.CompileError{message: message}})
  end

  defp unquotes?(code) do
    code
    |> Macro.prewalker()
    |> Enum.any?(fn
      {form, _meta, [_value]} when form in [:unquote, :unquote_splicing] -> true
      {{:., _dot_meta, [_receiver, :unquote]}, _meta, [_value]} -> true
      _node -> false
    end)
  end

  defp validate_directory!(abs_file, file) do
    dir = Path.dirname(abs_file)

    parent_dir_name =
      dir
      |> Path.dirname()
      |> Path.basename()

    if Path.basename(dir) != "migrations" or parent_dir_name != "app" do
      raise Hologram.CompileError,
        message:
          "#{file} uses Hologram.Migration - migration files live in the app/migrations/ " <>
            "directory"
    end
  end

  defp validate_file_name!(abs_file, file) do
    file_name = Path.basename(abs_file)

    case Regex.run(@file_name_regex, file_name, capture: :all_but_first) do
      nil when file_name == @draft_file_name ->
        :ok

      nil ->
        raise Hologram.CompileError,
          message:
            "invalid migration file name #{file} - a migration file is named after its " <>
              "version: 17 digits of a UTC time down to the millisecond with the \".ex\" " <>
              "extension, e.g. \"20260813091500945.ex\", or is the migration draft, " <>
              "#{@draft_file_name}"

      digits ->
        if not real_time?(digits) do
          raise Hologram.CompileError,
            message:
              "invalid migration file name #{file} - #{Path.basename(file_name, ".ex")} isn't " <>
                "a real date and time, and a migration file is named after the UTC time it " <>
                "was made at"
        end
    end
  end

  # Expansion-time check: global role ops take role modules - a literal atom arg is a
  # role of an entity type, whose op belongs inside an entity type block. Aliases are still
  # AST here, so the two shapes are distinguishable.
  defp validate_global_role_args!([role], :create_role, caller) do
    if is_atom(role), do: raise_create_role_name!(role, caller.line)

    :ok
  end

  defp validate_global_role_args!(args, op_name, caller) do
    Enum.each(args, fn arg ->
      if is_atom(arg) do
        raise Hologram.CompileError,
          message:
            "#{op_name} #{inspect(arg)} is an op on a role of an entity type - " <>
              "it lives inside an update_entity_type or create_entity_type block " <>
              "(line #{caller.line})"
      end
    end)
  end

  # A migration's file is named after its version, and its module after the file - the
  # version is read from the file name, and the module name only restates it, so a reader
  # never meets two versions that disagree. One directory holds every migration, so the
  # filesystem keeps versions unique. The draft, draft.ex, has no version yet: its module ends
  # in Draft.
  # The version a migration file's name gives it: its 17 digits, or :draft for the draft.
  defp file_version(abs_file) do
    case Path.basename(abs_file) do
      @draft_file_name -> :draft
      file_name -> Path.basename(file_name, ".ex")
    end
  end

  defp validate_location!(caller) do
    file = Path.relative_to_cwd(caller.file)

    validate_directory!(caller.file, file)
    validate_file_name!(caller.file, file)
    validate_module_name!(caller, file)
  end

  defp validate_module_name!(caller, file) do
    expected_segment =
      case file_version(caller.file) do
        :draft -> "Draft"
        version -> "V" <> version
      end

    # Split from the inspected name rather than with Module.split/1, which raises on a
    # module named by a bare atom - that name is refused like any other mismatch.
    module_segment =
      caller.module
      |> inspect()
      |> String.split(".")
      |> List.last()

    if module_segment != expected_segment do
      raise Hologram.CompileError,
        message:
          "#{file} defines #{inspect(caller.module)} - the module name must end in " <>
            expected_segment
    end
  end

  # An op is recorded as it expands, whether or not the code around it runs. A branch, a clause, a
  # comprehension or a fn has a scope of its own, so the mark of an op in one isn't among the aliases
  # at the end of the body.
  defp validate_no_control_flow!(env) do
    lines =
      for {mark, line} <- Module.get_attribute(env.module, @scope_marks_attribute),
          Macro.Env.fetch_alias(env, mark) == :error,
          do: line

    if lines != [], do: raise_control_flow!(lines, env.file)
  end

  # An op's code is placed in a function defined at the end of the module, so a macro of the
  # module it calls expands there, and an attribute the macro returns reads the value the body
  # assigned last. A macro defined below the op counts too, so the calls are judged only here.
  defp validate_no_op_macros!(env) do
    env.module
    |> Module.get_attribute(@op_run_calls_attribute)
    |> Enum.each(fn {calls, line} ->
      case Value.own_macro(calls, env.module) do
        nil ->
          :ok

        {name, arity} ->
          raise Hologram.CompileError,
            message:
              "a migration op can't call the migration's macro #{name}/#{arity} - make it a " <>
                "defp, or a defguardp in a guard",
            file: env.file,
            line: line
      end
    end)
  end

  # Raises the first of the stored refusals (see register/2).
  defp validate_no_refusals!(env) do
    refusals = Module.get_attribute(env.module, @refusals_attribute)

    if refusals != [], do: raise(List.last(refusals))
  end

  # The list of backfill functions is Hologram's to set: one the body set, or made to accumulate,
  # could let a backfill run a function no fn generated.
  defp validate_backfill_functions_unset!(env) do
    unless Module.get_attribute(env.module, @backfill_functions_attribute) == nil do
      raise Hologram.CompileError,
        message:
          "@#{@backfill_functions_attribute} is the attribute Hologram lists the functions " <>
            "backfill fns run as in - rename the attribute",
        file: env.file,
        line: env.line
    end
  end

  # An op's code is placed in a function defined at the end of the module, under the imports in
  # force there, so a call an import changes after the op would run another function than the one
  # written, and could store another value.
  defp validate_op_imports!(env) do
    for {imports, line} <- Module.get_attribute(env.module, @op_imports_attribute),
        {{name, arity} = call, at_op} <- imports,
        Macro.Env.lookup_import(env, call) != at_op do
      raise Hologram.CompileError,
        message:
          "a migration op calls #{name}/#{arity}, which an import changes between the op and " <>
            "the end of the module - put the import at the top of the module",
        file: env.file,
        line: line
    end

    :ok
  end

  # Checked before anything else an op macro does, so an op in the wrong place is told so
  # first, whatever else is wrong with it. Anywhere but a migration module's body - a function,
  # a module nested in a migration or one that only imports the vocabulary, a script - the op
  # has nowhere to go, so it is refused rather than dropped.
  defp validate_placement!(caller) do
    if not (module_body?(caller) and Module.has_attribute?(caller.module, @ops_attribute)) do
      raise Hologram.CompileError,
        message:
          "migration ops go in the body of a module that uses Hologram.Migration - " <>
            "#{Path.relative_to_cwd(caller.file)}:#{caller.line}"
    end
  end

  # An op is recorded however the module body runs around it, but its attribute snapshots are
  # taken only where the body runs: one left unset means the op sits in a branch that never
  # runs, and its value would silently be nil.
  defp validate_snapshots_taken!(env) do
    set_attributes = Module.attributes_in(env.module)

    untaken =
      env.module
      |> Module.get_attribute(@snapshots_attribute)
      |> Enum.reject(fn {snapshot, _name, _line} -> snapshot in set_attributes end)
      |> Enum.reverse()

    if untaken != [] do
      file = Path.relative_to_cwd(env.file)

      lines =
        Enum.map_join(untaken, "\n", fn {_snapshot, name, line} ->
          "  #{file}:#{line} - reads @#{name}"
        end)

      raise Hologram.CompileError,
        message:
          "a migration op reads an attribute in module-body code that never runs, so the " <>
            "op would record nil for it - ops are recorded wherever they are written, so " <>
            "write them outside if, case and the like:\n" <> lines
    end
  end

  # What the database couldn't keep of an op fails the build here, rather than the deploy that
  # applies it. The stored format takes a date or a time built by hand with fields its type doesn't
  # take, but a column doesn't, so that one is refused too, with what reading its fields raises.
  # No column holds a bitstring that isn't a binary either, though the stored format takes it.
  defp validate_storable!(ops, file) do
    Enum.each(ops, fn op ->
      try do
        Serializer.serialize_for_storage!(op)
        validate_storable_value!(op)
      rescue
        error ->
          reraise Hologram.CompileError,
                  [
                    message:
                      "an op holds a value that can't be stored in the database - " <>
                        Exception.message(error),
                    file: file,
                    line: op.line
                  ],
                  __STACKTRACE__
      end
    end)
  end

  defp validate_storable_value!(%module{calendar: Calendar.ISO} = value)
       when module in [Date, DateTime, NaiveDateTime, Time] do
    module.to_iso8601(value)

    # The ISO text leaves out some fields, like the zone's abbreviation.
    value
    |> Map.to_list()
    |> validate_storable_value!()
  end

  defp validate_storable_value!(map) when is_map(map) do
    map
    |> Map.to_list()
    |> validate_storable_value!()
  end

  # Walked cell by cell rather than through Enum, which raises on an improper list, and its last
  # tail is checked like any value.
  defp validate_storable_value!([head | tail]) do
    validate_storable_value!(head)
    validate_storable_value!(tail)
  end

  defp validate_storable_value!([]), do: :ok

  defp validate_storable_value!(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> validate_storable_value!()
  end

  defp validate_storable_value!(bitstring)
       when is_bitstring(bitstring) and not is_binary(bitstring) do
    raise ArgumentError, "can't encode #{inspect(bitstring)}"
  end

  defp validate_storable_value!(_term), do: :ok

  # A fn's body is judged on its own once it's known to be Elixir - inside query(...) its calls are
  # words, whatever the file imports.
  defp without_fn_bodies(quoted) do
    Macro.prewalk(quoted, fn
      {:__hologram_fn_backfill__, meta, [index, value, _body]} ->
        {:__hologram_fn_backfill__, meta, [index, value, nil]}

      node ->
        node
    end)
  end
end
