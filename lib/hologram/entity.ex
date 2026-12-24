defmodule Hologram.Entity do
  require Hologram.NativeRecord

  alias Hologram.Commons.Types, as: T
  alias Hologram.Compiler.AST
  alias Hologram.DB.Codec
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.DerivedExpression
  alias Hologram.Entity.Expression
  alias Hologram.Entity.IdClock
  alias Hologram.Entity.Model
  alias Hologram.Entity.NotIncluded
  alias Hologram.Entity.ServerOnly
  alias Hologram.Entity.Validator
  alias Hologram.Job
  alias Hologram.MisuseError
  alias Hologram.NativeRecord
  alias Hologram.Policy.Expression, as: PolicyExpression
  alias Hologram.Reflection

  @attribute_types [
    :boolean,
    :date,
    :datetime,
    :enum,
    :float,
    :id,
    :integer,
    :string,
    :time,
    :uuid
  ]

  @system_attributes [
    {:created_at, :datetime, []},
    {:id, :id, []},
    {:server_created_at, :datetime, []},
    {:server_created_seq, :integer, []},
    {:server_updated_at, :datetime, []},
    {:server_updated_seq, :integer, []},
    {:updated_at, :datetime, []}
  ]

  @sequence_attributes [:server_created_seq, :server_updated_seq]

  @typedoc """
  An entity id - the 128-bit number written in 22 base62 characters (0-9, A-Z, a-z), the spelling generate_id/0 mints.
  """
  @type id :: String.t()

  @typedoc """
  An entity operation - an atom, a grant lifecycle operation naming the role (or roles) it covers, or
  an update naming the field (or fields) it changes.
  """
  @type operation :: atom | {atom, atom | list(atom)}

  @typedoc """
  An entity struct - a struct of a module that uses Hologram.Entity.
  The entity types cannot be named here, since the framework is compiled before any of them exist.
  """
  @type t :: struct

  defmacro __using__(opts) do
    Validator.validate_use_opts!(__CALLER__.module, opts)

    [
      quote do
        import Hologram.Entity,
          only: [
            allow: 1,
            allow: 2,
            attribute: 2,
            attribute: 3,
            derived: 3,
            derived: 4,
            relationship: 2,
            relationship: 3,
            role: 1,
            role: 2,
            unique: 1,
            unique: 2
          ]

        import Hologram.Policy, only: [policy: 1]

        @before_compile Entity

        @doc """
        Returns true to indicate that the callee module is an entity type module (has "use Hologram.Entity" directive).

        ## Examples

            iex> __is_hologram_entity__()
            true
        """
        @spec __is_hologram_entity__() :: boolean
        def __is_hologram_entity__, do: true

        @doc """
        Builds a new entity struct of this entity type from the given values (a map or a keyword list).
        The id is generated unless provided, declared attribute defaults are applied to absent attributes, and system timestamps are nil.
        In the browser, an absent server-only attribute holds `%Hologram.Entity.ServerOnly{}` whether it declares a default or not, and the server fills in the default when it creates the row.
        To-one references are set via their `<name>_id` fields - relationship values themselves cannot be assigned at construction.
        """
        @spec new(%{optional(atom) => any} | keyword) :: t
        def new(values \\ []), do: Hologram.Entity.new(__MODULE__, values)

        defoverridable new: 0, new: 1
      end,
      register_attributes_accumulator(),
      register_derived_accumulators(),
      register_policies_accumulator(),
      register_policy_hints_accumulator(),
      register_policy_sources_accumulator(),
      register_role_declarations_accumulator(),
      register_relationships_accumulator(),
      register_inverse_relationships_accumulator(),
      register_relationship_locations_accumulator(),
      register_roles_attribute(),
      register_uniques_accumulator()
    ] ++ lazy_entity_marker(opts) ++ user_entity_marker(opts)
  end

  defmacro __before_compile__(env) do
    lower_derived_fields(env)

    Validator.validate_roles!(env.module)
    Validator.validate_derived_heads!(env.module)
    Validator.validate_uniques!(env.module)

    system_attributes =
      @system_attributes
      |> Enum.sort()
      |> Macro.escape()

    struct_fields =
      env.module
      |> struct_fields()
      |> Macro.escape()

    struct_type = struct_type(env.module)

    [
      quote do
        # The metadata struct is expanded HERE, in the entity's own module body, so the module
        # carries a compile-time dependency on it. Escaping a pre-built one instead bakes a copy of
        # whatever shape it had when the FRAMEWORK compiled, and an incremental build never
        # revisits it: a field added to the metadata would leave every entity holding the old
        # shape, disagreeing with a freshly constructed one for as long as the build lasts.
        defstruct Enum.sort([
                    {:__meta__, %Hologram.Entity.Metadata{}} | unquote(struct_fields)
                  ])

        @typedoc """
        An entity struct of this entity type.
        Every attribute field admits nil - a struct carries whatever it was built with, and declarations are checked at the write.
        """
        @type t :: unquote(struct_type)

        @doc """
        Returns the list of attribute definitions for the compiled entity type, sorted by attribute name.
        """
        @spec __attributes__() :: list({atom, atom, keyword})
        def __attributes__, do: Enum.sort(@__attributes__)

        @doc """
        Returns the list of policy definitions for the compiled entity type, in declaration order, each as {operation, to, via, predicates, name, fields}: name is the line's as: option or nil, and fields is {:only, names} or {:except, names} for an update line limited to some fields, or nil for a line covering the whole row.
        Policy rules are OR'd, so the order carries no semantics - it is preserved to keep reflection output readable against the source.
        """
        @spec __policies__() ::
                list(
                  {Hologram.Entity.operation(), term, atom | {atom, atom} | nil, keyword,
                   atom | nil, {:only | :except, list(atom)} | nil}
                )
        def __policies__, do: Enum.reverse(@__policies__)

        @doc false
        @spec __policy_hints__() :: list(list(Hologram.Query.Stage.name_hint()))
        def __policy_hints__, do: Enum.reverse(@__policy_hints__)

        @doc false
        @spec __policy_sources__() :: list(module)
        def __policy_sources__, do: Enum.reverse(@__policy_sources__)

        @doc false
        @spec __role_declarations__() :: list({atom, keyword, module})
        def __role_declarations__, do: Enum.reverse(@__role_declarations__)

        @doc """
        Returns the list of role definitions for the compiled entity type, sorted by role name.
        """
        @spec __roles__() :: list({atom, keyword})
        def __roles__, do: Enum.sort(@__roles__)

        @doc """
        Returns the list of system attribute definitions present on every entity type, sorted by attribute name.
        """
        @spec __system_attributes__() :: list({atom, atom, keyword})
        def __system_attributes__, do: unquote(system_attributes)
      end,
      relationships_function(env.module),
      relationship_reflection(env.module),
      derived_reflection(env.module)
    ]
  end

  @doc """
  Accumulates the given policy definition in __policies__ module attribute.

  An allow line grants the given operation, one of the framework's: `:create`, `:read`,
  `:update`, `:delete`, `:grant_role`, `:revoke_role` or `:read_roles`. A word of the app's own,
  like `:archive`, is a name on a line (`as:`), not an operation - any other atom fails the build.
  A job type (`Hologram.Job`) has one more, `:cancel`, which says who may cancel the job:
  `allow :cancel, when: actor_id == user_id()`. On any other entity type an `allow :cancel` line
  fails the build, and `:cancel` is free to be a name there, `allow :update, as: :cancel`.
  A `:delete` line on the user entity type fails the build too, since deleting users is not
  supported yet.
  Every key on the line is an option:

    * `as:` - a name for the line, an atom: `allow :update, as: :archive, to: :owner`. The line
      still grants its operation, and the name lets `can?` ask about it alone,
      `can?(user, :archive, channel)`, and a `via:` delegate to it, `via: {:archive, channel}`.
      The name labels the line, it doesn't narrow it - a named update line grants every update
      its other options allow. Several lines of one operation may share a name, and `can?` is true
      when any of them holds. A name can't be a framework operation, `:cancel` on a job type
      included, and one name can't label lines of two operations (`allow :grant_role` and
      `allow {:grant_role, role}` are one operation).
    * `only:` / `except:` - on an update line, the fields it covers: `only: [topic]` covers the
      listed fields, `except: [project]` every field but the listed ones, fields added to the
      entity type later included. A field is an attribute or a relationship, a to-one by its
      relationship name (`project`, not `project_id`), written as a bare name - an atom never names
      a field on an allow line. A list from the surrounding code is pinned (`only: ^fields`), and so
      is a field name (`only: [title, ^field]`). An update passes when every field it
      changes is covered by some update line that holds - a line without either option covers
      every field. `can?(user, :update, row)` and `via: {:update, relationship}` count only the
      lines without either. A line covering a relationship lets its holders point the row at any
      row of the related type its condition allows.
    * `to:` - who holds the operation: a role name (`:editor`), a global role module (`Admin`), a
      role held on the row a to-one relationship, or a path of them, points at as
      `{role, relationship}` (`{:editor, project}`, `{:owner, trip.user}`), a role held on a whole
      entity type as `{role, entity type}` (`{:moderator, MyApp.Post}`), or a list of them, any
      one of which suffices.
    * `via:` - a to-one relationship, written as a bare name (`via: project`), or a path of them
      (`via: trip.user`): the operation is granted when the same operation is granted on the row
      it leads to. Written as `{operation, relationship}` (`via: {:update, project}`,
      `via: {:update, stop.trip}`), it is granted when the named operation is granted on that
      row. A create rule names one when the related type's own create rule says nothing about who
      may add to an existing row, as on a type whose rows nobody holds a role on before they exist.
    * `when:` - a condition on the row: `when: priority < 3 and archived == false`,
      `when: owner_id == nil or owner_id == user_id()`. A bare name is an attribute of the row,
      on either side of a comparison, so `when: guests <= capacity` compares two attributes, `^`
      marks a value from the surrounding code (`^@max_priority`), literals need nothing, and
      `user_id()` is the acting user's entity id, which needs a user entity type in the model: a
      condition naming it fails the build without one. The operators are `==`, `!=`, `<`, `<=`,
      `>`, `>=`, `in`, `not in`, `and` and `or`, `and` binding tighter and parentheses grouping. A
      dotted name is a path through to-one relationships, read off the row they lead to,
      `when: project.archived == false`, through as many relationships as it names. The rows along
      a path are read as stored, whatever the acting user may read of them. A path that leads
      nowhere - an empty relationship or a reference to a row that is gone - reads as nil, so `!=`
      and `not in` admit a row whose path ends nowhere: `project.archived != true` holds for a task
      with no project. A condition that wants the related row there says so,
      `project.id != nil and project.archived != true`. A condition built from data goes in pinned,
      `when: ^predicates`, as a list of predicates pairing names with values, where an `or:` entry
      holding two or more predicate lists is a disjunction. A related set is read through `any`,
      `none` and `all`, as in a filter:
      `when: any(member <- project.members, member.user_id == user_id())` holds when some member
      of the row's project is the acting user, `when: none(tasks)` while the row has no task, and
      `when: all(seat <- seats, seat.paid == true)` while every seat is paid for, a row with no
      seat included. Quantifiers nest, a source runs through to-one relationships and sets
      (`tasks.tags`) and may end at a derived set, and the rows of the set are read as stored. For
      a session with no user, a `none` or an `all` whose condition names `user_id()` anywhere is
      false. A derived field holding a value compares like an attribute,
      `when: display_name == "ann"`, and the condition reads what its definition reads, related
      rows as stored. A derived value reading a related set, through a count or a query builder,
      stands only inside a quantifier's condition, and fails the build anywhere else.

  The options on one line must all hold at once, and several lines for one operation are
  alternatives.
  A line with no options grants the operation unconditionally.

  A client that checks permissions holds the related rows its checks read - the row a `via:` leads
  to and the rows the rules it asks read through it, the rows before the last relationship of a
  `to:` reference, the rows along a `when:` path, the rows of the sets an `any` reads - beside the
  rows it holds, read under the session user's own read rules and kept current. A row the user may
  not read is missing there, so a path through a row the client doesn't hold is undecided rather
  than nil: the rule it stands in grants nothing, though another alternative of an `or` still can. A
  change to a related row answers the check again. Some quantifiers need more than the rows a client
  holds - a `none`, an `all`, one over a derived set, and one whose condition nests one of those or
  reads a derived value reading a related set - so the server answers them for each row it sends and
  keeps that answer current. Over a stored set, a row the client holds that settles one answers it
  first: a task added in the browser makes `none(tasks)` false at once. While a write naming a type
  the quantifier reads is pending, the quantifier is undecided, and the rule it stands in grants
  nothing until the server answers again.

  So a rule that reads a related row through an entity type with no read rules fails the build: no
  client ever holds such a row, and the browser would answer no where the server may answer yes. A
  quantifier the server answers is exempt, since its answer stands in for the rows it reads. So are
  a condition, a role reference and a delegation in a rule for `:read`: the server answers each for
  every row it sends too, and the browser checks a read rule only on rows as they were sent. A rule
  for any other operation is checked on rows an action changed, which the server's answer for the
  stored row doesn't cover.
  """
  @spec allow(operation, T.opts()) :: Macro.t()
  defmacro allow(operation, spec \\ []) do
    spec = PolicyExpression.spec(operation, spec, __CALLER__)

    quote do
      Entity.__put_policy__(__MODULE__, unquote(operation), unquote(spec), __MODULE__)
    end
  end

  @doc """
  Accumulates the given attribute definition in __attributes__ module attribute.
  """
  @spec attribute(atom, atom, T.opts()) :: Macro.t()
  defmacro attribute(name, type, opts \\ []) do
    quote do
      name = unquote(name)
      type = unquote(type)
      opts = unquote(opts)

      Validator.validate_attribute!(__MODULE__, name, type, opts)
      Module.put_attribute(__MODULE__, :__attributes__, {name, type, opts})
    end
  end

  @doc """
  Declares a derived field: data computed for each row from the row's other fields, read-only, and
  loaded when a query includes it. See derived/4.
  """
  @spec derived(atom, atom | module | list(module), Macro.t()) :: Macro.t()
  defmacro derived(name, type, definition) do
    derived_declaration(name, type, [], definition, __CALLER__)
  end

  @doc """
  Declares a derived field with the given options: data computed for each row from the row's other
  fields, read-only, and loaded when a query includes it.

  The type is an attribute type, an entity type for one row, or a list of one for a set. The
  definition is a function whose arguments name fields of the entity type - attributes, reference
  fields, relationships and other derived fields - and whose body reads only them:

      derived :message_count, :integer, fn messages -> count(messages) end

      derived :unread_count, :integer, fn channel, last_seen_seq ->
        channel.messages
        |> filter(server_created_seq > ^last_seen_seq)
        |> count()
      end

  The database computes the field, and the outermost part of the body decides how the body is read. A
  field, a path like `channel.name` or a query stage makes it a query, as above. An operator (`<>`, a
  comparison, `and`, `or`, `in`, `not in`) or `if` needs `query(...)` around the whole body, which
  always marks a query:

      derived :heading, :string, fn title, channel -> query(title <> " in " <> channel.name) end

  Inside a query, a module attribute is pinned (`^@x`). A body of only a module attribute is a
  constant, so it's plain `@x` there:

      derived :load, :enum, [values: [:quiet, :busy]], fn unread_count ->
        query(if unread_count > ^@busy_from, do: :busy, else: :quiet)
      end

      derived :max_members, :integer, fn -> @max_members end

  When the outermost call is to another function, the body is Elixir. The function is a query
  builder, one of another module or of the entity type's own, and it takes the fields by position:

      derived :recent_messages, [MyApp.Message], fn messages -> recent(messages, @limit) end

  A module attribute is plain `@x` there, and a body that also needs a query stage in the arguments
  needs `query(...)` around the whole body. `<>`, `if` and a comparison compute the field's own value,
  so none of them is an argument of a builder. A builder called inside a query stands where a query
  goes, and its module attributes are pinned:

      derived :recent_count, :integer, fn messages -> count(recent(messages, ^@limit)) end

      derived :top_messages, [MyApp.Message], fn messages, score ->
        query(recent(filter(messages, position > ^score), 20))
      end

  A call to a function the module defines or imports is that function rather than a query stage of
  the same name, unless the body is wrapped in `query(...)`, where the name is always the stage. A
  module can't define or import `query/1` beside a body using `query(...)`.

  A field reads its row, so a capture of a function, which leaves the fields it reads unwritten, is
  refused: a zero-arity one reads no field at all, and one with arguments hides them.

  The options go between the type and the function, bracketed, since the function comes last:
  `values:` names an enum's values, in the order sorts and comparisons read them.

      derived :tier, :enum, [values: [:noisy, :quiet]], fn unread_count -> ... end
  """
  @spec derived(atom, atom | module | list(module), T.opts(), Macro.t()) :: Macro.t()
  defmacro derived(name, type, opts, definition) do
    derived_declaration(name, type, opts, definition, __CALLER__)
  end

  @doc """
  Accumulates the given relationship definition - in __relationships__ module attribute, or in
  __inverse_relationships__ module attribute for an inverse.
  A relationship is to-one when its type is a module and to-many when its type is a one-element list wrapping a module.

  The options:

    * `inverse:` - the relationship is the inverse of one the related type declares, named bare:
      `relationship :messages, [Message], inverse: channel` holds the messages whose `channel`
      is the row, `relationship :posts, [Post], inverse: tags` the posts whose `tags` hold it,
      and `relationship :profile, Profile, inverse: user` the one profile whose `user` is the
      row. An inverse stores nothing of its own, so declaring or removing one never moves data,
      and it is read-only: a write goes to the row that stores the fact, and a path in a
      condition, `via:` and the relationship of a `to:` reference go through stored to-ones only.
      It takes no `optional:` or `unique:`, since the relationship it reverses carries both.
    * `optional:` - a to-one may reference nothing, its reference holding nil.
    * `sort:` - the order of a to-many, stored or inverse, named bare and read on the related
      type: `sort: created_at`, `sort: [created_at: :desc]`. An include of the set, and a derived
      field reading it, take this order when they state none. It orders reads only, so declaring
      or changing it never moves data.
    * `unique:` - no two rows of the entity type reference the same row, enforced in the
      database and reported by the write verbs as `:unique` on the `<name>_id` field. To-one
      only. An optional unique to-one admits any number of rows referencing nothing.

  `inverse:` and `sort:` name the related type's vocabulary and are written in place on the line.
  A value chosen in the surrounding code is pinned, `inverse: ^name`.
  """
  @spec relationship(atom, module | list(module), T.opts()) :: Macro.t()
  defmacro relationship(name, type, opts \\ []) do
    lowered_opts = Expression.relationship_opts(opts, __CALLER__)
    location = {__CALLER__.file, __CALLER__.line}

    quote do
      Entity.__put_relationship__(
        __MODULE__,
        unquote(name),
        unquote(type),
        unquote(lowered_opts),
        unquote(location)
      )
    end
  end

  @doc """
  Accumulates the given role definition in __roles__ module attribute.
  A role is a named grantable capability set of the entity type - role names live in their own namespace, separate from attribute and relationship names.
  A role name is one role however many places declare it, here and in the policies the entity type takes on: extends targets union, and granted_to follows the last declaration mentioning it.
  """
  @spec role(atom, T.opts()) :: Macro.t()
  defmacro role(name, opts \\ []) do
    quote do
      Entity.__put_role__(__MODULE__, unquote(name), unquote(opts), __MODULE__)
    end
  end

  @doc """
  Declares a key: a set of fields whose values, taken together, no two rows of the entity type
  share.

      unique [workspace, slug]

  The fields are attributes and to-one relationships, two or more, named as they are declared and
  written as bare names, and an entity type takes any number of keys. A list from the surrounding
  code is pinned (`unique ^@key`), and so is a field name (`unique [workspace, ^field]`). A single
  field is unique through its own option, `attribute :slug, :string, unique: true`.

  A create or an update that would leave a row sharing a key with another row is refused, and
  every field of the key carries the reason, `{:unique, fields}`, a to-one named by its
  reference field:

      {:error,
       %{
         slug: [unique: [:workspace_id, :slug]],
         workspace_id: [unique: [:workspace_id, :slug]]
       }}

  Nil counts as a value here: two rows holding nil in the same field of a key, and equal values
  in its other fields, share the key. A single field unique through its own option is different,
  any number of rows can hold nil in it.

  A key leaves out the rows holding nil in a field its `when:` condition names, so any number of
  them can share the rest of the key:

      unique [workspace, employee_number], when: employee_number != nil
      unique [workspace, team, number], when: team != nil and number != nil

  The condition takes only `!= nil` checks on the key's own fields, a to-one named as the key
  names it, joined with `and`. A nil in a field the condition doesn't name still counts as a
  value.

  The strings of a key share one index entry, so each takes a `{:max_bytes, max_bytes}` bound
  smaller than a unique string's own.

  The refusal comes from the server, where the other rows are. A client writes the row to its
  own store first, online or not, and the server refuses the whole batch the write arrived in
  when the key is taken by then: on the client a row the batch created goes away and one it
  updated goes back to what it held, and the app is told the reason. Two devices creating the same key offline have the second one's batch refused.
  """
  @spec unique(Macro.t()) :: Macro.t()
  defmacro unique(fields) do
    put_unique(fields, :error, __CALLER__)
  end

  @doc """
  Declares a key that leaves out the rows holding nil in a field its `when:` condition names, see
  `unique/1`.

      unique [workspace, employee_number], when: employee_number != nil
  """
  @spec unique(Macro.t(), Macro.t()) :: Macro.t()
  defmacro unique(fields, opts) do
    put_unique(fields, {:ok, opts}, __CALLER__)
  end

  # The fields are lowered before the options, so a wrong field list is what a line with both
  # wrong reports. The condition is lowered as written, nothing of it evaluated.
  defp put_unique(fields, opts, caller) do
    location = {caller.file, caller.line}
    lowered_fields = Expression.unique_fields(fields, caller)

    lowered_opts =
      case opts do
        {:ok, opts} -> Expression.unique_opts(opts, fields, :unique, caller)
        :error -> []
      end

    quote do
      Module.put_attribute(
        __MODULE__,
        :__uniques__,
        {unquote(lowered_fields), unquote(lowered_opts), unquote(location)}
      )
    end
  end

  @doc """
  Returns the given role name together with every role of the given entity type whose extends chain reaches it, sorted.
  A role that extends another one carries all of its capabilities, so a requirement for the given role is satisfied by every role in the returned list.
  """
  @spec expand_role(module, atom) :: list(atom)
  def expand_role(entity_type, role_name) do
    extends_by_name =
      Map.new(entity_type.__roles__(), fn {name, opts} ->
        {name, List.wrap(Keyword.get(opts, :extends, []))}
      end)

    expand_role_names(MapSet.new([role_name]), extends_by_name)
  end

  # The server-only placeholder in a server-only attribute of an entity being created means nobody
  # set the attribute, so it takes its declared default, or nil with none.
  @doc false
  @spec fill_server_only(t) :: t
  def fill_server_only(entity) do
    Enum.reduce(entity.__struct__.__attributes__(), entity, fn {name, _type, opts}, filled ->
      if opts[:server_only] == true and server_only?(Map.get(filled, name)) do
        %{filled | name => opts[:default]}
      else
        filled
      end
    end)
  end

  @doc """
  Generates a new entity id - the bits of a UUIDv7, the number of milliseconds since the Unix epoch (1970-01-01 UTC, 48 bits), then a counter (12 bits), then random bits (62 bits), written in 22 base62 characters.
  Ids made on one server sort as strings in the order they were made, within a millisecond too.
  new/2 and each entity type's new/1 use it when no id is given, on the server and in the browser alike.
  An id from elsewhere works too, like a random UUID (a UUIDv4 or UUIDv7) from another database turned into an id with uuid_to_id/1.
  Never give one built from a name or other data: sync tells a browser which rows to drop by a hash of their ids, and a guessable id can be read back from its hash.
  A UUIDv4 doesn't hold the time it was made, so it doesn't sort by age like an id this function makes.
  """
  @spec generate_id() :: id
  def generate_id do
    <<seed::11, rand::62, _discarded::7>> = :crypto.strong_rand_bytes(10)
    {unix_ms, counter} = IdClock.next(seed)

    Codec.decode(<<unix_ms::48, 7::4, counter::12, 2::2, rand::62>>, :id)
  end

  @doc """
  Returns the 36-character UUID spelling of the given entity id - the same 128-bit number, in the
  lowercase 8-4-4-4-12 form DB.sql/3 returns uuid columns in and SQL consoles show.
  Raises ArgumentError for a value that is not an entity id.
  """
  @spec id_to_uuid(id) :: String.t()
  def id_to_uuid(id) do
    if Validator.attribute_value_valid?(id, :id) do
      id
      |> Codec.encode(:id)
      |> Codec.decode(:uuid)
    else
      raise ArgumentError, "expected an entity id (22 base62 characters), got: #{inspect(id)}"
    end
  end

  @doc """
  Returns `false` when the given entity field value is the `Hologram.Entity.NotIncluded`
  placeholder, and `true` for anything else, `nil` and lists included.
  A relationship or a derived field holds the placeholder when the query that read the entity
  didn't include it, and in an entity no query read, like one built with `new/1` or one a create
  returns. Works on the server and in the browser, and is imported into pages and components.
  """
  @spec included?(any) :: boolean
  def included?(%NotIncluded{}), do: false

  def included?(_value), do: true

  @doc """
  Builds a new entity struct of the given entity type from the given values (a map or a keyword list).
  The id is generated unless provided, declared attribute defaults are applied to absent attributes, and system timestamps are nil.
  In the browser, an absent server-only attribute holds `%Hologram.Entity.ServerOnly{}` whether it declares a default or not, and the server fills in the default when it creates the row.
  To-one references are set via their `<name>_id` fields - relationship values themselves cannot be assigned at construction.
  This is the form for an entity type held in a variable - a type written by name has its own generated new/1, which delegates here.
  """
  @spec new(module, %{optional(atom) => any} | keyword) :: t
  def new(entity_type, values \\ %{}) do
    values_map = Map.new(values)

    Validator.validate_writable!(entity_type)
    validate_construction_values!(entity_type, values_map)

    fields = Map.put_new(values_map, :id, generate_id())

    struct!(entity_type, fields)
  end

  @doc """
  Returns `true` when the given entity field value is the `Hologram.Entity.ServerOnly`
  placeholder, and `false` for anything else.
  Returns `true` in the browser and in any template, since Hologram removes server-only values
  from the entities it sends to the browser. Returns `false` on an entity your server code reads
  through `DB`, which holds the real value.
  Works on the server and in the browser, and is imported into pages and components.
  """
  @spec server_only?(any) :: boolean
  def server_only?(%ServerOnly{}), do: true

  def server_only?(_value), do: false

  @doc """
  Returns the entity id spelling of the given UUID - the same 128-bit number in 22 base62
  characters, for an id a uuid column returned through DB.sql/3, one copied from an SQL console, or
  a UUID kept from another database, like the id of a row moved into Hologram.
  Takes the lowercase 8-4-4-4-12 form only. Raises ArgumentError for any other value.
  """
  @spec uuid_to_id(String.t()) :: id
  def uuid_to_id(uuid) do
    if Validator.attribute_value_valid?(uuid, :uuid) do
      uuid
      |> Codec.encode(:uuid)
      |> Codec.decode(:id)
    else
      raise ArgumentError,
            "expected a lowercase 8-4-4-4-12 UUID, got: #{inspect(uuid)}"
    end
  end

  # The function is lowered once the module body has run (see lower_derived_fields/1), so only what
  # has to be read where the field is declared is kept here: the values of the module attributes it
  # reads.
  @doc false
  @spec __put_derived__(
          module,
          atom,
          any,
          T.opts(),
          non_neg_integer,
          %{atom => any},
          {String.t(), pos_integer}
        ) :: :ok
  def __put_derived__(module, name, type, opts, ref, attribute_values, location) do
    Validator.validate_derived!(module, name, type, opts)

    Module.put_attribute(module, :__derived__, {name, type, opts})
    Module.put_attribute(module, :__derived_locations__, {name, location})

    Module.put_attribute(module, :__derived_declarations__, {name, ref, attribute_values})

    :ok
  end

  @doc false
  @spec __put_policy__(module, operation, T.opts(), module) :: :ok
  def __put_policy__(module, operation, spec, source) do
    Validator.validate_allow!(module, operation, spec)

    policy =
      {operation, Keyword.get(spec, :to), Keyword.get(spec, :via), Keyword.get(spec, :when, []),
       Keyword.get(spec, :as), fields(spec)}

    # Pushed for every line, so the three lists line up.
    Module.put_attribute(module, :__policies__, policy)
    Module.put_attribute(module, :__policy_hints__, Keyword.get(spec, :__name_hints__, []))
    Module.put_attribute(module, :__policy_sources__, source)

    :ok
  end

  defp fields(spec) do
    cond do
      Keyword.has_key?(spec, :only) -> {:only, Keyword.fetch!(spec, :only)}
      Keyword.has_key?(spec, :except) -> {:except, Keyword.fetch!(spec, :except)}
      true -> nil
    end
  end

  # An inverse goes into a list of its own: every reader of the stored relationships reads what a
  # row stores, and an inverse stores nothing. Where each line was written is kept for the checks
  # made once every entity type is compiled, whose messages point at the line the way a compile
  # error does.
  @doc false
  @spec __put_relationship__(module, atom, any, T.opts(), {String.t(), pos_integer}) :: :ok
  def __put_relationship__(module, name, type, opts, location) do
    Validator.validate_relationship!(module, name, type, opts)

    accumulator =
      if Keyword.has_key?(opts, :inverse),
        do: :__inverse_relationships__,
        else: :__relationships__

    Module.put_attribute(module, accumulator, {name, type, opts})
    Module.put_attribute(module, :__relationship_locations__, {name, location})

    :ok
  end

  # A role name is one role, however many places declare it - a policy taken on, another policy
  # nested inside it, and the entity type itself. The RAW declarations are kept beside the merged
  # list, because a merged entry cannot say which source declared which extends target, which is
  # what an error message about one of them has to name.
  # Every declaration is validated, then merged:
  # extends unions, and granted_to follows the LAST declaration that mentions it, a declaration
  # that omits it having no opinion. Merged options are sorted, so the entry does not depend on
  # which side declared what.
  @doc false
  @spec __put_role__(module, atom, T.opts(), module) :: :ok
  def __put_role__(module, name, opts, source) do
    Validator.validate_role!(module, name, opts)

    Module.put_attribute(module, :__role_declarations__, {name, opts, source})

    declarations = Module.get_attribute(module, :__roles__)

    Module.put_attribute(module, :__roles__, put_role_declaration(declarations, name, opts))

    :ok
  end

  # The order a set relationship of the entity type declares, stored or inverse, in the sort stage's
  # data form - an empty list for one that declares none and for a name that is no set.
  @doc false
  @spec declared_order(module, atom) :: atom | list
  def declared_order(entity_type, name) do
    relationship =
      entity_type.__relationships__()
      |> Enum.concat(entity_type.__inverse_relationships__())
      |> List.keyfind(name, 0)

    case relationship do
      {_name, [_target], opts} -> Keyword.get(opts, :sort, [])
      _no_set -> []
    end
  end

  # How a refusal names where the fact behind a declared inverse lives: the reference column of the
  # related type for an inverse of a to-one, the related type's relationship for an inverse of a
  # to-many.
  @doc false
  @spec describe_inverse(module, atom) :: String.t()
  def describe_inverse(entity_type, name) do
    inverse = inverse_relationship(entity_type, name)

    if inverse.reference? do
      "the #{inverse.forward}_id reference of #{inspect(inverse.target)}"
    else
      "the #{inverse.forward} relationship of #{inspect(inverse.target)}"
    end
  end

  # The fields of the entity type that can hold embedded rows: its stored relationships and its
  # inverses.
  @doc false
  @spec includable_names(module) :: list(atom)
  def includable_names(entity_type) do
    entity_type.__relationships__()
    |> Enum.concat(entity_type.__inverse_relationships__())
    |> Enum.map(fn {name, _type, _opts} -> name end)
    |> Enum.sort()
  end

  # What an inverse reads: the related type, the relationship it reverses there and whether
  # that one is a to-one (read from its reference column) or a to-many (read from its join table),
  # the declared order in the sort stage's data form, and whether the inverse is a set. Nil for a
  # name that is no inverse of the entity type. The related type has to be compiled and to declare
  # the reversed relationship.
  @doc false
  @spec inverse_relationship(module, atom) ::
          %{
            forward: atom,
            reference?: boolean,
            sort: atom | list,
            target: module,
            to_many?: boolean
          }
          | nil
  def inverse_relationship(entity_type, name) do
    case Enum.find(entity_type.__inverse_relationships__(), &(elem(&1, 0) == name)) do
      {_name, type, opts} ->
        target =
          type
          |> List.wrap()
          |> hd()

        forward = Keyword.fetch!(opts, :inverse)

        %{
          forward: forward,
          reference?: not is_list(relationship_target(target, forward)),
          sort: Keyword.get(opts, :sort, []),
          target: target,
          to_many?: is_list(type)
        }

      nil ->
        nil
    end
  end

  # The inverses of the entity type reversing the given to-many of another type - the sets a client
  # files under this type's rows that an edge of that relationship moves. The relationship comes
  # by name as an effect spells it, so a name this node never compiled matches nothing.
  @doc false
  @spec inverses_of_to_many(module, module, String.t()) :: list(atom)
  def inverses_of_to_many(entity_type, forward_type, forward_name) do
    entity_type.__inverse_relationships__()
    |> Enum.map(fn {name, _type, _opts} -> {name, inverse_relationship(entity_type, name)} end)
    |> Enum.filter(fn {_name, inverse} ->
      not inverse.reference? and inverse.target == forward_type and
        Atom.to_string(inverse.forward) == forward_name
    end)
    |> Enum.map(fn {name, _inverse} -> name end)
  end

  # The fields of the entity type a query loads only when it includes them: its relationships, its
  # inverses and its derived fields.
  @doc false
  @spec loadable_names(module) :: list(atom)
  def loadable_names(entity_type) do
    derived_names = Enum.map(entity_type.__derived__(), fn {name, _type, _opts} -> name end)

    entity_type
    |> includable_names()
    |> Enum.concat(derived_names)
    |> Enum.sort()
  end

  # One row read twice - at the root and as another row's embed, or by two queries of one render -
  # arrives as two copies whose includes differ. The kept copy keeps its values and takes every
  # relationship it did not include from the other one, so whichever copy is met first, the row
  # carries what either included. Two statements can read different versions of the row, so the
  # kept copy keeps its own metadata too - the revisions and the hidden numbers of its own values.
  @doc false
  @spec merge_copies(struct, struct) :: struct
  def merge_copies(%entity_type{} = kept, copy) do
    entity_type
    |> loadable_names()
    |> Enum.reduce(kept, fn name, merged ->
      case {Map.fetch!(merged, name), Map.fetch!(copy, name)} do
        {%NotIncluded{}, included} -> Map.put(merged, name, included)
        {_included, _other} -> merged
      end
    end)
  end

  @doc false
  @spec register_attributes_accumulator() :: AST.t()
  def register_attributes_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__attributes__, accumulate: true)
    end
  end

  @doc false
  @spec register_derived_accumulators() :: AST.t()
  def register_derived_accumulators do
    quote do
      Module.register_attribute(__MODULE__, :__derived__, accumulate: true)
      Module.register_attribute(__MODULE__, :__derived_bodies__, accumulate: true)
      Module.register_attribute(__MODULE__, :__derived_builder_calls__, accumulate: true)
      Module.register_attribute(__MODULE__, :__derived_declarations__, accumulate: true)
      Module.register_attribute(__MODULE__, :__derived_locations__, accumulate: true)
    end
  end

  @doc false
  @spec register_inverse_relationships_accumulator() :: AST.t()
  def register_inverse_relationships_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__inverse_relationships__, accumulate: true)
    end
  end

  @doc false
  @spec register_policies_accumulator() :: AST.t()
  def register_policies_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__policies__, accumulate: true)
    end
  end

  @doc false
  @spec register_policy_hints_accumulator() :: AST.t()
  def register_policy_hints_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__policy_hints__, accumulate: true)
    end
  end

  @doc false
  @spec register_policy_sources_accumulator() :: AST.t()
  def register_policy_sources_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__policy_sources__, accumulate: true)
    end
  end

  @doc false
  @spec register_relationship_locations_accumulator() :: AST.t()
  def register_relationship_locations_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__relationship_locations__, accumulate: true)
    end
  end

  @doc false
  @spec register_relationships_accumulator() :: AST.t()
  def register_relationships_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__relationships__, accumulate: true)
    end
  end

  @doc false
  @spec register_role_declarations_accumulator() :: AST.t()
  def register_role_declarations_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__role_declarations__, accumulate: true)
    end
  end

  @doc false
  @spec register_roles_attribute() :: AST.t()
  def register_roles_attribute do
    quote do
      @__roles__ []
    end
  end

  @doc false
  @spec register_uniques_accumulator() :: AST.t()
  def register_uniques_accumulator do
    quote do
      Module.register_attribute(__MODULE__, :__uniques__, accumulate: true)
    end
  end

  # The type a chain of relationships leads to - each followed to the type its rows are, so a chain
  # may pass through a to-many or an inverse as well as a to-one.
  @doc false
  @spec path_target(module, list(atom | {module, atom})) :: module
  def path_target(entity_type, relationship_names) do
    Enum.reduce(relationship_names, entity_type, &related_type(&2, &1))
  end

  # The type the rows of a relationship are: a stored to-one's target, a stored to-many's element
  # type, or an inverse's target, single or set. A type with the name of its to-one stands for the rows
  # of that type pointing at the entity type's, an inverse no entity type has to declare.
  @doc false
  @spec related_type(module, atom | {module, atom}) :: module
  def related_type(_entity_type, {type, _name}), do: type

  def related_type(entity_type, name) do
    case inverse_relationship(entity_type, name) do
      %{target: target} ->
        target

      nil ->
        entity_type
        |> relationship_target(name)
        |> List.wrap()
        |> hd()
    end
  end

  @doc false
  @spec relationship_target(module, atom) :: module | list(module)
  def relationship_target(entity_type, relationship_name) do
    {_name, target_type, _opts} =
      Enum.find(entity_type.__relationships__(), fn {name, _target, _opts} ->
        name == relationship_name
      end)

    target_type
  end

  # The given relationships, as a job type or the role grant store declares them, with each
  # placeholder target filled in with the given user entity type. With none there is nothing for such
  # a relationship to point at, so it's left out.
  @doc false
  @spec resolve_relationships(
          list({atom, module | list(module) | :user_entity, keyword}),
          module | nil
        ) :: list({atom, module | list(module), keyword})
  def resolve_relationships(declared, nil) do
    Enum.reject(declared, &match?({_name, :user_entity, _opts}, &1))
  end

  def resolve_relationships(declared, user_entity) do
    Enum.map(declared, fn
      {name, :user_entity, opts} -> {name, user_entity, opts}
      relationship -> relationship
    end)
  end

  defp merge_role_opts(declared_opts, opts) do
    extends =
      [declared_opts, opts]
      |> Enum.flat_map(&List.wrap(&1[:extends]))
      |> Enum.uniq()
      |> Enum.sort()

    granted_to =
      if Keyword.has_key?(opts, :granted_to) do
        opts[:granted_to]
      else
        declared_opts[:granted_to]
      end

    Enum.reject([extends: extends, granted_to: granted_to], fn {_key, value} ->
      value in [[], nil]
    end)
  end

  # granted_to: nil is the neutral spelling of "no grant" - the same fact as never mentioning
  # the option - so it is dropped rather than stored, and one role has one spelling of it.
  # Nothing else is normalized here: a first declaration keeps extends exactly as written, and
  # only a merge turns it into a list.
  # A new name is PREPENDED, which is what the accumulating attribute did before: both readers
  # of :__roles__ (the generated __roles__/0 and Validator.validate_roles!/1) sort, so the
  # stored order carries nothing.
  defp put_role_declaration(declarations, name, opts) do
    if Keyword.has_key?(declarations, name) do
      Enum.map(declarations, fn
        {^name, declared_opts} -> {name, merge_role_opts(declared_opts, opts)}
        declaration -> declaration
      end)
    else
      kept_opts =
        Keyword.reject(opts, fn {key, value} -> key == :granted_to and is_nil(value) end)

      [{name, kept_opts} | declarations]
    end
  end

  # Whether the given name is one of the two sequence numbers every entity carries. The server takes
  # them from the log's sequence, and until one is final a browser and the server can read it
  # differently.
  @doc false
  @spec sequence_attribute?(any) :: boolean
  def sequence_attribute?(name), do: name in @sequence_attributes

  @doc false
  @spec server_only_attribute_names(module) :: list(atom)
  def server_only_attribute_names(entity_type) do
    entity_type.__attributes__()
    |> Enum.filter(fn {_name, _type, opts} -> opts[:server_only] == true end)
    |> Enum.map(fn {name, _type, _opts} -> name end)
  end

  @doc false
  @spec strip_server_only(t) :: t
  def strip_server_only(entity) do
    attribute_names = server_only_attribute_names(entity.__struct__)

    Enum.reduce(attribute_names, entity, fn name, stripped ->
      %{stripped | name => %ServerOnly{__meta__: %{field: name}}}
    end)
  end

  # Sentinels are terminal - they hold no entity structs, and re-walking one would rebuild it
  # for nothing.
  @doc false
  @spec strip_server_only_deep(any) :: any
  def strip_server_only_deep(%NotIncluded{} = term), do: term

  def strip_server_only_deep(%ServerOnly{} = term), do: term

  def strip_server_only_deep(term) when is_struct(term) do
    stripped =
      if Reflection.entity?(term.__struct__) do
        strip_server_only(term)
      else
        term
      end

    walked_fields =
      stripped
      |> Map.from_struct()
      |> Map.new(fn {name, value} -> {name, strip_server_only_deep(value)} end)

    Map.merge(stripped, walked_fields)
  end

  # Keys are walked as well as values - any term can key a map, an entity struct included.
  def strip_server_only_deep(term) when is_map(term) do
    Map.new(term, fn {key, value} ->
      {strip_server_only_deep(key), strip_server_only_deep(value)}
    end)
  end

  def strip_server_only_deep(term) when is_list(term) do
    strip_server_only_deep_list(term)
  end

  def strip_server_only_deep(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.map(&strip_server_only_deep/1)
    |> List.to_tuple()
  end

  if NativeRecord.supported?() do
    def strip_server_only_deep(term) when :erlang.is_record(term) do
      NativeRecord.map_values(term, &strip_server_only_deep/1)
    end
  end

  def strip_server_only_deep(term), do: term

  # The declared attribute or to-one reference field holding the server-only placeholder in the
  # given values, or nil when none does - the first one, attributes before references, when several
  # do. A struct's values can be given as the struct itself.
  @doc false
  @spec server_only_placeholder_field(module, %{atom => any}) :: atom | nil
  def server_only_placeholder_field(entity_type, values) do
    entity_type
    |> validated_field_names()
    |> Enum.find(&server_only?(Map.get(values, &1)))
  end

  @doc """
  Returns the attributes every entity type has beside the ones it declares, in the shape
  `__attributes__/0` returns.
  """
  @spec system_attributes() :: list({atom, atom, keyword})
  def system_attributes, do: @system_attributes

  # Everything the entity DECLARES, sorted by name. The framework's own __meta__ field is added
  # by the caller rather than here, so that its struct is expanded in the entity's module.
  # An attribute field holds what its declaration declares as the default, so a bare struct
  # agrees with new/2 on everything but the id - which only the constructor can mint, a struct
  # default being evaluated once, at compile time.
  @doc false
  # sobelow_skip ["DOS.BinToAtom"]
  @spec struct_fields(module) :: list({atom, any})
  def struct_fields(module) do
    system_attribute_fields =
      Enum.map(@system_attributes, fn {name, _type, _opts} -> {name, nil} end)

    attribute_fields =
      module
      |> Module.get_attribute(:__attributes__)
      |> Enum.map(fn {name, _type, opts} -> {name, Keyword.get(opts, :default)} end)

    relationship_fields =
      module
      |> Module.get_attribute(:__relationships__)
      |> Enum.flat_map(fn
        {name, [_target], _opts} ->
          [{name, %NotIncluded{__meta__: %{field: name}}}]

        {name, _target, _opts} ->
          # Compile-time atom creation - the reference field atoms are being defined here.
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          [{:"#{name}_id", nil}, {name, %NotIncluded{__meta__: %{field: name}}}]
      end)

    # An inverse stores no reference, so it holds the one field its rows are embedded in.
    inverse_fields =
      module
      |> Module.get_attribute(:__inverse_relationships__)
      |> Enum.map(fn {name, _type, _opts} -> {name, %NotIncluded{__meta__: %{field: name}}} end)

    # A derived field holds nothing until a query includes it.
    derived_fields =
      module
      |> Module.get_attribute(:__derived__)
      |> Enum.map(fn {name, _type, _opts} -> {name, %NotIncluded{__meta__: %{field: name}}} end)

    Enum.sort(
      system_attribute_fields ++
        attribute_fields ++ relationship_fields ++ inverse_fields ++ derived_fields
    )
  end

  @doc """
  Validates the given entity struct against its entity type's declarations - attribute types, enum values, required presence, the declared constraint options, and to-one references (required presence, canonical entity id format).
  Returns :ok, or {:error, violations} where violations maps each violating field name to the list of its violation reasons, all violations accumulated.
  On the server, a server-only attribute holding `%Hologram.Entity.ServerOnly{}` is judged as its declared default, or as nil with none - the value `Hologram.DB.create/1` writes for it. In the browser, which never gets a server-only value, a server-only attribute isn't judged at all.
  """
  @spec validate(t) :: :ok | {:error, %{atom => list(atom | {atom, any})}}
  def validate(entity) when is_struct(entity) do
    entity_type = entity.__struct__

    data =
      entity
      |> fill_server_only()
      |> Map.take(validated_field_names(entity_type))

    entity_type
    |> Validator.validate(data)
    |> group_errors()
  end

  @doc """
  Validates the given partial changes (a map or keyword list) against the given entity type's declarations.
  Only present pairs are validated - absence is legal in a partial map, and a nil value is a violation only for a non-optional attribute or reference.
  Returns :ok, or {:error, violations} in the validate/1 shape, all violations accumulated.
  """
  @spec validate(module, %{atom => any} | keyword) ::
          :ok | {:error, %{atom => list(atom | {atom, any})}}
  def validate(entity_type, changes) do
    entity_type
    |> Validator.validate_changes(Map.new(changes))
    |> group_errors()
  end

  # A server-only attribute holds its sentinel in a struct on its way to the client - the page
  # context and a derived field's rows both carry one - so the field admits it beside the declared
  # type.
  defp attribute_field_type_ast(type, opts) do
    sentinel_types =
      if opts[:server_only] == true do
        [remote_type_ast(Entity.ServerOnly)]
      else
        []
      end

    union_types = Enum.concat([attribute_type_asts(type, opts), sentinel_types, [nil]])

    type_union(union_types)
  end

  # The Elixir types an attribute's field holds, from the type its declaration names. An id or a uuid
  # is a string here - the canonical format is a declaration check, not something a type can state.
  # An enum answers with its values rather than with a union of them, so that the field's own
  # union stays flat: a nested one is equivalent but renders as ":x | :y | nil" wrapped in
  # parentheses, and this type is what ExDoc shows on every entity's page.
  defp attribute_type_asts(:boolean, _opts), do: [quote(do: boolean())]
  defp attribute_type_asts(:date, _opts), do: [remote_type_ast(Date)]
  defp attribute_type_asts(:datetime, _opts), do: [remote_type_ast(DateTime)]
  defp attribute_type_asts(:enum, opts), do: Keyword.fetch!(opts, :values)
  defp attribute_type_asts(:float, _opts), do: [quote(do: float())]
  defp attribute_type_asts(:id, _opts), do: [remote_type_ast(Entity, :id)]
  defp attribute_type_asts(:integer, _opts), do: [quote(do: integer())]
  defp attribute_type_asts(:string, _opts), do: [remote_type_ast(String)]
  defp attribute_type_asts(:time, _opts), do: [remote_type_ast(Time)]
  defp attribute_type_asts(:uuid, _opts), do: [remote_type_ast(String)]

  # An entity type with no derived field defines no definition function, which nothing asks of it.
  defp definition_function_clauses([]), do: []

  defp definition_function_clauses(clauses) do
    [
      quote do
        @doc false
        @spec __derived_definition__(atom) :: Derived.definition()
      end
      | clauses
    ]
  end

  defp derived_declaration(name, type, opts, definition, env) do
    Validator.validate_derived_name!(name, env)
    Validator.validate_derived_capture!(name, definition, env)

    definition = Hologram.Derived.function(name, definition, env)

    Hologram.Derived.validate_function!(name, definition, env)

    DerivedExpression.validate_no_unquote!(name, definition, env)

    # Kept while the module body is expanded, before any of it runs, so no accumulator is registered
    # yet.
    functions = Module.get_attribute(env.module, :__derived_functions__, %{})
    ref = map_size(functions)

    Module.put_attribute(
      env.module,
      :__derived_functions__,
      Map.put(functions, ref, {definition, env})
    )

    attribute_reads =
      definition
      |> DerivedExpression.module_attributes()
      |> Map.to_list()

    location = {env.file, env.line}

    quote do
      Entity.__put_derived__(
        __MODULE__,
        unquote(name),
        unquote(type),
        unquote(opts),
        unquote(ref),
        %{unquote_splicing(attribute_reads)},
        unquote(location)
      )
    end
  end

  # A derived field holds the sentinel until a query includes it, and once included what it
  # computes: a value of its type or nil, one row or nil, or a list of rows.
  defp derived_field_type_ast({name, [target], _opts}) do
    {name,
     type_union([{:list, [], [remote_type_ast(target)]}, remote_type_ast(Entity.NotIncluded)])}
  end

  defp derived_field_type_ast({name, type, opts}) when type in @attribute_types do
    union_types =
      Enum.concat([attribute_type_asts(type, opts), [remote_type_ast(Entity.NotIncluded), nil]])

    {name, type_union(union_types)}
  end

  defp derived_field_type_ast({name, target, _opts}) do
    {name, type_union([remote_type_ast(target), remote_type_ast(Entity.NotIncluded), nil])}
  end

  # The function each derived field's definition is built by, one clause per field, emitted once
  # every field is declared. The query stages are macros called through their module, which the import
  # of nothing requires. It also takes the module's own import of the stages out of the clause, where
  # it would conflict with a function of the module named like one.
  defp derived_reflection(module) do
    clauses =
      module
      |> Module.get_attribute(:__derived_bodies__)
      |> Enum.map(fn {name, _args, body} ->
        quote do
          def __derived_definition__(unquote(name)) do
            import Hologram.Query, only: [], warn: false

            Derived.lower(unquote(DerivedExpression.qualify_stages(body)))
          end
        end
      end)

    quote do
      @doc """
      Returns the list of derived field definitions for the compiled entity type, sorted by field name - fields computed for each row from its other fields.
      """
      @spec __derived__() :: list({atom, atom | module | list(module), keyword})
      def __derived__, do: Enum.sort(@__derived__)

      # The derived fields whose function calls a query builder - the build resolves those by
      # following the builder.
      @doc false
      @spec __derived_builder_calls__() :: list(atom)
      def __derived_builder_calls__, do: Enum.sort(@__derived_builder_calls__)

      @doc false
      @spec __derived_locations__() :: %{atom => {String.t(), pos_integer}}
      def __derived_locations__, do: Map.new(@__derived_locations__)

      unquote_splicing(definition_function_clauses(clauses))
    end
  end

  # Reverse-expansion fixpoint - each pass admits the roles extending anything already admitted,
  # so a role reaching the given one through any number of hops ends up in the result.
  defp expand_role_names(names, extends_by_name) do
    expanded =
      Enum.reduce(extends_by_name, names, fn {name, targets}, acc ->
        if Enum.any?(targets, &MapSet.member?(names, &1)) do
          MapSet.put(acc, name)
        else
          acc
        end
      end)

    if MapSet.size(expanded) == MapSet.size(names) do
      Enum.sort(expanded)
    else
      expand_role_names(expanded, extends_by_name)
    end
  end

  defp field_type_asts(module) do
    attribute_field_types =
      module
      |> Module.get_attribute(:__attributes__)
      |> Enum.map(fn {name, type, opts} -> {name, attribute_field_type_ast(type, opts)} end)

    relationship_field_types =
      module
      |> Module.get_attribute(:__relationships__)
      |> Enum.flat_map(&relationship_field_type_asts/1)

    inverse_field_types =
      module
      |> Module.get_attribute(:__inverse_relationships__)
      |> Enum.map(&inverse_field_type_ast/1)

    derived_field_types =
      module
      |> Module.get_attribute(:__derived__)
      |> Enum.map(&derived_field_type_ast/1)

    system_attribute_field_types =
      Enum.map(@system_attributes, fn {name, type, opts} ->
        {name, attribute_field_type_ast(type, opts)}
      end)

    [
      {:__meta__, remote_type_ast(Entity.Metadata)}
      | Enum.concat([
          attribute_field_types,
          relationship_field_types,
          inverse_field_types,
          derived_field_types,
          system_attribute_field_types
        ])
    ]
  end

  defp group_errors(:ok), do: :ok

  defp group_errors({:error, errors}) do
    grouped =
      Enum.group_by(errors, fn {name, _reason} -> name end, fn {_name, reason} -> reason end)

    {:error, grouped}
  end

  # An inverse holds its sentinel when not included, and once included a list of the related type's
  # structs for a set, one struct or nil for a single one.
  defp inverse_field_type_ast({name, [target], _opts}) do
    {name,
     type_union([{:list, [], [remote_type_ast(target)]}, remote_type_ast(Entity.NotIncluded)])}
  end

  defp inverse_field_type_ast({name, target, _opts}) do
    {name, type_union([remote_type_ast(target), remote_type_ast(Entity.NotIncluded), nil])}
  end

  # Lowers the function of each declared derived field, in declaration order. It waits for the end of
  # the module body, since only then is it known which functions the module defines.
  defp lower_derived_fields(%{module: module} = end_env) do
    functions = Module.get_attribute(module, :__derived_functions__, %{})
    defines? = &Module.defines?(module, &1)

    module
    |> Module.get_attribute(:__derived_declarations__)
    |> Enum.reverse()
    |> Enum.each(fn {name, ref, attribute_values} ->
      {definition, env} = Map.fetch!(functions, ref)

      {args, body, builder_call?} =
        DerivedExpression.function(name, definition, env, end_env, defines?, attribute_values)

      Module.put_attribute(module, :__derived_bodies__, {name, args, body})

      if builder_call? do
        Module.put_attribute(module, :__derived_builder_calls__, name)
      end
    end)
  end

  # The reflection of the relationships kept apart from the stored ones - the inverses and where each
  # relationship was declared - generated beside the rest of __before_compile__, in a quote of its
  # own so the one __before_compile__ builds stays within the complexity the project's linter
  # allows.
  defp relationship_reflection(module) do
    # Read here rather than in the generated body: the declarations carry where each was written,
    # which the validation has already spent.
    uniques =
      module
      |> Module.get_attribute(:__uniques__)
      |> Enum.map(fn {fields, opts, _location} -> Model.normalize_unique(fields, opts) end)
      |> Enum.sort()

    quote do
      @doc """
      Returns the list of inverse relationship definitions for the compiled entity type, sorted by relationship name - relationships declared with the inverse option, which store nothing of their own and read the relationship they reverse on the related type.
      """
      @spec __inverse_relationships__() :: list({atom, module | list(module), keyword})
      def __inverse_relationships__, do: Enum.sort(@__inverse_relationships__)

      @doc false
      @spec __relationship_locations__() :: %{atom => {String.t(), pos_integer}}
      def __relationship_locations__, do: Map.new(@__relationship_locations__)

      @doc """
      Returns the keys declared with unique for the compiled entity type, sorted - each a {fields, opts} tuple, fields the list of its field names, attributes and to-one relationships, in the order the declaration names them, and opts the key's options - when: with the fields whose nil leaves a row out of the key, as {field, {:!=, nil}} checks in the key's field order, or none.
      """
      @spec __uniques__() :: list({list(atom), keyword})
      def __uniques__, do: unquote(uniques)
    end
  end

  # The reflection of the stored relationships. A job type's actor points at the app's user entity
  # type, which isn't known while the job type compiles, so its list is resolved at run time and the
  # declared one is kept apart, for a reader with a model of its own to resolve it in or one that runs
  # before the data model is compiled. Hologram.Auth.RoleGrant keeps the same two lists by hand.
  defp relationships_function(module) do
    if Module.defines?(module, {:__is_hologram_job__, 0}) do
      quote do
        @doc false
        @spec __declared_relationships__() ::
                list({atom, module | list(module) | :user_entity, keyword})
        def __declared_relationships__, do: Enum.sort(@__relationships__)

        @doc """
        Returns the list of relationship definitions for the compiled entity type, sorted by relationship name.
        Inverse relationships are listed apart, with the inverse relationship definitions.
        The actor's target is the app's user entity type, and the actor is left out in an app with none.
        """
        @spec __relationships__() :: list({atom, module | list(module), keyword})
        def __relationships__ do
          Entity.resolve_relationships(__declared_relationships__(), Model.user_entity())
        end
      end
    else
      quote do
        @doc """
        Returns the list of relationship definitions for the compiled entity type, sorted by relationship name.
        Inverse relationships are listed apart, with the inverse relationship definitions.
        """
        @spec __relationships__() :: list({atom, module | list(module), keyword})
        def __relationships__, do: Enum.sort(@__relationships__)
      end
    end
  end

  # Spelled with the module ATOM rather than with an alias, so that an entity module's own
  # aliases cannot redirect the name.
  defp remote_type_ast(module, name \\ :t), do: {{:., [], [module, name]}, [], []}

  # A to-many holds its sentinel until a query includes it and a list of the target's structs
  # after. A to-one splits into a reference field and an embed, and the embed admits nil whether
  # or not the reference is optional - a struct built by hand can carry one.
  defp relationship_field_type_asts({name, [target], _opts}) do
    union_types = [{:list, [], [remote_type_ast(target)]}, remote_type_ast(Entity.NotIncluded)]

    [{name, type_union(union_types)}]
  end

  defp relationship_field_type_asts({name, target, _opts}) do
    # A placeholder's type isn't known while the module compiles, so the field admits any struct.
    target_type = if target == :user_entity, do: {:struct, [], []}, else: remote_type_ast(target)
    union_types = [target_type, remote_type_ast(Entity.NotIncluded), nil]

    # The reference field's atom is created by struct_fields/1, called just above in
    # __before_compile__ - this only has to find it.
    reference_name = String.to_existing_atom("#{name}_id")

    [
      {reference_name, type_union([remote_type_ast(Entity, :id), nil])},
      {name, type_union(union_types)}
    ]
  end

  # Walks the list cell by cell rather than through Enum, which raises on an improper list: one
  # whose last tail is not an empty list. Such a tail is stripped like any other term, and whoever
  # writes the list out decides whether it can carry one.
  defp strip_server_only_deep_list([head | tail]) do
    [strip_server_only_deep(head) | strip_server_only_deep_list(tail)]
  end

  defp strip_server_only_deep_list([]), do: []

  defp strip_server_only_deep_list(tail), do: strip_server_only_deep(tail)

  # A type is AST, not data: the field types name other modules' t/0, and those names have to
  # arrive in the entity's module unexpanded - which is why this is built rather than escaped.
  defp struct_type(module) do
    fields =
      module
      |> field_type_asts()
      |> Enum.sort()

    {:%, [], [{:__MODULE__, [], nil}, {:%{}, [], fields}]}
  end

  defp type_union(asts) do
    asts
    |> Enum.reverse()
    |> Enum.reduce(fn ast, acc -> {:|, [], [ast, acc]} end)
  end

  defp lazy_entity_marker(opts) do
    if Keyword.get(opts, :sync_mode) == :lazy do
      [
        quote do
          @doc """
          Returns true to indicate that the callee module is a lazy entity type module (has "use Hologram.Entity, sync_mode: :lazy" directive).

          ## Examples

              iex> __is_hologram_lazy_entity__()
              true
          """
          @spec __is_hologram_lazy_entity__() :: boolean
          def __is_hologram_lazy_entity__, do: true
        end
      ]
    else
      []
    end
  end

  defp user_entity_marker(opts) do
    if Keyword.get(opts, :user) == true do
      [
        quote do
          @doc """
          Returns true to indicate that the callee module is the project's user entity type module (has "use Hologram.Entity, user: true" directive).

          ## Examples

              iex> __is_hologram_user_entity__()
              true
          """
          @spec __is_hologram_user_entity__() :: boolean
          def __is_hologram_user_entity__, do: true
        end
      ]
    else
      []
    end
  end

  defp validate_construction_values!(entity_type, values_map) do
    assigned_derived_name =
      entity_type.__derived__()
      |> Enum.map(fn {name, _type, _opts} -> name end)
      |> Enum.find(&Map.has_key?(values_map, &1))

    if assigned_derived_name do
      raise MisuseError,
        message: Derived.read_only_message(entity_type, assigned_derived_name)
    end

    # Before the relationships, so that a relationship the framework sets isn't answered with advice
    # to set its reference, which is refused too.
    validate_framework_values!(entity_type, values_map)

    assigned_inverse_name =
      entity_type.__inverse_relationships__()
      |> Enum.map(fn {name, _type, _opts} -> name end)
      |> Enum.find(&Map.has_key?(values_map, &1))

    if assigned_inverse_name do
      raise MisuseError,
        message:
          "relationship #{inspect(assigned_inverse_name)} of #{inspect(entity_type)} cannot be assigned at construction - it is an inverse that reads #{describe_inverse(entity_type, assigned_inverse_name)}, so write that instead"
    end

    assigned_relationship_name =
      entity_type.__relationships__()
      |> Enum.map(fn {name, _type, _opts} -> name end)
      |> Enum.find(&Map.has_key?(values_map, &1))

    if assigned_relationship_name do
      raise MisuseError,
        message:
          "relationship #{inspect(assigned_relationship_name)} of #{inspect(entity_type)} cannot be assigned at construction - set a to-one reference via the :#{assigned_relationship_name}_id field, to-many edges via add_relationship"
    end

    :ok
  end

  # A job is enqueued as queued, by whoever is acting, and what happens to it afterwards is the
  # worker's to record - so the fields carrying that are refused here rather than silently
  # overwritten at the write.
  defp validate_framework_values!(entity_type, values_map) do
    framework_name =
      if Reflection.job?(entity_type) do
        Enum.find(Job.framework_field_names(), &Map.has_key?(values_map, &1))
      end

    if framework_name do
      raise MisuseError,
        message:
          "#{inspect(framework_name)} of #{inspect(entity_type)} is set by the framework - a job is enqueued as queued, and the worker records the rest"
    end

    :ok
  end

  defp validated_field_names(entity_type) do
    attribute_names = Enum.map(entity_type.__attributes__(), fn {name, _type, _opts} -> name end)

    reference_names =
      entity_type.__relationships__()
      |> Enum.reject(fn {_name, type, _opts} -> is_list(type) end)
      |> Enum.map(fn {name, _type, _opts} -> String.to_existing_atom("#{name}_id") end)

    attribute_names ++ reference_names
  end
end
