defmodule Hologram.Policy do
  @moduledoc """
  The construct for policies shared by several entity types.

  `use Hologram.Policy` defines a policy module, which holds `role` and `allow` declarations
  written exactly as they are written inside an entity type:

      defmodule MyApp.Policies.AdminManaged do
        use Hologram.Policy

        alias MyApp.Roles.Admin

        allow :read, to: Admin
        allow :update, to: Admin
        allow :delete, to: Admin
      end

  `policy Mod` takes one on, and the taking module keeps declaring its own alongside:

      defmodule MyApp.Invoice do
        use Hologram.Entity

        attribute :number, :string

        policy MyApp.Policies.AdminManaged

        role :admin
        allow :grant_role, to: :admin
        allow :revoke_role, to: :admin
      end

  The canonical order inside an entity type is attributes, relationships, `policy` lines, roles,
  allows. Policy modules compose with the same line - one may take another, to any depth - and an
  entity type taking on the outer one receives the declarations of both.

  A role name is one role, however many places declare it. Every declaration adds to it: `extends`
  targets union, and `granted_to` follows the last declaration that mentions it, a declaration
  omitting the option having no opinion. So a policy can carry a role's extension while the entity
  type adds the creator grant, without either repeating the other:

      # in the policy
      role :owner, extends: :editor

      # in the entity type
      role :owner, granted_to: :creator

      # the entity type's __roles__/0
      [owner: [extends: [:editor], granted_to: :creator]]

  Rules accumulate the same way and are OR'd, so the order of `allow` lines carries no meaning.

  Declarations are evaluated where they are written, so aliases, module attributes and helper
  functions in a policy module mean what they mean there - the taking module receives values,
  not code to re-resolve.
  """

  alias Hologram.Auth.RoleGrant
  alias Hologram.Commons.CryptographicUtils
  alias Hologram.Commons.Types, as: T
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator, as: EntityValidator
  alias Hologram.MisuseError
  alias Hologram.Policy.Expression
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Reflection
  alias Plug.Crypto.KeyGenerator

  @digest_bytes 16

  @cursor_digest_key {__MODULE__, :cursor_digest}

  @digest_key {__MODULE__, :digest}

  @locked_set_links_key {__MODULE__, :locked_set_links}

  @model_facts_key {__MODULE__, :model_facts}

  # The clauses asking about the row after an update's change, by a role or an operation.
  @new_row_checks [:can, :has_role]

  @quantifiers [:all, :any, :none]

  @verdict_digest_bytes 8

  @verdict_operations_key {__MODULE__, :verdict_operations}

  # The operations the framework itself asks about: the four verbs' own and the three gates.
  # Always askable on every entity type, declared or not - default deny answers false.
  # IMPORTANT: Model.frameworkOperations in assets/js/model.mjs is the hand-ported twin, pinned on
  # both tiers - always update both together.
  @framework_operations [:create, :delete, :grant_role, :read, :read_roles, :revoke_role, :update]

  # The operations the framework asks about on job types alone. Any other entity type may use such a
  # word as a name of its own (allow :update, as: :cancel).
  # IMPORTANT: Model.jobOperations in assets/js/model.mjs is the hand-ported twin, pinned on both
  # tiers - always update both together.
  @job_operations [:cancel]

  # The three operations gating the grant lifecycle
  @gate_operations [:grant_role, :read_roles, :revoke_role]

  # The two gate operations whose rules are compiled per role
  @role_operations [:grant_role, :revoke_role]

  defmacro __using__(_opts) do
    EntityValidator.validate_use_policy!(__CALLER__.module)

    quote do
      import Hologram.Policy, only: [allow: 1, allow: 2, policy: 1, role: 1, role: 2]

      @doc """
      Returns true to indicate that the callee module is a policy module (has "use Hologram.Policy" directive).

      ## Examples

          iex> __is_hologram_policy__()
          true
      """
      @spec __is_hologram_policy__() :: boolean
      def __is_hologram_policy__, do: true

      Module.register_attribute(__MODULE__, :__policy_declarations__, accumulate: true)
      Module.register_attribute(__MODULE__, :__policy_declaration_sources__, accumulate: true)

      @before_compile Hologram.Policy
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    declarations =
      env.module
      |> Module.get_attribute(:__policy_declarations__)
      |> Enum.reverse()

    declaration_sources =
      env.module
      |> Module.get_attribute(:__policy_declaration_sources__)
      |> Enum.reverse()

    quote do
      @doc """
      Returns the role and allow declarations of the callee policy module, in declaration order.
      A role declaration is a {:role, name, opts} tuple and an allow declaration is an {:allow, operation, spec} tuple.
      """
      @spec __declarations__() :: list(tuple)
      def __declarations__, do: unquote(Macro.escape(declarations))

      @doc false
      @spec __declaration_sources__() :: list(module)
      def __declaration_sources__, do: unquote(Macro.escape(declaration_sources))
    end
  end

  @doc false
  @spec __take__(module, module) :: :ok
  def __take__(module, policy_module) do
    validate_policy_module!(module, policy_module)

    policy_module.__declarations__()
    |> Enum.zip(policy_module.__declaration_sources__())
    |> Enum.each(fn {declaration, source} -> replay(module, declaration, source) end)
  end

  @doc """
  Accumulates the given policy declaration, for replay into the entity types taking this policy on.

  Takes the same operation and spec as `Hologram.Entity.allow/2`.
  """
  @spec allow(atom, T.opts()) :: Macro.t()
  defmacro allow(operation, spec \\ []) do
    spec = Expression.spec(operation, spec, __CALLER__)

    quote do
      operation = unquote(operation)
      spec = unquote(spec)

      EntityValidator.validate_allow!(__MODULE__, operation, spec)

      @__policy_declarations__ {:allow, operation, spec}
      @__policy_declaration_sources__ __MODULE__
    end
  end

  @doc """
  Takes on the roles and rules of the given policy module.

  Can be written in an entity type or in another policy module, to any depth. The declarations are
  copied in where the line is written, so they land in the taking module exactly as locally written
  ones do, and a role name declared on both sides is one role.
  """
  @spec policy(module) :: Macro.t()
  defmacro policy(module) do
    quote do
      # The require is load-bearing: it states a COMPILE-TIME dependency on the policy module,
      # which is what makes Elixir recompile this module when that policy changes. The
      # declarations are copied at compile time, so an out-of-date taker would silently carry
      # stale roles and rules. A bare alias passed as a function argument is only a runtime
      # reference, and an export dependency would not help either - a policy's declarations
      # change without its exported functions changing.
      require unquote(module)

      Hologram.Policy.__take__(__MODULE__, unquote(module))
    end
  end

  @doc """
  Accumulates the given role declaration, for replay into the entity types taking this policy on.

  Takes the same name and options as `Hologram.Entity.role/2`.
  """
  @spec role(atom, T.opts()) :: Macro.t()
  defmacro role(name, opts \\ []) do
    quote do
      name = unquote(name)
      opts = unquote(opts)

      EntityValidator.validate_role!(__MODULE__, name, opts)

      @__policy_declarations__ {:role, name, opts}
      @__policy_declaration_sources__ __MODULE__
    end
  end

  @doc """
  Builds the compiled policy of the given entity type: a map of operation to the list of rules granting it, in declaration order.

  The grant store's own policy is framework-supplied rather than declared: a user always sees
  the grants they hold, and sees others' grants on an entity when they hold one of that entity
  type's read-grants roles.

  A rule holds the predicate clauses of its allow line - triples, and a `{:or, alternatives}` clause
  for a condition written with `or` - its grant references, and its delegation as {operation,
  chain}, the operation it asks of the related row and the to-one relationships followed to that
  row, in order - one for a relationship, several for a path - nil when the line has none.
  Predicates carry the actor sentinel in value position where the declaration called user_id(),
  and a `{:logged_in}` clause where it called logged_in(), at any depth.
  Grant references are extends-expanded, so a reference to a role also names every role carrying it:
  own roles as {:own, role names}, another entity type's roles as {:type, entity type, role names},
  a related instance's roles as {:rel, chain, role names} - the chain of to-one relationships to
  that row, one for a relationship and several for a path - and global role modules as
  {:global, role modules} - nil when the line has none. The grant store's framework-supplied rules
  carry a fifth kind no declaration can spell, {:named, entity type, role names}: roles held on
  the entity a grant row names or on its whole type.
  A rule grants its operation when its predicates hold, one of its grant references is held, and the
  related row grants the operation its delegation names - and a policy grants its operation when any
  of its rules does.
  A named line (`as:`) is keyed under its name as well as its operation, so a name is asked the way
  an operation is - by can?, and by a delegation naming it. For a grant lifecycle line the name
  holds the line's per-role rules.
  An update line limited to some fields (`only:` or `except:`) is keyed under `{:update, field}` for
  each field it covers, and not under :update, which holds the lines covering the whole row - so
  `can?(user, :update, row)` and a delegation asking :update count those alone. A field key exists
  only for a field some limited line covers, and holds the limited lines alone: the rules covering a
  field are its key's together with :update's (see `field_rules/2`).
  The grant lifecycle operations grant_role and revoke_role are compiled per role: a line naming a
  role, or a list of them, yields one {operation, role} key per role, and a bare line yields one per
  declared role its holders may cover - a holder's own role and every role it extends, so nobody is
  qualified above what they hold. The bare key is then the union of the per-role rules, answering
  whether the acting user may grant (or revoke) some role at all.

  Raises while the data model is under a hold (see `Hologram.Entity.Model.ensure_released!/0`): the
  policy is read from the loaded module, which may be ahead of the validated model.
  """
  @spec build(module) :: %{
          Entity.operation() =>
            list(%{
              optional(:exact) => %{predicates: list(tuple)},
              predicates: list(tuple),
              to: list(tuple) | nil,
              via: {Entity.operation(), list(atom)} | nil
            })
        }
  def build(RoleGrant), do: %{read: role_grant_read_rules()}

  def build(entity_type) do
    Model.ensure_released!()

    entity_type.__policies__()
    |> Enum.flat_map(fn {operation, to, via, predicates, name, fields} ->
      rule = line_rule(entity_type, operation, to, via, predicates)

      keyed_rules = keyed_rules(entity_type, operation, fields, rule)

      keyed_rules ++ named_rules(name, keyed_rules)
    end)
    |> Enum.group_by(fn {operation, _rule} -> operation end, fn {_operation, rule} -> rule end)
    |> put_role_operation_unions()
  end

  @doc """
  Returns the rules of the given compiled policy that cover the given field of an update: the ones
  of the limited update lines covering it, then the ones covering the whole row.
  """
  @spec field_rules(map, atom) :: list(map)
  def field_rules(policy, field) do
    Map.get(policy, {:update, field}, []) ++ Map.get(policy, :update, [])
  end

  # Whether a rule the given operation of the given entity type is judged by reads a server-only
  # attribute (see reads_server_only?/2), the clauses it reads the row after a change with included
  # (see read_clauses/1). An update, whole or of some fields, counts every update line's rules,
  # since a field is judged by its own lines' and the whole row's. An operation of no shape the
  # policy keys holds no rules, so it reads none.
  @doc false
  @spec operation_reads_server_only?(module, any) :: boolean
  def operation_reads_server_only?(entity_type, operation) do
    entity_type
    |> build()
    |> Enum.filter(fn {key, _rules} -> judges_operation?(key, operation) end)
    |> Enum.flat_map(fn {_key, rules} -> rules end)
    |> Enum.flat_map(&standing_clauses(read_clauses(&1)))
    |> Enum.any?(&reads_server_only?(entity_type, &1))
  end

  # The clauses a line's condition builds: an update line's are read with the row after the change
  # one level above the rule's own row, which is what new() lowers to.
  @doc false
  @spec condition_clauses(module, Entity.operation(), Query.policy_predicates(), list) ::
          list(Query.policy_clause())
  def condition_clauses(entity_type, operation, predicates, hints \\ [])

  def condition_clauses(entity_type, :update, predicates, hints),
    do: Stage.new_row_triples!(entity_type, predicates, hints)

  def condition_clauses(entity_type, _operation, predicates, hints),
    do: Stage.predicate_triples!(entity_type, predicates, hints)

  # The given predicates of a rule as a browser sees them, read on the rows of the given types,
  # nearest first - the rule's own row alone outside any quantifier: every part no client may see
  # replaced by :server_only, which the build renders as the marker a client answers as unknown.
  # That is each predicate reading a server-only attribute - of the row it is read on, of one a path
  # leads to, or of a row above inside a quantifier - by its name or by an attribute operand, and
  # each quantifier over a derived set, whose rows a client never holds, so what its condition
  # compares stays hidden too. The bundle and the public digests both read this (see digest/1 and
  # verdict_key/2), so the digests move exactly when what a client holds of the rules does.
  # Every part this hides has its client answer wait for the operation's verdict, so
  # reads_server_only?/2 and deciding_clause?/2 must find it too, or the operation gets no verdict
  # and the client never grants it.
  @doc false
  @spec masked_predicates(list(module), list(tuple)) :: list(tuple | :server_only)
  def masked_predicates(types, predicates) do
    Enum.map(predicates, &masked_clause(types, &1))
  end

  # The type of the rows of the set a quantifier's source leads to, from the row it is read on - the
  # row the quantifier is about, the nearest of the given types, or the row that many out.
  @doc false
  @spec quantified_type(atom | list(atom) | {:outer, non_neg_integer, list(atom)}, list(module)) ::
          module
  def quantified_type({:outer, levels, hops}, types) do
    types
    |> Enum.at(levels)
    |> Derived.path_target(hops)
  end

  def quantified_type(hops, [entity_type | _types_above]),
    do: Derived.path_target(entity_type, hops)

  @doc """
  Returns the given entity type modules that declare no allow lines, sorted.

  Such an entity type is statically dead under default deny - every query against it returns
  nothing, whatever the acting user holds. The grant store is never listed: its policy is
  framework-supplied rather than declared.
  """
  @spec dead_entity_types(list(module)) :: list(module)
  def dead_entity_types(entity_types) do
    entity_types
    |> Enum.filter(&(&1 != RoleGrant and &1.__policies__() == []))
    |> Enum.sort_by(&inspect/1)
  end

  @doc """
  Returns whether the given clause of a rule of the given entity type and operation is a deciding
  one: a quantifier whose clause tree holds a `none`, an `all` or a quantifier whose source runs
  through a derived field holding rows - itself, or one in its condition at any depth - or whose
  condition reads a derived field holding a value that reads a related set, or any clause, a
  predicate included, reading a server-only attribute - the row's own, one a path or a quantifier's
  set leads to, or one an attribute operand or an outer name reads - or, in a read rule, any clause
  reading a row of a type no session may read (see `readable_type?/1`) along its paths and sets. A
  client can't answer such a clause, so the server sends its verdict on the operation the clause's
  rule grants (see `verdict_operations/1` and `Hologram.Auth.verdicts/2`): the rows a client holds
  of a set can't decide one for certain - a bounded or filtered set computed over the rows it holds
  can hold rows the server's doesn't, so not even an `any` over one, and a count it can't compute
  at all - it never holds a server-only value, and it never holds a row of a type nobody may read.
  A rule for any other operation reading such a row fails the build instead, unless the clause is
  deciding for another reason (see `Hologram.Policy.Validator`): a client checks those on the
  structs its own actions change, which no verdict on the stored row answers. The name dates from
  when only quantifiers were. Only the `:read` key counts as a read rule here:
  a named read line's rules under its name read the rows a browser holds, like any other check.

  A read rule's role reference, given as `{:to, reference}`, is a deciding one when it reads a row
  of a type no session may read: a reference two or more relationships away reads the rows before
  its last relationship, whose last reference holds the id the role is held on. So is a read rule's
  delegation, given as `{:via, {operation, chain}}`, whose chain passes a row of such a type, the
  row it leads to included: the client could ask no rule of that row.
  """
  @spec deciding_quantifier?(module, Entity.operation(), tuple) :: boolean
  def deciding_quantifier?(entity_type, operation, {:to, _reference} = item) do
    operation == :read and reads_unreadable_type?(entity_type, item)
  end

  def deciding_quantifier?(entity_type, operation, {:via, {_delegated_operation, chain}}) do
    operation == :read and readable_prefix(entity_type, chain) != chain
  end

  def deciding_quantifier?(entity_type, operation, clause) do
    deciding_clause?(clause, [entity_type]) or reads_set_value?(entity_type, clause) or
      reads_server_only?(entity_type, clause) or
      (operation == :read and reads_unreadable_type?(entity_type, clause))
  end

  @doc """
  Returns what the given via option of an allow line for the given operation delegates, as
  {operation, chain}: the chain is the to-one relationships followed to the related row, in order -
  one for a relationship, several for a path. A relationship or a path asks the related row the
  same operation, and an {operation, relationship} tuple, around a relationship or a path, names the
  one it asks. Returns nil for a line that delegates nothing.
  """
  @spec delegation(Entity.operation(), atom | list(atom) | {atom, atom | list(atom)} | nil) ::
          {atom, list(atom)} | nil
  def delegation(_operation, nil), do: nil

  def delegation(_operation, {delegated_operation, relationship}),
    do: {delegated_operation, chain(relationship)}

  def delegation(operation, relationship), do: {operation, chain(relationship)}

  @doc """
  Returns the digest identifying the rules of the project's compiled data model (see `digest/1`).

  Cached, with the model facts: every client arriving to sync is asked about it. Raises while the
  data model is under a hold (see `Hologram.Entity.Model.ensure_released!/0`).
  """
  @spec digest() :: String.t()
  def digest do
    Model.ensure_released!()

    case :persistent_term.get(@digest_key, nil) do
      nil ->
        rules_digest = digest(Model.entity_types())

        :persistent_term.put(@digest_key, rules_digest)

        rules_digest

      rules_digest ->
        rules_digest
    end
  end

  @doc """
  Returns the digest identifying what decides who may do what to the rows of the given entity
  types - a lowercase hex string of the truncated SHA-256 of a pinned encoding, so a build and the
  node running it agree across OTP releases.

  It covers what the data model digest leaves out on purpose and the rules read: each type's rules
  as a browser sees them and the operations they name, each operation the server sends its verdict
  on with the types its rules read, the definitions of the derived fields the rules read, and the
  inverse relationships their chains walk. A derived field or an inverse no rule reads is left out,
  so changing one moves no digest. Rules are OR'd, so their order within an operation, and the order
  of the types, move nothing either.

  A browser sees a rule with every part reading a server-only attribute, and every quantifier over
  a derived set, hidden (see `masked_predicates/2`), so a change to a hidden compared value moves no
  digest, and the digest lets nobody check a guess of one. Only `cursor_digest/0` moves with it.
  """
  @spec digest(list(module)) :: String.t()
  def digest(entity_types) do
    entity_types
    |> rules_binary(true)
    |> CryptographicUtils.short_digest(@digest_bytes)
  end

  @doc """
  Returns the digest a cursor names the rules of the project's compiled data model by (see
  `cursor_digest/1`).

  Cached, with the model facts: every returning client is asked about it. Raises while the data
  model is under a hold (see `Hologram.Entity.Model.ensure_released!/0`), and when no secret key
  base resolves (see `Hologram.secret_key_base/0`).
  """
  @spec cursor_digest() :: String.t()
  def cursor_digest do
    Model.ensure_released!()

    case :persistent_term.get(@cursor_digest_key, nil) do
      nil ->
        rules_digest = cursor_digest(Model.entity_types())

        :persistent_term.put(@cursor_digest_key, rules_digest)

        rules_digest

      rules_digest ->
        rules_digest
    end
  end

  # The digest a cursor names the rules of the given entity types by: what `digest/1` covers, as a
  # lowercase hex string of the truncated HMAC-SHA256 keyed by the app's secret key base. Only the
  # server can compute it, so a client holding a cursor cannot check a guess of the rules against
  # it - not even of a compared value the browser never sees.
  @doc false
  @spec cursor_digest(list(module)) :: String.t()
  def cursor_digest(entity_types) do
    # The label still says hash, because it goes into the key: another one would change every
    # digest.
    key = KeyGenerator.generate(Hologram.secret_key_base(), "hologram policy hash")

    CryptographicUtils.short_hmac(key, rules_binary(entity_types, false), @digest_bytes)
  end

  # The pinned encoding of the given entity types' rules both digests are taken over, so a build and
  # the node running it agree across OTP releases - masked, as a browser sees them, or whole (see
  # rules_term/2).
  defp rules_binary(entity_types, masked?) do
    entity_types
    |> Map.new(&{&1, rules_term(&1, masked?)})
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
  end

  @doc """
  Returns the given global role module together with every global role module of the project's
  data model whose extends chain reaches it, sorted.

  A reference to a role module is satisfied by every module in the returned list. The sweep is
  model-wide: role modules resolve globally, so a reference means the same thing in every entity
  type.
  """
  @spec expand_global_role(module) :: list(module)
  def expand_global_role(role_module) do
    expand_global_role_modules(MapSet.new([role_module]), model_facts().extends_by_role_module)
  end

  @doc """
  Returns the given global role module together with every one of the given role modules whose
  extends chain reaches it, sorted.

  Only the given modules are swept, so a module extending the role that is not among them is left
  out.
  """
  @spec expand_global_role(module, list(module)) :: list(module)
  def expand_global_role(role_module, role_modules) do
    extends_by_module = Map.new(role_modules, &{&1, &1.__extends__()})

    expand_global_role_modules(MapSet.new([role_module]), extends_by_module)
  end

  @doc """
  Returns the operations the framework itself asks about on every entity type, sorted: the four verbs' own (create, delete, read, update) and the three grant lifecycle gates (grant_role, read_roles, revoke_role).

  Every entity type can be asked about each of them, declared or not - an undeclared one is denied by default rather than refused as unknown. A job type has more, see `framework_operations/1`.
  """
  @spec framework_operations() :: list(atom)
  def framework_operations, do: @framework_operations

  @doc """
  Returns the operations the framework itself asks about on the given entity type, sorted: the ones every entity type has (see `framework_operations/0`), and on a job type the ones job types alone have (see `job_operations/0`).
  """
  @spec framework_operations(module) :: list(atom)
  def framework_operations(entity_type) do
    if Reflection.job?(entity_type) do
      Enum.sort(@framework_operations ++ @job_operations)
    else
      @framework_operations
    end
  end

  @doc """
  Returns the own roles qualifying their holders to grant some role on the given entity type, sorted.

  These are the extends-expanded own roles across its allow :grant_role rules - empty when the entity
  type declares none, which leaves granting on it to the trusted tier.
  """
  @spec grant_role_qualifying_roles(module) :: list(atom)
  def grant_role_qualifying_roles(entity_type) do
    own_role_names(entity_type, :grant_role)
  end

  @doc """
  Returns the own roles qualifying their holders to grant the given role on the given entity type, sorted.

  These are the extends-expanded own roles of its allow :grant_role rules covering that role - empty
  when no rule covers it.
  """
  @spec grant_role_qualifying_roles(module, atom) :: list(atom)
  def grant_role_qualifying_roles(entity_type, role_name) do
    own_role_names(entity_type, {:grant_role, role_name})
  end

  # The names the given entity type's update lines carry, sorted.
  @doc false
  @spec update_names(module) :: list(atom)
  def update_names(entity_type) do
    names =
      for {:update, _to, _via, _predicates, name, _fields} <- entity_type.__policies__(),
          name != nil,
          uniq: true,
          do: name

    Enum.sort(names)
  end

  # The given names of a write's values as allow lines name them: an attribute by its name, a to-one
  # by its relationship's rather than its reference field's.
  @doc false
  @spec changed_field_names(module, list(atom)) :: list(atom)
  def changed_field_names(entity_type, names) do
    reference_names =
      for {name, type, _opts} <- entity_type.__relationships__(),
          not is_list(type),
          into: %{},
          do: {String.to_existing_atom("#{name}_id"), name}

    Enum.map(names, &Map.get(reference_names, &1, &1))
  end

  # Whether a rule covering one of the given fields of an update reads the row after the change.
  @doc false
  @spec judges_change?(module, list(atom)) :: boolean
  def judges_change?(entity_type, fields) do
    policy = build(entity_type)

    Enum.any?(fields, fn field ->
      policy
      |> field_rules(field)
      |> Enum.any?(&Map.has_key?(&1, :exact))
    end)
  end

  @doc """
  Returns the chains `related_chains/2` returns for the given operation of the given entity type
  that a client answers from the rows it holds, sorted: those its rules read outside any deciding
  clause, role reference or delegation (see `deciding_quantifier?/3`), whose sets and paths and the
  rows on the way to them the server's verdict answers over the rows as stored. A delegation's are
  those of the operation it asks the related row, the delegation's own chain among them.

  Takes a validated data model, for the reason `related_chains/1` does.
  """
  @spec held_chains(module, Entity.operation()) :: list(list(atom))
  def held_chains(entity_type, operation) do
    entity_type
    |> build()
    |> Map.get(operation, [])
    |> Enum.flat_map(&rule_chains(entity_type, &1, {:held, operation}))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the operations the framework asks about on job types alone, sorted: cancel, which says who may cancel a job.

  Only a job type's allow lines can grant one. Any other entity type may carry the word as a name (`as:`).
  """
  @spec job_operations() :: list(atom)
  def job_operations, do: @job_operations

  @doc """
  Returns the chains the rule of one allow line of the given entity type reads that a client
  answers from the rows it holds, sorted - what `held_chains/2` returns for a key, for one line as
  `__policies__/0` lists it. Several lines can share a key, like the limited update lines covering
  one field, and this tells which of them reads a chain.

  Takes a validated data model, for the reason `related_chains/1` does.
  """
  @spec line_held_chains(module, tuple) :: list(list(atom))
  def line_held_chains(entity_type, {operation, to, via, predicates, _name, _fields}) do
    entity_type
    |> rule_chains(line_rule(entity_type, operation, to, via, predicates), {:held, operation})
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the set links of the project's compiled data model a row joining could turn some rule's
  grant into a refusal through - read by a none or an all whose truth helps the rule, or by an any
  whose truth hurts it, inside a none (see `Hologram.Query.Stage.joining_row_refuses?/2`) - each as
  how a row joins the set: `{:reference, entity type, reference field, owner type}` for a row of the
  entity type whose reference field names the owner row, and `{:edge, entity type, relationship,
  side, owner type}` for a pair added to the entity type's to-many relationship, whose `:source` or
  `:target` id names the owner row. A source ending at a derived set names its links whatever the
  quantifier, and so does every set its definition reads, through its queries' chains, the
  quantifiers in its conditions and filters and the derived fields those read, at both polarities.

  Cached for the lifetime of the runtime and derived on the first call, like the model facts. Raises
  while the data model is under a hold, as `build/1` does.
  """
  @spec locked_set_links() :: MapSet.t()
  def locked_set_links do
    Model.ensure_released!()

    case :persistent_term.get(@locked_set_links_key, nil) do
      nil ->
        links = locked_set_links(Model.entity_types())

        :persistent_term.put(@locked_set_links_key, links)

        links

      links ->
        links
    end
  end

  @doc """
  Returns the set links of the given entity types' rules as `locked_set_links/0` does.
  """
  @spec locked_set_links(list(module)) :: MapSet.t()
  def locked_set_links(entity_types) do
    for entity_type <- entity_types,
        {_operation, rules} <- build(entity_type),
        rule <- rules,
        link <- rule_links(entity_type, read_clauses(rule)),
        into: MapSet.new(),
        do: link
  end

  @doc """
  Returns the key the given entity operation is baked under for the client: an atom as its name, and a per-role grant lifecycle operation or a field of an update as the two names joined by a colon - a field key always starts with update:, and no role or allow line name can contain a colon, so no two keys spell alike.

  The client builds the same key in operationKey in assets/js/elixir/hologram/auth.mjs - a hand-ported pair, so a change here is a change there.
  """
  @spec operation_key(Entity.operation()) :: String.t()
  def operation_key(operation) when is_atom(operation), do: Atom.to_string(operation)

  def operation_key({name, role_name}), do: "#{name}:#{role_name}"

  @doc """
  Returns the entity types the rules of the given operation of the given entity type read, sorted:
  those `verdict_reads/2` gives each of their items - every clause standing in their predicates,
  role reference and delegation, deciding or not (see `deciding_quantifier?/3`). The operation's
  rules are the ones `operation_rules/2` gives. A client takes the server's verdict on the
  operation as current only while none of its own unanswered writes names one of them, since any
  part of the rules can move the answer.
  """
  @spec operation_reads(module, Entity.operation()) :: list(module)
  def operation_reads(entity_type, operation) do
    entity_type
    |> build()
    |> operation_rules(operation)
    |> Enum.flat_map(&rule_items/1)
    |> Enum.flat_map(&verdict_reads(entity_type, &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the rules of the given compiled policy that `Hologram.Auth.can?/3` reads for the given
  operation, an update naming one field at most: for a field of an update, those of the limited
  update lines covering it and those covering the whole row (see `field_rules/2`), and for any
  other operation its own.
  """
  @spec operation_rules(map, atom | {atom, atom}) :: list(map)
  def operation_rules(policy, {:update, field}) when is_atom(field),
    do: field_rules(policy, field)

  def operation_rules(policy, operation), do: Map.get(policy, operation, [])

  @doc """
  Returns the chains of relationship names the given entity type's conditions on the row after a change walk, sorted, which no dependency edge names since they judge no stored row. A role or an operation asked of that row counts up to the row before its target: a role's target declares it, and a target declaring no rule is one no client holds a row of.
  """
  @spec new_row_chains(module) :: list(list(atom))
  def new_row_chains(entity_type) do
    entity_type
    |> build()
    |> Map.values()
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.filter(&Map.has_key?(&1, :exact))
    |> Enum.flat_map(fn %{exact: %{predicates: predicates}} = rule ->
      new_row_read_chains(entity_type, read_clauses(rule)) ++ new_row_check_hops(predicates)
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The clauses among the given ones asking about the row after the change by a role or an
  # operation, those in a disjunction's alternatives included.
  @doc false
  @spec new_row_checks(list(tuple)) :: list(tuple)
  def new_row_checks(clauses) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} -> Enum.flat_map(alternatives, &new_row_checks/1)
      {check, {_asked, _chain}} = clause when check in @new_row_checks -> [clause]
      _clause -> []
    end)
  end

  # The given clauses of an update line as what they read on the stored row: a name of the row after
  # the change spelled as the same name of the rule's own row, which has the same type and the same
  # chains - so whatever asks what a clause reads takes it as it takes any other.
  @doc false
  @spec stored_spelling(list(tuple)) :: list(tuple)
  def stored_spelling(clauses), do: stored_spelling(clauses, 0)

  @doc """
  Returns the operations the given entity type can be asked about, sorted: the framework's own for the type (see `framework_operations/1`), and every name an allow line carries - its own lines and the ones taken from its policy modules alike, since both land in __policies__/0.
  """
  @spec operations(module) :: list(atom)
  def operations(entity_type) do
    entity_type.__policies__()
    |> Enum.map(fn {_operation, _to, _via, _predicates, name, _fields} -> name end)
    |> Enum.reject(&is_nil/1)
    |> Enum.concat(framework_operations(entity_type))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the fields an allow line can cover on the given entity type, sorted: its declared
  attributes and its relationships, a to-one by its relationship name - the names `only:` and
  `except:` take and `can?(user, {:update, field}, row)` asks about. Inverses, derived fields and
  system attributes are left out, since no update sets them, and so are a job type's
  framework-owned fields (`Hologram.Job.framework_field_names/0`), the framework's to set: no
  update can change one.
  """
  @spec update_fields(module) :: list(atom)
  def update_fields(entity_type) do
    framework_names =
      if Reflection.job?(entity_type), do: Hologram.Job.framework_field_names(), else: []

    declared = entity_type.__attributes__() ++ entity_type.__relationships__()
    names = for {name, _type, _opts} <- declared, name not in framework_names, do: name

    Enum.sort(names)
  end

  @doc """
  Returns the own roles whose holders see the grants others hold on the given entity type, sorted.

  These are the extends-expanded own roles of its allow :read_roles rules together with every role
  qualifying to grant or revoke on it - a declared line adds readers, so nobody can change a list
  they cannot see. A holder sees the grants on the row they hold the role on, or on every row of
  the type when they hold it on the whole type.
  """
  @spec read_roles_qualifying_roles(module) :: list(atom)
  def read_roles_qualifying_roles(entity_type) do
    [
      own_role_names(entity_type, :read_roles),
      grant_role_qualifying_roles(entity_type),
      revoke_role_qualifying_roles(entity_type)
    ]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the global role modules whose holders see the grants others hold on the given entity type, sorted.

  These are the extends-expanded role modules named as holders by its allow :read_roles rules and
  by its allow :grant_role and :revoke_role rules - the same rule as for own roles: whoever can
  change the list can see it.
  """
  @spec read_roles_qualifying_role_modules(module) :: list(module)
  def read_roles_qualifying_role_modules(entity_type) do
    @gate_operations
    |> Enum.flat_map(&global_role_modules(entity_type, &1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns whether some session may read rows of the given entity type: it has read rules, its own
  lines or the ones taken from its policy modules. The grant store's are supplied by the framework.
  No client ever holds a row of a type without them.

  Read off the declarations rather than the built rules: a page render asks it for every type its
  queries' rules read.
  """
  @spec readable_type?(module) :: boolean
  def readable_type?(RoleGrant), do: true

  def readable_type?(entity_type) do
    Enum.any?(
      entity_type.__policies__(),
      &match?({:read, _to, _via, _predicates, _name, _fields}, &1)
    )
  end

  @doc """
  Returns the relationships of the given chain, read from a row of the given entity type, before
  its first hop to a type no session may read (see `readable_type?/1`): the part of it a client can
  hold rows along. Past that type no client gets a row: a client answers a read rule's condition,
  role reference or delegation reading it as unknown, and the server's verdict on the operation
  answers the rule.
  """
  @spec readable_prefix(module, list(atom)) :: list(atom)
  def readable_prefix(entity_type, chain) do
    chain
    |> Enum.scan({entity_type, nil}, fn name, {type, _name} ->
      {Entity.related_type(type, name), name}
    end)
    |> Enum.take_while(fn {type, _name} -> readable_type?(type) end)
    |> Enum.map(fn {_type, name} -> name end)
  end

  @doc """
  Returns the chains of relationship names whose rows the given entity type's rules read, across
  every operation, sorted: every row along a path in a condition, every set a quantifier reads and
  the rows along its source - a to-many or an inverse holding them all - the rows before the last
  relationship of a role reference - its last reference id is read off the row before it - and the
  row a delegation leads to, with everything the delegated operation's rules read through it,
  prefixed with the delegation's chain. A set a derived field holds is left out, since the browser
  answers a quantifier over one as unknown and the server's verdict on the operation answers the
  rule.

  A chain is followed hop by hop, so the rows these chains lead to are what a client needs beside a
  row it holds to answer the type's rules over it. Rules reading only the row itself, the grant
  store, a whole type or the app-wide roles give none.

  Takes a validated data model: the walk follows delegation to its end, so a via cycle would not
  terminate - Hologram.Policy.Validator refuses one before anything reads the model.
  """
  @spec related_chains(module) :: list(list(atom))
  def related_chains(entity_type) do
    # One build, each rule walked once: a rule can sit under several keys - every field a limited
    # line covers, a line's name, a role operation's union.
    entity_type
    |> build()
    |> Map.values()
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.flat_map(&rule_chains(entity_type, &1, :all))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the chains of relationship names whose rows the given entity type's rules for the given
  operation read, sorted - the chains `related_chains/1` returns, for one operation. A
  delegation's chains are those of the operation it asks the related row, whatever operation
  delegates. An operation with no rules gives none.

  Takes a validated data model, for the reason `related_chains/1` does.
  """
  @spec related_chains(module, Entity.operation()) :: list(list(atom))
  def related_chains(entity_type, operation) do
    entity_type
    |> build()
    |> Map.get(operation, [])
    |> Enum.flat_map(&rule_chains(entity_type, &1, :all))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc false
  @spec reset_model_facts_cache() :: :ok
  def reset_model_facts_cache do
    :persistent_term.erase(@cursor_digest_key)
    :persistent_term.erase(@digest_key)
    :persistent_term.erase(@locked_set_links_key)
    :persistent_term.erase(@model_facts_key)
    :persistent_term.erase(@verdict_operations_key)

    :ok
  end

  @doc """
  Returns the own roles qualifying their holders to revoke some role on the given entity type, sorted.

  These are the extends-expanded own roles across its allow :revoke_role rules - empty when the
  entity type declares none, which leaves revoking on it to the trusted tier.
  """
  @spec revoke_role_qualifying_roles(module) :: list(atom)
  def revoke_role_qualifying_roles(entity_type) do
    own_role_names(entity_type, :revoke_role)
  end

  @doc """
  Returns the own roles qualifying their holders to revoke the given role on the given entity type, sorted.

  These are the extends-expanded own roles of its allow :revoke_role rules covering that role - empty
  when no rule covers it.
  """
  @spec revoke_role_qualifying_roles(module, atom) :: list(atom)
  def revoke_role_qualifying_roles(entity_type, role_name) do
    own_role_names(entity_type, {:revoke_role, role_name})
  end

  @doc """
  Refuses an operation the given entity type cannot be asked about, or returns :ok.

  A framework operation of the entity type always passes (see `framework_operations/1`). An atom passes when an allow line on the entity type carries it as its name (`as:`). A {:grant_role, role} or {:revoke_role, role} tuple passes when the entity type declares the role, and an {:update, field} or {:update, fields} tuple when every field it names is one of `update_fields/1` - a list naming at least one. Anything else raises Hologram.MisuseError naming what the entity type does declare - so a typo or a renamed operation fails at the line that asks, on the tier asking, instead of being denied as if the rules had been consulted.

  The client mirrors the same refusals in validateOperation in assets/js/model.mjs - a hand-ported pair, so a change here is a change there.
  """
  @spec validate_operation!(module, Entity.operation()) :: :ok
  def validate_operation!(_entity_type, operation) when operation in @framework_operations,
    do: :ok

  def validate_operation!(entity_type, operation) when is_atom(operation) do
    if operation in operations(entity_type) do
      :ok
    else
      raise MisuseError, message: unknown_operation_message(entity_type, operation)
    end
  end

  def validate_operation!(entity_type, {name, role_name} = operation)
      when name in @role_operations do
    declared_names = Keyword.keys(entity_type.__roles__())

    if role_name in declared_names do
      :ok
    else
      raise MisuseError,
        message:
          "unknown role #{inspect(role_name)} in #{inspect(operation)} for #{inspect(entity_type)} - #{declared_roles_description(declared_names)}"
    end
  end

  def validate_operation!(entity_type, {:update, []} = operation) do
    raise MisuseError,
      message:
        "unknown operation #{inspect(operation)} for #{inspect(entity_type)} - {:update, fields} names at least one field"
  end

  def validate_operation!(entity_type, {:update, field_names} = operation)
      when is_list(field_names) do
    if List.improper?(field_names) do
      raise MisuseError, message: unknown_tuple_message(entity_type, operation)
    end

    Enum.each(field_names, &validate_update_field!(entity_type, operation, &1))
  end

  def validate_operation!(entity_type, {:update, field_name} = operation)
      when is_atom(field_name) do
    validate_update_field!(entity_type, operation, field_name)
  end

  def validate_operation!(entity_type, operation) when is_tuple(operation) do
    raise MisuseError, message: unknown_tuple_message(entity_type, operation)
  end

  # Nothing production reaches here - can?/3 refuses a shape this far off before asking, and a
  # via: option names an atom - but this function is public, and its docstring promises a
  # Hologram.MisuseError for anything else.
  def validate_operation!(entity_type, operation) do
    raise MisuseError,
      message:
        "unknown operation #{inspect(operation)} for #{inspect(entity_type)} - an entity operation is an atom, {:grant_role, role} / {:revoke_role, role} or {:update, field} / {:update, fields}"
  end

  @doc """
  Returns the key the server's verdict on the given operation of the given entity type is sent
  under, and the client finds it by: the operation's key - `update` for a field of an update - a
  colon, and a short digest of what the answer rests on - the operation's rules (see
  `operation_rules/2`) as a browser sees them (see `masked_predicates/2`), the definitions of the
  derived fields their clauses read, and the digest of the rules of every type their delegations
  read (see `digest/1`) but the grant store's, whose rules every type's grant lifecycle lines make.
  A changed rule, definition or delegated rule gets a new key, so a client holding a verdict on what
  the rules used to mean never reads it for what they mean now - a deploy changing only policies or
  derived fields reloads no bundle. A change to a hidden compared value moves no key, so the key
  lets nobody check a guess of one; such a change moves `cursor_digest/0` instead, which drops the
  verdicts a returning client holds. The digest's encoding is pinned, so a build and the node
  running it agree across OTP releases.

  Fields of an update covered by the same lines answer alike, so they share one key, and a row
  carries one verdict for them: a line naming every field but a few covers the rest with one. A
  field the server sends a verdict on has lines of its own, so its rules are never the whole-row
  operation's alone. A field's digest also covers the positions of those lines among the type's
  allow lines, since rules hiding different parts can look alike to a browser.
  """
  @spec verdict_key(module, Entity.operation()) :: String.t()
  def verdict_key(entity_type, operation) do
    rules =
      entity_type
      |> build()
      |> operation_rules(operation)

    items = Enum.flat_map(rules, &rule_items/1)

    clauses = Enum.reject(items, &match?({kind, _reference_or_via} when kind in [:to, :via], &1))

    definitions =
      entity_type
      |> Derived.read_fields(clauses)
      |> Enum.map(fn {type, name} -> {name, Derived.definition(type, name)} end)

    rules_digest =
      items
      |> Enum.filter(&match?({:via, _via}, &1))
      |> Enum.flat_map(&verdict_related_reads(entity_type, &1))
      |> Enum.uniq()
      |> Enum.sort()
      |> List.delete(RoleGrant)
      |> digest()

    digested =
      case covering_line_positions(entity_type, operation) do
        [] -> {masked_rules(entity_type, rules), definitions, rules_digest}
        positions -> {masked_rules(entity_type, rules), definitions, rules_digest, positions}
      end

    "#{verdict_key_prefix(operation)}:#{verdict_digest(digested)}"
  end

  @doc """
  Returns the operations of the given entity type the server sends its verdict on with each of its
  rows, as `{key, operation}` pairs sorted by key (see `verdict_key/2`): every key of its compiled
  policy whose own rules hold a deciding item (see `deciding_quantifier?/3`) - a clause standing in
  their predicates, a role reference or a delegation - and every key but `:create` whose own rules
  hold an item reading a related row a reader of the row may not hold: a row along a clause's paths
  and sets, before a role reference's last relationship, or along a delegation's chain. A client
  holds only the rows its user may read, so it answers a path, a set, a role reference or a
  delegation reaching a missing row as unknown. A client answers such an operation from the verdict
  when the rows it holds leave the answer open. `:read` counts like any other key.

  A related row counts as held when every session may read every row of its type - a read rule
  with no condition, role reference or delegation - or when every read rule of the row before it
  admits only readers of it - delegating the read to it, or naming only roles held on it that a
  read rule of its type with no condition or delegation admits - hop by hop along the chain. A row
  of a lazy type (`sync_mode: :lazy`) never counts as held, whoever may read it: a client holds only
  the ones its queries brought.

  A create check asks about a struct no row stores yet, which no verdict answers, so `:create`
  counts by its deciding items alone. A named create line counts under its name like any other
  key. So a rule delegating `:create` to a row the client holds, whose create rules read a row
  the client doesn't, answers no on the client while the server may answer yes, and so does one
  reading a row of a lazy type none of the client's queries brought.

  A field of an update counts by the items of the limited lines covering it, deciding ones and ones
  reading a related row a reader may not hold, though its verdict answers those lines and the ones
  covering the whole row: a client answers a field with no verdict of its own from the whole-row
  operation's, so a type with many limited fields and one deciding whole-row rule sends one verdict
  rather than one per field. Fields covered by the same lines share a key, so several pairs can hold
  one.

  Cached, with the model facts, for the types of the project's compiled data model - a row's
  verdicts are worked out for every row a client is sent.
  """
  @spec verdict_operations(module) :: list({String.t(), Entity.operation()})
  def verdict_operations(entity_type) do
    Model.ensure_released!()

    cache =
      case :persistent_term.get(@verdict_operations_key, nil) do
        nil ->
          cache = Map.new(Model.entity_types(), &{&1, derived_verdict_operations(&1)})

          :persistent_term.put(@verdict_operations_key, cache)

          cache

        cache ->
          cache
      end

    case Map.fetch(cache, entity_type) do
      {:ok, pairs} -> pairs
      :error -> derived_verdict_operations(entity_type)
    end
  end

  @doc """
  Returns the entity types the given item of a rule of the given entity type reads, deciding or not
  (see `deciding_quantifier?/3`), sorted: every type along its sets' sources and its paths, and
  through the derived fields it reads, nested quantifiers included - a derived set's own reads among
  them - and for a quantifier the rule's own. A client takes the server's verdict on an operation
  as current only while none of its own unanswered writes names a type one of the operation's
  items reads (see `operation_reads/2`).

  Whether a user is logged in reads no type. A predicate leaves the rule's own type out unless a
  path leads back to it. It reads the row itself
  and the rows its to-one paths lead to, and a struct a pending write changed is not the stored row,
  which a client checks before it reads a verdict at all - so no unanswered write to the row, or to
  another row of its type, can move the answer. A pending delete leaves the stored row's verdict
  standing for a struct of it, which is still true of the row as stored. A role reference and a
  delegation leave it out the same way: they read the rows their to-one chains lead to, what the
  delegated rules read from there, and the grant store.
  """
  @spec verdict_reads(module, tuple) :: list(module)
  def verdict_reads(_entity_type, {:logged_in}), do: []

  def verdict_reads(entity_type, {_name, _operator, _value} = clause) do
    verdict_related_reads(entity_type, clause)
  end

  def verdict_reads(entity_type, {kind, _reference_or_via} = item) when kind in [:to, :via] do
    verdict_related_reads(entity_type, item)
  end

  def verdict_reads(entity_type, clause) do
    [entity_type | verdict_related_reads(entity_type, clause)]
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Returns the entity types the given item reads through relationships, deciding or not, sorted -
  those of `verdict_reads/2` but the rule's own type, which is among them only when a relationship
  leads to a row of it, a set of rows of the type itself. A role reference reads the rows along its
  chain before the last relationship, and the grant store: a pending grant or revoke names it, and a
  changed grant works the verdicts out again. A delegation reads the rows along its chain, the row
  it leads to included, and what every rule it asks there reads through relationships - their
  clauses', role references' and delegations' reads, as their own items would.
  """
  @spec verdict_related_reads(module, tuple) :: list(module)
  def verdict_related_reads(entity_type, {:to, reference}) do
    types =
      for chain <- reference_chains([reference]),
          length <- 1..length(chain)//1,
          do: Entity.path_target(entity_type, Enum.take(chain, length))

    [RoleGrant | types]
    |> Enum.uniq()
    |> Enum.sort()
  end

  def verdict_related_reads(entity_type, {:via, {delegated_operation, chain}}) do
    target_type = Entity.path_target(entity_type, chain)

    chain_types =
      for length <- 1..length(chain)//1,
          do: Entity.path_target(entity_type, Enum.take(chain, length))

    delegated_types =
      target_type
      |> build()
      |> Map.get(delegated_operation, [])
      |> Enum.flat_map(&rule_related_reads(target_type, &1))

    (chain_types ++ delegated_types)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def verdict_related_reads(entity_type, clause) do
    clauses = [clause]

    {set_references, set_chains} = Derived.set_reads(entity_type, clauses)

    references =
      entity_type
      |> Derived.expanded_references(set_references)
      |> Enum.map(fn {relationship_names, _name} -> relationship_names end)

    chains = references ++ set_chains

    types =
      for chain <- chains,
          length <- 1..length(chain)//1,
          do: Entity.path_target(entity_type, Enum.take(chain, length))

    types
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp build_global_reference([]), do: []

  defp build_global_reference(role_modules) do
    expanded_modules =
      role_modules
      |> Enum.flat_map(&expand_global_role/1)
      |> Enum.uniq()
      |> Enum.sort()

    [{:global, expanded_modules}]
  end

  defp build_own_reference(_entity_type, []), do: []

  defp build_own_reference(entity_type, role_names) do
    expanded_names =
      role_names
      |> Enum.flat_map(&Entity.expand_role(entity_type, &1))
      |> Enum.uniq()
      |> Enum.sort()

    [{:own, expanded_names}]
  end

  defp build_to(_entity_type, nil), do: nil

  defp build_to(entity_type, to) do
    references = List.wrap(to)

    {role_modules, plain_references} = Enum.split_with(references, &Reflection.alias?/1)
    {role_names, typed_references} = Enum.split_with(plain_references, &is_atom/1)

    own_reference = build_own_reference(entity_type, role_names)
    typed = Enum.map(typed_references, &build_typed_reference(entity_type, &1))
    global_reference = build_global_reference(role_modules)

    own_reference ++ typed ++ global_reference
  end

  defp build_typed_reference(entity_type, {role_name, reference}) do
    if Reflection.alias?(reference) do
      {:type, reference, Entity.expand_role(reference, role_name)}
    else
      relationship_names = chain(reference)
      target_type = Entity.path_target(entity_type, relationship_names)

      {:rel, relationship_names, Entity.expand_role(target_type, role_name)}
    end
  end

  # A relationship is a chain of one, and a path the chain of its names.
  defp chain(relationship_names) when is_list(relationship_names), do: relationship_names

  defp chain(relationship_name), do: [relationship_name]

  # The set links a chain of relationships, perhaps ending at a derived set, follows from a row of
  # the given type, with the type it leads to and whether it ends at a derived set - whose links are
  # those its definition reads.
  defp chain_links(entity_type, relationship_names, walked) do
    Enum.reduce(relationship_names, {entity_type, [], false}, fn name, {type, links, derived?} ->
      if Derived.declared?(type, name) do
        {Derived.related_type(type, name), links ++ derived_links(type, name, walked), true}
      else
        {Entity.related_type(type, name), links ++ link_entries(type, name), derived?}
      end
    end)
  end

  # The inverses the given clauses walk from a row of the given entity type.
  defp clause_inverses(entity_type, clauses) do
    clauses
    |> Stage.relationship_chains()
    |> Enum.flat_map(&walked_inverses(entity_type, &1))
  end

  # The set links the given clauses read on a row of the first of the given types, with the rows of
  # the others above it, every quantifier among them at both polarities, and those of the derived
  # fields they read - their names resolved through the given prefixes, the relationships from a row
  # of the last type to each of those rows.
  defp clause_links(clauses, types, prefixes, walked) do
    quantifier_links =
      clauses
      |> quantifier_clauses()
      |> Enum.flat_map(&quantifier_links(&1, types, :both, walked))

    field_links =
      clauses
      |> Stage.predicate_references(prefixes)
      |> Enum.flat_map(&field_links(List.last(types), &1, walked))

    quantifier_links ++ field_links
  end

  # Whether a clause read on a row of the first of the given types, with the rows of the others
  # above it, is a deciding quantifier (see deciding_quantifier?/3).
  defp deciding_clause?({quantifier, {source, clauses}}, types) when quantifier in @quantifiers do
    {start_type, relationship_names} =
      case source do
        {:outer, levels, names} -> {Enum.at(types, levels), names}
        names -> {hd(types), names}
      end

    set_type = Derived.path_target(start_type, relationship_names)

    quantifier in [:all, :none] or Derived.through_set?(start_type, relationship_names) or
      clauses
      |> quantifier_clauses()
      |> Enum.any?(&deciding_clause?(&1, [set_type | types]))
  end

  defp deciding_clause?(_clause, _types), do: false

  defp declared_roles_description([]), do: "it declares no role"

  defp declared_roles_description(declared_names) do
    "declared roles are: #{Enum.map_join(declared_names, ", ", &inspect/1)}"
  end

  # The set links a derived field's definition reads off a row of the given type: its queries'
  # chains, the sets its conditions and filters read and those of the derived fields they read, each
  # at both polarities, since a derived value can be compared either way. A query's filter and sort
  # are read on the set's rows, with the row the field belongs to above them.
  defp definition_links({:concat, operands}, entity_type, walked),
    do: Enum.flat_map(operands, &definition_links(&1, entity_type, walked))

  defp definition_links({:condition, clauses}, entity_type, walked),
    do: clause_links(clauses, [entity_type], [[]], walked)

  defp definition_links({:if, clauses, then_value, else_value}, entity_type, walked) do
    clause_links(clauses, [entity_type], [[]], walked) ++
      definition_links(then_value, entity_type, walked) ++
      definition_links(else_value, entity_type, walked)
  end

  defp definition_links({:name, path}, entity_type, walked) when is_list(path) do
    {relationship_names, [name]} = Enum.split(path, -1)

    field_links(entity_type, {relationship_names, name}, walked)
  end

  defp definition_links({:name, name}, entity_type, walked),
    do: field_links(entity_type, {[], name}, walked)

  defp definition_links({:query, %{source: {_owner_type, chain}} = term}, entity_type, walked) do
    {set_type, links, _derived?} = chain_links(entity_type, chain, walked)

    sort_links =
      Enum.flat_map(term.sort, fn {name, _direction} ->
        field_links(set_type, {[], name}, walked)
      end)

    links ++ clause_links(term.filter, [set_type, entity_type], [chain, []], walked) ++ sort_links
  end

  defp definition_links({:value, _value}, _entity_type, _walked), do: []

  # The inverses the given derived field definition of the given entity type walks: along a query's
  # chain and its filter's, along a condition's chains, and along a path to a related row's value.
  #
  # A query's filter is read on the rows its chain leads to, with the owning row above them - which
  # an outer name reads - so its chains are resolved through both and walked from the owning row.
  defp definition_inverses(_owner, {:query, %Query{} = term}) do
    {source_owner, chain} = term.source

    term.filter
    |> Stage.relationship_chains([chain, []])
    |> then(&[chain | &1])
    |> Enum.flat_map(&walked_inverses(source_owner, &1))
  end

  defp definition_inverses(owner, {:concat, operands}) do
    Enum.flat_map(operands, &definition_inverses(owner, &1))
  end

  defp definition_inverses(owner, {:condition, clauses}), do: clause_inverses(owner, clauses)

  defp definition_inverses(owner, {:if, clauses, then_value, else_value}) do
    clause_inverses(owner, clauses) ++
      definition_inverses(owner, then_value) ++ definition_inverses(owner, else_value)
  end

  defp definition_inverses(owner, {:name, path}) when is_list(path) do
    walked_inverses(owner, Enum.drop(path, -1))
  end

  defp definition_inverses(_owner, _definition), do: []

  # A create check asks about a struct no row stores yet, which no verdict answers, so a create
  # key's verdict would go out with every row for nothing when its rules only read a related row.
  defp derived_verdict_operations(entity_type) do
    entity_type
    |> verdict_operation_list(build(entity_type))
    |> Enum.map(&{verdict_key(entity_type, &1), &1})
    |> Enum.sort()
  end

  # The operations of the given compiled policy of the given entity type the server sends its
  # verdict on (see verdict_operations/1), in the policy's order.
  defp verdict_operation_list(entity_type, policy) do
    policy
    |> Enum.filter(fn {operation, rules} ->
      items = Enum.flat_map(rules, &rule_items/1)

      Enum.any?(items, &deciding_quantifier?(entity_type, operation, &1)) or
        (operation != :create and Enum.any?(items, &reads_unheld_row?(entity_type, &1)))
    end)
    |> Enum.map(fn {operation, _rules} -> operation end)
  end

  defp derived_links(entity_type, name, walked) do
    if {entity_type, name} in walked do
      []
    else
      entity_type
      |> Derived.definition(name)
      |> definition_links(entity_type, [{entity_type, name} | walked])
    end
  end

  defp delegation_chains(_entity_type, nil, _reads), do: []

  # The row a delegation leads to, and every row the delegated operation's rules read through it -
  # the target's own chains, followed from the row the delegation reaches.
  defp delegation_chains(entity_type, {operation, relationship_names}, reads) do
    target_type = Entity.path_target(entity_type, relationship_names)

    target_chains =
      case reads do
        :all -> related_chains(target_type, operation)
        {:held, _operation} -> held_chains(target_type, operation)
      end

    lifted_chains = Enum.map(target_chains, &(relationship_names ++ &1))

    [relationship_names | lifted_chains]
  end

  # A bare grant lifecycle line covers, for each declared role, the holders it names whose own
  # role is that role or extends it - so the rule for a role above what a holder holds names
  # nobody. A global role module it names sits in no own extends chain and outranks every own
  # role, so it covers every declared role. A role nobody covers gets no rule. A line naming a
  # list of roles is one rule per role, and one naming a single role stands as written.
  defp expand_role_operation(entity_type, {operation, rule}) when operation in @role_operations do
    global_references = global_references(rule)

    entity_type.__roles__()
    |> Enum.map(fn {role_name, _opts} ->
      holders =
        rule
        |> own_reference_names()
        |> Enum.filter(&(&1 in Entity.expand_role(entity_type, role_name)))

      {role_name, own_references(holders) ++ global_references}
    end)
    |> Enum.reject(fn {_role_name, references} -> references == [] end)
    |> Enum.map(fn {role_name, references} ->
      {{operation, role_name}, %{rule | to: references}}
    end)
  end

  defp expand_role_operation(_entity_type, {{operation, role_names}, rule})
       when operation in @role_operations and is_list(role_names) do
    Enum.map(role_names, &{{operation, &1}, rule})
  end

  defp expand_role_operation(_entity_type, {operation, rule}), do: [{operation, rule}]

  defp expand_global_role_modules(modules, extends_by_module) do
    expanded =
      Enum.reduce(extends_by_module, modules, fn {module, targets}, acc ->
        if Enum.any?(targets, &MapSet.member?(modules, &1)) do
          MapSet.put(acc, module)
        else
          acc
        end
      end)

    if MapSet.size(expanded) == MapSet.size(modules) do
      Enum.sort(expanded)
    else
      expand_global_role_modules(expanded, extends_by_module)
    end
  end

  # The set links a derived field holding a value reads, given a reference to it on a row of the
  # given type - none for any other name.
  defp field_links(entity_type, {relationship_names, name}, walked) do
    type = Derived.path_target(entity_type, relationship_names)

    if Derived.value_field?(type, name),
      do: derived_links(type, name, walked),
      else: []
  end

  # How a row joins the set a relationship of the given type holds: through the reference field its
  # rows hold for an inverse of a to-one, through a pair of the join table for a to-many or an
  # inverse of one - none for a to-one, which reads the row its own reference names.
  defp link_entries(entity_type, relationship_name) do
    case Entity.inverse_relationship(entity_type, relationship_name) do
      %{reference?: true, forward: forward, target: target_type} ->
        [{:reference, target_type, String.to_existing_atom("#{forward}_id"), entity_type}]

      %{forward: forward, target: target_type} ->
        [{:edge, target_type, forward, :target, entity_type}]

      nil ->
        if is_list(Entity.relationship_target(entity_type, relationship_name)),
          do: [{:edge, entity_type, relationship_name, :source, entity_type}],
          else: []
    end
  end

  # Both facts are derived from the model cache (see Hologram.Entity.Model), and policies are built
  # on the request path - per policied query, per delegation hop and per can? call - so they are
  # derived once and kept, like the physical name mapping. The compiler and the application boot
  # reset the cache, so a recompiled model is picked up.
  defp model_facts do
    Model.ensure_released!()

    case :persistent_term.get(@model_facts_key, nil) do
      nil ->
        facts = %{
          entity_types: Model.entity_types(),
          extends_by_role_module:
            Map.new(Model.roles(), fn module -> {module, module.__extends__()} end)
        }

        :persistent_term.put(@model_facts_key, facts)

        facts

      facts ->
        facts
    end
  end

  defp global_reference_modules(%{to: nil}), do: []

  defp global_reference_modules(%{to: references}) do
    Enum.flat_map(references, fn
      {:global, role_modules} -> role_modules
      _other_reference -> []
    end)
  end

  defp global_references(%{to: nil}), do: []

  defp global_references(%{to: references}) do
    Enum.filter(references, fn
      {:global, _role_modules} -> true
      _other_reference -> false
    end)
  end

  defp global_role_modules(entity_type, operation) do
    entity_type
    |> build()
    |> Map.get(operation, [])
    |> Enum.flat_map(&global_reference_modules/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # ":a", ":a and :b", ":a, :b and :c" - the spoken form, for a message listing a few names
  defp join_names([name]), do: inspect(name)

  defp join_names(names) do
    {init, [last]} = Enum.split(names, -1)

    "#{Enum.map_join(init, ", ", &inspect/1)} and #{inspect(last)}"
  end

  defp own_reference_names(%{to: nil}), do: []

  defp own_reference_names(%{to: references}) do
    Enum.flat_map(references, fn
      {:own, role_names} -> role_names
      _other_reference -> []
    end)
  end

  defp own_references([]), do: []

  defp own_references(role_names), do: [{:own, role_names}]

  defp own_role_names(entity_type, operation) do
    entity_type
    |> build()
    |> Map.get(operation, [])
    |> Enum.flat_map(&own_reference_names/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # Every path a condition reads, the compared name and an attribute operand alike, and every set a
  # quantifier reads, whether or not its condition reads anything on it. A derived field reads what
  # its definition reads, written in place. A set a derived field holds is left out: the browser
  # answers a quantifier over one as unknown, never from rows it holds.
  defp predicate_chains(entity_type, predicates) do
    references =
      predicates
      |> Stage.predicate_references()
      |> Enum.reject(fn {relationship_names, _name} ->
        Derived.through_set?(entity_type, relationship_names)
      end)

    read_chains =
      entity_type
      |> Derived.expanded_references(references)
      |> Enum.flat_map(fn
        {[], _name} -> []
        {relationship_names, _name} -> [relationship_names]
      end)

    source_chains =
      predicates
      |> Stage.relationship_chains()
      |> Enum.reject(&Derived.through_set?(entity_type, &1))

    read_chains ++ source_chains
  end

  # The bare key answers whether the acting user may grant (or revoke) some role: every per-role
  # rule, in role order. A bare line's own rule is not kept - the per-role rules it expanded to
  # are its meaning, and their union says the same about "some role" as the line did.
  defp put_role_operation_unions(rules_by_operation) do
    Enum.reduce(@role_operations, rules_by_operation, fn operation, acc ->
      union =
        acc
        |> Enum.filter(fn
          {{^operation, _role_name}, _rules} -> true
          _other -> false
        end)
        |> Enum.sort()
        |> Enum.flat_map(fn {_key, rules} -> rules end)

      if union == [] do
        Map.delete(acc, operation)
      else
        Map.put(acc, operation, union)
      end
    end)
  end

  # A rule reading the row after the change keeps its clauses as written under :exact, for what
  # judges one specific change, and its own predicates are what's left for anything asking with no
  # change in hand: whether some change could pass.
  defp line_rule(entity_type, operation, to, via, predicates) do
    clauses =
      entity_type
      |> condition_clauses(operation, predicates)
      |> expanded_role_checks(entity_type)

    rule = %{
      predicates: planned_clauses(clauses),
      to: build_to(entity_type, to),
      via: delegation(operation, via)
    }

    if reads_new_row?(clauses, 0),
      do: Map.put(rule, :exact, %{predicates: clauses}),
      else: rule
  end

  # A role asked of the row after the change is extends-expanded, as a role reference is.
  defp expanded_role_checks(clauses, entity_type) do
    Enum.map(clauses, fn
      {:has_role, {role_name, chain}} ->
        target_type = Entity.path_target(entity_type, chain)

        {:has_role, {Entity.expand_role(target_type, role_name), chain}}

      {:or, alternatives} ->
        {:or, Enum.map(alternatives, &expanded_role_checks(&1, entity_type))}

      clause ->
        clause
    end)
  end

  # The given clauses, nested in the given number of quantifiers, without those reading the row
  # after the change, which no row answers until there is a change: each counts as holding. An
  # alternative left with nothing holds, and so does its disjunction. An any over a stored set keeps
  # the set, since no change can pass on an empty one, and what's left of its condition. An all
  # keeps what's left of its condition too, since a row failing that fails it whatever the change.
  # A none keeps only what matches a row whatever the change, since dropping a clause inside it
  # would narrow it the wrong way. A quantifier over the row after the change goes whole.
  defp planned_clauses(clauses, depth \\ 0) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} ->
        planned = Enum.map(alternatives, &planned_clauses(&1, depth))

        if [] in planned, do: [], else: [{:or, planned}]

      {:any, {source, inner}} = clause ->
        if new_row_name?(source, depth),
          do: [],
          else: [put_elem(clause, 1, {source, planned_clauses(inner, depth + 1)})]

      {quantifier, {source, inner}} = clause when quantifier in [:all, :none] ->
        cond do
          not reads_new_row?([clause], depth) -> [clause]
          new_row_name?(source, depth) -> []
          true -> planned_quantifier(quantifier, source, inner, depth)
        end

      clause ->
        if reads_new_row?([clause], depth), do: [], else: [clause]
    end)
  end

  defp planned_quantifier(:all, source, inner, depth) do
    case planned_clauses(inner, depth + 1) do
      [] -> []
      planned -> [{:all, {source, planned}}]
    end
  end

  defp planned_quantifier(:none, source, inner, depth) do
    case sure_clauses(inner, depth + 1) do
      nil -> []
      sure -> [{:none, {source, sure}}]
    end
  end

  # The given clauses cut down to what matches a row whatever the change, or nil when nothing does:
  # every clause has to, and of a disjunction one alternative is enough.
  defp sure_clauses(clauses, depth) do
    sure = Enum.map(clauses, &sure_clause(&1, depth))

    if nil in sure, do: nil, else: sure
  end

  defp sure_clause({:or, alternatives}, depth) do
    sure =
      alternatives
      |> Enum.map(&sure_clauses(&1, depth))
      |> Enum.reject(&is_nil/1)

    if sure == [], do: nil, else: {:or, sure}
  end

  defp sure_clause(clause, depth) do
    if reads_new_row?([clause], depth), do: nil, else: clause
  end

  # Every clause a rule reads, those judging a change included, each as what it reads on a stored
  # row: the row after the change has the same type and the same chains.
  defp read_clauses(%{exact: %{predicates: predicates}}), do: stored_spelling(predicates)

  defp read_clauses(%{predicates: predicates}), do: predicates

  # Whether the given clauses, nested in the given number of quantifiers, read the row after the
  # change: the row one level past the rule's own.
  defp reads_new_row?(clauses, depth) do
    Enum.any?(clauses, fn
      {:or, alternatives} ->
        Enum.any?(alternatives, &reads_new_row?(&1, depth))

      {check, {_asked, _chain}} when check in @new_row_checks ->
        true

      {quantifier, {source, inner}} when quantifier in @quantifiers ->
        new_row_name?(source, depth) or reads_new_row?(inner, depth + 1)

      {:logged_in} ->
        false

      {name, _operator, {:attribute, other}} ->
        new_row_name?(name, depth) or new_row_name?(other, depth)

      {name, _operator, _value} ->
        new_row_name?(name, depth)
    end)
  end

  defp new_row_name?({:outer, levels, _name}, depth), do: levels == depth + 1

  defp new_row_name?(_name, _depth), do: false

  # A role or an operation asked of the new row reads no name of a row: what it follows is counted
  # by new_row_check_chains/3.
  defp stored_spelling(clauses, depth) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} ->
        [{:or, Enum.map(alternatives, &stored_spelling(&1, depth))}]

      {check, {_asked, _chain}} when check in @new_row_checks ->
        []

      {quantifier, {source, inner}} when quantifier in @quantifiers ->
        [{quantifier, {stored_name(source, depth), stored_spelling(inner, depth + 1)}}]

      {:logged_in} ->
        [{:logged_in}]

      {name, operator, {:attribute, other}} ->
        [{stored_name(name, depth), operator, {:attribute, stored_name(other, depth)}}]

      {name, operator, value} ->
        [{stored_name(name, depth), operator, value}]
    end)
  end

  defp stored_name({:outer, levels, name}, depth) when levels == depth + 1 do
    if depth == 0, do: name, else: {:outer, depth, name}
  end

  defp stored_name(name, _depth), do: name

  # A limited update line is keyed by the fields it covers, any other line by its operation, per
  # role for a grant lifecycle one.
  defp keyed_rules(entity_type, :update, fields, rule) when fields != nil do
    entity_type
    |> covered_fields(fields)
    |> Enum.map(&{{:update, &1}, rule})
  end

  defp keyed_rules(entity_type, operation, nil, rule) do
    expand_role_operation(entity_type, {operation, rule})
  end

  defp covered_fields(_entity_type, {:only, names}), do: Enum.uniq(names)

  defp covered_fields(entity_type, {:except, names}), do: update_fields(entity_type) -- names

  # A named line's rules, keyed under its name - each rule once, since a grant lifecycle line
  # expanded per role can yield the same rule for several roles.
  defp named_rules(nil, _keyed_rules), do: []

  defp named_rules(name, keyed_rules) do
    keyed_rules
    |> Enum.map(fn {_key, rule} -> {name, rule} end)
    |> Enum.uniq()
  end

  # The quantifier clauses among the given ones, those in a disjunction's alternatives included.
  defp quantifier_clauses(clauses) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} -> Enum.flat_map(alternatives, &quantifier_clauses/1)
      {quantifier, {_source, _inner}} = clause when quantifier in @quantifiers -> [clause]
      _triple -> []
    end)
  end

  # The set links a quantifier's source follows, from the row it is read on - the row the
  # quantifier is about, or one above it - when a row joining one can refuse what the rule granted,
  # and those of the quantifiers in its condition, read on the set's rows at the condition's
  # polarity. The types are those of the rows each name is read on, nearest first.
  #
  # A source ending at a derived set is held whole whatever the quantifier - a row joining can push
  # another out of its bound, and a row changing can move in or out of its filter - and so is
  # everything its definition reads.
  # The derived fields already being walked are given, so one reached again adds nothing.
  defp quantifier_links({quantifier, {source, clauses}}, types, polarity, walked) do
    {start_type, relationship_names} =
      case source do
        {:outer, levels, names} -> {Enum.at(types, levels), names}
        names -> {hd(types), names}
      end

    {set_type, links, derived?} = chain_links(start_type, relationship_names, walked)
    condition_polarity = Stage.condition_polarity(quantifier, polarity)

    nested_links =
      clauses
      |> quantifier_clauses()
      |> Enum.flat_map(&quantifier_links(&1, [set_type | types], condition_polarity, walked))

    if derived? or Stage.joining_row_refuses?(quantifier, polarity),
      do: links ++ nested_links,
      else: nested_links
  end

  # Whether a quantifier's condition reads a derived field holding a value that reads a related set.
  defp reads_set_value?(entity_type, {quantifier, {_source, _clauses}} = clause)
       when quantifier in @quantifiers do
    [clause]
    |> Stage.predicate_references()
    |> Enum.any?(fn {relationship_names, name} ->
      read_type = Derived.path_target(entity_type, relationship_names)

      Derived.value_field?(read_type, name) and Derived.set_reading(read_type, name) != nil
    end)
  end

  defp reads_set_value?(_entity_type, _clause), do: false

  # Whether an item reads a row of a type no session may read - a role reference before its last
  # relationship, a clause along the chains predicate_chains/2 gives it, which reads its derived
  # values through their definitions as they resolve, since the validator asks before the build
  # resolves any definition. A chain through a derived set is left out: a quantifier reading one is
  # deciding already.
  defp reads_unreadable_type?(entity_type, {:to, _reference} = item) do
    entity_type
    |> verdict_related_reads(item)
    |> Enum.any?(&(not readable_type?(&1)))
  end

  defp reads_unreadable_type?(entity_type, clause) do
    entity_type
    |> predicate_chains([clause])
    |> Enum.any?(&(readable_prefix(entity_type, &1) != &1))
  end

  # Whether an item reads a row through relationships that a reader of the rule's row may not hold:
  # one along a clause's paths and sets, before a role reference's last relationship, or along a
  # delegation's chain, the row it leads to included. The delegated rules' own reads are left out:
  # a client holding the row they are asked of answers them there, its verdict included.
  defp reads_unheld_row?(entity_type, item) do
    chains =
      case item do
        {:to, reference} -> reference_chains([reference])
        {:via, {_operation, chain}} -> [chain]
        clause -> predicate_chains(entity_type, [clause])
      end

    Enum.any?(chains, &(not held_chain?(entity_type, &1)))
  end

  # Whether every reader of a row of the given type holds every row along the given chain from it,
  # hop by hop: whoever reads the row reads the row a held hop leads to, so the next hop is asked
  # from there. A client is sent every row of a synced type its user may read, bar a lazy one's,
  # and the types any rule reads are synced.
  defp held_chain?(entity_type, chain) do
    result =
      Enum.reduce_while(chain, entity_type, fn name, type ->
        related_type = Entity.related_type(type, name)

        if held_hop?(type, name, related_type),
          do: {:cont, related_type},
          else: {:halt, :unheld}
      end)

    result != :unheld
  end

  # A hop is held when every session may read every row it can lead to, or when each read rule of
  # the row it starts from admits only readers of the row it leads to - a rule holds only when its
  # delegation and one of its role references do. A type with no read rules passes: no client is
  # sent its rows, so none carries a verdict. A hop to a lazy type (`sync_mode: :lazy`) never does:
  # a client holds only the rows of it its queries brought, whoever may read the rest.
  defp held_hop?(entity_type, relationship_name, related_type) do
    not Reflection.lazy_entity?(related_type) and
      readers_hold_hop?(entity_type, relationship_name, related_type)
  end

  defp readers_hold_hop?(entity_type, relationship_name, related_type) do
    related_read_rules =
      related_type
      |> build()
      |> Map.get(:read, [])

    Enum.any?(related_read_rules, &match?(%{predicates: [], to: nil, via: nil}, &1)) or
      entity_type
      |> build()
      |> Map.get(:read, [])
      |> Enum.all?(&admits_only_readers?(&1, relationship_name, related_read_rules))
  end

  # Whether a read rule admits only readers of the row the given relationship leads to: it
  # delegates the read there, or each of its role references is held on that row, by a role some
  # read rule of it with no condition and no delegation admits the holders of - a role held on the
  # row is held on it or type-wide, which an own reference covers.
  defp admits_only_readers?(%{via: {:read, [relationship_name]}}, relationship_name, _rules),
    do: true

  defp admits_only_readers?(%{to: [_reference | _references] = references}, name, rules) do
    own_role_names =
      for %{predicates: [], to: [_reference | _references] = to, via: nil} <- rules,
          {:own, role_names} <- to,
          role_name <- role_names,
          do: role_name

    Enum.all?(references, fn
      {:rel, [^name], role_names} -> Enum.all?(role_names, &(&1 in own_role_names))
      _reference -> false
    end)
  end

  defp admits_only_readers?(_rule, _relationship_name, _rules), do: false

  defp reference_chains(nil), do: []

  # A role held on the row a chain leads to is looked up by the id its last reference holds, read off
  # the row before it - so the rows before the last relationship are read, the one at the end never
  # is. Every other reference reads the grant store alone.
  defp reference_chains(references) do
    Enum.flat_map(references, fn
      {:rel, [_relationship_name], _role_names} -> []
      {:rel, relationship_names, _role_names} -> [Enum.drop(relationship_names, -1)]
      _other_reference -> []
    end)
  end

  defp reference_items(nil), do: []

  defp reference_items(references), do: Enum.map(references, &{:to, &1})

  # Everyone sees the grants they hold. Seeing someone else's grants on an entity takes one of
  # that entity type's read-grants roles, held on the entity the grant row names or on its whole
  # type - so the check reads grant rows through grant rows, never through this policy again.
  # The source travels with the declaration rather than being recomputed here: a line taken
  # through several policies names the module whose BODY wrote it, not the last hop it came by.
  defp replay(module, declaration, source) do
    if Module.has_attribute?(module, :__policies__) do
      replay_into_entity(module, declaration, source)
    else
      Module.put_attribute(module, :__policy_declarations__, declaration)
      Module.put_attribute(module, :__policy_declaration_sources__, source)
    end
  end

  defp replay_into_entity(module, {:allow, operation, spec}, source) do
    Entity.__put_policy__(module, operation, spec, source)
  end

  defp replay_into_entity(module, {:role, name, opts}, source) do
    Entity.__put_role__(module, name, opts, source)
  end

  defp role_grant_read_rules do
    named_rules =
      model_facts().entity_types
      |> Enum.reject(&(&1 == RoleGrant))
      |> Enum.map(&{&1, read_roles_qualifying_roles(&1), read_roles_qualifying_role_modules(&1)})
      |> Enum.reject(fn {_entity_type, role_names, role_modules} ->
        role_names == [] and role_modules == []
      end)
      |> Enum.sort_by(fn {entity_type, _role_names, _role_modules} -> entity_type end)
      |> Enum.map(&role_grant_named_rule/1)

    [%{predicates: [{:user_id, :==, {:actor}}], to: nil, via: nil} | named_rules]
  end

  # Own readers hold their role on the entity the grant row names or on its whole type, global
  # readers hold theirs app-wide - one rule, since either reference satisfies it.
  defp role_grant_named_rule({entity_type, role_names, role_modules}) do
    named_reference = if role_names == [], do: [], else: [{:named, entity_type, role_names}]
    global_reference = build_global_reference(role_modules)

    %{
      predicates: [{:entity_type, :==, entity_type}],
      to: named_reference ++ global_reference,
      via: nil
    }
  end

  # The chains a rule reads - all of them, or those a client answers from the rows it holds.
  defp rule_chains(entity_type, %{to: to, via: via} = rule, reads) do
    clauses = read_clauses(rule)

    {read_predicates, read_references, read_via} =
      case reads do
        :all ->
          {clauses, to, via}

        {:held, operation} ->
          {undecided_predicates(entity_type, operation, clauses),
           undecided_references(entity_type, operation, to),
           undecided_via(entity_type, operation, via)}
      end

    predicate_chains(entity_type, read_predicates) ++
      reference_chains(read_references) ++
      delegation_chains(entity_type, read_via, reads) ++
      new_row_check_chains(entity_type, rule, reads)
  end

  # What a role or an operation asked of the row after the change reads along its chain, as a role
  # reference or a delegation reads it.
  defp new_row_check_chains(entity_type, %{exact: %{predicates: predicates}}, reads) do
    predicates
    |> new_row_checks()
    |> Enum.flat_map(fn
      {:has_role, {role_names, chain}} -> reference_chains([{:rel, chain, role_names}])
      {:can, via} -> delegation_chains(entity_type, via, reads)
    end)
  end

  defp new_row_check_chains(_entity_type, _rule, _reads), do: []

  # The chains the given clauses walk, those a derived field's definition reads included, a count's
  # among them.
  defp new_row_read_chains(entity_type, clauses) do
    {references, chains} = Derived.set_reads(entity_type, clauses)

    read_chains =
      entity_type
      |> Derived.expanded_references(references)
      |> Enum.flat_map(fn
        {[], _name} -> []
        {relationship_names, _name} -> [relationship_names]
      end)

    read_chains ++ chains
  end

  # The rows a role or an operation asked of the row after the change passes through on the way to
  # its target.
  defp new_row_check_hops(predicates) do
    predicates
    |> new_row_checks()
    |> Enum.map(fn
      {:has_role, {_role_names, chain}} -> Enum.drop(chain, -1)
      {:can, {_operation, chain}} -> Enum.drop(chain, -1)
    end)
    |> Enum.reject(&(&1 == []))
  end

  # The set links a rule's condition reads: those of its quantifiers, and those of the derived
  # fields their conditions name - a derived value is read at both polarities, since it can be
  # compared either way. One the rule's own predicates name reads no set, which the build refuses.
  defp rule_links(entity_type, predicates) do
    quantifiers = quantifier_clauses(predicates)

    quantifier_links =
      Enum.flat_map(quantifiers, &quantifier_links(&1, [entity_type], :positive, []))

    field_links =
      quantifiers
      |> Stage.predicate_references()
      |> Enum.flat_map(&field_links(entity_type, &1, []))

    quantifier_links ++ field_links
  end

  # What the given entity type's rules read beyond the stored values of the rows they are read on,
  # each sorted: the derived fields their conditions read, on any row and through other derived
  # fields, and the inverses their chains walk, theirs and those of the derived fields'
  # definitions - each as the type declaring it and its name.
  defp rule_reads(entity_type) do
    predicates =
      entity_type
      |> build()
      |> Map.values()
      |> Enum.concat()
      |> Enum.flat_map(&read_clauses/1)

    derived = Derived.read_fields(entity_type, predicates)

    # A derived field's definition names the relationships it reads but not what an inverse among
    # them reverses, so the inverses its definition walks are taken with the rules' own.
    definition_inverses =
      Enum.flat_map(derived, fn {type, name} ->
        definition_inverses(type, Derived.definition(type, name))
      end)

    # The chains the conditions follow, a quantifier over a derived set's rows included - which the
    # related chains leave out, since a client answers such a quantifier as unknown, while what the
    # server decides still turns on the inverses its condition walks.
    condition_chains = Stage.relationship_chains(predicates)

    inverses =
      entity_type
      |> related_chains()
      |> Enum.concat(condition_chains)
      |> Enum.flat_map(&walked_inverses(entity_type, &1))
      |> Enum.concat(definition_inverses)
      |> Enum.uniq()
      |> Enum.sort()

    %{derived: derived, inverses: inverses}
  end

  # The positions, in the given entity type's __policies__/0, of the limited update lines covering
  # the field of the given operation - none for any other operation. Every field key shares the
  # update prefix, and rules hiding different parts can mask alike, so a field's key digests its
  # lines' positions to stay apart from another field's (see verdict_key/2).
  defp covering_line_positions(entity_type, {:update, field}) when is_atom(field) do
    entity_type.__policies__()
    |> Enum.with_index()
    |> Enum.filter(fn {{operation, _to, _via, _predicates, _name, fields}, _index} ->
      operation == :update and fields != nil and field in covered_fields(entity_type, fields)
    end)
    |> Enum.map(fn {_line, index} -> index end)
  end

  defp covering_line_positions(_entity_type, _operation), do: []

  defp verdict_key_prefix({:update, _field}), do: "update"

  defp verdict_key_prefix(operation), do: operation_key(operation)

  # The items of a rule: every clause standing in its predicates, each role reference of its to as
  # {:to, reference}, and its delegation as {:via, via}.
  defp rule_items(%{predicates: predicates, to: to, via: via}) do
    standing_clauses(predicates) ++ reference_items(to) ++ via_items(via)
  end

  # The types a rule reads through relationships from a row of the given type, each of its items'
  # (see verdict_related_reads/2).
  defp rule_related_reads(entity_type, %{predicates: predicates, to: to, via: via}) do
    items = predicates ++ reference_items(to) ++ via_items(via)

    Enum.flat_map(items, &verdict_related_reads(entity_type, &1))
  end

  # What the policy digest covers of the given entity type: its rules, each operation's sorted, the
  # operations its lines name, and what the rules read beyond the row's stored values. A derived
  # field's declaration and definition and an inverse's declaration are code the data model digest
  # never sees, so a rule reading one changes what it decides when they change - a derived enum's
  # values order what a comparison with one of them decides as much as its body does.
  #
  # Masked, the rules are as a browser sees them (see masked_policy/2), so a change to a hidden
  # compared value moves nothing a client can compute. The term then still covers everything else the
  # rules envelope carries that derives from the whole rules (see Compiler.render_rules/1): each
  # verdict operation with the types its rules read and the lines its key digests (see
  # verdict_key/2). What the rules read is taken from the whole rules either way.
  defp rules_term(entity_type, masked?) do
    reads = rule_reads(entity_type)
    policy = build(entity_type)

    rules =
      if masked? do
        masked_policy(entity_type, policy)
      else
        Map.new(policy, fn {operation, operation_rules} ->
          {operation, Enum.sort(operation_rules)}
        end)
      end

    %{
      derived:
        Enum.map(reads.derived, fn {type, name} ->
          {type, List.keyfind(type.__derived__(), name, 0), Derived.definition(type, name)}
        end),
      inverses:
        Enum.map(reads.inverses, fn {type, name} ->
          {type, name, Entity.inverse_relationship(type, name)}
        end),
      operations: operations(entity_type),
      rules: rules,
      update_names: update_names(entity_type),
      verdicts:
        entity_type
        |> verdict_operation_list(policy)
        |> Enum.map(fn operation ->
          {operation, operation_reads(entity_type, operation),
           covering_line_positions(entity_type, operation)}
        end)
        |> Enum.sort()
    }
  end

  # Whether the rules under the given key of a compiled policy judge the given operation (see
  # operation_reads_server_only?/2).
  defp judges_operation?(key, operation)
       when operation == :update or elem(operation, 0) == :update,
       do: key == :update or (is_tuple(key) and elem(key, 0) == :update)

  defp judges_operation?(key, operation), do: key == operation

  # The given clause as a browser sees it (see masked_predicates/2).
  defp masked_clause(types, {:or, alternatives}) do
    {:or, Enum.map(alternatives, &masked_predicates(types, &1))}
  end

  defp masked_clause(types, {quantifier, {source, clauses}})
       when quantifier in @quantifiers do
    if quantified_through_derived_set?(source, types) do
      :server_only
    else
      related_type = quantified_type(source, types)

      {quantifier, {source, masked_predicates([related_type | types], clauses)}}
    end
  end

  defp masked_clause(_types, {kind, _check} = clause) when kind in @new_row_checks, do: clause

  defp masked_clause(_types, {:logged_in} = clause), do: clause

  defp masked_clause(types, {_name, _operator, _value} = clause) do
    if masked_reads_server_only?(types, clause), do: :server_only, else: clause
  end

  # Whether the given predicate, read on the rows of the given types nearest first, reads a
  # server-only attribute, by its name or by an attribute operand (see masked_predicates/2).
  defp masked_reads_server_only?(types, {name, _operator, {:attribute, other}}) do
    server_only_name?(name, types) or server_only_name?(other, types)
  end

  defp masked_reads_server_only?(types, {name, _operator, _value}),
    do: server_only_name?(name, types)

  # The rules of the given compiled policy as a browser sees them: each rule's predicates and those
  # it holds as written masked (see masked_predicates/2) - read on the row, those as written with
  # the row after the change one level above - then each operation's rules sorted, so the order a
  # hidden value would give them stays hidden too.
  defp masked_policy(entity_type, policy) do
    Map.new(policy, fn {operation, rules} ->
      {operation, masked_rules(entity_type, rules)}
    end)
  end

  defp masked_rules(entity_type, rules) do
    rules
    |> Enum.map(&masked_rule(entity_type, &1))
    |> Enum.sort()
  end

  defp masked_rule(entity_type, %{exact: %{predicates: exact_predicates}} = rule) do
    rule
    |> Map.delete(:exact)
    |> then(&masked_rule(entity_type, &1))
    |> Map.put(:exact, %{
      predicates: masked_predicates([entity_type, entity_type], exact_predicates)
    })
  end

  defp masked_rule(entity_type, rule) do
    %{rule | predicates: masked_predicates([entity_type], rule.predicates)}
  end

  # Whether a quantifier's source, read on the rows of the given types nearest first, runs through a
  # derived field holding rows (see quantified_type/2).
  defp quantified_through_derived_set?({:outer, levels, hops}, types) do
    types
    |> Enum.at(levels)
    |> Derived.through_set?(hops)
  end

  defp quantified_through_derived_set?(hops, [entity_type | _types_above]) do
    Derived.through_set?(entity_type, hops)
  end

  # Whether the given clause of a rule of the given entity type reads a server-only attribute - of
  # the row, of one a path or a set leads to, or of one above inside a quantifier. A derived field
  # never reads one, which the build refuses, so the names the clause writes are all there is. No
  # client ever holds such a value, so it answers the clause as unknown, and the server's verdict on
  # the operation answers the rule. The build renders every predicate reading one as a marker
  # (see masked_predicates/2), which waits for that verdict, so the two must agree.
  defp reads_server_only?(entity_type, clause) do
    entity_type
    |> server_only_references(clause)
    |> Enum.any?(fn {_relationship_names, server_only?} -> server_only? end)
  end

  # Every name the clause reads, as its relationships from the row and whether it is server-only -
  # nil for one read through a derived set, whose rows are the set's, never the stored ones. A
  # clause reading one that way is deciding anyway (see deciding_clause?/2), and a client answers a
  # server-only name as unknown wherever it reads one.
  defp server_only_references(entity_type, clause) do
    [clause]
    |> Stage.predicate_references()
    |> Enum.map(fn {relationship_names, name} ->
      if Derived.through_set?(entity_type, relationship_names) do
        {relationship_names, nil}
      else
        read_type = Derived.path_target(entity_type, relationship_names)

        {relationship_names, name in Entity.server_only_attribute_names(read_type)}
      end
    end)
  end

  # Whether the given name, read on the rows of the given types nearest first, is a server-only
  # attribute's: of the row it is read on, of one a path leads to, or of a row an outer name reads.
  defp server_only_name?({:outer, levels, name}, types) do
    server_only_name?(name, [Enum.at(types, levels)])
  end

  defp server_only_name?(path, [entity_type | _types_above]) when is_list(path) do
    {relationship_names, [name]} = Enum.split(path, -1)

    server_only_name?(name, [Entity.path_target(entity_type, relationship_names)])
  end

  defp server_only_name?(name, [entity_type | _types_above]) do
    name in Entity.server_only_attribute_names(entity_type)
  end

  # The clauses standing in the given ones - predicates and quantifiers, those in a disjunction's
  # alternatives included, none inside a quantifier.
  defp standing_clauses(clauses) do
    Enum.flat_map(clauses, fn
      {:or, alternatives} -> Enum.flat_map(alternatives, &standing_clauses/1)
      clause -> [clause]
    end)
  end

  # The given predicates without their deciding clauses - in a disjunction's alternatives too.
  defp undecided_predicates(entity_type, operation, predicates) do
    Enum.flat_map(predicates, fn
      {:or, alternatives} ->
        [{:or, Enum.map(alternatives, &undecided_predicates(entity_type, operation, &1))}]

      clause ->
        if deciding_quantifier?(entity_type, operation, clause), do: [], else: [clause]
    end)
  end

  # The given role references without their deciding ones.
  defp undecided_references(_entity_type, _operation, nil), do: nil

  defp undecided_references(entity_type, operation, references) do
    Enum.reject(references, &deciding_quantifier?(entity_type, operation, {:to, &1}))
  end

  # The given delegation, or nil when it is a deciding one.
  defp undecided_via(_entity_type, _operation, nil), do: nil

  defp undecided_via(entity_type, operation, via) do
    if deciding_quantifier?(entity_type, operation, {:via, via}), do: nil, else: via
  end

  defp unknown_operation_message(entity_type, operation) do
    framework_operations = framework_operations(entity_type)
    names = operations(entity_type) -- framework_operations

    carried =
      case names do
        [] -> "carry no name"
        [name] -> "carry the name #{inspect(name)}"
        _names -> "carry the names #{join_names(names)}"
      end

    "unknown operation #{inspect(operation)} for #{inspect(entity_type)} - the framework's operations are #{join_names(framework_operations)}, and its allow lines #{carried}"
  end

  defp unknown_tuple_message(entity_type, operation) do
    "unknown operation #{inspect(operation)} for #{inspect(entity_type)} - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}"
  end

  defp update_fields_description([]), do: "it has no field an update sets"

  defp update_fields_description(field_names),
    do: "the fields an update sets are #{Enum.map_join(field_names, ", ", &inspect/1)}"

  defp validate_policy_module!(module, policy_module) do
    if not Reflection.policy?(policy_module) do
      raise Hologram.CompileError,
        message:
          "invalid policy #{inspect(policy_module)} taken in #{inspect(module)} - #{inspect(policy_module)} is not a policy module (define it with use Hologram.Policy)"
    end
  end

  defp validate_update_field!(entity_type, operation, field_name) do
    update_fields = update_fields(entity_type)

    if field_name in update_fields do
      :ok
    else
      raise MisuseError,
        message:
          "unknown field #{inspect(field_name)} in #{inspect(operation)} for #{inspect(entity_type)} - #{update_fields_description(update_fields)}"
    end
  end

  defp verdict_digest(term) do
    term
    |> :erlang.term_to_binary([:deterministic, minor_version: 2])
    |> CryptographicUtils.short_digest(@verdict_digest_bytes)
  end

  defp via_items(nil), do: []

  defp via_items(via), do: [{:via, via}]

  # The inverses the given chain walks from the given entity type, each as the type declaring it and
  # its name. A chain may run through a derived field holding rows, whose own inverses its
  # definition answers for.
  defp walked_inverses(entity_type, chain) do
    chain
    |> Enum.with_index()
    |> Enum.flat_map(fn {name, index} ->
      hop_type = Derived.path_target(entity_type, Enum.take(chain, index))

      case Entity.inverse_relationship(hop_type, name) do
        nil -> []
        _inverse -> [{hop_type, name}]
      end
    end)
  end
end
