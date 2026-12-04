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
  # Each instance (see `Hologram.DB.Instance`) has a pair of its own, and a process reads its
  # instance's. The default one's is a persistent term. Another's is in the store's table, since one
  # comes and goes with every test, and a persistent term erased makes every process scan its heap.
  #
  # A render pins the pair once, so that every query of one page reads the same limit: a number
  # shown in one list and hidden in another would leave the server's HTML disagreeing with what the
  # browser works out from the rows the page carries. The pin is the process's own: a process the
  # render starts reads the published pair, which may have moved on from the pinned one.
  #
  # Only processes in a test's sandbox read every number as final (see `current/0`). A sandbox
  # instance is that of every process of its test, but the mark Hologram's own database tests make
  # is the process's own, so a process one of those starts reads the published limit, 0 unless a
  # dispatcher has run, and every number it reads is nil.

  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store

  @pin_key {__MODULE__, :pin}
  @published_key {__MODULE__, :published}

  # Above every serial: a limit nothing is above.
  @all_final 9_223_372_036_854_775_807

  @doc """
  Returns a limit every number is at or below, which a read that shows numbers raw binds.
  """
  @spec all_final() :: pos_integer
  def all_final, do: @all_final

  @doc """
  Returns the limit: the pinned one while a pin is set, else the published one, or 0 when nothing
  was published.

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
  one, or nil when nothing was published or a loss was found. It's sure to belong to the limit
  `current/0` returns only while a pin is set, since another pair can be published between the two
  reads.

  A process in a test's sandbox gets nil, as its limit is worked out under no digest.
  """
  @spec sync_tokens_digest() :: String.t() | nil
  def sync_tokens_digest do
    {_seq, sync_tokens_digest} = current_pair()

    sync_tokens_digest
  end

  @doc """
  Publishes a new limit for every process of the calling process's instance, worked out under the
  digest of the sync tokens already published.
  """
  @spec publish(non_neg_integer) :: :ok
  def publish(seq) do
    {_seq, sync_tokens_digest} = published_pair()

    publish(seq, sync_tokens_digest)
  end

  @doc """
  Publishes a new limit for every process of the calling process's instance, with the digest of the
  sync tokens it was worked out under, or nil when it was worked out under none.
  """
  @spec publish(non_neg_integer, String.t() | nil) :: :ok
  def publish(seq, sync_tokens_digest) when is_integer(seq) and seq >= 0 do
    instance = Instance.current()

    case get_published(instance) do
      {ref, ^sync_tokens_digest} ->
        :atomics.put(ref, 1, seq)

      # A persistent term put again makes every process copy it anew, so it's put only when the
      # digest changes. Only the instance's dispatcher publishes, so two puts never race.
      _none_or_other_digest ->
        ref = :atomics.new(1, signed: true)
        :atomics.put(ref, 1, seq)
        put_published(instance, {ref, sync_tokens_digest})
    end
  end

  @doc """
  Runs the function with the limit and the digest of the sync tokens pinned at the ones published
  now, and restores what was pinned before once it returns or raises. A pin already set is kept, so
  a pinned render calling another keeps one pair throughout.
  """
  @spec with_pinned((-> result)) :: result when result: any
  def with_pinned(fun) do
    {seq, sync_tokens_digest} = current_pair()

    with_pinned(seq, sync_tokens_digest, fun)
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
    previous = Process.put(@pin_key, {seq, sync_tokens_digest})

    try do
      fun.()
    after
      if previous, do: Process.put(@pin_key, previous), else: Process.delete(@pin_key)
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
    cond do
      pinned = Process.get(@pin_key) -> pinned
      Connection.sandboxed?() -> {@all_final, nil}
      true -> published_pair()
    end
  end

  defp get_published(%Instance{id: nil}), do: :persistent_term.get(@published_key, nil)

  defp get_published(%Instance{id: id}), do: Store.final_seq(id)

  defp published_pair do
    case get_published(Instance.current()) do
      nil -> {0, nil}
      {ref, sync_tokens_digest} -> {:atomics.get(ref, 1), sync_tokens_digest}
    end
  end

  defp put_published(%Instance{id: nil}, published) do
    :persistent_term.put(@published_key, published)
  end

  defp put_published(%Instance{id: id}, published), do: Store.put_final_seq(id, published)
end
