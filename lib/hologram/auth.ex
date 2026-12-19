defmodule Hologram.Auth do
  @moduledoc false

  require Hologram.Query

  alias Hologram.Auth.Context
  alias Hologram.Auth.RoleGrant
  alias Hologram.DB
  alias Hologram.DB.Authority
  alias Hologram.DB.Clock
  alias Hologram.DB.Codec
  alias Hologram.DB.Connection
  alias Hologram.DB.DriverError
  alias Hologram.DB.EntityOperations
  alias Hologram.DB.Mapper
  alias Hologram.DB.QueryRunner
  alias Hologram.DB.SetLock
  alias Hologram.Entity
  alias Hologram.Entity.Model
  alias Hologram.Entity.Validator
  alias Hologram.MisuseError
  alias Hologram.Policy
  alias Hologram.Policy.Evaluator
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Reflection
  alias Hologram.Server
  alias Hologram.Sync.Carry

  # The shape refusal can?/3 shares with its client twin (operationKey in
  # assets/js/elixir/hologram/auth.mjs) - a hand-ported pair, pinned on both tiers.
  @operation_shape_message "can? takes an operation atom, a {:grant_role, role} / {:revoke_role, role} tuple or an {:update, field} / {:update, fields} tuple"

  # Marks a struct as a row of the database as a change would leave it. Kept on the struct rather
  # than in its metadata, whose fields travel to the browser with every entity: a marked row lives
  # only for the length of a rule's evaluation.
  @after_change :__after_change__

  # Marks a struct as a row being created, whose own to-many sets hold the links recorded on it too.
  # Kept on the struct for the reason @after_change is.
  @new_row :__new_row__

  @doc false
  # The text that names a session's user in the browser, or nil for a visitor: i and the digits for
  # an integer, u and 22 base62 characters for an entity id, s and the text for any other string.
  # As a JSON number, an integer past 2^53 would round into its neighbor, and the type letter keeps
  # the id 1 and the id "1" apart, so two users never read as one owner. Browsers store this text
  # across deploys, so its format must never change, which rules out inspect/1 and the term
  # serializer, whose output can move between versions.
  @spec actor_key(Server.identity_id() | nil) :: String.t() | nil
  def actor_key(nil), do: nil

  def actor_key(user_id) when is_integer(user_id), do: "i#{user_id}"

  def actor_key(user_id) when is_binary(user_id) do
    case canonical_id(user_id) do
      nil ->
        "s" <> user_id

      entity_id ->
        "u" <> entity_id
    end
  end

  # The checker a rule's exact clauses are evaluated with (see Hologram.Policy.Evaluator): what it
  # reads from a row marked by after_row/4, and from the rows reached from one, is the database as
  # the change would leave it. An unmarked row reads as stored, so a bare name keeps meaning the
  # stored value. The source is the one can_from?/4 takes.
  @doc false
  @spec after_checker(struct, list(struct) | :held | :stored) :: fun
  def after_checker(new_row, source) do
    &check_after_requirement(&1, &2, &3, source, new_row)
  end

  # The given stored row as the given change leaves it: the values put, the amounts moved and the
  # edges the call adds or deletes, marked for after_checker/2 to read.
  @doc false
  @spec after_row(struct, map, map, %{{atom, Entity.id()} => :add | :delete}) :: struct
  def after_row(row, values, deltas, edge_ops) do
    moved = Map.new(deltas, fn {name, amount} -> {name, Map.fetch!(row, name) + amount} end)

    row
    |> Map.merge(values)
    |> Map.merge(moved)
    |> Map.put(:__meta__, %{row.__meta__ | relationship_ops: edge_ops})
    |> Map.put(@after_change, true)
  end

  @doc """
  Returns the grant rows answering the permission checks a render ran - the rows the given
  {user id, scope} pairs ask about, read as the session user.

  What a check asks is whether a grant EXISTS, so nothing it reads can be gathered. The questions
  are gathered instead, and answered here in one query per distinct user and entity type: a
  page checking a hundred rows of one type asks once, with the ids as a membership list.

  Read through the policied path, as the fill is - so a row travels only when the session user
  may hold it. A template checking ANOTHER user's access carries that user's row exactly when
  the session user's own read rules admit it.
  """
  @spec carried_grants(MapSet.t({String.t() | nil, tuple | atom})) :: list(struct)
  def carried_grants(scopes) do
    # A user id no user entity can have reads as an anonymous session, which no grant row's read
    # rules admit, so it carries none, as an anonymous session doesn't - without asking.
    session_user_id = canonical_id(user_id())

    if session_user_id && MapSet.size(scopes) > 0 do
      scopes
      |> grant_scope_groups()
      |> Enum.flat_map(&grant_group_rows(&1, session_user_id))
      |> Enum.uniq_by(& &1.id)
    else
      []
    end
  end

  @doc """
  Returns true when the given user may perform the given operation on the given entity, or false otherwise.

  Takes the user entity or a bare user id, and nil for an anonymous session - rules referencing
  the acting user never match then. A user id in any spelling other than the 22 base62 characters
  Hologram generates names no user entity, so it is answered as an anonymous session too - as
  somebody holding nothing, an inequality on the acting user would grant it every row it doesn't
  own. A framework operation the entity type declares no rule for is denied, `:cancel` among them on
  a job type alone; an atom that is neither a framework operation of the entity type nor a name an
  allow line on it carries is refused with Hologram.MisuseError - see
  Hologram.Policy.validate_operation!/2.

  The operation is an atom, or `{:grant_role, role}` / `{:revoke_role, role}` asking about one role -
  the bare `:grant_role` or `:revoke_role` asks whether the user may grant or revoke some role at all.
  A tuple naming several roles raises: can? asks about one role at a time.

  `{:update, field}` asks whether the user may change that field: some update line covering it
  holds, a line limited with `only:` or `except:` or one covering the whole row. `{:update, fields}`
  asks the same of every field in the list, each covered by some line that holds - what an update
  changing them all needs. The bare `:update` counts only the lines covering the whole row. A field
  is one of `Hologram.Policy.update_fields/1`, a to-one by its relationship name.

  In the browser, a rule reading a related row the user may not read - through a condition, a set, a
  role reference or a delegation - is answered from the server's verdict on the row as stored, sent
  with it (see `Hologram.Policy.verdict_operations/1`), since the browser holds only the rows its
  user may read. Where no verdict speaks for the question, the browser answers no while the server
  may answer yes: a check on a new struct, any create among them, or on a struct an action changed
  and hasn't written yet, a check on, or delegating to, a row the browser created that the server
  hasn't sent back with its verdicts, a check about another user, or about a visitor in a logged-in
  session, a check while a write of the browser's the server hasn't answered names a type the
  operation's rules read, a check on a row held from before the rules changed, until sync sends it
  again, and a rule delegating `:create` to a row whose create rules read a row the browser doesn't
  hold.
  """
  @spec can?(struct | Server.identity_id() | nil, atom | {atom, atom | list(atom)}, struct) ::
          boolean
  def can?(user_or_id, operation, entity) do
    DriverError.convert(fn ->
      evaluate(user_or_id, operation, with_stored_server_only(entity, operation), :stored)
    end)
  end

  # The same evaluation with the grants taken from the given source rather than read plainly from
  # the store.
  #
  # A list the caller supplies is for asking what a user COULD have seen under a set of grants that
  # is not the current one. Every rule kind is answered from the list, delegations included - a
  # rule that fell back to the store would judge half the policy under grants the caller did not
  # ask about.
  #
  # :held reads the store and share-locks the grant rows the answer rests on, and the related rows
  # `via:` delegations, grant references through relationships, paths in conditions and the sets of
  # quantifiers read - every row along a path or a set's chain included, a join table's pairs too -
  # until the enclosing transaction ends. It is what a write under an acting user asks: a revocation
  # of the authority the write rests on, or a change to a row a rule read, then lands after the
  # write, never between its evaluation and its commit.
  # Outside a transaction the lock ends with the statement, so it holds nothing there.
  @doc false
  @spec can_from?(
          struct | Server.identity_id() | nil,
          atom | {atom, atom | list(atom)},
          struct,
          list(struct) | :held | :stored
        ) ::
          boolean
  def can_from?(user_or_id, operation, entity, source) do
    evaluate(user_or_id, operation, entity, source)
  end

  # Whether the given user may make one specific change to the given stored row, the values named
  # as DB.update/3 names them: the rules reading the row after the change read it with those values
  # on it. :update asks what the Writer asks, every field the values change covered by a line that
  # holds. A name asks that name's rules, and {:update, field} or {:update, fields} those fields'.
  @doc false
  @spec can?(
          struct | Server.identity_id() | nil,
          atom | {atom, atom | list(atom)},
          struct,
          keyword | map
        ) ::
          boolean
  def can?(user_or_id, operation, %entity_type{} = row, values) do
    DriverError.convert(fn ->
      row = with_stored_server_only(row, operation)

      validate_change_row!(row)
      validate_change_values!(entity_type, values)

      changes = Map.new(values)
      new_row = if reads_changed_row?(entity_type), do: row_with_values(row, changes)

      evaluate_change(user_or_id, operation, row, changes, new_row)
    end)
  end

  # The fields among the given ones of an update of the given row that no update rule holding for the
  # given user covers, sorted - none when the user may change them all. A field is covered by the
  # field-limited lines covering it and by every line covering the whole row (see
  # Hologram.Policy.field_rules/2). Each rule is evaluated once however many fields it covers, with
  # the grants taken from the given source as can_from?/4 takes them. The fields are not validated: the
  # Writer passes what a write changed, and can? what it validated. Given the row the change leaves
  # (see after_row/4), a rule reading it is judged on it, and otherwise asked whether some change
  # could pass.
  @doc false
  @spec uncovered_fields(
          struct | Server.identity_id() | nil,
          struct,
          list(atom),
          list(struct) | :held | :stored,
          struct | nil
        ) :: list(atom)
  def uncovered_fields(user_or_id, %entity_type{} = row, fields, source, new_row \\ nil) do
    policy = Policy.build(entity_type)
    judge = rule_judge(row, new_row, acting_user_id(user_or_id), source)

    {uncovered, _held_by_rule} =
      fields
      |> Enum.uniq()
      |> Enum.reduce({[], %{}}, fn field, {uncovered, held_by_rule} ->
        rules = Policy.field_rules(policy, field)

        case covered?(rules, judge, held_by_rule) do
          {true, held_by_rule} -> {uncovered, held_by_rule}
          {false, held_by_rule} -> {[field | uncovered], held_by_rule}
        end
      end)

    Enum.sort(uncovered)
  end

  # The id of the row a chain of to-one relationships ends at, or nil when any hop along the way
  # is empty. The intermediate rows are read raw, the way a render's delegation reads its target:
  # what is being asked is where the chain LEADS, and a read that applied the intermediate row's
  # own rules would answer nil for a chain the policy follows. They are read with the given
  # options, so a write holding what its answer rests on holds them too.
  #
  # A hop naming a row that is gone answers nil the same way an empty reference does - a chain
  # that leads nowhere leads nowhere, however it got there.
  @doc false
  @spec chain_target_id(struct, list(atom), keyword) :: Entity.id() | nil
  def chain_target_id(entity, relationship_names, read_opts \\ []) do
    {hops, [last_name]} = Enum.split(relationship_names, -1)

    case chain_row(entity, hops, read_opts) do
      nil -> nil
      row -> related_id(row, last_name)
    end
  end

  @doc """
  Grants the given global role to the given user and returns :ok.

  Takes the user entity or a bare user id. The role is a module defined with use Hologram.Role -
  a global role is held without an entity, so it applies everywhere.
  Granting a role the user already holds keeps the original grant, metadata included.

  Trusted-only: raises in a session, logged in or not, since no role qualifies its holder to hand
  out powers that span the whole app. Server code in a session that means it claims the server's
  authority with grant_role/4: `Auth.grant_role(user, MyApp.Admin, :global, trust: true)`.
  """
  @spec grant_role(struct | String.t(), module) :: :ok
  def grant_role(user_or_id, role), do: grant_global_role(user_or_id, role, [])

  @doc """
  Grants the given role to the given user on the given entity and returns :ok.

  Takes the user entity or a bare user id, the role name as the entity's own type declares it,
  and the entity: an entity struct grants the role on that row, an entity type module grants it
  on every row of the type, and :global grants the global role module the second argument names,
  as grant_role/2 does. Granting a role the user already holds on the same entity keeps the
  original grant, metadata included.

  A logged-in user must be allowed to grant the role by the entity type's allow :grant_role rules,
  the same answer can?/3 gives for {:grant_role, role} - by default their own role and every role
  it extends, so nobody hands out more than they hold, or a global role the line names. A
  logged-out visitor grants nothing. Code outside a session, like a seed, a Mix task, a console or
  an app's own plug or controller, grants whatever it needs, and a type-wide grant is
  trusted-only. The gate's answer holds until the grant lands: a revocation of the role it rests
  on waits for the grant to commit rather than slipping in between the two.
  """
  @spec grant_role(struct | String.t(), atom, struct | module | :global) :: :ok
  def grant_role(user_or_id, role, entity), do: grant_role(user_or_id, role, entity, [])

  @doc """
  Like grant_role/3, with options. `trust: true` is the only one: it claims the server's own
  authority, so the grant passes no gate, on a row, on a whole type or globally, in a session
  logged in or not. It is how a registration command gives the new user a role:

      Auth.grant_role(user, :member, team, trust: true)
      Auth.grant_role(user, MyApp.Admin, :global, trust: true)

  Options go only here, never in the third argument, so a command passing browser params as the
  entity can't have them claim trust. The grant records no granter, since the server gave it and
  a recorded granter can't be deleted while the grant stands. The browser refuses the option, since
  a client can't claim the server's authority. Raises Hologram.MisuseError for any other option.
  """
  @spec grant_role(struct | String.t(), atom, struct | module | :global, keyword) :: :ok
  def grant_role(user_or_id, role, :global, opts) do
    grant_global_role(user_or_id, role, opts)
  end

  def grant_role(_user_or_id, _role, entity, _opts) when is_list(entity) do
    raise MisuseError, misplaced_options_message("grant_role", entity)
  end

  def grant_role(user_or_id, role, entity, opts) do
    user_id = validate_user_id!(user_or_id)
    {entity_type, entity_id} = entity_reference(entity)

    validate_declared_role!(entity_type, role)

    trust? = trust_claimed?(opts, "grant_role")

    # Gate and write in one transaction, so the authority the gate read is still there when the
    # write lands - the gate holds the grant rows its answer rests on until the transaction ends.
    grant = fn ->
      if not trust?, do: authorize_grant!(entity_type, entity_id, role)

      granter_id = if not trust?, do: Context.actor_entity_id()

      trust?
      |> claimed_authority()
      |> Authority.with_authority(fn ->
        write_grant(user_id, entity_type, entity_id, role, granter_id)
      end)
    end

    {:ok, :ok} = DriverError.convert(fn -> Connection.transaction(grant) end)

    :ok
  end

  @doc false
  @spec apply_grant_write(RoleGrant.t(), String.t() | nil, MapSet.t({module, String.t()})) ::
          :created | :present | {:error, %{user_id: [:not_found]}}
  # grant_role/3's twin for a grant made in a browser: the same gate, asked about the actor the
  # request authenticated rather than about anything the batch carried.
  #
  # Where the verb reads an absent session as trusted code, this reads it as an anonymous one -
  # a client is never the trusted tier, so both shapes trusted code writes are refused outright and
  # nobody signed in grants nothing. The row is already built and its granter already overwritten
  # by Hologram.WriteBatch.Write.to_entity/1, so what is left is the gate and the insert.
  #
  # The creator's own grant is the one shape that passes no gate, for the reason
  # EntityOperations.create/1 asks none: granted_to: :creator is a declaration, not a permission
  # somebody holds. The rows the batch has created so far are what tell one from any other grant.
  def apply_grant_write(%RoleGrant{entity_id: nil} = grant, _actor_user_id, _created_rows) do
    raise Hologram.AccessDeniedError, trusted_write_message(trusted_scope(grant), "granted")
  end

  def apply_grant_write(%RoleGrant{}, nil, _created_rows) do
    raise Hologram.AccessDeniedError, logged_in_write_message("granted")
  end

  def apply_grant_write(%RoleGrant{} = grant, actor_user_id, created_rows) do
    entity_type = RoleGrant.entity_type(grant.entity_type)

    authority =
      if creator_grant?(grant, entity_type, actor_user_id, created_rows) do
        :creator_grant
      else
        check_grant!(gate_entity(entity_type, grant.entity_id), grant.role, actor_user_id)

        :rules
      end

    Authority.with_authority(authority, fn -> EntityOperations.create_if_absent(grant) end)
  rescue
    error in Postgrex.Error ->
      # A grantee that does not exist is the write's own mistake, answered the way any create
      # naming no row is - the verb raises for it, a batch is refused with the reference named.
      # The granter's reference cannot fail this way: the actor is authorized by a grant of their
      # own, which keeps their row undeletable - except for a creator's grant, whose granter and
      # grantee are the same acting user, and which the database may report under either name.
      grantee_constraint = grantee_fk_constraint()

      case error.postgres do
        %{code: :foreign_key_violation, constraint: ^grantee_constraint} ->
          {:error, %{user_id: [:not_found]}}

        _other_violation ->
          reraise error, __STACKTRACE__
      end
  end

  @doc """
  Returns true when the given user holds the given global role, or false otherwise.

  Takes the user entity or a bare user id, and nil for an anonymous session, which holds no role.
  The role is a module defined with use Hologram.Role. A module whose extends chain reaches the
  role counts as holding it, the way a rule referencing the role is satisfied by it.

  has_role? answers who someone is: a badge, an admin-only menu entry. It implies no permission
  and consults no policy. Anything that gates an action asks can?/3 - a rule can later admit other
  roles, and a role check would then be wrong with no error anywhere.

  Reads the grant store. Inside a render the question is recorded, so the rows answering it travel
  with the page and the browser answers the same from its own rows.
  """
  @spec has_role?(struct | Server.identity_id() | nil, module) :: boolean
  def has_role?(user_or_id, role) do
    validate_global_role!(role)

    DriverError.convert(fn ->
      user_or_id
      |> acting_user_id()
      |> grant_exists?(:global, Policy.expand_global_role(role), :stored)
    end)
  end

  @doc """
  Returns true when the given user holds the given role on the given entity, or false otherwise.

  Takes the user entity or a bare user id, and nil for an anonymous session, which holds no role.
  The role is a name the entity's own type declares - an undeclared one raises Hologram.MisuseError.
  A role whose extends chain reaches the given role counts as holding it: with
  `role :owner, extends: :member`, an owner has :member.

  The entity is a struct, asking about that row - a role held on the whole entity type counts
  there too - or an entity type module, asking about the role held on the whole type alone.

  has_role? answers who someone is on an entity: a badge, a join state, a leave button, a promote
  menu. It implies no permission and consults no policy. Anything that gates an action asks
  can?/3 - a rule can later admit other roles, and a role check would then be wrong with no error
  anywhere.

  Reads the grant store. Inside a render the question is recorded, so the rows answering it travel
  with the page and the browser answers the same from its own rows.
  """
  @spec has_role?(struct | Server.identity_id() | nil, atom, struct | module) :: boolean
  def has_role?(user_or_id, role, entity) do
    {entity_type, scope} = role_scope(entity)

    validate_declared_role!(entity_type, role)

    DriverError.convert(fn ->
      user_or_id
      |> acting_user_id()
      |> grant_exists?(scope, Entity.expand_role(entity_type, role), :stored)
    end)
  end

  @doc """
  Revokes the given global role from the given user and returns :ok.

  Takes the user entity or a bare user id. The role is a module defined with use Hologram.Role.
  Revoking a role the user does not hold is a no-op.

  Trusted-only: raises in a session, logged in or not, as its granting counterpart does. Server
  code in a session that means it claims the server's authority with revoke_role/4:
  `Auth.revoke_role(user, MyApp.Admin, :global, trust: true)`.
  """
  @spec revoke_role(struct | String.t(), module) :: :ok
  def revoke_role(user_or_id, role), do: revoke_global_role(user_or_id, role, [])

  @doc """
  Revokes the given role from the given user on the given entity and returns :ok.

  Takes the user entity or a bare user id, the role name, and an entity struct or entity type
  module for the entity, or :global for the global role module the second argument names, as
  revoke_role/2 does. Revoking a role the user does not hold is a no-op.

  For a logged-in user: revoking one's own role is always allowed, which is how a member leaves
  an entity - revoking someone else's requires being allowed to revoke that role by the entity
  type's allow :revoke_role rules, the same answer can?/3 gives for {:revoke_role, role}.
  Whether an entity may lose its last manager is the app's rule, not the framework's: a global
  role the gate names, or trusted code, can always grant on an entity nobody administers.
  A logged-out visitor revokes nothing. Code outside a session, like a seed, a Mix task, a console
  or an app's own plug or controller, is subject to neither gate, and is how an entity's roles are
  set up and torn down. A type-wide revocation is trusted-only. The gate's answer holds
  until the revocation lands: a revocation of the role it rests on waits for this one to commit
  rather than slipping in between the two.

  Two revocations taking each other's authority away at the same moment land one and refuse the
  other, as they would a moment apart. Inside a caller's transaction, the one PostgreSQL
  aborts as a deadlock victim raises Hologram.DatabaseError with the code :deadlock_detected instead,
  and the caller's transaction is the one to retry.
  """
  @spec revoke_role(struct | String.t(), atom, struct | module | :global) :: :ok
  def revoke_role(user_or_id, role, entity), do: revoke_role(user_or_id, role, entity, [])

  @doc """
  Like revoke_role/3, with options. `trust: true` is the only one: it claims the server's own
  authority, so the revocation passes no gate, on a row, on a whole type or globally, in a session
  logged in or not:

      Auth.revoke_role(user, :member, team, trust: true)
      Auth.revoke_role(user, MyApp.Admin, :global, trust: true)

  Options go only here, never in the third argument, so a command passing browser params as the
  entity can't have them claim trust. The browser refuses the option, since a client can't claim
  the server's authority. Raises Hologram.MisuseError for any other option.
  """
  @spec revoke_role(struct | String.t(), atom, struct | module | :global, keyword) :: :ok
  def revoke_role(user_or_id, role, :global, opts) do
    revoke_global_role(user_or_id, role, opts)
  end

  def revoke_role(_user_or_id, _role, entity, _opts) when is_list(entity) do
    raise MisuseError, misplaced_options_message("revoke_role", entity)
  end

  def revoke_role(user_or_id, role, entity, opts) do
    user_id = validate_user_id!(user_or_id)
    {entity_type, entity_id} = entity_reference(entity)

    validate_declared_role!(entity_type, role)

    trust? = trust_claimed?(opts, "revoke_role")

    # Gate and write in one transaction, so the authority the gate read is still there when the
    # write lands - the gate holds the grant rows its answer rests on until the transaction ends.
    revoke = fn ->
      if not trust?, do: authorize_revoke!(entity_type, entity_id, user_id, role)

      trust?
      |> claimed_authority()
      |> Authority.with_authority(fn ->
        delete_grant(user_id, entity_type, entity_id, role)
      end)
    end

    # Two gated revocations taking each other's authority away each hold the row the other
    # wants, and PostgreSQL aborts one as a deadlock victim: rerun, its gate finds the role gone
    # and refuses, the answer it would have given a moment later.
    {:ok, :ok} = DriverError.convert(fn -> Connection.retry_on_deadlock(revoke) end)

    :ok
  end

  @doc false
  @spec apply_revocation_write(RoleGrant.t(), String.t() | nil, pos_integer) :: :ok
  # revoke_role/3's twin for a revocation made in a browser: the same two gates, asked about the
  # actor the request authenticated rather than about anything the batch carried.
  #
  # Where the verb reads an absent session as trusted code, this reads it as an anonymous one -
  # a client is never the trusted tier, so both shapes trusted code writes are refused outright and
  # nobody signed in revokes nothing. The row comes from the store rather than from the write, so
  # its columns are the ones the grant was made with, whatever the client believed it was deleting.
  # The stamp is the write's, since the row read from the store carries none.
  def apply_revocation_write(%RoleGrant{} = grant, actor_user_id, stamp) do
    authorize_revocation_write!(grant, actor_user_id)

    # delete/3 refuses a row something else references, naming the referrer. Nothing references a
    # grant row - its relationships point at the user table, and no entity points at the store -
    # so the refusal has nothing to answer here, and the match says so rather than passing one on
    # as the :ok this function promises.
    :ok =
      Authority.with_authority(:rules, fn ->
        EntityOperations.delete(RoleGrant, grant.id, stamp: stamp)
      end)

    :ok
  end

  @doc false
  @spec authorize_revocation_write!(RoleGrant.t(), String.t() | nil) :: :ok
  # The gate of apply_revocation_write/3 on its own, for the applier to ask about the grant a
  # revocation states BEFORE it reads the store: a stale revocation answers with the row it was
  # stale against, and whether there is a row at all is an answer too - both for whoever may
  # revoke, not for whoever knows the id, which every client does since a grant's id is derived
  # from its grant. Asked about the grant rather than the row, the gate answers the same whether
  # or not the row exists.
  def authorize_revocation_write!(_grant, nil) do
    raise Hologram.AccessDeniedError, logged_in_write_message("revoked")
  end

  def authorize_revocation_write!(%RoleGrant{entity_id: nil} = grant, _actor_user_id) do
    raise Hologram.AccessDeniedError, trusted_write_message(trusted_scope(grant), "revoked")
  end

  def authorize_revocation_write!(%RoleGrant{} = grant, actor_user_id) do
    entity_type = RoleGrant.entity_type(grant.entity_type)
    entity = gate_entity(entity_type, grant.entity_id)

    check_revocation!(entity, grant.user_id, grant.role, actor_user_id)
  end

  @doc false
  # The given id when it is one Hologram generates - 22 base62 characters an entity id is - and
  # nil otherwise, for any value. A session's user id may be any UTF-8 string or integer (see
  # Hologram.Server.put_user_id/2), and one that names no user entity is anonymous to the rules,
  # the way the render's session user is nil for it.
  @spec canonical_id(any) :: Entity.id() | nil
  def canonical_id(id) do
    if Validator.attribute_value_valid?(id, :id), do: id
  end

  @doc """
  Returns the id of the user the running work is authorized as - the session's user id (see
  `Hologram.Server.put_user_id/2`), an entity id when the app signs its user entity in - or nil
  when the session is anonymous. Framework wrappers set the actor around the work they run, so the
  value always comes from an authenticated session and never from anything a client sends.

  A user id no user entity can have - an app's own serial id, say - is returned as it is. The data
  layer reads such a session as one with no user: its rules answer it as an anonymous session, and
  its writes are judged by them rather than trusted.

  Raises Hologram.MisuseError in a process started for a request's work that doesn't carry the user
  (see `as_current_user/1`), since nil there would read as a logged-out visitor.
  """
  @spec user_id() :: Server.identity_id() | nil
  defdelegate user_id, to: Context

  @doc """
  Wraps the given function so that it runs as the current user wherever it's called, for moving a
  request's work to another process:

      Task.start(Auth.as_current_user(fn -> DB.read(Note, id) end))

  Call it in the process doing the request's work, so outside the function you hand to the `Task`:
  the user is remembered right here, and stays the same whatever that process goes on to do. The
  wrapped function is judged by the same rules as the request, a logged-out visitor's included.
  Called in code no request started, like a seed, it keeps the server's authority.

  Run the wrapped function in a process started for it. A long-lived process that runs one, handed
  over through `Agent.update/2` or a `GenServer` message, counts as having served a request from
  then on, so the tasks a `Task.Supervisor` starts for it, and the processes it starts on another
  node, have to carry a user or claim trust.

  Takes a function of no arguments, or of one for the likes of `Task.async_stream/3`, and returns a
  function of the same arity. It takes no user, so it can't be used to act as anyone else.
  """
  @spec as_current_user((-> result)) :: (-> result) when result: any
  @spec as_current_user((arg -> result)) :: (arg -> result) when arg: any, result: any
  defdelegate as_current_user(fun), to: Context, as: :capture

  @doc """
  Returns the server's verdict on each operation of the given row's type it sends one on (see
  `Hologram.Policy.verdict_operations/1`) for the given user, keyed by its verdict key: what
  `can?/3` answers for the operation on the row, read as stored - what a client answers the
  operation by when the rows it holds leave the answer open. The read verdict is true without
  asking, since a client is sent only rows its user may read. Empty for a type with none. Takes
  nil for an anonymous session. A rule several operations share - a whole-row update rule covering
  a field's operation too - is answered once.
  """
  @spec verdicts(Server.identity_id() | nil, struct) :: %{String.t() => boolean}
  def verdicts(actor_user_id, %entity_type{} = row) do
    case Policy.verdict_operations(entity_type) do
      [] ->
        %{}

      pairs ->
        policy = Policy.build(entity_type)
        checker = &check_requirement(&1, &2, &3, :stored)
        canonical_user_id = canonical_id(actor_user_id)

        {answers, _held_by_rule} =
          Enum.map_reduce(pairs, %{}, fn
            {key, :read}, held_by_rule ->
              {{key, true}, held_by_rule}

            {key, operation}, held_by_rule ->
              rules = Policy.operation_rules(policy, operation)

              judge = &Evaluator.rule_matches?(&1, row, canonical_user_id, checker)
              {holds?, held_by_rule} = covered?(rules, judge, held_by_rule)

              {{key, holds?}, held_by_rule}
          end)

        Map.new(answers)
    end
  end

  # The acting user as rules read it - nil, an anonymous session, for an id no user entity can have.
  defp acting_user_id(user_or_id) do
    user_or_id
    |> actor_user_id()
    |> canonical_id()
  end

  defp actor_user_id(%{id: id}), do: id

  defp actor_user_id(user_id), do: user_id

  # Granting on an entity is the per-role question can?/3 answers, asked of the evaluator with
  # an id-only struct: a gate line carries no predicate and no delegation (the policy validator
  # refuses both), so nothing but the id is ever read, and the button and the gate agree by
  # construction. Running with no session is the trusted tier - scripts, consoles, seeds and an
  # app's own plugs and controllers grant whatever they need - and a signed-out visitor grants
  # nothing.
  defp authorize_grant!(_entity_type, nil, _role),
    do: authorize_trusted_write!("type-wide", "granted")

  defp authorize_grant!(entity_type, entity_id, role) do
    if Context.session?() do
      actor_user_id = logged_in_actor!("granted")

      check_grant!(gate_entity(entity_type, entity_id), role, actor_user_id)
    else
      :ok
    end
  end

  # Users may always revoke their own roles - leaving an entity needs no permission. Taking
  # a role from someone else is the per-role question can?/3 answers.
  defp authorize_revoke!(_entity_type, nil, _user_id, _role) do
    authorize_trusted_write!("type-wide", "revoked")
  end

  defp authorize_revoke!(entity_type, entity_id, user_id, role) do
    if Context.session?() do
      actor_user_id = logged_in_actor!("revoked")

      check_revocation!(gate_entity(entity_type, entity_id), user_id, role, actor_user_id)
    else
      :ok
    end
  end

  defp authorize_trusted_write!(scope, verb) do
    if Context.session?() do
      raise Hologram.AccessDeniedError, trusted_write_message(scope, verb)
    end

    :ok
  end

  # The per-role question both gates ask, with the answer held until the transaction ends: the
  # grant rows it rests on are share-locked as they are read, so a revocation of one of them - a
  # row lock of its own - waits for this transaction to commit rather than landing between the
  # read and the write it authorizes. A gate line reads nothing of the row but its id, so an
  # id-only struct is the whole entity it needs.
  defp check_authority!(entity, operation, role, actor_user_id) do
    if not can_from?(actor_user_id, {operation, role}, entity, :held) do
      raise Hologram.AccessDeniedError,
            unqualified_role_message(
              entity.__struct__,
              entity.id,
              actor_user_id,
              role,
              operation
            )
    end

    :ok
  end

  # The gate a grant passes, asked the same way by the verb and by a batch's grant write so the two
  # cannot drift: whoever is acting must be allowed to grant this role on this row.
  defp check_grant!(entity, role, actor_user_id) do
    check_authority!(entity, :grant_role, role, actor_user_id)
  end

  # Global roles are held without an entity - the grant shape leaving both scope columns nil.
  defp check_requirement({:global, role_modules}, _entity, actor_user_id, source) do
    grant_exists?(actor_user_id, :global, role_modules, source)
  end

  # Own roles are held on the entity itself or on its whole type - the two grant shapes the
  # store keeps apart by whether its entity_id column is nil.
  defp check_requirement({:own, role_names}, entity, actor_user_id, source) do
    grant_exists?(actor_user_id, {:own, entity.__struct__, entity.id}, role_names, source)
  end

  defp check_requirement(
         {:type, target_type, role_names},
         _entity,
         actor_user_id,
         source
       ) do
    grant_exists?(actor_user_id, {:type, target_type}, role_names, source)
  end

  # A role held on the row a chain of relationships leads to - the rows along the way read the way
  # a delegation reads its target, held under a write.
  defp check_requirement(
         {:rel, relationship_names, role_names},
         entity,
         actor_user_id,
         source
       ) do
    case chain_target_id(entity, relationship_names, delegation_read_opts(source)) do
      nil ->
        false

      target_id ->
        target_type = Entity.path_target(entity.__struct__, relationship_names)

        grant_exists?(actor_user_id, {:instance, target_type, target_id}, role_names, source)
    end
  end

  # The row a path in a condition reads its attribute off - the rows along the way read the way a
  # delegation reads its target, held under a write.
  defp check_requirement({:related, relationship_names}, entity, _actor_user_id, source) do
    chain_row(entity, relationship_names, delegation_read_opts(source))
  end

  # The rows of the set a quantifier's source leads to - each to-one followed to its row, each set
  # read whole, a set before the last relationship making the rows every path reaches one set, each
  # once - read raw, the way a delegation reads its target, and held under a write.
  defp check_requirement({:set, relationship_names}, entity, _actor_user_id, source) do
    set_rows(entity, relationship_names, delegation_read_opts(source), false)
  end

  # A write resting on the whole set also keeps rows from joining it until it commits - see
  # Hologram.DB.SetLock. A render, the sync and a check against a supplied grants list take no such
  # lock, as they take no row locks.
  defp check_requirement({:set, relationship_names, :whole}, entity, _actor_user_id, source) do
    set_rows(entity, relationship_names, delegation_read_opts(source), source == :held)
  end

  # The grant store's own policy: a role held on the entity this grant row names, or on its whole
  # type, as the gates that change the row read one. A type-wide grant row names no entity, and
  # only trusted code changes one, so this reference never admits it.
  defp check_requirement(
         {:named, target_type, role_names},
         entity,
         actor_user_id,
         source
       ) do
    case entity.entity_id do
      nil ->
        false

      entity_id ->
        grant_exists?(actor_user_id, {:own, target_type, entity_id}, role_names, source)
    end
  end

  # Delegation asks the related entity's policy for the operation the rule names, of the row its
  # chain of relationships leads to. The rows are read raw, because a policy that could not see its
  # own delegation target would deny everything. Under :held each is also share-locked until the
  # transaction ends, so the delegation is judged against the rows as they stand when the write
  # commits.
  defp check_requirement(
         {:via, delegated_operation, relationship_names},
         entity,
         actor_user_id,
         source
       ) do
    entity
    |> chain_row(relationship_names, delegation_read_opts(source))
    |> delegates?(actor_user_id, delegated_operation, source)
  end

  # What a rule can read as the row after a change, from the values it states: a value failing its
  # declaration or naming a row that doesn't exist can't be on that row, so the column reads as
  # stored and its name comes back, apart for each reason: whether a row exists isn't something a
  # refusal may say. A target found under :held stays locked, so it can't go between this read and
  # a rule's hop to it.
  @doc false
  @spec judged_values(module, map, list(struct) | :held | :stored) ::
          {map, list(atom), list(atom)}
  def judged_values(entity_type, values, source) do
    invalid =
      case Entity.validate(entity_type, values) do
        :ok -> []
        {:error, violations} -> Map.keys(violations)
      end

    valid = Map.drop(values, invalid)
    missing = missing_references(entity_type, valid, delegation_read_opts(source))

    {Map.drop(valid, missing), invalid, missing}
  end

  # What a rule can read as the row after a change, from the amounts it moves counters by: an amount
  # the column can't take, or a move to a value failing its declaration, can't be on that row, so
  # the column reads as stored and its name comes back.
  @doc false
  @spec judged_deltas(struct, %{atom => integer}) :: {%{atom => integer}, list(atom)}
  def judged_deltas(%entity_type{} = row, deltas) do
    {valid, invalid} =
      Enum.split_with(deltas, fn {name, amount} ->
        Validator.attribute_value_valid?(amount, :integer) and
          Entity.validate(entity_type, %{name => Map.fetch!(row, name) + amount}) == :ok
      end)

    {Map.new(valid), Keyword.keys(invalid)}
  end

  # The edges among the given ones that add a target with no row, which a rule reads as left out of
  # the set. A target found under :held stays locked, as a reference's does.
  @doc false
  @spec missing_edge_targets(
          module,
          %{{atom, Entity.id()} => :add | :delete},
          list(struct) | :held | :stored
        ) :: list({atom, Entity.id()})
  def missing_edge_targets(entity_type, edges, source) do
    read_opts = delegation_read_opts(source)

    for {{name, target_id} = edge, :add} <- edges,
        Validator.attribute_value_valid?(target_id, :id),
        target_type = Entity.related_type(entity_type, name),
        EntityOperations.get(target_type, target_id, read_opts) == nil do
      edge
    end
  end

  defp missing_references(entity_type, values, read_opts) do
    entity_type.__relationships__()
    |> Enum.reject(fn {_name, target, _opts} -> is_list(target) end)
    |> Enum.flat_map(fn {name, target_type, _opts} ->
      field = String.to_existing_atom("#{name}_id")
      target_id = Map.get(values, field)

      if target_id == nil or EntityOperations.get(target_type, target_id, read_opts),
        do: [],
        else: [field]
    end)
  end

  # What a rule reads from a row of the database as a change would leave it. Each hop applies the
  # change, since a set read by id can't see it: the changed row is presented as it will be, and joins
  # or leaves the sets its new values and edges put it in or take it out of. A role is looked up, and
  # a delegated rule judged, against the database as stored, on the row the chain leads to.
  defp check_after_requirement(
         {:related, relationship_names},
         %{@after_change => true} = row,
         _actor_user_id,
         source,
         new_row
       ) do
    after_chain_row(row, relationship_names, delegation_read_opts(source), new_row)
  end

  defp check_after_requirement(
         {:set, relationship_names},
         %{@after_change => true} = row,
         _actor_user_id,
         source,
         new_row
       ) do
    after_set_rows(row, relationship_names, delegation_read_opts(source), false, new_row)
  end

  defp check_after_requirement(
         {:set, relationship_names, :whole},
         %{@after_change => true} = row,
         _actor_user_id,
         source,
         new_row
       ) do
    read_opts = delegation_read_opts(source)

    after_set_rows(row, relationship_names, read_opts, source == :held, new_row)
  end

  defp check_after_requirement(
         {:rel, relationship_names, role_names},
         %{@after_change => true} = row,
         actor_user_id,
         source,
         new_row
       ) do
    {hops, [last_name]} = Enum.split(relationship_names, -1)

    with %{} = end_row <- after_chain_row(row, hops, delegation_read_opts(source), new_row),
         target_id when target_id != nil <- related_id(end_row, last_name) do
      target_type = Entity.path_target(row.__struct__, relationship_names)

      grant_exists?(actor_user_id, {:instance, target_type, target_id}, role_names, source)
    else
      nil -> false
    end
  end

  defp check_after_requirement(
         {:via, delegated_operation, relationship_names},
         %{@after_change => true} = row,
         actor_user_id,
         source,
         new_row
       ) do
    read_opts = delegation_read_opts(source)

    row
    |> after_chain_row(relationship_names, read_opts, new_row)
    |> stored_target(read_opts, new_row)
    |> delegates?(actor_user_id, delegated_operation, source)
  end

  defp check_after_requirement(requirement, row, actor_user_id, source, _new_row) do
    check_requirement(requirement, row, actor_user_id, source)
  end

  # A delegated rule is asked about a row as it stands, so a chain leading back to the changed row
  # asks about the row as stored.
  defp stored_target(%new_type{id: new_id}, read_opts, %new_type{id: new_id}),
    do: EntityOperations.get(new_type, new_id, read_opts)

  defp stored_target(target, _read_opts, _new_row), do: target

  defp after_chain_row(nil, _relationship_names, _read_opts, _new_row), do: nil

  defp after_chain_row(row, [], _read_opts, _new_row), do: row

  defp after_chain_row(row, [relationship_name | rest], read_opts, new_row) do
    row
    |> after_to_one(relationship_name, read_opts, new_row)
    |> after_chain_row(rest, read_opts, new_row)
  end

  # A reference naming the changed row leads to it as it will be, with no read.
  defp after_to_one(row, relationship_name, read_opts, %new_type{id: new_id} = new_row) do
    target_type = relationship_target(row.__struct__, relationship_name)

    case related_id(row, relationship_name) do
      nil ->
        nil

      ^new_id when target_type == new_type ->
        new_row

      target_id ->
        with %{} = target <- EntityOperations.get(target_type, target_id, read_opts) do
          Map.put(target, @after_change, true)
        end
    end
  end

  defp after_set_rows(row, relationship_names, read_opts, hold_set?, new_row) do
    Enum.reduce(relationship_names, [row], fn relationship_name, rows ->
      rows
      |> Enum.flat_map(&after_linked_rows(&1, relationship_name, read_opts, hold_set?, new_row))
      |> Enum.uniq_by(& &1.id)
    end)
  end

  # In id order, as a set is read, so a derived set's bounds see what the database would return.
  defp after_linked_rows(row, relationship_name, read_opts, hold_set?, new_row) do
    entity_type = row.__struct__

    cond do
      to_one?(entity_type, relationship_name) ->
        row
        |> after_to_one(relationship_name, read_opts, new_row)
        |> List.wrap()

      row.id == nil ->
        []

      true ->
        if hold_set?, do: SetLock.hold!(entity_type, row.id)

        entity_type
        |> EntityOperations.related_rows(row.id, relationship_name, read_opts)
        |> after_set_members(row, relationship_name, read_opts, new_row)
        |> Enum.map(&Map.put(&1, @after_change, true))
        |> Enum.sort_by(& &1.id)
    end
  end

  # The members of the set the given owner holds under the given relationship, once the change has
  # applied, from the ones stored.
  defp after_set_members(rows, %owner_type{} = owner, relationship_name, read_opts, new_row) do
    %new_type{id: new_id} = new_row

    case Entity.inverse_relationship(owner_type, relationship_name) do
      %{reference?: true, forward: forward, target: ^new_type} ->
        after_reference_members(rows, owner, forward, new_row)

      %{forward: forward, target: ^new_type} ->
        after_pair_members(rows, owner, forward, new_row)

      nil when owner_type == new_type and owner.id == new_id ->
        rows
        |> with_call_edges(owner_type, relationship_name, read_opts, new_row)
        |> present_row(new_row)

      _other_set ->
        present_row(rows, new_row)
    end
  end

  # The changed row belongs to the set its reference names, whatever it held before.
  defp after_reference_members(rows, owner, forward, new_row) do
    others = without_row(rows, new_row)
    reference_field = String.to_existing_atom("#{forward}_id")

    if Map.fetch!(new_row, reference_field) == owner.id, do: [new_row | others], else: others
  end

  # A pair of the changed row's own to-many: the call's edge on this owner overrides the stored one.
  defp after_pair_members(rows, owner, forward, new_row) do
    case Map.get(new_row.__meta__.relationship_ops, {forward, owner.id}) do
      :add -> [new_row | without_row(rows, new_row)]
      :delete -> without_row(rows, new_row)
      nil -> present_row(rows, new_row)
    end
  end

  # The changed row's own to-many with the call's edges applied: an add already stored and a delete
  # not stored change nothing, and a target that is gone is left out for the edge write to refuse.
  defp with_call_edges(rows, entity_type, relationship_name, read_opts, new_row) do
    target_type = Entity.related_type(entity_type, relationship_name)

    new_row.__meta__.relationship_ops
    |> Enum.filter(fn {{name, _target_id}, _op} -> name == relationship_name end)
    |> Enum.reduce(rows, fn
      {{_name, target_id}, :delete}, members ->
        Enum.reject(members, &(&1.id == target_id))

      {{_name, target_id}, :add}, members ->
        if Enum.any?(members, &(&1.id == target_id)) do
          members
        else
          target_type
          |> EntityOperations.get(target_id, read_opts)
          |> List.wrap()
          |> Enum.concat(members)
        end
    end)
  end

  defp present_row(rows, %new_type{id: new_id} = new_row) do
    Enum.map(rows, fn
      %^new_type{id: ^new_id} -> new_row
      row -> row
    end)
  end

  defp without_row(rows, %new_type{id: new_id}) do
    Enum.reject(rows, &match?(%^new_type{id: ^new_id}, &1))
  end

  # The gate a revocation passes, asked the same way by the verb and by a batch's revocation write
  # so the two cannot drift: dropping one's own role needs no permission, taking someone else's is
  # the per-role question. Whether an entity may lose its last manager is the app's rule.
  defp check_revocation!(_entity, user_id, _role, user_id), do: :ok

  defp check_revocation!(entity, _user_id, role, actor_user_id) do
    check_authority!(entity, :revoke_role, role, actor_user_id)
  end

  # The authority of a write the verb's own gate let through, or that a trust claim took past it. A
  # user dropping their own role is on the rules' authority too: the gate is what answers for them.
  defp claimed_authority(true), do: Authority.resolve(:trust)

  defp claimed_authority(false), do: Authority.resolve(nil)

  # The row a chain of to-one relationships leads to, read with the given options, or nil at the
  # first reference that is empty or names a row that is gone. A reference to the row's own id on
  # its own type that finds no stored row names the row being created, so it leads to the row in
  # hand: no other transaction can commit a row under that id, since the insert would collide with
  # it. A stored row is found by the read, so the reference leads to it as stored.
  defp chain_row(nil, _relationship_names, _read_opts), do: nil

  defp chain_row(entity, [], _read_opts), do: entity

  defp chain_row(%entity_type{} = entity, [relationship_name | rest], read_opts) do
    case related_id(entity, relationship_name) do
      nil ->
        nil

      target_id ->
        target_type = relationship_target(entity_type, relationship_name)

        target_type
        |> EntityOperations.get(target_id, read_opts)
        |> own_row_if_missing(entity, target_type, target_id)
        |> chain_row(rest, read_opts)
    end
  end

  defp own_row_if_missing(nil, %entity_type{id: id} = entity, entity_type, id), do: entity

  defp own_row_if_missing(row, _entity, _target_type, _target_id), do: row

  # The creator's own grant, arriving beside the create that earned it: the acting user taking a
  # role the type declares granted_to: :creator, on a row an earlier write of this same batch made.
  # The server writes that grant itself inside the create's transaction, so what the browser sends
  # can only be the same row - it sends it to hold the role before the write lands, and asking the
  # rules about it would refuse every type that declares a creator role without also declaring who
  # may grant it.
  #
  # All three parts are read here rather than taken from the write. The batch's own creates are
  # what make the third checkable, and it is the one carrying the weight: a grant on a row this
  # batch did not make is an ordinary grant, whoever sent it and whatever it names.
  defp creator_grant?(grant, entity_type, actor_user_id, created_rows) do
    grant.user_id == actor_user_id and
      MapSet.member?(created_rows, {entity_type, grant.entity_id}) and
      creator_role?(entity_type, grant.role)
  end

  defp creator_role?(entity_type, role) do
    Enum.any?(entity_type.__roles__(), fn {name, opts} ->
      name == role and Keyword.get(opts, :granted_to) == :creator
    end)
  end

  # Whether one of the given rules holds, reusing the answers already known for rules other fields
  # share - a rule covering several fields reads the grants and rows it rests on once.
  defp covered?([], _judge, held_by_rule), do: {false, held_by_rule}

  defp covered?([rule | later_rules], judge, held_by_rule) do
    {holds?, held_by_rule} =
      case Map.fetch(held_by_rule, rule) do
        {:ok, holds?} ->
          {holds?, held_by_rule}

        :error ->
          holds? = judge.(rule)

          {holds?, Map.put(held_by_rule, rule, holds?)}
      end

    if holds?,
      do: {true, held_by_rule},
      else: covered?(later_rules, judge, held_by_rule)
  end

  defp delegates?(nil, _actor_user_id, _operation, _source), do: false

  defp delegates?(target, actor_user_id, operation, source) do
    evaluate(actor_user_id, operation, target, source)
  end

  # A write holds the delegation target it read until it commits, the way it holds the grant rows -
  # share-locked, so a change to the row waits for the write rather than landing between its
  # evaluation and its commit. A render, the sync and a check against a supplied grants list read
  # it plainly: nothing is being written on their answer.
  defp delegation_read_opts(:held), do: [lock: :share]

  defp delegation_read_opts(_source), do: []

  # Nils encode the type-wide and global grant shapes, so the lookup matches them as values -
  # the same comparison the store's unique index makes, which is what identifies ONE grant and
  # why the row is not found by id. It is locked as it is found, so the delete that follows
  # removes the row this statement read rather than whatever stands there by then.
  #
  # Removing it through the delete verb rather than with a DELETE of its own is what records it:
  # one path records every deletion, and a grant row is spoken of on the stream exactly as any
  # other row is. A client watching its own grants is told a row is gone by the round the effect
  # wakes, so a revocation nothing records is a revocation no client hears about until it renders
  # afresh. Revoking a role the user does not hold finds no rows and records nothing.
  #
  # The statement raises its own error rather than failing a match, since a deadlock victim is
  # told apart by that error.
  # sobelow_skip ["SQL.Query"]
  defp delete_grant(user_id, entity_type, entity_id, role) do
    statement = """
    SELECT "id" FROM "#{Mapper.data_schema()}"."hologram_role_grant"
    WHERE "user_id" = $1
      AND "entity_type" IS NOT DISTINCT FROM $2::#{qualified_enum_type("entity_type")}
      AND "entity_id" IS NOT DISTINCT FROM $3
      AND "role" = $4::#{qualified_enum_type("role")}
    FOR UPDATE
    """

    params = [
      Codec.encode(user_id, :id),
      entity_type && Codec.encode_enum_value(entity_type),
      Codec.encode(entity_id, :id),
      Codec.encode(role, :enum)
    ]

    {:ok, :ok} =
      Connection.transaction(fn ->
        rows =
          case Connection.query(statement, params) do
            {:ok, %Postgrex.Result{rows: rows}} -> rows
            {:error, error} -> raise error
          end

        Enum.each(rows, fn [id] ->
          :ok = EntityOperations.delete(RoleGrant, Codec.decode(id, :id))
        end)
      end)

    :ok
  end

  # An own-scope check matches the row naming the entity AND the type-wide row, which is why
  # nil rides in the id list beside the ids - the store keeps the two apart by that column being
  # null, and a membership list holding nil compiles to "= ANY(...) OR IS NULL".
  defp entity_reference(entity) when is_struct(entity) do
    {entity.__struct__, validate_id!(entity.id, "entity")}
  end

  defp entity_reference(entity), do: {entity, nil}

  defp entity_type_value(entity_type), do: Codec.encode_enum_value(entity_type)

  # The DSL takes a list of roles as sugar for one line per role, so there is no rule keyed by a
  # list to answer - and "all of them" and "any of them" are each other's opposite, so neither is
  # chosen silently.
  defp evaluate(_user_or_id, {name, role_names} = operation, _entity, _source)
       when name in [:grant_role, :revoke_role] and is_list(role_names) do
    raise MisuseError, "can? asks about one role - #{inspect(operation)} names several"
  end

  # A field is covered by its own key's rules and the whole row's, so it is answered through the
  # coverage the Writer judges an update by rather than through one key's rules.
  defp evaluate(user_or_id, {:update, field_names} = operation, entity, source)
       when is_atom(field_names) or is_list(field_names) do
    if is_list(field_names) and List.improper?(field_names) do
      raise MisuseError, @operation_shape_message
    end

    Policy.validate_operation!(entity.__struct__, operation)

    uncovered_fields(user_or_id, entity, List.wrap(field_names), source) == []
  end

  defp evaluate(_user_or_id, {name, role_name}, _entity, _source)
       when not is_atom(name) or not is_atom(role_name) do
    raise MisuseError, @operation_shape_message
  end

  defp evaluate(_user_or_id, operation, _entity, _source)
       when is_tuple(operation) and tuple_size(operation) != 2 do
    raise MisuseError, @operation_shape_message
  end

  defp evaluate(_user_or_id, operation, _entity, _source)
       when not is_atom(operation) and not is_tuple(operation) do
    raise MisuseError, @operation_shape_message
  end

  defp evaluate(user_or_id, operation, entity, source) do
    Policy.validate_operation!(entity.__struct__, operation)

    policy = Policy.build(entity.__struct__)
    checker = &check_requirement(&1, &2, &3, source)
    row = judged_row(entity, operation)

    Evaluator.grants?(policy, operation, row, acting_user_id(user_or_id), checker)
  end

  defp evaluate_change(user_or_id, :update, %entity_type{} = row, changes, new_row) do
    fields = Policy.changed_field_names(entity_type, Map.keys(changes))

    uncovered_fields(user_or_id, row, fields, :stored, new_row) == []
  end

  defp evaluate_change(user_or_id, {:update, field_names} = operation, row, _changes, new_row)
       when is_atom(field_names) or is_list(field_names) do
    Policy.validate_operation!(row.__struct__, operation)

    uncovered_fields(user_or_id, row, List.wrap(field_names), :stored, new_row) == []
  end

  defp evaluate_change(user_or_id, operation, %entity_type{} = row, _changes, new_row)
       when is_atom(operation) do
    Policy.validate_operation!(entity_type, operation)

    if operation not in Policy.update_names(entity_type) do
      raise MisuseError, change_operation_message(operation)
    end

    judge = rule_judge(row, new_row, acting_user_id(user_or_id), :stored)

    entity_type
    |> Policy.build()
    |> Map.get(operation, [])
    |> Enum.any?(judge)
  end

  defp evaluate_change(_user_or_id, operation, _row, _changes, _new_row) do
    raise MisuseError, change_operation_message(operation)
  end

  defp change_operation_message(operation) do
    "can? with values takes :update, the name of an allow :update line, or {:update, field} / {:update, fields} - got #{inspect(operation)}"
  end

  defp reads_changed_row?(entity_type) do
    entity_type
    |> Policy.build()
    |> Map.values()
    |> Enum.any?(fn rules -> Enum.any?(rules, &Map.has_key?(&1, :exact)) end)
  end

  # The row the given values leave, carrying the timestamps a write of them would set, so a rule
  # ranking a set by them reads what the write would.
  defp row_with_values(%entity_type{} = row, changes) do
    {values, _invalid, _missing} = judged_values(entity_type, changes, :stored)

    written =
      if values == %{},
        do: values,
        else: Map.merge(values, EntityOperations.written_timestamps(row, nil, Clock.stamp()))

    after_row(row, written, %{}, %{})
  end

  defp validate_change_row!(%{__meta__: %{attribute_ops: attribute_ops, relationship_ops: edges}})
       when attribute_ops == %{} and edges == %{},
       do: :ok

  defp validate_change_row!(%entity_type{id: id}) do
    raise MisuseError,
          "can? with values asks about a row as stored - #{inspect(entity_type)} #{inspect(id)} carries recorded changes, so its fields no longer hold the stored values"
  end

  # The given row with the stored value put back into each server-only attribute holding the
  # placeholder - a template, a derived field and the props it passes hold the row stripped (see
  # Hologram.Entity.ServerOnly), while a rule reading such an attribute is the server's to judge on
  # the row as stored, as the browser's verdict on it is. Read raw by id, the way a delegation
  # reads its target, and only when a rule of the asked operation reads a server-only attribute -
  # for an update, any update line's (see Policy.operation_reads_server_only?/2) - so a template
  # asking about each row it lists reads none for a type whose rules read none. Only those
  # attributes are put back, so a field the caller changed is judged as given, and a row with no
  # stored copy, a new struct, keeps its placeholders. A struct that is no entity reaches the
  # operation's validation as it did.
  defp with_stored_server_only(%entity_type{} = row, operation) do
    placeholder_names =
      for {name, value} <- Map.from_struct(row), Entity.server_only?(value), do: name

    if placeholder_names != [] and Reflection.entity?(entity_type) and row.id != nil do
      put_stored_server_only(row, placeholder_names, operation)
    else
      row
    end
  end

  defp with_stored_server_only(entity, _operation), do: entity

  defp put_stored_server_only(%entity_type{} = row, placeholder_names, operation) do
    names =
      entity_type
      |> Entity.server_only_attribute_names()
      |> Enum.filter(&(&1 in placeholder_names))

    case names != [] and Policy.operation_reads_server_only?(entity_type, operation) and
           EntityOperations.get(entity_type, row.id) do
      %^entity_type{} = stored -> Map.merge(row, Map.take(stored, names))
      _no_stored_copy -> row
    end
  end

  # A keyword list holding a __struct__ key becomes a struct once it's a map, so it's judged as one.
  defp validate_change_values!(entity_type, values) do
    changes = if Keyword.keyword?(values), do: Map.new(values), else: values

    if is_struct(changes) or not is_map(changes) do
      raise MisuseError,
            "can? takes the values of a change as a keyword list or a map - got #{inspect(values)}"
    end

    EntityOperations.validate_update!(entity_type, changes)
  end

  defp grant_answer(rows, :held), do: rows != []

  defp grant_answer([[exists?]], :stored), do: exists?

  # Private so grant_role/2, which only ever refuses in a browser, reaches no permission function:
  # a page calling it has no grant rows to sync. A global grant is the server's, so it records no
  # granter.
  defp grant_global_role(user_or_id, role, opts) do
    user_id = validate_user_id!(user_or_id)

    validate_global_role!(role)

    trust? = trust_claimed?(opts, "grant_role")

    if not trust?, do: authorize_trusted_write!("global", "granted")

    DriverError.convert(fn ->
      trust?
      |> claimed_authority()
      |> Authority.with_authority(fn -> write_grant(user_id, nil, nil, role, nil) end)
    end)
  end

  defp grant_group_key({user_id, {:own, entity_type, _entity_id}}), do: {user_id, entity_type}

  defp grant_group_key({user_id, {:instance, entity_type, _entity_id}}),
    do: {user_id, entity_type}

  defp grant_group_key({user_id, {:type, entity_type}}), do: {user_id, entity_type}

  defp grant_group_key({user_id, :global}), do: {user_id, nil}

  defp grant_group_entity_ids({:own, _entity_type, entity_id}), do: [entity_id, nil]

  defp grant_group_entity_ids({:instance, _entity_type, entity_id}), do: [entity_id]

  defp grant_group_entity_ids({:type, _entity_type}), do: [nil]

  defp grant_group_entity_ids(:global), do: [nil]

  defp grant_group_rows({{user_id, nil}, _scopes}, session_user_id) do
    RoleGrant
    |> Query.filter(user_id: ^user_id, entity_type: nil, entity_id: nil)
    |> run_carried_grants_query(session_user_id)
  end

  defp grant_group_rows({{user_id, entity_type}, scopes}, session_user_id) do
    entity_ids =
      scopes
      |> Enum.flat_map(&grant_group_entity_ids/1)
      |> Enum.uniq()

    RoleGrant
    |> Query.filter(
      user_id == ^user_id and entity_type == ^entity_type and entity_id in ^entity_ids
    )
    |> run_carried_grants_query(session_user_id)
  end

  defp grant_scope_groups(scopes) do
    scopes
    |> Enum.group_by(&grant_group_key/1, fn {_user_id, scope} -> scope end)
    |> Enum.sort_by(fn {{user_id, entity_type}, _scopes} -> {user_id, inspect(entity_type)} end)
  end

  defp grant_exists?(_actor_user_id, _scope, [], _source), do: false

  # No stored grant can name an id the framework never generated, so an id in any other
  # spelling holds nothing - checking access with one is a denial, not an error.
  defp grant_exists?(actor_user_id, scope, role_names, source) do
    case canonical_id(actor_user_id) do
      nil -> false
      user_id -> grant_held?(user_id, scope, role_names, source)
    end
  end

  # Every rule kind funnels through here, so this is the one place a render's questions can be
  # caught - and questions are all there is to catch: what runs below answers with a boolean, or
  # with a bare 1 per matching row, and materializes no entity row either way.
  defp grant_held?(actor_user_id, scope, role_names, source) when source in [:held, :stored] do
    Carry.record_grant_scope(actor_user_id, scope)

    query_grant_exists?(actor_user_id, scope, role_names, source)
  end

  # A check against a list the caller supplied is nobody's question: the rows are already in
  # hand, so there is nothing for a render to gather and nothing to record.
  defp grant_held?(actor_user_id, scope, role_names, grants) do
    Enum.any?(grants, &grant_matches?(&1, actor_user_id, scope, role_names))
  end

  # What the store's own statement asks, asked of a row already read: the same comparison per
  # column, nil included, which is what keeps the two ways of answering one rule in step.
  defp grant_matches?(grant, actor_user_id, scope, role_names) do
    grant.user_id == actor_user_id and grant.role in role_names and scope_matches?(grant, scope)
  end

  defp grant_statement(selection, :held), do: selection <> "FOR SHARE"

  defp grant_statement(selection, :stored), do: "SELECT EXISTS (#{selection})"

  defp run_carried_grants_query(query, session_user_id) do
    query
    |> Stage.normalize()
    |> QueryRunner.run_policied(DB.mapping(), session_user_id)
  end

  defp grantee_fk_constraint do
    %{columns: columns} = Map.fetch!(DB.mapping(), RoleGrant)

    columns
    |> Enum.find(&(&1.name == "user_id"))
    |> Map.fetch!(:fk_constraint)
  end

  # The row a rule reads for the given operation. A create is judged on everything the row is created
  # with, the links recorded on it included, so its row is marked for linked_rows/4 to add them. The
  # mark stays on the row when a reference leads back to it. A row read from the database has no
  # recorded links, so a delegated :create reads it as stored.
  defp judged_row(entity, :create), do: Map.put(entity, @new_row, true)

  defp judged_row(entity, _operation), do: entity

  # The rows one relationship of a row leads to: a stored to-one's row, or nothing when its reference
  # is empty or names a row that is gone, and the rows of a set - a to-many or an inverse, which may
  # hold one row. A row with no id yet has nothing stored in any set of its. A row being created holds
  # the links recorded on it too.
  defp linked_rows(row, relationship_name, read_opts, hold_set?) do
    entity_type = row.__struct__

    cond do
      to_one?(entity_type, relationship_name) ->
        row
        |> chain_row([relationship_name], read_opts)
        |> List.wrap()

      row.id == nil ->
        with_recorded_links([], row, relationship_name, read_opts)

      true ->
        if hold_set?, do: SetLock.hold!(entity_type, row.id)

        entity_type
        |> EntityOperations.related_rows(row.id, relationship_name, read_opts)
        |> with_recorded_links(row, relationship_name, read_opts)
    end
  end

  # The given stored rows of a set of the given row, with the targets of the links recorded on a row
  # being created, in id order, as a set is read. A recorded delete removes nothing, since a new row
  # has no links, and a target with no row is left out. A link to the row itself leads to the row in
  # hand.
  defp with_recorded_links(
         rows,
         %entity_type{@new_row => true} = row,
         relationship_name,
         read_opts
       ) do
    stored_ids = MapSet.new(rows, & &1.id)

    linked =
      for {{^relationship_name, target_id}, :add} <- row.__meta__.relationship_ops,
          target_id not in stored_ids,
          target_type = Entity.related_type(entity_type, relationship_name),
          target = recorded_target(row, target_type, target_id, read_opts) do
        target
      end

    rows
    |> Enum.concat(linked)
    |> Enum.sort_by(& &1.id)
  end

  defp with_recorded_links(rows, _row, _relationship_name, _read_opts), do: rows

  defp recorded_target(%entity_type{id: id} = row, entity_type, id, _read_opts), do: row

  defp recorded_target(_row, target_type, target_id, read_opts) do
    EntityOperations.get(target_type, target_id, read_opts)
  end

  # Enum params are cast to their column's type in SQL rather than the columns to text, so
  # grant lookups keep using the store's unique index.
  defp qualified_enum_type(column_name) do
    %{columns: columns} = Map.fetch!(DB.mapping(), RoleGrant)

    enum_type =
      columns
      |> Enum.find(&(&1.name == column_name))
      |> Map.fetch!(:sql_type)

    ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(enum_type)})
  end

  # The :held statement share-locks the rows it matches, so a revocation's FOR UPDATE on any of
  # them waits for this transaction - and only those rows, the ones the answer rests on. :stored
  # keeps the EXISTS, which stops at the first matching row: a sync round asks it many times over.
  #
  # The statement raises its own error rather than failing a match: a held read waits on a
  # revocation's row lock, and a deadlock victim is told apart by that error.
  # sobelow_skip ["SQL.Query"]
  defp query_grant_exists?(actor_user_id, scope, role_names, source) do
    {scope_condition, scope_params} = scope_condition(scope)
    role_placeholder = "$#{length(scope_params) + 2}"

    selection = """
    SELECT 1 FROM "#{Mapper.data_schema()}"."hologram_role_grant"
    WHERE "user_id" = $1
      AND #{scope_condition}
      AND "role" = ANY(#{role_placeholder}::#{qualified_enum_type("role")}[])
    """

    role_values = Enum.map(role_names, &Codec.encode(&1, :enum))
    params = Enum.concat([[Codec.encode(actor_user_id, :id)], scope_params, [role_values]])

    statement = grant_statement(selection, source)

    rows =
      case Connection.query(statement, params) do
        {:ok, %Postgrex.Result{rows: rows}} -> rows
        {:error, error} -> raise error
      end

    grant_answer(rows, source)
  end

  defp related_id(entity, relationship_name) do
    Map.fetch!(entity, String.to_existing_atom("#{relationship_name}_id"))
  end

  defp relationship_target(entity_type, relationship_name) do
    {_name, target_type, _opts} =
      Enum.find(entity_type.__relationships__(), fn {name, _type, _opts} ->
        name == relationship_name
      end)

    target_type
  end

  # How a rule is judged for an update: on the row the change leaves when given one, and otherwise
  # on the stored row alone.
  defp rule_judge(row, nil, actor_user_id, source) do
    checker = &check_requirement(&1, &2, &3, source)

    &Evaluator.rule_matches?(&1, row, actor_user_id, checker)
  end

  defp rule_judge(row, new_row, actor_user_id, source) do
    checker = after_checker(new_row, source)

    &Evaluator.rule_matches?(&1, row, new_row, actor_user_id, checker)
  end

  # Private for the reason grant_global_role/3 is.
  defp revoke_global_role(user_or_id, role, opts) do
    user_id = validate_user_id!(user_or_id)

    validate_global_role!(role)

    trust? = trust_claimed?(opts, "revoke_role")

    if not trust?, do: authorize_trusted_write!("global", "revoked")

    DriverError.convert(fn ->
      trust?
      |> claimed_authority()
      |> Authority.with_authority(fn -> delete_grant(user_id, nil, nil, role) end)
    end)
  end

  # What a role check reads. A struct asks about its row and the type-wide grant beside it - the
  # scope a rule naming the type's own role reads, so the two agree on every id, a nil id matching
  # the type-wide grant alone. An entity type module asks about the type-wide grant.
  defp role_scope(entity) when is_struct(entity) do
    {entity.__struct__, {:own, entity.__struct__, entity.id}}
  end

  defp role_scope(entity_type), do: {entity_type, {:type, entity_type}}

  defp scope_matches?(grant, :global) do
    grant.entity_type == nil and grant.entity_id == nil
  end

  defp scope_matches?(grant, {:instance, entity_type, entity_id}) do
    grant.entity_type == entity_type and grant.entity_id == entity_id
  end

  # An own-scope check matches the row naming the entity AND the type-wide row, which is the
  # nil the store's condition admits beside the id.
  defp scope_matches?(grant, {:own, entity_type, entity_id}) do
    grant.entity_type == entity_type and grant.entity_id in [entity_id, nil]
  end

  defp scope_matches?(grant, {:type, entity_type}) do
    grant.entity_type == entity_type and grant.entity_id == nil
  end

  defp scope_condition({:own, entity_type, entity_id}) do
    condition =
      ~s|"entity_type" = $2::#{qualified_enum_type("entity_type")} | <>
        ~s|AND ("entity_id" = $3 OR "entity_id" IS NULL)|

    {condition, [entity_type_value(entity_type), Codec.encode(entity_id, :id)]}
  end

  defp scope_condition({:instance, entity_type, entity_id}) do
    condition =
      ~s|"entity_type" = $2::#{qualified_enum_type("entity_type")} AND "entity_id" = $3|

    {condition, [entity_type_value(entity_type), Codec.encode(entity_id, :id)]}
  end

  defp scope_condition({:type, entity_type}) do
    condition =
      ~s|"entity_type" = $2::#{qualified_enum_type("entity_type")} AND "entity_id" IS NULL|

    {condition, [entity_type_value(entity_type)]}
  end

  defp scope_condition(:global) do
    {~s|"entity_type" IS NULL AND "entity_id" IS NULL|, []}
  end

  # The rows of the set a chain of relationships leads to from the given row, each once.
  defp set_rows(entity, relationship_names, read_opts, hold_set?) do
    Enum.reduce(relationship_names, [entity], fn relationship_name, rows ->
      rows
      |> Enum.flat_map(&linked_rows(&1, relationship_name, read_opts, hold_set?))
      |> Enum.uniq_by(& &1.id)
    end)
  end

  # A stored to-one holds its reference on the row - every other relationship, an inverse holding
  # one row included, is read from the other side.
  defp to_one?(entity_type, relationship_name) do
    Entity.inverse_relationship(entity_type, relationship_name) == nil and
      is_atom(relationship_target(entity_type, relationship_name))
  end

  defp unknown_global_role_message(role) do
    case Model.roles() do
      [] ->
        "unknown global role #{inspect(role)} - no module is defined with use Hologram.Role"

      role_modules ->
        declared_roles =
          role_modules
          |> Enum.sort_by(&inspect/1)
          |> Enum.map_join(", ", &inspect/1)

        "unknown global role #{inspect(role)} - defined global roles are: #{declared_roles}"
    end
  end

  # The refusal teaches: which roles the acting user holds that reach the entity, what those
  # may grant (or revoke) there, whether the role asked for extends one of them, and the line
  # that would cover it if the omission was not intended.
  defp unqualified_role_message(entity_type, entity_id, actor_user_id, role, operation) do
    verb = operation_verb(operation)
    entity = "#{inspect(entity_type)} #{inspect(entity_id)}"

    case held_role_names(actor_user_id, entity_type, entity_id) do
      [] ->
        "the acting user holds no role on #{entity} that may #{verb} #{inspect(role)}"

      held_names ->
        covered = covered_role_names(entity_type, entity_id, actor_user_id, operation)

        "the acting user holds #{join_role_names(held_names)} on #{entity}, which may #{verb} #{covered_description(covered, role)}. " <>
          extends_sentence(entity_type, held_names, role) <>
          "Declare `allow {#{inspect(operation)}, #{inspect(role)}}, to: #{inspect(single_or_list(held_names))}` on #{inspect(entity_type)} if that is intended."
    end
  end

  defp covered_description([], role), do: "no role there, #{inspect(role)} included"

  defp covered_description(covered, role),
    do: "#{join_role_names(covered)} but not #{inspect(role)}"

  # The declared roles the acting user may grant (or revoke) on the entity - the same question
  # the gate asked, once per role. Not through can?/3, which raises the database's failure as the
  # app gets it, while the callers match the driver's errors.
  defp covered_role_names(entity_type, entity_id, actor_user_id, operation) do
    entity = gate_entity(entity_type, entity_id)

    entity_type.__roles__()
    |> Enum.map(fn {name, _opts} -> name end)
    |> Enum.filter(&can_from?(actor_user_id, {operation, &1}, entity, :stored))
  end

  # Named when the role asked for extends a held own role - the case the derived default exists
  # for. A held global role module sits in no own chain.
  defp extends_sentence(entity_type, held_names, role) do
    declared_names = Enum.map(entity_type.__roles__(), fn {name, _opts} -> name end)

    extended =
      Enum.filter(held_names, fn held ->
        held != role and held in declared_names and role in Entity.expand_role(entity_type, held)
      end)

    case extended do
      [] -> ""
      _extended -> "#{inspect(role)} extends #{join_role_names(extended)}, so it holds more. "
    end
  end

  # A gate line reads nothing of the row but its id - the policy validator refuses predicates and
  # delegations on one - so the evaluator is asked about an id-only struct.
  defp gate_entity(entity_type, entity_id), do: struct(entity_type, id: entity_id)

  # The roles the acting user holds that reach the entity, as the gate reads them: on the row
  # itself or on its whole type, and the global roles held app-wide. Sorted, own names first. No
  # stored grant names an id no user entity can have, so there is nothing to look up for one.
  defp held_role_names(actor_user_id, entity_type, entity_id) do
    case canonical_id(actor_user_id) do
      nil -> []
      user_id -> stored_role_names(user_id, entity_type, entity_id)
    end
  end

  defp stored_role_names(user_id, entity_type, entity_id) do
    RoleGrant
    |> Query.filter(user_id: ^user_id)
    |> Stage.normalize()
    |> QueryRunner.run(DB.mapping())
    |> Enum.filter(fn grant ->
      (grant.entity_type == entity_type and grant.entity_id in [entity_id, nil]) or
        (grant.entity_type == nil and grant.entity_id == nil)
    end)
    |> Enum.map(& &1.role)
    |> Enum.sort_by(&{Reflection.alias?(&1), &1})
  end

  defp join_role_names(role_names), do: Enum.map_join(role_names, " and ", &inspect/1)

  defp misplaced_options_message(verb, entity) do
    "#{verb} takes an entity, an entity type or :global as its third argument, got: #{inspect(entity)} - options go fourth"
  end

  defp operation_verb(:grant_role), do: "grant"

  defp operation_verb(:revoke_role), do: "revoke"

  # The session's user, for a gate only a signed-in user can pass: a signed-out visitor is refused
  # the way a browser batch from one is.
  defp logged_in_actor!(verb) do
    case Context.actor_user_id() do
      nil -> raise Hologram.AccessDeniedError, logged_in_write_message(verb)
      actor_user_id -> actor_user_id
    end
  end

  defp logged_in_write_message(verb) do
    "a role is #{verb} only by a logged-in user - nobody is logged in"
  end

  defp single_or_list([role_name]), do: role_name

  defp single_or_list(role_names), do: role_names

  # The server's authority, claimed call by call the way Job.create/3 claims it.
  defp trust_claimed?([], _verb), do: false

  defp trust_claimed?([trust: true], _verb), do: true

  defp trust_claimed?(opts, verb) do
    raise MisuseError, "#{verb} takes trust: true as its only option, got: #{inspect(opts)}"
  end

  # A grant row carrying no entity id is one of the two trusted-only shapes, told apart by
  # whether it names a type at all.
  defp trusted_scope(%RoleGrant{entity_type: nil}), do: "global"

  defp trusted_scope(%RoleGrant{}), do: "type-wide"

  defp trusted_write_message(scope, verb) do
    "#{scope} roles are #{verb} only by server code claiming trust: true or running outside a session"
  end

  defp validate_declared_role!(entity_type, role) do
    declared_names = Enum.map(entity_type.__roles__(), fn {name, _opts} -> name end)

    if role not in declared_names do
      declared_roles = Enum.map_join(declared_names, ", ", &inspect/1)

      raise MisuseError,
            "unknown role #{inspect(role)} for #{inspect(entity_type)} - declared roles are: #{declared_roles}"
    end
  end

  defp validate_global_role!(role) do
    if not Reflection.role?(role) do
      raise MisuseError, unknown_global_role_message(role)
    end

    :ok
  end

  defp validate_id!(id, subject) do
    if canonical_id(id) == nil do
      raise MisuseError,
            "invalid #{subject} id #{inspect(id)} - entity ids are strings of 22 base62 characters"
    end

    id
  end

  defp validate_user_id!(user_or_id) do
    user_or_id
    |> actor_user_id()
    |> validate_id!("user")
  end

  # The grant goes through the internal entity write path, so it is validated, stamped and
  # encoded like any row - the public write surface is closed to role grants on purpose.
  defp write_grant(user_id, entity_type, entity_id, role, granter_id) do
    # One identity scheme for the store, whoever writes it: a grant made here and the same grant
    # made in a browser are one row, because both derive the id from the grant itself.
    grant = %RoleGrant{
      id: RoleGrant.derive_id(user_id, entity_type, entity_id, role),
      entity_id: entity_id,
      entity_type: entity_type,
      granted_by_id: granter_id,
      role: role,
      user_id: user_id
    }

    EntityOperations.create_if_absent(grant)

    # Both verbs are documented idempotent - granting a role the user already holds keeps the
    # original grant - so whether a row went in is nothing a caller of theirs asked about.
    :ok
  rescue
    error in Postgrex.Error ->
      # A grant row references the user table twice - the grantee and whoever granted it - so the
      # violated constraint is what says which id was unknown. Only the grantee's is the caller's
      # mistake: a recorded granter is authorized by a grant of their own, whose reference keeps
      # their row undeletable, so their id going missing mid-write is a database story, not a
      # caller one.
      grantee_constraint = grantee_fk_constraint()

      case error.postgres do
        %{code: :foreign_key_violation, constraint: ^grantee_constraint} ->
          message =
            "unknown user id #{inspect(user_id)} - roles are granted only to existing users"

          reraise MisuseError, [message: message], __STACKTRACE__

        _other_violation ->
          reraise error, __STACKTRACE__
      end
  end
end
