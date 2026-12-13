defmodule Hologram.Sync.FinalSeqTest do
  # Not async: the published limit is one for the whole node.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Sync.FinalSeq

  alias Hologram.DB.Connection
  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Sync.FinalSeq

  @sync_tokens_digest "0123456789abcdef0123456789abcdef"
  @other_sync_tokens_digest "fedcba9876543210fedcba9876543210"

  @run "0123456789abcdef0123456789abcdef/1765400000000000"
  @other_run "0123456789abcdef0123456789abcdef/1765500000000000"

  # Runs the function in a process of its own marked as a test's sandbox, as the database case
  # marks the test process.
  defp sandboxed(fun) do
    fn ->
      Connection.enter_sandbox()
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  # The cell is put back whole, so the run it names and the count it was vouched at stay too. So is
  # the counter: each test doubts a counter of its own, which leaves the one the cell was vouched at
  # where it was, so the cell stays checked for the modules run after this one.
  setup do
    published_before = :persistent_term.get({FinalSeq, :published}, nil)
    doubts_before = :persistent_term.get({FinalSeq, :doubts}, nil)

    on_exit(fn ->
      put_back({FinalSeq, :published}, published_before)
      put_back({FinalSeq, :doubts}, doubts_before)
    end)

    # Neither is written in place: a cell published under the same digest and run would be.
    :persistent_term.erase({FinalSeq, :published})
    :persistent_term.erase({FinalSeq, :doubts})
    put_doubt_counter(Instance.default())

    # A cell a round has vouched for, which publish/1 keeps.
    publish_checked(0, nil)
  end

  defp put_back(key, nil), do: :persistent_term.erase(key)
  defp put_back(key, value), do: :persistent_term.put(key, value)

  # Publishes the limit under the run and vouches for it, as a checked round of the dispatcher does.
  defp publish_checked(seq, sync_tokens_digest) do
    :ok = publish(seq, sync_tokens_digest, @run)
    :ok = vouch(@run, doubts())
  end

  # Runs the function in a process of its own running under the given instance.
  defp under_instance(instance, fun) do
    fn ->
      Instance.put_current(instance)
      fun.()
    end
    |> Task.async()
    |> Task.await()
  end

  describe "all_final/0" do
    test "is the highest bigint" do
      assert all_final() == 9_223_372_036_854_775_807
    end
  end

  describe "current/0" do
    test "returns the published limit" do
      :ok = publish(4_216)

      assert current() == 4_216
    end

    test "returns the published limit in every process" do
      :ok = publish(4_216)

      task = Task.async(fn -> current() end)

      assert Task.await(task) == 4_216
    end

    test "returns the pinned limit while a pin is set" do
      :ok = publish(4_216)

      assert with_pinned(17, fn -> current() end) == 17
    end

    test "reads every number as final in a test's sandbox" do
      :ok = publish(4_216)

      assert sandboxed(fn -> current() end) == all_final()
    end

    test "returns the pinned limit in a test's sandbox" do
      assert sandboxed(fn -> with_pinned(17, fn -> current() end) end) == 17
    end

    test "returns 0 while the published limit is unchecked" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      doubt(Instance.default(), @other_run)

      assert {current(), sync_tokens_digest()} == {0, nil}
      assert published() == 4_216
    end

    test "returns 0 while no round has vouched for the published limit" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert {current(), sync_tokens_digest()} == {0, nil}
    end

    test "returns the published limit again once a round vouches for it" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      doubt(Instance.default(), @other_run)

      :ok = vouch(@run, doubts())

      assert {current(), sync_tokens_digest()} == {4_216, @sync_tokens_digest}
    end

    test "reads every number as final in a test's sandbox, checked or not" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert sandboxed(fn -> current() end) == all_final()
    end
  end

  describe "sync_tokens_digest/0" do
    test "returns the published digest" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert sync_tokens_digest() == @sync_tokens_digest
    end

    test "returns the published digest in every process" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      task = Task.async(fn -> sync_tokens_digest() end)

      assert Task.await(task) == @sync_tokens_digest
    end

    test "returns nil when nothing was published" do
      :persistent_term.erase({FinalSeq, :published})

      assert sync_tokens_digest() == nil
      assert current() == 0
    end

    test "returns the pinned digest while a pin is set" do
      :ok = publish(4_216, @sync_tokens_digest, nil)

      assert with_pinned(17, @other_sync_tokens_digest, fn -> sync_tokens_digest() end) ==
               @other_sync_tokens_digest
    end

    test "returns nil while a pin with no digest is set" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(17, fn -> sync_tokens_digest() end) == nil
    end

    test "returns nil in a test's sandbox" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert sandboxed(fn -> sync_tokens_digest() end) == nil
    end

    test "returns the pinned digest in a test's sandbox" do
      assert sandboxed(fn ->
               with_pinned(17, @sync_tokens_digest, fn -> sync_tokens_digest() end)
             end) == @sync_tokens_digest
    end
  end

  describe "publish/1" do
    test "replaces the published limit" do
      :ok = publish(4_216)
      :ok = publish(4_217)

      assert current() == 4_217
    end

    test "publishes a limit nothing is final below" do
      :ok = publish(4_216)
      :ok = publish(0)

      assert current() == 0
    end

    test "keeps the published digest of the sync tokens" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      :ok = publish(4_217)

      assert current() == 4_217
      assert sync_tokens_digest() == @sync_tokens_digest
    end

    test "keeps the published run and the count it was vouched at" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      :ok = vouch(@run, doubts())

      :ok = publish(4_217)

      assert current() == 4_217
      assert {_ref, @sync_tokens_digest, @run} = :persistent_term.get({FinalSeq, :published})
      assert checked?()
    end

    test "publishes no digest of the sync tokens when nothing was published" do
      :persistent_term.erase({FinalSeq, :published})

      :ok = publish(4_216)

      assert published() == 4_216
      assert {_ref, nil, nil} = :persistent_term.get({FinalSeq, :published})
      refute checked?()
    end
  end

  describe "publish/3" do
    test "publishes the limit with its digest of the sync tokens" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert {current(), sync_tokens_digest()} == {4_216, @sync_tokens_digest}
    end

    test "moves the limit under the same digest" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      :ok = publish(4_217, @sync_tokens_digest, @run)

      assert {current(), sync_tokens_digest()} == {4_217, @sync_tokens_digest}
    end

    test "replaces both when the digest changes" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      :ok = publish_checked(17, @other_sync_tokens_digest)

      assert {current(), sync_tokens_digest()} == {17, @other_sync_tokens_digest}
    end

    test "leaves the limit of the digest before in its own cell" do
      :ok = publish(4_216, @sync_tokens_digest, nil)
      {ref, @sync_tokens_digest, nil} = :persistent_term.get({FinalSeq, :published})

      :ok = publish(17, @other_sync_tokens_digest, nil)

      assert :atomics.get(ref, 1) == 4_216
    end

    test "publishes nothing final with no digest" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      :ok = publish(0, nil, nil)

      assert published() == 0
      assert {current(), sync_tokens_digest()} == {0, nil}
    end

    test "publishes the limit with its digest of the sync tokens and its run" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert published() == 4_216
      assert {_ref, @sync_tokens_digest, @run} = :persistent_term.get({FinalSeq, :published})
    end

    test "moves the limit under the same digest and run in the same cell, still vouched for" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      {ref, _sync_tokens_digest, _run} = :persistent_term.get({FinalSeq, :published})
      :ok = vouch(@run, doubts())

      :ok = publish(4_217, @sync_tokens_digest, @run)

      assert {^ref, _sync_tokens_digest, _run} = :persistent_term.get({FinalSeq, :published})
      assert current() == 4_217
      assert checked?()
    end

    test "takes a new cell no round has vouched for under another run" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      {ref, _sync_tokens_digest, _run} = :persistent_term.get({FinalSeq, :published})
      :ok = vouch(@run, doubts())

      :ok = publish(4_216, @sync_tokens_digest, @other_run)

      assert :atomics.get(ref, 1) == 4_216

      assert {_ref, @sync_tokens_digest, @other_run} =
               :persistent_term.get({FinalSeq, :published})

      refute checked?()
    end

    test "takes a new cell no round has vouched for under another digest" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      :ok = vouch(@run, doubts())

      :ok = publish(4_216, @other_sync_tokens_digest, @run)

      assert {_ref, @other_sync_tokens_digest, @run} =
               :persistent_term.get({FinalSeq, :published})

      refute checked?()
    end
  end

  describe "dropped?/0" do
    test "is false with no pin" do
      refute dropped?()
    end

    test "is false under a pin of the published pair a doubt was added to" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      refute with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               dropped?()
             end)
    end

    test "is true once a statement runs under a pin after a doubt" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               with_limit(fn _limit -> :read end)
               dropped?()
             end)

      refute dropped?()
    end

    test "is false under a pin of a given limit" do
      refute with_pinned(17, fn -> dropped?() end)
    end
  end

  describe "doubt/2" do
    test "adds nothing for the run the limit was published under" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      doubts = doubts()

      refute doubt(Instance.default(), @run)
      assert doubts() == doubts
    end

    test "adds one for another run" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      doubts = doubts()

      assert doubt(Instance.default(), @other_run)
      assert doubts() == doubts + 1
    end

    test "adds one for a run that couldn't be read" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      doubts = doubts()

      assert doubt(Instance.default(), nil)
      assert doubts() == doubts + 1
    end

    test "adds one when the limit was published under no run" do
      :ok = publish(4_216, @sync_tokens_digest, nil)
      doubts = doubts()

      assert doubt(Instance.default(), @run)
      assert doubt(Instance.default(), nil)
      assert doubts() == doubts + 2
    end

    test "adds one when nothing was published" do
      :persistent_term.erase({FinalSeq, :published})
      doubts = doubts()

      assert doubt(Instance.default(), @run)
      assert doubts() == doubts + 1
    end
  end

  describe "vouch/2 and checked?/0" do
    test "nothing published is unchecked" do
      :persistent_term.erase({FinalSeq, :published})

      refute checked?()
    end

    test "a limit no round has vouched for is unchecked" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      refute checked?()
    end

    test "a limit vouched for at the doubt count is checked" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert vouch(@run, doubts()) == :ok
      assert checked?()
    end

    test "a limit is checked in every process" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      :ok = vouch(@run, doubts())

      assert fn -> checked?() end
             |> Task.async()
             |> Task.await()
    end

    test "a doubt makes a vouched limit unchecked" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      :ok = vouch(@run, doubts())

      doubt(Instance.default(), @other_run)

      refute checked?()
    end

    test "a vouch at a count read before a doubt leaves the doubt standing" do
      :ok = publish(4_216, @sync_tokens_digest, @run)
      doubts = doubts()
      doubt(Instance.default(), @other_run)

      :ok = vouch(@run, doubts)

      refute checked?()

      :ok = vouch(@run, doubts())

      assert checked?()
    end

    test "a vouch for another run does nothing" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert vouch(@other_run, doubts()) == :ok
      refute checked?()
    end

    test "a vouch with no run does nothing for a limit published under none" do
      :ok = publish(4_216, @sync_tokens_digest, nil)

      assert vouch(nil, doubts()) == :ok
      refute checked?()
    end

    test "a limit is checked in a test's sandbox" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert sandboxed(fn -> checked?() end)
    end

    test "a limit is checked while a pin is set" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert with_pinned(17, fn -> checked?() end)
    end
  end

  describe "put_doubt_counter/1" do
    test "keeps the default instance's counter and its count" do
      counter = :persistent_term.get({FinalSeq, :doubts})
      doubt(Instance.default(), nil)
      doubts = doubts()

      assert put_doubt_counter(Instance.default()) == :ok

      assert :persistent_term.get({FinalSeq, :doubts}) == counter
      assert doubts() == doubts
    end
  end

  describe "published/0" do
    test "returns the published limit with no pin or sandbox in the way" do
      :ok = publish(4_216, @sync_tokens_digest, nil)

      assert with_pinned(17, fn -> published() end) == 4_216
      assert sandboxed(fn -> published() end) == 4_216
    end
  end

  describe "another instance" do
    setup do
      start_supervised!(Store)

      %{instance: Instance.new("my_db")}
    end

    test "has no doubts until it has a counter", %{instance: instance} do
      assert under_instance(instance, fn -> doubts() end) == 0
    end

    test "keeps its counter and its count", %{instance: instance} do
      :ok = put_doubt_counter(instance)
      counter = Store.doubts(instance.id)
      assert doubt(instance, nil)

      assert put_doubt_counter(instance) == :ok

      assert Store.doubts(instance.id) == counter
      assert under_instance(instance, fn -> doubts() end) == 1
    end

    test "counts its own doubts, and leaves every other's alone", %{instance: instance} do
      :ok = put_doubt_counter(instance)
      doubts = doubts()

      assert doubt(instance, @run)

      assert under_instance(instance, fn -> doubts() end) == 1
      assert doubts() == doubts
    end

    test "vouches for its own limit only", %{instance: instance} do
      :ok = put_doubt_counter(instance)
      :ok = publish(4_216, @sync_tokens_digest, @run)

      :ok =
        under_instance(instance, fn ->
          :ok = publish(17, @sync_tokens_digest, @run)
          vouch(@run, doubts())
        end)

      assert under_instance(instance, fn -> checked?() end)
      refute checked?()
    end

    test "has nothing published until it publishes", %{instance: instance} do
      :ok = publish(4_216, @sync_tokens_digest, nil)

      assert under_instance(instance, fn -> {current(), sync_tokens_digest(), published()} end) ==
               {0, nil, 0}
    end

    test "publishes its own pair, and leaves every other alone", %{instance: instance} do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      other = Instance.new("my_db")

      :ok = under_instance(instance, fn -> publish_checked(17, @other_sync_tokens_digest) end)
      :ok = under_instance(other, fn -> publish_checked(18, nil) end)

      assert {current(), sync_tokens_digest()} == {4_216, @sync_tokens_digest}

      assert under_instance(instance, fn -> {current(), sync_tokens_digest()} end) ==
               {17, @other_sync_tokens_digest}

      assert under_instance(other, fn -> {current(), sync_tokens_digest()} end) == {18, nil}
    end

    test "moves its limit under the same digest in the same cell", %{instance: instance} do
      :ok = under_instance(instance, fn -> publish(17, @sync_tokens_digest, nil) end)
      {ref, @sync_tokens_digest, nil} = Store.final_seq(instance.id)

      :ok = under_instance(instance, fn -> publish(18, @sync_tokens_digest, nil) end)

      assert Store.final_seq(instance.id) == {ref, @sync_tokens_digest, nil}
      assert under_instance(instance, fn -> published() end) == 18
    end

    test "takes a new cell with another digest", %{instance: instance} do
      :ok = under_instance(instance, fn -> publish(17, @sync_tokens_digest, nil) end)
      {ref, @sync_tokens_digest, nil} = Store.final_seq(instance.id)

      :ok = under_instance(instance, fn -> publish_checked(18, @other_sync_tokens_digest) end)

      assert :atomics.get(ref, 1) == 17

      assert under_instance(instance, fn -> {current(), sync_tokens_digest()} end) ==
               {18, @other_sync_tokens_digest}
    end
  end

  describe "with_pinned/1" do
    test "pins the limit published when it starts" do
      :ok = publish(4_216)

      assert with_pinned(fn ->
               :ok = publish(4_217)
               current()
             end) == 4_216
    end

    test "pins the digest of the sync tokens published when it starts" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               :ok = publish(17, @other_sync_tokens_digest, nil)
               {current(), sync_tokens_digest()}
             end) == {4_216, @sync_tokens_digest}
    end

    test "keeps the digest of the sync tokens of a pin already set" do
      assert with_pinned(17, @sync_tokens_digest, fn ->
               with_pinned(fn -> sync_tokens_digest() end)
             end) == @sync_tokens_digest
    end

    test "keeps a pin already set" do
      :ok = publish(4_216)

      assert with_pinned(17, fn -> with_pinned(fn -> current() end) end) == 17
    end

    test "pins 0 and no digest while the published limit is unchecked" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      assert with_pinned(fn ->
               :ok = vouch(@run, doubts())
               {current(), sync_tokens_digest()}
             end) == {0, nil}
    end

    test "keeps the pinned pair once a doubt is added, until a statement runs under it" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               {current(), sync_tokens_digest()}
             end) == {4_216, @sync_tokens_digest}
    end

    test "pins 0 and no digest for the rest of the pin once a statement runs after a doubt" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               with_limit(fn _limit -> :read end)
               :ok = vouch(@run, doubts())

               {current(), sync_tokens_digest()}
             end) == {0, nil}

      assert {current(), sync_tokens_digest()} == {4_216, @sync_tokens_digest}
    end

    test "leaves the limit unchecked under the pin of 0 a doubt left" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      refute with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               with_limit(fn _limit -> :read end)
               :ok = vouch(@run, doubts())

               checked?()
             end)
    end

    test "leaves the published limit unchecked under its pin" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      refute with_pinned(fn -> checked?() end)
    end
  end

  describe "with_pinned/2" do
    test "returns what the function returns" do
      assert with_pinned(17, fn -> :done end) == :done
    end

    test "restores the published limit once the function returns" do
      :ok = publish(4_216)

      with_pinned(17, fn -> :done end)

      assert current() == 4_216
    end

    test "restores the pin it replaced once the function returns" do
      assert with_pinned(17, fn ->
               with_pinned(18, fn -> :done end)
               current()
             end) == 17
    end

    test "restores the published limit once the function raises" do
      :ok = publish(4_216)

      assert_raise RuntimeError, fn -> with_pinned(17, fn -> raise "failed" end) end

      assert current() == 4_216
    end

    test "keeps the pinned limit once a doubt is added" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(17, fn ->
               doubt(Instance.default(), @other_run)
               current()
             end) == 17
    end
  end

  describe "with_pinned/3" do
    test "returns what the function returns" do
      assert with_pinned(17, @sync_tokens_digest, fn -> :done end) == :done
    end

    test "restores the pin it replaced once the function returns" do
      assert with_pinned(17, @sync_tokens_digest, fn ->
               with_pinned(18, @other_sync_tokens_digest, fn -> :done end)
               {current(), sync_tokens_digest()}
             end) == {17, @sync_tokens_digest}
    end

    test "restores the published pair once the function raises" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert_raise RuntimeError, fn ->
        with_pinned(17, @other_sync_tokens_digest, fn -> raise "failed" end)
      end

      assert {current(), sync_tokens_digest()} == {4_216, @sync_tokens_digest}
    end
  end

  describe "with_limit/1" do
    test "calls the function with the limit and returns what it returns" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_limit(fn limit -> {:read, limit} end) == {:read, 4_216}
    end

    test "calls the function again with 0 when a doubt is added while it runs" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_limit(fn limit ->
               if limit > 0, do: doubt(Instance.default(), @other_run)
               send(self(), {:called, limit})

               {:read, limit}
             end) == {:read, 0}

      assert_received {:called, 4_216}
      assert_received {:called, 0}
    end

    test "calls the function once when no doubt is added while it runs" do
      :ok = publish_checked(4_216, @sync_tokens_digest)
      doubt(Instance.default(), @other_run)
      :ok = vouch(@run, doubts())

      with_limit(fn limit -> send(self(), {:called, limit}) end)

      assert_received {:called, 4_216}
      refute_received {:called, _limit}
    end

    test "calls the function once with 0 while the published limit is unchecked" do
      :ok = publish(4_216, @sync_tokens_digest, @run)

      with_limit(fn limit ->
        doubt(Instance.default(), @other_run)
        send(self(), {:called, limit})
      end)

      assert_received {:called, 0}
      refute_received {:called, _limit}
    end

    test "pins 0 and no digest when a doubt is added while it runs under a pin" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               result =
                 with_limit(fn limit ->
                   doubt(Instance.default(), @other_run)
                   limit
                 end)

               :ok = vouch(@run, doubts())

               {result, current(), sync_tokens_digest()}
             end) == {0, 0, nil}
    end

    test "calls the function once with 0 under a pin a doubt was added to before it" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      assert with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               :ok = vouch(@run, doubts())
               with_limit(fn limit -> send(self(), {:called, limit}) end)

               {current(), sync_tokens_digest()}
             end) == {0, nil}

      assert_received {:called, 0}
      refute_received {:called, _limit}
    end

    test "pins no digest when a doubt is added while it runs under a pin of 0" do
      :ok = publish_checked(0, @sync_tokens_digest)

      assert with_pinned(fn ->
               with_limit(fn limit ->
                 doubt(Instance.default(), @other_run)
                 send(self(), {:called, limit})
               end)

               :ok = vouch(@run, doubts())

               {current(), sync_tokens_digest()}
             end) == {0, nil}

      assert_received {:called, 0}
      refute_received {:called, _limit}
    end

    test "pins no digest under a pin of 0 a doubt was added to before it" do
      :ok = publish_checked(0, @sync_tokens_digest)

      assert with_pinned(fn ->
               doubt(Instance.default(), @other_run)
               :ok = vouch(@run, doubts())
               with_limit(fn _limit -> :read end)

               {current(), sync_tokens_digest()}
             end) == {0, nil}
    end

    test "keeps the digest of a pin of 0 when no doubt is added" do
      :ok = publish_checked(0, @sync_tokens_digest)

      assert with_pinned(fn ->
               with_limit(fn _limit -> :read end)

               {current(), sync_tokens_digest()}
             end) == {0, @sync_tokens_digest}
    end

    test "calls the function once under a pin of a given limit" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      with_pinned(17, fn ->
        with_limit(fn limit ->
          doubt(Instance.default(), @other_run)
          send(self(), {:called, limit})
        end)
      end)

      assert_received {:called, 17}
      refute_received {:called, _limit}
    end

    test "calls the function once with every number final in a test's sandbox" do
      :ok = publish_checked(4_216, @sync_tokens_digest)

      limits =
        sandboxed(fn ->
          with_limit(fn limit ->
            doubt(Instance.default(), @other_run)
            send(self(), {:called, limit})
          end)

          receive_limits()
        end)

      assert limits == [all_final()]
    end
  end

  defp receive_limits do
    receive do
      {:called, limit} -> [limit | receive_limits()]
    after
      0 -> []
    end
  end
end
