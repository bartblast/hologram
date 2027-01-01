defmodule Hologram.Sync.Frame do
  @moduledoc false

  # What a client is sent, on the stream it already has open. Deltas ride beside the realtime
  # events as their own chunk kinds rather than on a connection of their own, so a tab keeps one
  # stream and sync inherits its handshake, heartbeats and reconnect.
  #
  # These kinds carry JSON where every other chunk on that stream carries JavaScript source.
  # The others hand over arbitrary terms and need an encoder that can spell any of them - a delta
  # holds values a database stores, and paying ten times the bytes to say so, on the payload a
  # whole-app fill is mostly made of, buys nothing.

  alias Hologram.Auth
  alias Hologram.DB.Codec
  alias Hologram.DB.QueryCache
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.Server
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Inverses
  alias Hologram.Sync.PackedIds
  alias Hologram.Sync.WireData

  # Stays 1 until the data layer's first release, whatever changes in the messages before it. After
  # the release, it goes up with each change that makes old and new messages incompatible. It is
  # sent only on a tab's greeting, and part of the name of its bundle's database, so going up
  # reloads every tab and refills every browser.
  #
  # Queued writes carry no version: a browser sends them long after the bundle that made them, so
  # the server keeps reading every released shape of them (see `Hologram.Migration.History.build/3`
  # for the bare model digest of bundles from before client digests). A change the server can tell
  # from the message itself needs nothing more. The first change it can't tell that way adds a
  # format version to each queued write, stored with it when queued, and a write without one is
  # from before that change. The cluster tests replay what every release recorded, and
  # test/cluster/recordings/README.md says what to do when a change breaks one of its shapes.
  @protocol_version 1

  @type query_scope ::
          {:count, String.t(), non_neg_integer, non_neg_integer | nil}
          | {:held, %{String.t() => [String.t()]}, [map]}
          | {:ready, String.t(), [String.t()], Carry.stated_values(), non_neg_integer | nil}
          | {:refused, String.t(), :limit | :raised | :stale}

  @doc """
  Returns what each inverse set the given rows state reverses, by type and by the inverse's name, the
  way a frame says it of its own rows (see `encode_deltas_envelope/8`). The rows are spelled the way a
  page carries them (see `Hologram.Sync.Carry.take/1`), in the names of the current model, and nil is
  no rows.

  Reads the data model only when there are rows, and raises then while the data model is under a hold
  (see `Hologram.Sync.Inverses.meanings/1`).
  """
  @spec carried_inverses(map | nil) :: Inverses.meanings()
  def carried_inverses(%{put_entity: rows_by_type}) do
    deltas =
      for {type, rows} <- rows_by_type, row <- rows do
        %{data: row, op: :put_entity, type: type}
      end

    stated_inverses(deltas, Inverses.meanings())
  end

  def carried_inverses(_no_rows), do: %{}

  @doc """
  Turns what a session worked out for one client into the deltas a frame carries.

  A row that appeared travels whole, because a client that did not have it needs all of it, with
  the server's verdicts for the given user (see `put_entity/3`): the ones given for it, per entity
  type and id - worked out already, as a batch's recheck works them out - and otherwise worked out
  here (see `row_verdicts/2`). A row that changed travels as the attributes that moved, each patch
  given as `{row, changes, verdicts}` - the verdicts that moved beside them, or nil when none did.
  A row that left travels as its id, and an edge as the pair it joined or parted.

  Every delta names its own type: an arrived row carries it, an edge carries the type of the row
  the relationship lives on, and a row that left arrives here as its id paired with the type it
  was held under - a row no longer there to be asked is named by the bookkeeping that watched it
  arrive.

  News may also hold `hidden`, the rows a client may hold that no longer reach it, as
  `{entity_type, salt, ids}` - told by hash rather than by id (see `unsync_hashed/3`).

  A row that appeared among the given ones, per entity type, packed (see
  `Hologram.Sync.PackedIds.pack/1`), is one the client's own batches created, and travels marked as
  its own (see `put_entity/3`).

  No op of a delta is the name of an op of the log, so one is told from the other by its op.
  """
  @spec deltas(
          map,
          Hologram.Server.identity_id() | nil,
          %{module => %{String.t() => map}},
          %{module => binary}
        ) :: list(map)
  def deltas(news, actor_user_id, verdicts \\ %{}, own \\ %{}) do
    Enum.concat([
      Enum.map(news.appeared, fn row ->
        put_entity(row, appeared_verdicts(row, actor_user_id, verdicts), own?(own, row))
      end),
      Enum.map(news.patched, fn {row, patch, verdicts} -> patch_entity(row, patch, verdicts) end),
      Enum.map(news.unsynced, fn {id, entity_type} -> unsync_entity(id, entity_type) end),
      Enum.map(Map.get(news, :hidden, []), fn {entity_type, salt, ids} ->
        unsync_hashed(entity_type, salt, ids)
      end),
      Enum.map(news.edges, &relationship/1)
    ])
  end

  @doc """
  Returns the digest a client is told to drop a row by (see `unsync_hashed/3`): the first 64 bits of
  the SHA-256 of the given salt followed by the row's id, as 16 lowercase hex digits. The browser
  works the same digest out over the ids it holds (`assets/js/drop_digest.mjs`).

  It has to keep the id from being read back, which holds for an id with random bits in it - not
  for one worked out from what it names, like a grant's, which is never dropped by hash, only kept
  by it (see `keep_hashed/3`). An id `Hologram.Entity.generate_id/0` makes holds the bits of a UUIDv7,
  the same layout on the server and in the browser: the creation millisecond, a 12-bit counter that
  starts at a random value each millisecond, and 62 random bits. Finding an id that hashes to a
  given digest means guessing the 62 random bits one at a time - there is no shortcut back through
  SHA-256 - which is costly but not impossible, and a client that saw another row made in the same
  millisecond on the same server can narrow the counter down, so a search that finishes may single
  the id out. The backstop is that an id is no secret and grants no access: the access rules decide
  who reads a row, so all such a search could learn is an id and its creation time.
  """
  @spec drop_digest(String.t(), String.t()) :: String.t()
  def drop_digest(salt, id) do
    <<prefix::binary-size(8), _rest::binary>> = :crypto.hash(:sha256, salt <> id)

    Base.encode16(prefix, case: :lower)
  end

  @doc """
  Returns a fresh salt for hashing the ids of the rows a client is told to drop: 16 random bytes,
  url-safe base64 without padding. One per catch-up, so the same row is told under another digest
  each time, and two clients' drops can't be laid side by side.
  """
  @spec drop_salt() :: String.t()
  def drop_salt do
    16
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Builds the SSE event-stream chunk carrying a batch of deltas, with the place in the log they
  leave the client at.

  The cursor is the client's to keep and hand back. It reads nothing in it but the seq at its front,
  the rules and the rebuild it names (see `Hologram.Sync.Cursor`): the rest is the server's business,
  so its shape can change without the protocol changing.

  The data model digest is stamped once for the frame rather than once per delta, and it is the
  client digest of the build the server runs (see `Hologram.Migration.History.client_digest/0`),
  the one a bundle of that build carries. Every value in the frame was read from the rows as they
  stand, so a frame's deltas are always of one model - the server's, or, for a client built against
  an older one, that client's, translated through its lens (see `Hologram.Sync.Lens`). Such a client
  tells from the digest that the server runs another model than its own, and loads its next page
  afresh rather than running the new build's page code over its own runtime and store.

  The deltas travel grouped op -> type, with the payload alone as the delta: a whole row for a
  put (its id is one of its attributes), the changed attributes plus the id for a patch or an
  edge, and the bare id for an unsync. The op and type are spelled once per group rather than
  once per delta - constants amortize to nothing on the payload an app-wide fill is mostly made
  of. Grouping loses no ordering, because a frame's deltas are statements about one snapshot. A
  row and an edge of its own can both be in one, and often are - a row that arrives with a pair
  added in the same round is the ordinary case - but they cannot disagree: the row states the
  whole target set of the relationship, the edge states one pair of it, and both were read
  from the one round. Whichever is applied first, the same facts are left behind.

  The final sequence number says how far the numbers the rows carry are final: the client holds
  every row it may read numbered at or below it, so a number there tells it nothing it holds is
  missing below it, and a number above it may still be passed by a save that hasn't ended. Nil says
  nothing, as on every frame of a batch but its last, which a client cut off among them replays.
  Each node works out its own, so a client keeps the highest it was told under one digest of the
  sync tokens.

  The digest of the sync tokens (see `Hologram.DB.Oplog.sync_tokens_digest/0`) is the one the final
  sequence number and the rows' numbers were taken under, on every frame, whether or not it says how
  far they are final or names a place. The numbers taken under another digest may have been given
  out again under this one, so the number a client was told under one digest says nothing about the
  rows sent under another.

  The applied sequence number says how far the receiving replica's own writes are reflected in
  what this frame carries: every batch it sent up to that number has been applied to the rows the
  frame was built from. That is what lets it tell a change of its own, arriving back, from one it
  has still to make - which the values cannot say, since a write that landed looks exactly like
  the write that made it.

  It is ONE integer, and it is about the receiving replica alone - never a list of who wrote what.
  A frame therefore says nothing about any other replica's writes, which is the whole of what
  keeps this from telling one client which rows another client is responsible for.

  Nil says nothing rather than nothing-applied: a stream serving no replica has no number to give,
  and a reader must not read that as "none of my writes have landed".

  The log sequence number says how far the log went when the rows were read: every logged change in
  them, in the edges and in the verdicts is at or below it (see `Hologram.DB.Oplog.last_seq/0`). It
  doesn't say that every change up to it is in them. It can be higher than the log's last entry was at
  the read, never lower. Nil says nothing.

  The frame says what each inverse set it states reverses, under `inverses`, by type and by the
  inverse's name: the ones a put or patched row holds, and the ones an edge moves. A tab whose own
  inverse of that name reverses something else doesn't take the set as its own. The meanings are
  picked from the given ones (see `Hologram.Sync.Inverses.meanings/1`), and the key is left out when
  the frame states no inverse set.
  """
  @spec encode_deltas_envelope(
          integer,
          String.t() | nil,
          list(map),
          non_neg_integer | nil,
          non_neg_integer | nil,
          String.t() | nil,
          non_neg_integer | nil,
          Inverses.meanings()
        ) :: String.t()
  def encode_deltas_envelope(
        id,
        cursor,
        deltas,
        applied_seq,
        final_seq,
        sync_tokens_digest,
        log_seq,
        inverses \\ %{}
      ) do
    payload =
      maybe_put_inverses(
        %{
          applied_seq: applied_seq,
          cursor: cursor,
          data_model_digest: History.client_digest(),
          deltas: group(deltas),
          final_seq: Codec.encode_wire(final_seq, :integer),
          log_seq: Codec.encode_wire(log_seq, :integer),
          protocol_version: @protocol_version,
          sync_tokens_digest: sync_tokens_digest
        },
        deltas,
        inverses
      )

    "event: sync_deltas\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk saying how much of what the client will hold has arrived.

  The scope says which queries it may now answer from its own store: `{:types, types, applied_seq}`
  names entity types whose every row the client may see it now holds, and `:all` says it holds
  everything, so navigating needs no server. Until a query's types have arrived the client answers
  it from what the server rendered, because a store filled only part way would answer with part of
  the truth.

  Per entity type rather than per page, because a type is what a fill sends whole,
  and whether it is complete is the same claim on every page and in every tab - which a page is
  not. The types are spelled the way a frame spells a row's type.

  `applied_seq` is how far the client's own batches are in the rows read for those types, nil when
  none of them is or the client has no replica. A row one of those batches created that the fill
  didn't send is one its user may not read, so the client doesn't keep it.

  The place comes with the marker for the same reason the marker exists: this is the moment the
  client holds a whole pot, and a place is a claim only a client holding one can honour. A deltas
  frame carries it too, but a client filled and then left alone receives no further frame - so
  without this a quiet app would keep everything it was sent and still have nowhere to resume
  from, and would be filled from nothing on its next visit.

  It names the model the server runs, as a deltas frame does (see `encode_deltas_envelope/8`): a
  client caught up with nothing to be told receives no deltas frame.

  The final sequence number says how far the numbers the rows of the scope carry are final, as a
  deltas frame's does. Past what a JavaScript number holds exactly it travels as its decimal
  text, as the rows' numbers do (see `Hologram.DB.Codec.encode_wire/2`). A fill has one for all of it, read before its first type, so a marker for
  some types says it of those, and the rows a fill sends carry none until their type's marker.
  The digest of the sync tokens is the one the number was taken under, as a deltas frame's is.

  Whether the marker names a place is about the CLIENT, not the scope. A first arrival holds a
  whole pot only once `:all` has been announced, so its types markers name none - the scope is
  narrower than the claim. And nil for `:all` on a build whose log has no places to speak of.
  """
  @spec encode_synced_envelope(
          integer,
          :all | {:types, list(module), non_neg_integer | nil},
          String.t() | nil,
          non_neg_integer | nil,
          String.t() | nil
        ) :: String.t()
  def encode_synced_envelope(id, scope, cursor, final_seq, sync_tokens_digest) do
    payload =
      scope
      |> scope_payload()
      |> Map.merge(%{
        cursor: cursor,
        data_model_digest: History.client_digest(),
        final_seq: Codec.encode_wire(final_seq, :integer),
        protocol_version: @protocol_version,
        sync_tokens_digest: sync_tokens_digest
      })

    "event: synced\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk naming the session serving the client, by the token the
  client's requests to it carry. It is the session's first frame, so a client hearing a new token
  knows a new session serves it, one that knows nothing of what it asked the session before.
  """
  @spec encode_session_envelope(integer, String.t()) :: String.t()
  def encode_session_envelope(id, token) do
    payload = %{protocol_version: @protocol_version, token: token}

    "event: sync_session\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk telling a client where one of the lazy queries it subscribed to
  stands, named by its key (see `Hologram.Sync.Carry.spell_query/1`), or which of the rows of lazy
  types it presented it holds from here on.

  `{:ready, key, ids, values, applied_seq}` says the client holds every row answering the query when
  it was read, with the client's own batches up to the number in that answer - nil when none of them
  is or the client has no replica. The rows it lacked are in the deltas frames just before. The ids
  are the answer's rows, in its order: other rows the client holds can match the query too, and it
  doesn't hold the ones a window skips, so it can't work the answer out from the rows it holds. The
  number covers the ids and the values, but not a row the client already held: a batch up to it may
  not have reached that row yet.

  The values are those of the derived fields the server states to the client, for the answer's rows
  and the ones embedded under them (see `Hologram.Sync.Carry.stated_values/1`), all of them each time.
  A frame with no values leaves the field out.

  `{:count, key, n, applied_seq}` is the answer to a counting query, read with the batches up to the
  number in it.

  `{:held, ids_by_label, links}` answers the rows a client presented, per entity type as the client
  spelled its label: the ids of the ones its user may read, which get changes and drops from here on.
  The links are the deltas adding each pair under or naming one of those rows, whose both ends the
  session knows the client to hold. Any other pair naming one of those rows can be one removed while
  the client wasn't told, so the client takes those out of its rows as it takes the links. It is sent
  before the deltas telling what changed of those rows and of the ones the user may not read, which
  state the sets of every row it names, and the links again under a number. It carries the given log
  sequence number, which says how far the log went when the presented rows were read, as a deltas
  frame's does (see `encode_deltas_envelope/8`), and what each inverse set its links are in reverses,
  as a deltas frame does.

  `{:refused, key, reason}` says the query isn't subscribed to: `:stale` for one this build doesn't
  run as the client asked it, `:raised` for one that raised, and `:limit` for one past the number of
  queries a session keeps open.
  """
  @spec encode_query_envelope(integer, query_scope, non_neg_integer | nil, Inverses.meanings()) ::
          String.t()
  def encode_query_envelope(id, scope, log_seq, inverses \\ %{}) do
    payload =
      scope
      |> query_payload(log_seq, inverses)
      |> Map.put(:protocol_version, @protocol_version)

    "event: sync_query\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk telling a client to drop everything it holds, because what
  follows is the whole of what it may see rather than what changed.

  Sent when a returning client cannot be told what it missed - its place could not be read, the
  place is from before a rebuild, it was judged under rules other than the current ones, the place
  predates the log, the gap is too big to be worth replaying, or the gap spans a change of model.
  The reason says which, for the sake of whoever is looking at why a client paid for a resync, and
  for the client: the rows it holds wait for the refill whichever it is, and the reason says what
  else it lets go of at once.

  It is its own chunk rather than a flag on the rows that follow, because there may be none: a
  client whose rows are all gone still has to be told to let go of them.

  A resync a change of identity sends names the tag of the identity it is for (see
  `Hologram.Runtime.Session.identity_tag/1`), so a client that already followed that change from
  `encode_identity_envelope/6` lets it pass instead of dropping its rows a second time.
  """
  @spec encode_resync_envelope(integer, atom, String.t() | nil) :: String.t()
  def encode_resync_envelope(id, reason, identity_tag \\ nil) do
    payload =
      maybe_put_identity_tag(%{protocol_version: @protocol_version, reason: reason}, identity_tag)

    "event: sync_resync\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk telling a client who its session is now: the user's id as the
  browser keys its store by it (see `Hologram.Auth.actor_key/1`), the id its rules compare (see
  `Hologram.Auth.canonical_id/1`), and the tag of the identity (see
  `Hologram.Runtime.Session.identity_tag/1`), with the user's row spelled the way a page carries its
  rows (see `Hologram.Template.Renderer.session_user_rows/1`), or nil when there's none to carry.

  The digest of the sync tokens is the one the row's numbers were taken under, as a page names the
  one of its rows (see `Hologram.Sync.FinalSeq.sync_tokens_digest/0`), or is nil when there's no row
  or its numbers were taken under no digest.

  What the inverse sets the row states reverse travels beside it, under `inverses` (see
  `carried_inverses/1`), and the key is left out when it states none.

  Sent on every stream of a session whose identity changed, whether or not it syncs, so that every
  tab hears it from its own stream, whichever tab leads its group. It carries no replica pair: each
  tab takes one from its next handshake, which mints a pair for it alone.
  """
  @spec encode_identity_envelope(
          integer,
          Server.identity_id() | nil,
          String.t() | nil,
          map | nil,
          String.t() | nil,
          Inverses.meanings()
        ) :: String.t()
  def encode_identity_envelope(
        id,
        user_id,
        identity_tag,
        user_rows,
        sync_tokens_digest,
        inverses \\ %{}
      ) do
    payload =
      %{
        actor_entity_id: Auth.canonical_id(user_id),
        actor_key: Auth.actor_key(user_id),
        protocol_version: @protocol_version,
        sync_tokens_digest: sync_tokens_digest
      }
      |> maybe_put_identity_tag(identity_tag)
      |> maybe_put_user_rows(user_rows)
      |> maybe_put_inverses(inverses)

    "event: sync_identity\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk telling a client its bundle no longer matches this build.

  It is a notice rather than an order, and what the client makes of it is the client's business:
  it is told that nothing will be synced to it, not told to restart. A client that threw its page
  away over this would be throwing away what someone was doing to fix a mismatch they did not
  cause. A client of an older model is served through a lens where one can be built (see
  `Hologram.Sync.Lens`), so this goes to one only when its model changed in a way a lens can't give
  back, the history doesn't know its model, it reads a type this build doesn't sync or doesn't
  say which it reads, or it syncs a type lazily this build syncs whole or the other way round (see
  `Hologram.Sync.Handshake.check/1`).
  """
  @spec encode_reload_envelope(integer, atom) :: String.t()
  def encode_reload_envelope(id, reason) do
    payload = %{protocol_version: @protocol_version, reason: reason}

    "event: sync_reload\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Builds the SSE event-stream chunk handing a client the rules this build enforces, rendered (see
  `Hologram.Compiler.render_rules/1`), with the digest they go by.

  Sent to a client whose bundle was built with other rules but the same model - a deploy that
  changed only policies - so it answers permission checks the way the server does from its next
  render, without reloading. The digest is what the client greets with from then on, so a reconnect
  is not sent them again. The rules are spliced in as rendered rather than encoded again: they are
  JSON already, cached once for every client a deploy sends back.
  """
  @spec encode_rules_envelope(integer, String.t(), String.t()) :: String.t()
  def encode_rules_envelope(id, policy_digest, rules) do
    payload = %{
      policy_digest: policy_digest,
      protocol_version: @protocol_version,
      rules: Jason.Fragment.new(rules)
    }

    "event: sync_rules\nid: #{id}\ndata: #{Jason.encode!(payload)}\n\n"
  end

  @doc """
  Returns the protocol version this build speaks.
  """
  @spec protocol_version() :: pos_integer
  def protocol_version, do: @protocol_version

  @doc """
  Returns the delta handing a client a whole row, which is what a client that does not have it
  needs, with the server's verdicts on the operations of the row's type for the client's user (see
  `row_verdicts/2`).

  The verdicts travel beside the row's data as `$verdicts`, a name no attribute can have, the way
  its revisions travel as `$revisions` - and only when there are some, so a row of a type the
  server sends no verdict on is spelled as it always was.

  A row the client's own batch created travels with `$own` set, the same way. Its numbers come
  back with it, and while they aren't final it is the client's own unnumbered row to the client's
  queries, whichever of its tabs it reaches, the one that wrote it or not (see
  `Hologram.Sync.Live.parts/7`'s `own_creates`).
  """
  @spec put_entity(struct, %{String.t() => boolean}, boolean) :: map
  def put_entity(row, verdicts, own? \\ false) do
    row_data = WireData.row(row)
    data = if verdicts == %{}, do: row_data, else: Map.put(row_data, :"$verdicts", verdicts)

    %{
      data: if(own?, do: Map.put(data, :"$own", true), else: data),
      id: row.id,
      op: :put_entity,
      type: type_of(row)
    }
  end

  @doc """
  Returns whether the rows of the given entity type carry the server's verdicts, so that building a
  put of one reads them (see `row_verdicts/2`).
  """
  @spec reads_verdicts?(module) :: boolean
  def reads_verdicts?(entity_type) do
    Policy.verdict_operations(entity_type) != [] and QueryCache.permission_checking?()
  end

  @doc """
  Returns the server's verdicts on the operations of the given row's type for the given user, as a
  put carries them (see `Hologram.Auth.verdicts/2`) - none when the build has no client checking
  permissions, which never reads one, or the server sends no verdict on the row's type (see
  `Hologram.Policy.verdict_operations/1`).
  """
  @spec row_verdicts(Hologram.Server.identity_id() | nil, struct) :: %{String.t() => boolean}
  def row_verdicts(actor_user_id, %entity_type{} = row) do
    if reads_verdicts?(entity_type) do
      Auth.verdicts(actor_user_id, row)
    else
      %{}
    end
  end

  @doc """
  Returns the delta telling a client a row is no longer its to hold.

  Not the same as the row being gone: it is sent for a deleted row and for one the client may no
  longer see alike, which is why the type comes from the caller - a row that left may no longer be
  there to name its own.
  """
  @spec unsync_entity(String.t(), module) :: map
  def unsync_entity(id, entity_type) do
    %{id: id, op: :unsync_entity, type: Codec.encode_enum_value(entity_type)}
  end

  @doc """
  Returns the delta telling a client to keep only the given rows of the given entity type, each
  named by its digest under the given salt (see `drop_digest/2`), and to drop every other row of the
  type it holds, along with every pair naming a row of the type off the list.

  For a returning client whose user lost a grant reaching every row of a type: the rows the grant
  hid can't be listed without reading the whole type, while the rows the user may still read are
  what the session reads anyway. And for the grants a returning client may hold that its user can
  no longer read: a grant's id is worked out from what it names, so dropping one by hash would let
  a client confirm a grant it guessed, while a list of the grants it may keep names only grants it
  may read. Named by hash for the same reason a drop is, and whole - a client keeping only part of
  the list would drop the rest.
  """
  @spec keep_hashed(module, String.t(), list(String.t())) :: map
  def keep_hashed(entity_type, salt, ids) do
    %{
      data: %{digests: Enum.map(ids, &drop_digest(salt, &1)), salt: salt},
      op: :keep_hashed,
      type: Codec.encode_enum_value(entity_type)
    }
  end

  @doc """
  Returns the delta telling a client to drop whichever of the given rows of the given entity type
  it holds, and the pairs naming them, each named by its digest under the given salt rather than by
  its id (see `drop_digest/2`).

  For rows a client may hold that the session can't say it does: their user lost them before the
  session read what a returning client holds. Telling a client the ids of rows it never had would
  tell it rows exist that it may not read, while a digest names a row only to a client that already
  has its id, in the row or in a pair a cut stream left naming it.
  """
  @spec unsync_hashed(module, String.t(), list(String.t())) :: map
  def unsync_hashed(entity_type, salt, ids) do
    %{
      data: %{digests: Enum.map(ids, &drop_digest(salt, &1)), salt: salt},
      op: :unsync_hashed,
      type: Codec.encode_enum_value(entity_type)
    }
  end

  defp appeared_verdicts(%entity_type{id: id} = row, actor_user_id, verdicts) do
    case verdicts do
      %{^entity_type => %{^id => row_verdicts}} -> row_verdicts
      _not_given -> row_verdicts(actor_user_id, row)
    end
  end

  defp own?(own, %entity_type{id: id}) do
    own
    |> Map.get(entity_type, "")
    |> PackedIds.member?(id)
  end

  defp group(deltas) do
    deltas
    |> Enum.group_by(& &1.op)
    |> Map.new(fn {op, grouped} -> {op, group_by_type(op, grouped)} end)
  end

  defp group_by_type(op, deltas) do
    deltas
    |> Enum.group_by(& &1.type)
    |> Map.new(fn {type, grouped} -> {type, Enum.map(grouped, &payload(op, &1))} end)
  end

  # The type, the relationship and the row are spelled once for all the rows linked by them.
  defp group_links(links) do
    links
    |> Enum.group_by(& &1.type)
    |> Map.new(fn {type, of_type} ->
      by_relationship =
        of_type
        |> Enum.group_by(& &1.data.relationship)
        |> Map.new(fn {relationship, deltas} ->
          {relationship, Enum.group_by(deltas, & &1.id, & &1.data.target_id)}
        end)

      {type, by_relationship}
    end)
  end

  # A tag is named only when there is one: a client reads a missing one as a server that says
  # nothing of whom it serves.
  defp maybe_put_identity_tag(payload, nil), do: payload

  defp maybe_put_identity_tag(payload, identity_tag) do
    Map.put(payload, :identity_tag, identity_tag)
  end

  defp maybe_put_inverses(payload, stated) when stated == %{}, do: payload

  defp maybe_put_inverses(payload, stated), do: Map.put(payload, :inverses, stated)

  defp maybe_put_inverses(payload, deltas, inverses) do
    maybe_put_inverses(payload, stated_inverses(deltas, inverses))
  end

  defp maybe_put_user_rows(payload, nil), do: payload

  defp maybe_put_user_rows(payload, user_rows), do: Map.put(payload, :user_row, user_rows)

  # The row comes along for its type as much as its id: a bag of changed attributes cannot say
  # what it belongs to, and without that the values cannot be written the way the wire wants them.
  #
  # Every column the patch names was set at a revision the row's own map holds - the row is the
  # fresh read the frame is built from - so the patch carries those entries and the client writes
  # them over its map rather than being sent one. They are taken against the WRITTEN data rather
  # than against the changes: a change to a server-only column reaches here (the log stopped
  # dropping it) and is gone from the data, so taking from the data is what keeps a client from
  # being told that a column it may not have has moved.
  #
  # Verdicts that moved ride the patch as `$verdicts`, replacing what the client holds - nil when
  # they did not move, which leaves them out. A row whose verdicts moved while none of its values
  # did is a patch naming no value.
  defp patch_entity(row, patch, verdicts) do
    data = WireData.patch(row.__struct__, patch)
    revisions = Map.take(row.__meta__.revisions, Map.keys(data))
    told = Map.put(data, :"$revisions", revisions)

    %{
      data: if(verdicts == nil, do: told, else: Map.put(told, :"$verdicts", verdicts)),
      id: row.id,
      op: :patch_entity,
      type: type_of(row)
    }
  end

  defp scope_payload(:all), do: %{scope: :all}

  defp scope_payload({:types, types, applied_seq}) do
    %{
      applied_seq: applied_seq,
      scope: :types,
      types: Enum.map(types, &Codec.encode_enum_value/1)
    }
  end

  defp payload(op, delta) when op in [:keep_hashed, :put_entity, :unsync_hashed], do: delta.data

  defp payload(:unsync_entity, delta), do: delta.id

  defp payload(_op_carrying_id_beside_data, delta), do: Map.put(delta.data, :id, delta.id)

  defp query_payload({:count, key, n, applied_seq}, _log_seq, _inverses) do
    %{applied_seq: applied_seq, key: key, n: n, scope: :count}
  end

  defp query_payload({:held, ids_by_label, links}, log_seq, inverses) do
    maybe_put_inverses(
      %{
        ids: ids_by_label,
        links: group_links(links),
        log_seq: Codec.encode_wire(log_seq, :integer),
        scope: :held
      },
      links,
      inverses
    )
  end

  defp query_payload({:ready, key, ids, values, applied_seq}, _log_seq, _inverses) do
    payload = %{applied_seq: applied_seq, ids: ids, key: key, scope: :ready}

    if values == %{}, do: payload, else: Map.put(payload, :values, values)
  end

  defp query_payload({:refused, key, reason}, _log_seq, _inverses) do
    %{key: key, reason: reason, scope: :refused}
  end

  defp relationship(edge) do
    data = %{relationship: edge.relationship, target_id: edge.target_id}

    %{data: data, id: edge.entity_id, op: edge.op, type: Codec.encode_enum_value(edge.type)}
  end

  # The given meanings of the inverses whose sets the given deltas state.
  defp stated_inverses(deltas, inverses) do
    for {type, of_type} <- Enum.group_by(deltas, & &1.type),
        %{^type => meanings} <- [inverses],
        stated = Map.filter(meanings, fn {name, _meaning} -> states_set?(of_type, name) end),
        stated != %{},
        into: %{},
        do: {type, stated}
  end

  # A row spells the names of its sets as atoms, and an edge its relationship as a string. No other
  # delta states a set, whatever its data holds.
  defp states_set?(deltas, name) do
    edge_name = Atom.to_string(name)

    Enum.any?(deltas, fn
      %{data: data, op: op} when op in [:patch_entity, :put_entity] ->
        is_map_key(data, name)

      %{data: data, op: op} when op in [:put_relationship, :unsync_relationship] ->
        data.relationship == edge_name

      _delta ->
        false
    end)
  end

  defp type_of(row) do
    Codec.encode_enum_value(row.__struct__)
  end
end
