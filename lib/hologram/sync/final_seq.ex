defmodule Hologram.Sync.FinalSeq do
  @moduledoc false

  # The highest oplog serial this node knows to be final: every save at or below it has ended. A
  # query reads it to tell `server_created_seq` and `server_updated_seq` that are final from ones a
  # save still running might yet be ordered below, and hides the rest as nil.
  #
  # Kept in an atomics cell, so that every query reads it without a call to the dispatcher that
  # works it out. The cell is made on the first publish; a node that has published nothing answers
  # 0, below every serial, so no number reads as final until the dispatcher's first round has run.
  #
  # The limit is published with the digest of the sync tokens it was worked out under (see
  # `Hologram.DB.Oplog.sync_tokens_digest/0`), as a number is final only under its own digest. The
  # cell and the digest are kept as one term, and another digest comes with a new cell, so a reader
  # never pairs the limit worked out under one digest with another.
  #
  # The cell also names the server run (see `Hologram.DB.Oplog.run_statement/0`) the round that
  # worked the limit out read, and another run comes with a new cell too. A limit is final only in
  # the run it was checked in: a server that restarts or fails over may have lost commits the limit
  # stands above, and a node learns of a new run only once a connection reads it. So each instance
  # keeps a doubt counter, which a connection that opens adds one to when it reads a run other than
  # the cell's (see `doubt/2`), and the cell keeps the count its run was last vouched at: a round of
  # the dispatcher that read the cell's run vouches for it with the count read before the round's
  # first statement (see `vouch/2`). A doubt added before that came from a connection that read an
  # older run, or failed to read one, as the round read the cell's run after it, so the doubt is
  # stale. A doubt added after it is left standing. The limit is checked while the count is the
  # vouched one (see `checked?/0`), and a new cell starts unvouched. While it isn't checked, a
  # process reads the limit as 0 and the digest as nil, so no number reads as final: a number
  # hidden is never wrong, one shown that a lost commit stands below is.
  #
  # A read that took the limit can wait for a connection long enough for the server to restart, and
  # then run on one that opened in the new run, after the limit was read. So a read that runs a
  # statement takes the limit through `with_limit/1`, which runs it again under 0 when a doubt was
  # added while it ran.
  #
  # The counter is made once per instance and never replaced, since a new one would start its count
  # over and could climb back to a count vouched at before: the default instance's when the database
  # starts (see `Hologram.DB`), another's when its unit does (see
  # `Hologram.DB.Instance.Supervisor`), before any pool of theirs opens a connection.
  #
  # Each instance (see `Hologram.DB.Instance`) has a cell and a doubt counter of its own, and a
  # process reads its instance's. The default one's are persistent terms. Another's are in the
  # store's table, since one comes and goes with every test, and a persistent term erased makes
  # every process scan its heap.
  #
  # A render pins the pair once, so that every query of one page reads the same limit: a number
  # shown in one list and hidden in another would leave the server's HTML disagreeing with what the
  # browser works out from the rows the page carries. The pin is the process's own: a process the
  # render starts reads the published pair, which may have moved on from the pinned one. A pin of
  # the published pair keeps the doubt count it was taken at, and a statement run under it once the
  # count has moved (see `with_limit/1`) pins 0 and no digest for the rest of the render, as hiding
  # every number from then on leaves no number shown that a lost commit stands below. That's the
  # one way a page shows a number in one list and hides it in another, and it's safe: each number
  # shown was read under a limit checked as its statement ran, and the browser drops the numbers a
  # page naming no digest hid. Until a statement runs, the pin stays, so the sync point and the
  # digest a render sends are the pair its rows were read under: each of those reads was checked as
  # it ran. A pin of a given pair carries no count and stays as given.
  #
  # Only processes in a test's sandbox read every number as final, checked or not (see
  # `current/0`). A sandbox instance is that of every process of its test, but the mark Hologram's
  # own database tests make is the process's own, so a process one of those starts reads the
  # published limit, 0 unless a dispatcher has run, and every number it reads is nil.

  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store

  @doubts_key {__MODULE__, :doubts}

  @pin_key {__MODULE__, :pin}
  @published_key {__MODULE__, :published}

  # Above every serial: a limit nothing is above.
  @all_final 9_223_372_036_854_775_807

  # The vouched count of a cell no round has vouched for, below every doubt count.
  @unvouched -1

  @doc """
  Returns a limit every number is at or below, which a read that shows numbers raw binds.
  """
  @spec all_final() :: pos_integer
  def all_final, do: @all_final

  @doc """
  Returns whether the published limit of the calling process's instance is checked: whether no
  doubt was added since a round vouched for it, that is whether the instance's doubt count is the
  one the published cell was vouched at (see `doubt/2` and `vouch/2`). False when nothing was
  published or no round has vouched for it.

  A process in a test's sandbox, or one with a given pair pinned (see `with_pinned/3`), gets true.
  One with the published pair pinned (see `with_pinned/1`) gets whether the published limit is
  checked now, and one whose pin was replaced by 0 and no digest gets false.
  """
  @spec checked?() :: boolean
  def checked? do
    cond do
      match?({_seq, _sync_tokens_digest, nil}, Process.get(@pin_key)) -> true
      match?({_seq, _sync_tokens_digest, :unchecked}, Process.get(@pin_key)) -> false
      Connection.sandboxed?() -> true
      true -> published_checked?(Instance.current())
    end
  end

  @doc """
  Returns whether the calling process's pin was replaced by 0 and no digest, because a statement
  run under a pin of the published pair found the limit doubted (see `with_limit/1`). The numbers
  read under the pin before that came from the server as it was before the doubt, while the page
  names no digest, so a page under such a pin carries none of them (see
  `Hologram.Sync.Carry.take/1`).
  """
  @spec dropped?() :: boolean
  def dropped?, do: match?({_seq, _sync_tokens_digest, :unchecked}, Process.get(@pin_key))

  @doc """
  Adds one to the doubt count of the given instance unless the given server run, read on a
  connection as it opened, is the one the published limit was worked out or checked in. Nil, for a
  run that couldn't be read, adds one, as does a published limit of no run or nothing published.
  Returns whether it added one.
  """
  @spec doubt(Instance.t(), String.t() | nil) :: boolean
  def doubt(instance, run) do
    case get_published(instance) do
      {_ref, _sync_tokens_digest, ^run} when is_binary(run) ->
        false

      _none_or_other_run ->
        instance
        |> get_doubts()
        |> :atomics.add(1, 1)

        true
    end
  end

  @doc """
  Returns the doubt count of the calling process's instance (see `doubt/2`), or 0 when it has no
  counter.
  """
  @spec doubts() :: non_neg_integer
  def doubts, do: count_doubts(Instance.current())

  @doc """
  Returns the limit: the pinned one while a pin is set, else the published one, or 0 when nothing
  was published or it isn't checked (see `checked?/0`). A pin of the published pair stays as it
  was taken until a statement runs under it once its doubt count has moved (see `with_limit/1`).

  A process in a test's sandbox reads every number as final. Its transaction never commits, so no
  dispatcher sees its saves, and every number it can read is at or below the sequence's last value
  anyway - only a number written by hand above it reads differently than it would there.
  """
  @spec current() :: non_neg_integer
  def current do
    {seq, _sync_tokens_digest} = current_pair()

    seq
  end

  @doc """
  Returns the digest of the sync tokens the limit was worked out under (see
  `Hologram.DB.Oplog.sync_tokens_digest/0`): the pinned one while a pin is set, else the published
  one, or nil when nothing was published, it isn't checked (see `checked?/0`) or a loss was found.
  It's sure to belong to the limit `current/0` returns only while a pin is set, since another pair
  can be published between the two reads.

  A process in a test's sandbox gets nil, as its limit is worked out under no digest.
  """
  @spec sync_tokens_digest() :: String.t() | nil
  def sync_tokens_digest do
    {_seq, sync_tokens_digest} = current_pair()

    sync_tokens_digest
  end

  @doc """
  Publishes a new limit for every process of the calling process's instance in the published cell,
  so under the digest of the sync tokens and the server run already published and checked as far
  as that one is. With nothing published, it's published under no digest or run.
  """
  @spec publish(non_neg_integer) :: :ok
  def publish(seq) when is_integer(seq) and seq >= 0 do
    case get_published(Instance.current()) do
      nil -> publish(seq, nil, nil)
      {ref, _sync_tokens_digest, _run} -> :atomics.put(ref, 1, seq)
    end
  end

  @doc """
  Publishes a new limit for every process of the calling process's instance, with the digest of the
  sync tokens it was worked out under, or nil when it was worked out under none, and the server run
  the round that worked it out or checked it read, or nil when there was none. Another digest or
  run comes with a new cell, which no round has vouched for yet (see `vouch/2`).
  """
  @spec publish(non_neg_integer, String.t() | nil, String.t() | nil) :: :ok
  def publish(seq, sync_tokens_digest, run) when is_integer(seq) and seq >= 0 do
    instance = Instance.current()

    case get_published(instance) do
      {ref, ^sync_tokens_digest, ^run} ->
        :atomics.put(ref, 1, seq)

      # A persistent term put again makes every process copy it anew, so it's put only when the
      # digest or the run changes. Only the instance's dispatcher publishes, so two puts never race.
      _none_or_other ->
        ref = :atomics.new(2, signed: true)
        :atomics.put(ref, 1, seq)
        :atomics.put(ref, 2, @unvouched)
        put_published(instance, {ref, sync_tokens_digest, run})
    end
  end

  @doc """
  Makes the doubt counter of the given instance (see `doubt/2`) unless it has one already, so that
  a unit started again keeps its count.
  """
  @spec put_doubt_counter(Instance.t()) :: :ok
  def put_doubt_counter(%Instance{id: nil}) do
    if :persistent_term.get(@doubts_key, nil) == nil do
      :persistent_term.put(@doubts_key, new_doubt_counter())
    end

    :ok
  end

  def put_doubt_counter(%Instance{id: id}), do: Store.put_new_doubts(id, new_doubt_counter())

  @doc """
  Runs the function with the limit and the digest of the sync tokens pinned at the ones `current/0`
  and `sync_tokens_digest/0` return now, and the doubt count they were read at, and restores what
  was pinned before once it returns or raises. A statement run under the pin once the count has
  moved (see `with_limit/1`) pins 0 and no digest instead, until the pin is restored. A pin already
  set is kept, so a pinned render calling another keeps one pair throughout.
  """
  @spec with_pinned((-> result)) :: result when result: any
  def with_pinned(fun) do
    if Process.get(@pin_key) do
      fun.()
    else
      put_pin(current_state(), fun)
    end
  end

  @doc """
  Runs the function with the limit pinned at the given one and no digest of the sync tokens, and
  restores what was pinned before once it returns or raises.
  """
  @spec with_pinned(non_neg_integer, (-> result)) :: result when result: any
  def with_pinned(seq, fun) do
    with_pinned(seq, nil, fun)
  end

  @doc """
  Runs the function with the limit and the digest of the sync tokens pinned at the given ones, and
  restores what was pinned before once it returns or raises.
  """
  @spec with_pinned(non_neg_integer, String.t() | nil, (-> result)) :: result when result: any
  def with_pinned(seq, sync_tokens_digest, fun) when is_integer(seq) and seq >= 0 do
    put_pin({seq, sync_tokens_digest, nil}, fun)
  end

  @doc """
  Calls the function with the limit `current/0` returns and returns what it returns, unless a doubt
  was added (see `doubt/2`) while it ran, under a limit read from the published pair or a pin of
  it: then it calls it again with 0 and returns what that returns, and pins 0 and no digest when a
  pin is set. Under a pin of the published pair whose doubt count has moved since it was taken, it
  pins 0 and no digest first and calls it once with 0. A limit of 0 hides every number anyway, so
  it's called once, and under a pin of the published pair it pins 0 and no digest once a doubt was
  added before it returns, since the digest it pinned may be gone. So the function has to be one
  that can run twice, like a read.

  For a function that runs a statement under the limit: the statement can wait for a connection
  long enough for the server to restart, and then run on one that opened in the new run, which adds
  its doubt before the statement runs.
  """
  @spec with_limit((non_neg_integer -> result)) :: result when result: any
  def with_limit(fun) do
    case current_state() do
      {seq, _sync_tokens_digest, doubts} when is_integer(doubts) and seq > 0 ->
        if doubted_since?(doubts), do: call_unchecked(fun), else: call_checked(fun, seq, doubts)

      {0, _sync_tokens_digest, doubts} when is_integer(doubts) ->
        result = fun.(0)

        if Process.get(@pin_key) && doubted_since?(doubts), do: put_unchecked_pin()

        result

      {seq, _sync_tokens_digest, _doubts} ->
        fun.(seq)
    end
  end

  @doc """
  Has the published limit stand as checked at the given doubt count, read before the first
  statement of a round of the dispatcher that read the given server run, when the published limit
  was worked out or checked in that run. Does nothing for any other run.
  """
  @spec vouch(String.t() | nil, non_neg_integer) :: :ok
  def vouch(run, doubts) when is_integer(doubts) and doubts >= 0 do
    case get_published(Instance.current()) do
      {ref, _sync_tokens_digest, ^run} when is_binary(run) -> :atomics.put(ref, 2, doubts)
      _none_or_other_run -> :ok
    end
  end

  @doc """
  Returns the limit this node's dispatcher last published, or 0 when nothing was published, with
  no pin or sandbox in the way - what a sync session joining takes as final beside the read edge.
  """
  @spec published() :: non_neg_integer
  def published do
    {seq, _sync_tokens_digest} = published_pair()

    seq
  end

  defp current_pair do
    {seq, sync_tokens_digest, _doubts} = current_state()

    {seq, sync_tokens_digest}
  end

  # The limit, the digest and the doubt count they were checked at, or nil when no doubt can change
  # them: in a test's sandbox and under a pin of a given pair. Under a pin replaced by 0 and no
  # digest, the count is `:unchecked`.
  defp current_state do
    case Process.get(@pin_key) do
      nil ->
        if Connection.sandboxed?() do
          {@all_final, nil, nil}
        else
          checked_published_state(Instance.current())
        end

      pin ->
        pin
    end
  end

  # Calls the function with the limit, and again with 0 when a doubt was added while it ran.
  defp call_checked(fun, seq, doubts) do
    result = fun.(seq)

    if doubted_since?(doubts), do: call_unchecked(fun), else: result
  end

  # Pins 0 and no digest when a pin is set, and calls the function with 0.
  defp call_unchecked(fun) do
    if Process.get(@pin_key), do: put_unchecked_pin()

    fun.(0)
  end

  defp doubted_since?(doubts), do: count_doubts(Instance.current()) != doubts

  # The vouched count is read before the doubt count, as in `published_checked?/1`, and the limit
  # after both, so the limit read belongs to a cell checked at the count returned.
  defp checked_published_state(instance) do
    case get_published(instance) do
      nil ->
        {0, nil, count_doubts(instance)}

      {ref, sync_tokens_digest, _run} ->
        vouched = :atomics.get(ref, 2)
        doubts = count_doubts(instance)

        if vouched == doubts do
          {:atomics.get(ref, 1), sync_tokens_digest, doubts}
        else
          {0, nil, doubts}
        end
    end
  end

  defp count_doubts(instance) do
    case get_doubts(instance) do
      nil -> 0
      ref -> :atomics.get(ref, 1)
    end
  end

  defp get_doubts(%Instance{id: nil}), do: :persistent_term.get(@doubts_key, nil)

  defp get_doubts(%Instance{id: id}), do: Store.doubts(id)

  defp get_published(%Instance{id: nil}), do: :persistent_term.get(@published_key, nil)

  defp get_published(%Instance{id: id}), do: Store.final_seq(id)

  defp published_pair do
    case get_published(Instance.current()) do
      nil -> {0, nil}
      {ref, sync_tokens_digest, _run} -> {:atomics.get(ref, 1), sync_tokens_digest}
    end
  end

  # The vouched count is read first: a vouch puts a count read before it, so it's never above the
  # doubt count, which only grows. Equal to the count read after it, it was equal at its own read.
  defp published_checked?(instance) do
    case get_published(instance) do
      nil ->
        false

      {ref, _sync_tokens_digest, _run} ->
        vouched = :atomics.get(ref, 2)

        vouched == count_doubts(instance)
    end
  end

  defp new_doubt_counter, do: :atomics.new(1, signed: false)

  defp put_pin(pin, fun) do
    previous = Process.put(@pin_key, pin)

    try do
      fun.()
    after
      if previous, do: Process.put(@pin_key, previous), else: Process.delete(@pin_key)
    end
  end

  # Kept until the pin it replaces is restored, as a number hidden is never wrong.
  defp put_unchecked_pin do
    pin = {0, nil, :unchecked}
    Process.put(@pin_key, pin)

    pin
  end

  defp put_published(%Instance{id: nil}, published) do
    :persistent_term.put(@published_key, published)
  end

  defp put_published(%Instance{id: id}, published), do: Store.put_final_seq(id, published)
end
