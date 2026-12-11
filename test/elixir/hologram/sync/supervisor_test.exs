defmodule Hologram.Sync.SupervisorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Sync.Supervisor

  alias Hologram.DB.Instance
  alias Hologram.DB.Listener
  alias Hologram.Sync.Dispatcher
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Gate
  alias Hologram.Sync.Live
  alias Hologram.Sync.Pool
  alias Hologram.Sync.ReadEdge
  alias Hologram.Sync.Sessions

  defp child_ids do
    {:ok, {_flags, children}} = init([])

    Enum.map(children, & &1.id)
  end

  defp child_spec_of(id) do
    {:ok, {_flags, children}} = init([])

    Enum.find(children, &(&1.id == id))
  end

  describe "init/1, for another instance" do
    setup do
      instance = Instance.new("my_db")
      {:ok, {_flags, children}} = init(instance: instance)

      %{children: children, instance: instance}
    end

    test "starts every child under the instance's names, and no pool of sync's own", context do
      instance = context.instance

      assert Enum.map(context.children, & &1.start) == [
               {ReadEdge, :start_link, [[name: instance.read_edge]]},
               {Gate, :start_link, [[name: instance.gate]]},
               {Registry, :start_link, [[keys: :unique, name: instance.sessions]]},
               {Listener, :start_link, [[name: instance.sync_notifications, database: "my_db"]]},
               {Dispatcher, :start_link, [dispatcher_opts(context.children)]}
             ]
    end

    test "has the dispatcher read under the instance", context do
      instance = context.instance
      opts = dispatcher_opts(context.children)

      assert opts[:instance] == instance
      assert opts[:name] == instance.dispatcher
      assert opts[:notifications] == instance.sync_notifications
      assert opts[:read_edge] == instance.read_edge
    end

    defp dispatcher_opts(children) do
      %{start: {Dispatcher, :start_link, [opts]}} = List.last(children)

      opts
    end
  end

  describe "init/1" do
    test "starts what a node needs to keep its clients up to date" do
      assert child_ids() == [
               ReadEdge,
               Pool,
               Gate,
               Sessions.registry(),
               notifications(),
               Dispatcher
             ]
    end

    # Restarting one of these alone is what nothing here can survive quietly: a dispatcher left
    # listening to a replaced connection falls back to its poll, and no error is raised anywhere.
    test "restarts a child with everything that depends on it" do
      assert {:ok, {%{strategy: :rest_for_one}, _children}} = init([])
    end

    # Each session is its own key, so one leaving is cleared without a scan of every other.
    test "lists the sessions on the node, each under its own key" do
      spec = child_spec_of(Sessions.registry())

      assert {Registry, :start_link, [opts]} = spec.start
      assert opts[:keys] == :unique
      assert opts[:name] == Sessions.registry()
    end

    # A read edge replaced starts the dispatcher at the log's edge as it stands, and a session left
    # running would claim a place past the batches in between. Coming after it is what has every
    # session stopped along with it.
    test "keeps the session list behind the read edge" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == Sessions.registry())) >
               Enum.find_index(ids, &(&1 == ReadEdge))
    end

    # A gate replaced forgets whose turn it was, and the sessions caught up are replaced with the
    # list after it.
    test "keeps the session list behind the gate" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == Sessions.registry())) >
               Enum.find_index(ids, &(&1 == Gate))
    end

    test "hears about appends on a connection of its own, outside the pool" do
      spec = child_spec_of(notifications())

      assert spec.start == {Listener, :start_link, [[name: notifications()]]}
    end

    # The dispatcher reads the log and has to hand what it reads somewhere - the live router is
    # what turns a batch of writes into what it means for each session.
    test "reads the log into the live router, listening on the connection beside it" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:handler] == (&Live.route/4)
      assert opts[:notifications] == notifications()
    end

    # A session that finds the log replaced wakes it by name.
    test "names the dispatcher for the node's sessions" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:name] == Dispatcher
    end

    test "has the dispatcher read under the default instance" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:instance] == Instance.default()
    end

    test "publishes the final limit with its digest of the sync tokens and run for the node's queries" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:publish] == (&FinalSeq.publish/3)
      assert opts[:published] == (&FinalSeq.published/0)
    end

    test "has the dispatcher vouch for the final limit it published" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:doubts] == (&FinalSeq.doubts/0)
      assert opts[:final_checked] == (&FinalSeq.checked?/0)
      assert opts[:vouch] == (&FinalSeq.vouch/2)
    end

    # Nothing before the dispatcher is restarted when the dispatcher crashes, and sessions are not
    # in this tree at all - so it comes back beside the same sessions, still advancing from the
    # rounds it sends. Where it had read to has to outlive it for that to be safe, which is why it
    # is kept as a read edge rather than in the state that died with it.
    test "keeps where the log has been read outside the process reading it" do
      spec = child_spec_of(Dispatcher)

      assert {Dispatcher, :start_link, [opts]} = spec.start
      assert opts[:read_edge] == ReadEdge
    end

    test "starts the dispatcher after what it hands work to" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == Dispatcher)) >
               Enum.find_index(ids, &(&1 == Sessions.registry()))
    end

    # A dispatcher restarting reads the edge to resume from, which it can only do if what keeps it
    # is already up.
    test "starts the dispatcher after the read edge it resumes from" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == Dispatcher)) > Enum.find_index(ids, &(&1 == ReadEdge))
    end

    # The dispatcher listens once, at its own start. A replaced connection would leave it listening
    # to a process that no longer exists - it would fall back to its poll and be quietly slower for
    # as long as the node ran. Coming after is what has it restart and listen again.
    test "starts the dispatcher after the connection it listens on" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == Dispatcher)) >
               Enum.find_index(ids, &(&1 == notifications()))
    end

    # The other side of that: restarting the connection restarts the dispatcher, and a dispatcher
    # coming back has to find the edge it had reached still kept. Behind the connection it would be
    # replaced along with it, and every reconnection of a listener would skip part of the log.
    test "keeps the read edge ahead of what a restart of the dispatcher follows from" do
      ids = child_ids()

      assert Enum.find_index(ids, &(&1 == ReadEdge)) <
               Enum.find_index(ids, &(&1 == notifications()))
    end
  end
end
