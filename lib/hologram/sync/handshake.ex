defmodule Hologram.Sync.Handshake do
  @moduledoc false

  # What a client says when it arrives, and whether it can be served. Not to be confused with
  # `Hologram.Realtime.Handshake`, which stashes what an SSE connection redeems - this decides
  # whether that connection also syncs.
  #
  # A client's bundle was built against one model and speaks one protocol version. A digest says
  # which model, never which is newer: order lives in the migration table, where history is. A
  # client of another model is served when the table places its digest in this release's history and
  # every change since can be given back by a renaming, a cast back or what its migration says old
  # clients get (see `Hologram.Sync.Lens`) - through a lens, and only the entity types its bundle
  # names. Any other is told to reload, and so is one whose bundle syncs a type lazily that this
  # build syncs whole, or the other way round.

  alias Hologram.DB.Codec
  alias Hologram.DB.QueryCache
  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Policy
  alias Hologram.StaleDataModelError
  alias Hologram.Sync.Frame
  alias Hologram.Sync.Lens

  @doc """
  Decides what a connection carrying the given greeting gets.

  Answers `{:sync, page, cursor, policy_digest, stale_rules?, serving}` when the client can be
  served, `{:reload, reason}` when its bundle disagrees with this build in a way it can't be served
  across, and `:no_sync` when there is nothing to serve - which is
  either a client that said nothing about sync (what one built before any of this existed looks
  like) or a build with no data model at all. Both keep the realtime stream they already have.

  An app declaring no entity types has no database - the application tree gates the whole data
  layer on exactly that - so nothing about it can be synced and no client of it may be answered
  as though something could. Asked anyway, this says no rather than reaching for a pool that was
  never started.

  The page is the client's own claim and is taken at face value: what it names decides only which
  types fill first, never what it may see of them, which every row is checked against separately.

  The cursor passes through unread, and is nil for a client arriving for the first time. Whether
  the place it names can still be reached is a question about the log, and this is about the
  bundle.

  `policy_digest` is the digest of the rules this build enforces (see `Hologram.Policy.digest/0`),
  read once here so that whatever the client is served is judged by the rules it was compared with.
  `stale_rules?` is whether the bundle was built with rules other than those - a deploy that
  changed only policies leaves the data model digest as it was, so a client is served with them
  either way, and told the current ones beside its rows. A greeting naming no rules - a test
  client's, every bundle names them - is taken as current. Never for a client of another model: the
  current rules name what the current model calls things, and would be judged over rows in the
  client's shape. It keeps its bundle's rules, which decide only what its pages offer.

  `serving` says how: `%{lens: nil, types: nil}` for a client of this model, sent the entity types
  this build syncs as they are, and for one of another `%{data_model_digest: digest, lens: lens,
  types: types}`, with the lens it is served through, the digest of the data model the lens
  translates from and the current entity types of the ones its greeting names. Every one has
  to be a type this build syncs: one only an older build's code read has no rows coming, so a client
  naming it is told to reload, and so is one whose greeting says nothing of its types - a bundle
  built before bundles named them, or one whose list was too long to carry. A type deleted since is
  the exception, when its migration says what old clients get: it's none of the types served, and
  the lens names the ones the greeting does, for the client to be told it has no rows of them (see
  `Hologram.Sync.Session`).

  A client whose bundle syncs lazily a type this build syncs whole, or syncs whole one of its types
  this build syncs lazily (see `Hologram.DB.QueryCache.lazy_types/0`), is told to reload with the
  reason `:sync_mode`, whether it is of this model or another: the mode stays out of the model and
  its digest, and a bundle asks for the rows of a lazy type through its queries, so one taking a
  type the other way would hold rows no one sends, or wait for rows no query asks for. Only the
  types the bundle names are compared - a lazy type a client of this model doesn't name is one its
  code never reads - and of another model, those it is served, under their current names. A client
  of this model whose greeting doesn't name its types has only the ones it names lazily compared. A
  greeting naming no lazy types - a test client's, or one whose lists are too long to carry together
  - is taken as current.

  Answers `:held` for a greeting arriving while the data model is under a hold (see
  `Hologram.Entity.Model.hold/0`): neither the model nor its digest can be read until it is
  released, so whether the client can be served is not known yet.
  """
  @spec check(map) ::
          {:sync, module, String.t() | nil, String.t(), boolean,
           %{
             optional(:data_model_digest) => String.t(),
             lens: Lens.t() | nil,
             types: list(module) | nil
           }}
          | {:reload, atom}
          | :held
          | :no_sync
  def check(greeting) do
    case greeting do
      %{data_model_digest: data_model_digest, page: page, protocol_version: protocol_version} ->
        check_greeting(greeting, page, protocol_version, data_model_digest)

      _no_greeting ->
        :no_sync
    end
  end

  # Every answer but the protocol's reads the data model, and a hold can begin between any two of
  # those reads, so meeting one anywhere is the same answer as arriving under it.
  defp check_greeting(greeting, page, protocol_version, data_model_digest) do
    cond do
      not Model.exists?() -> :no_sync
      protocol_version != Frame.protocol_version() -> {:reload, :protocol_version}
      true -> sync_model(greeting, page, data_model_digest, History.client_digest())
    end
  rescue
    StaleDataModelError -> :held
  end

  defp stale_rules?(nil, _policy_digest), do: false

  defp stale_rules?(greeting_policy_digest, policy_digest),
    do: greeting_policy_digest != policy_digest

  defp sync(greeting, page) do
    policy_digest = Policy.digest()

    {:sync, page, greeting[:cursor], policy_digest,
     stale_rules?(greeting[:policy_digest], policy_digest), %{lens: nil, types: nil}}
  end

  defp sync_model(greeting, page, current_digest, current_digest) do
    if same_lazy_types?(greeting[:lazy_types], greeting[:synced_types]),
      do: sync(greeting, page),
      else: {:reload, :sync_mode}
  end

  defp sync_model(greeting, page, data_model_digest, _current_digest),
    do: sync_old(greeting, page, data_model_digest)

  # The lens is of the model running when it was built, which a live reload can change before the
  # session starts - so the serving names it, and the start checks it still runs (see
  # `Hologram.Realtime.SSE.read_sync_start/6`).
  defp sync_old(greeting, page, data_model_digest) do
    with labels when is_list(labels) <- greeting[:synced_types],
         {:ok, built_lens} <- Lens.for_digest(data_model_digest),
         lens = name_deleted_types(built_lens, labels),
         {:ok, types} <- served_types(lens, labels),
         :ok <- served_lazy_types(lens, greeting[:lazy_types], types) do
      serving = %{data_model_digest: lens.data_model_digest, lens: lens, types: types}

      {:sync, page, greeting[:cursor], Policy.digest(), false, serving}
    else
      {:reload, :sync_mode} -> {:reload, :sync_mode}
      _unservable -> {:reload, :data_model_digest}
    end
  end

  # A client is told nothing of a deleted type its bundle doesn't name, the type's name included.
  defp name_deleted_types(lens, labels) do
    named = Enum.filter(lens.deleted_types, &(Codec.encode_enum_value(&1) in labels))

    %{lens | deleted_types: named}
  end

  defp reject_deleted(labels, lens), do: Enum.reject(labels, &Lens.deleted_type?(lens, &1))

  # Only the served types, under their current names: the tab names the others nowhere.
  defp served_lazy_types(_lens, nil, _types), do: :ok

  defp served_lazy_types(lens, labels, types) do
    lazy_types =
      types
      |> Enum.filter(&QueryCache.lazy?/1)
      |> MapSet.new()

    named_types =
      labels
      |> reject_deleted(lens)
      |> MapSet.new(&Lens.current_type(lens, &1))

    if named_types == lazy_types, do: :ok, else: {:reload, :sync_mode}
  end

  # Every type a client of this model names lazily is lazy here, and every type here lazy that it
  # names is one it names lazily. A greeting naming no lazy types is taken as current.
  defp same_lazy_types?(nil, _synced_labels), do: true

  defp same_lazy_types?(lazy_labels, synced_labels) do
    lazy_labels = MapSet.new(lazy_labels)
    build_lazy_labels = MapSet.new(QueryCache.lazy_types(), &Codec.encode_enum_value/1)

    MapSet.subset?(lazy_labels, build_lazy_labels) and
      Enum.all?(
        synced_labels || [],
        &(not MapSet.member?(build_lazy_labels, &1) or MapSet.member?(lazy_labels, &1))
      )
  end

  defp served_types(lens, labels) do
    synced = MapSet.new(QueryCache.synced_types())

    types =
      labels
      |> reject_deleted(lens)
      |> Enum.map(&Lens.current_type(lens, &1))

    if Enum.all?(types, &MapSet.member?(synced, &1)) do
      {:ok, Enum.uniq(types)}
    else
      :error
    end
  end
end
