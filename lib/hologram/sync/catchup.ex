defmodule Hologram.Sync.Catchup do
  @moduledoc false

  # What a client that comes back missed while it was away - or why it cannot be told, and has to
  # be sent everything again.
  #
  # Replaying the gap costs what CHANGED while the client was away. Sending everything again costs
  # what it HOLDS. A client away for five minutes holding forty rows is told about the two that
  # moved, which is why the gap is the routine and the resync is the fallback.
  #
  # Seven doors lead to that fallback, and each is a thing that cannot usefully be answered rather
  # than a thing that went wrong: a place that cannot be read, a place from before a rebuild, a
  # place judged under other rules, a place filled with other entity types, a place the log no
  # longer holds, a gap too big to be worth replaying, and a gap spanning a change of model. All of
  # them are decided before a single ROW is looked at - the effects name which rows to read, and
  # none is read here.
  #
  # A rebuild is asked for because the rows clients hold can be wrong, with nothing in the log to
  # say which (see `Hologram.Sync.Rebuild`). It's asked about first once the place is read: the
  # client told of it lets go of all it would for any door after it, so whichever of those the place
  # would have met as well loses nothing.
  #
  # Rules are a change no gap can hold at all: a deploy that narrows or widens who may read a row
  # moves no row and writes no effect, so what the client holds was decided by rules that no longer
  # apply, and only judging all of it again under the current ones says what it may keep. The place
  # carries the rules it was judged under, which costs a client nothing when they match.
  #
  # A grant given or taken away while the client was gone is a change the gap holds like any other:
  # the backwards search reaches every row it moved (see `Hologram.Sync.Search`), so the session
  # judges those rows as it judges a live batch's.

  alias Hologram.DB.ModelHistory
  alias Hologram.DB.Oplog
  alias Hologram.Entity.Model
  alias Hologram.Sync.Cursor

  # The most effects a replay will carry, and past it the client is sent everything instead.
  #
  # A COUNT is an honest bound here only because the history read leaves a row's payload behind:
  # an effect it returns is 72 to 85 words whatever the row was, by whether it has an actor and a
  # batch, where one carrying the row's values runs to about 400 for a create of thirty short
  # strings - a fivefold spread a count cannot see. An edge keeps its payload, a relationship name
  # and an id, at 96 to 109 words whatever the entity, and an update that changed a reference keeps
  # the old one, at 86 to 99, and about 10 more for each further reference.
  # The session reads the gap without payloads and fills them in a chunk at a time, so 5,000 of
  # them is about 3.5 MB, and 4.4 MB were every one an edge, however wide the app's entities are -
  # and the stream deciding whether a client resumes only counts them.
  #
  # The economics set the ceiling rather than the memory does, which is why the number is thousands
  # and not tens of thousands: a replay re-reads every row it names, so by a few thousand touched
  # rows it already costs what a resync costs, and unlike a resync it is unbounded. Where between
  # those the line falls is the policy part - the per-effect size and the kill threshold are not.
  @gap_limit 5_000

  # Where the limits a test set are kept, see put_limits/1.
  @limits_key {__MODULE__, :limits}

  # How many rows one frame carries. A frame holds whole rows rather than the log's fixed-size
  # entries, so its cost moves with what the app stores - 500 wide rows is megabytes where 500
  # narrow ones is kilobytes, which is why this is smaller than the gap limit by an order of
  # magnitude rather than equal to it. Policy: it trades frames-per-fill against bytes-per-frame,
  # and neither end is dangerous.
  #
  # A catch-up is worked through in chunks of this many effects, each claiming the place of its last
  # one, so a client cut off mid catch-up resumes after the chunks it got.
  @rows_per_frame 500

  @doc """
  Returns the most effects a replay will carry.
  """
  @spec gap_limit() :: pos_integer
  def gap_limit, do: limit(:gap_limit, @gap_limit)

  @doc """
  Sets the gap limit and the rows per frame for the whole node, in place of whatever was set before.
  A limit not given has its fixed value, so an empty list goes back to both.

  Only tests call it, to reach a limit with a few rows. The limits are kept for the node rather
  than given to a session, so that they reach the sessions an SSE request starts on its own.
  """
  @spec put_limits(keyword) :: :ok
  def put_limits(limits) do
    :persistent_term.put(@limits_key, Keyword.validate!(limits, [:gap_limit, :rows_per_frame]))
  end

  @doc """
  Returns how many rows one frame carries.

  A frame is built, encoded and written whole, so this is what bounds the memory any single one
  costs - and on a replay it is also the granularity a cut-off client resumes at.
  """
  @spec rows_per_frame() :: pos_integer
  def rows_per_frame, do: limit(:rows_per_frame, @rows_per_frame)

  @doc """
  Returns whether a client coming back with the given cursor can be caught up, answering `:ok`, or
  why everything must be sent again, answering as `gap/5` does - without reading the gap: the
  effects are counted rather than read, and the model they were written under is asked about
  rather than compared one by one.

  For the stream deciding whether a returning client resumes, before its session waits its turn
  (see `Hologram.Sync.Gate`) and reads the gap for itself: a wave of clients coming back after a
  deploy pays for this once each, all at once. The session's own read answers again, since the log
  can move in between.
  """
  @spec check(term, String.t(), String.t(), non_neg_integer) :: :ok | {:full_resync, atom}
  def check(cursor, policy_digest, types_digest, rebuild_seq) do
    with {:ok, {seq, _transaction_id, _at} = place, sync_tokens_digest, cursor_policy_digest,
          cursor_types_digest, cursor_rebuild_seq} <- decode_place(cursor),
         :ok <- check_rebuild(cursor_rebuild_seq, rebuild_seq),
         :ok <- check_rules(cursor_policy_digest, policy_digest),
         :ok <- check_types(cursor_types_digest, types_digest),
         :ok <- check_retention(place, sync_tokens_digest) do
      limit = gap_limit()

      case Oplog.count_after(seq, limit + 1, Model.digest()) do
        {count, _other_model?} when count > limit -> {:full_resync, :gap_too_large}
        {_count, true} -> {:full_resync, :data_model_digest}
        {_count, false} -> :ok
      end
    end
  end

  @doc """
  Returns the effects written since the given cursor, in seq order and without their payloads (see
  `Hologram.DB.Oplog.read_after/2`) - or why everything must be sent again: a cursor judged under
  rules other than the given policy digest's (see `Hologram.Policy.cursor_digest/0`), one filled
  with entity types other than the given types digest's (see `Hologram.Sync.Cursor.types_digest/4`),
  and one naming a rebuild before the given one (see `Hologram.Sync.Rebuild.seq/0`), among the
  reasons.

  What comes back names WHICH rows moved, never what they now hold - the values come from reading
  those rows as they stand. That is what makes the log safe to read as history: its order is not
  commit order, so folding it would build a past that never happened, while using it as an index
  of ids cannot.

  Read it after the final limit the catch-up's places may reach (see `Hologram.Sync.FinalLimit`).
  A save with an entry above the limit can still have been running when the effects were read, and
  commit after, so a place past the limit would have a client cut off right then come back past
  changes it never got. Every effect at or below the limit is among the ones returned.
  """
  @spec gap(
          term,
          Hologram.Server.identity_id() | nil,
          String.t(),
          String.t(),
          non_neg_integer
        ) :: {:ok, list(map)} | {:full_resync, atom}
  def gap(cursor, _actor_user_id, policy_digest, types_digest, rebuild_seq) do
    with {:ok, {seq, _transaction_id, _at} = place, sync_tokens_digest, cursor_policy_digest,
          cursor_types_digest, cursor_rebuild_seq} <- decode_place(cursor),
         :ok <- check_rebuild(cursor_rebuild_seq, rebuild_seq),
         :ok <- check_rules(cursor_policy_digest, policy_digest),
         :ok <- check_types(cursor_types_digest, types_digest),
         :ok <- check_retention(place, sync_tokens_digest) do
      seq
      |> Oplog.read_after(gap_limit() + 1)
      |> check_size()
    end
  end

  # Read one past the limit, so "too many" is answered without holding them all: the extra row is
  # the only evidence needed that the gap does not fit.
  defp check_size(effects) do
    if length(effects) > gap_limit() do
      {:full_resync, :gap_too_large}
    else
      check_model(effects)
    end
  end

  # A gap spanning a deploy is refused whole rather than in part: the client's bundle reads rows of
  # one model, and half a replay would hand it rows of two.
  defp check_model([]), do: {:ok, []}

  defp check_model(effects) do
    data_model_id = ModelHistory.model_id(Model.digest())

    if Enum.all?(effects, &(&1.data_model_id == data_model_id)) do
      {:ok, effects}
    else
      {:full_resync, :data_model_digest}
    end
  end

  # A client can have done a rebuild this node doesn't know of, started by a node that booted after
  # it, and has done this node's as well.
  defp check_rebuild(cursor_rebuild_seq, rebuild_seq) when cursor_rebuild_seq < rebuild_seq,
    do: {:full_resync, :rebuild}

  defp check_rebuild(_cursor_rebuild_seq, _rebuild_seq), do: :ok

  # A client judged under other rules is sent everything again like any other resync, so the rows
  # it holds stay on screen until the marker ending the refill takes away the ones the current
  # rules hide - not dropped at once, as for a change of identity. Those rows were the client's to
  # see a moment ago and are already on the device, so hiding them before the refill lands
  # protects nothing, and it would empty every returning client's pages on every deploy that
  # touches a rule. It is the same window a grant revoked under a connected client has, until the
  # round that takes its rows away.
  defp check_rules(policy_digest, policy_digest), do: :ok

  defp check_rules(_cursor_policy_digest, _policy_digest), do: {:full_resync, :policy_digest}

  # A client filled before a deploy changed which types sync sends holds none of a type added since,
  # and nothing in the log says so - the rows were always there, the client was just never sent
  # them. Only filling it again does. The same goes for one filled under another model, whose rows a
  # migration can have changed at rest (see `Hologram.Sync.Cursor.types_digest/4`).
  defp check_types(types_digest, types_digest), do: :ok

  defp check_types(_cursor_types_digest, _types_digest), do: {:full_resync, :synced_types}

  # The cursor came from a frame, so the entry it names was written, under the digest of the sync
  # tokens it names. Another digest than the database's is one from before a loss, or from a dropped
  # database that was claimed again, whose serials start over. And an entry no longer there, or
  # another one at its seq, is a place the log no longer speaks for: the entry was pruned, or the
  # server lost its commit, and the serials above it went to other saves. The place before the first
  # entry names none (see `Hologram.DB.Oplog.place/1`).
  defp check_retention(place, sync_tokens_digest) do
    if sync_tokens_digest == Oplog.sync_tokens_digest() and Oplog.holds_place?(place) do
      :ok
    else
      {:full_resync, :retention}
    end
  end

  defp decode_place(cursor) do
    case Cursor.decode(cursor) do
      :error -> {:full_resync, :cursor}
      decoded -> decoded
    end
  end

  defp limit(name, fixed) do
    @limits_key
    |> :persistent_term.get([])
    |> Keyword.get(name, fixed)
  end
end
