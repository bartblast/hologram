defmodule Hologram.Auth.Context do
  @moduledoc false

  # The session the current process is working for. Framework wrappers set it around the work they
  # run, and Hologram.Test.as_user/1,2 is the sanctioned test-only door.
  #
  # With a session, a process is doing a request's work, for the session's user or, with a nil user
  # id, for a signed-out visitor, whom the rules judge as an anonymous session. With no session, it
  # is server code outside Hologram's request handling, like a seed, a Mix task, a console, a worker
  # or an app's own plug or controller, and that is the trusted tier - unless a session's process
  # started it, as the paragraph after next says.
  #
  # The guarantee is about where identity comes from, not about what server code is able to
  # call: the actor always traces to an authenticated session, and nothing a client sends -
  # params, mutation args, envelopes - ever becomes it. Server code is trusted by
  # construction and can read and write past every policy by claiming trust, so
  # neither setter is a boundary against it. Shipping no act-as-user API keeps impersonation
  # off the app-facing surface, which is a surface decision, not an enforced one.
  #
  # The session is process-local and is not inherited, since a child can't tell which of the users
  # its starter serves in turn it was started for. So a process started for a session's work is
  # neither that user nor the trusted tier: session?/0 refuses it, until it carries the session
  # with capture/1 or its call claims trust. started_by_request?/0 says what can be told and what
  # can't: work handed to a process that was already running, like a call into a GenServer, still
  # has the server's authority. Framework code continuing a session's work in another process
  # re-establishes identity with with_actor/2.

  alias Hologram.Auth
  alias Hologram.Auth.SpawnMark
  alias Hologram.Server

  # Holds {:session, user_id}, so a signed-out visitor's nil user id is told from no session, or
  # :server inside without_session/1, which is no session by explicit choice.
  @actor_key {__MODULE__, :actor_user_id}

  # Set while a template or a derived function is being evaluated, so what it reads holds its
  # server-only attributes as placeholders, as what the template is handed does. SpawnMark holds the
  # same for the processes started meanwhile.
  @rendering_key {__MODULE__, :rendering}

  # The search's answer, kept since how a process was started can't change, while what the search
  # can read about its ancestors does as they end or go on to serve a session.
  @started_by_request_key {__MODULE__, :started_by_request}

  # How long another node gets to say whether one of its processes is doing a request's work. The
  # search runs inside a data call's first check, so a node that doesn't answer mustn't hang it.
  @remote_answer_timeout 5_000

  @doc """
  Returns the user id of the actor set for the calling process, or nil for a logged-out visitor's
  session and when the process has no session. session?/0 tells those two apart.
  """
  @spec actor_user_id() :: Server.identity_id() | nil
  def actor_user_id do
    case Process.get(@actor_key) do
      {:session, user_id} -> user_id
      _no_session -> nil
    end
  end

  @doc """
  Returns the actor's id as the data layer stores a user - the 22 base62 characters a user entity's
  id is - or nil when no actor is set and when the actor's id is one no user entity can have, like an
  app's own serial id. Such an actor is still set, so its work is judged rather than trusted, but
  the data layer reads it as a session with no user: nothing records it as anyone.
  """
  @spec actor_entity_id() :: String.t() | nil
  def actor_entity_id do
    Auth.canonical_id(actor_user_id())
  end

  @doc false
  # Refuses a value no user is identified by, as with_actor/2 does. A nil user id is a signed-out
  # visitor's session.
  @spec put_actor(Server.identity_id() | nil) :: :ok
  def put_actor(user_id) do
    enter_state({:session, Server.validate_user_id!(user_id)})

    :ok
  end

  @doc false
  # Returns true when the calling process carries a session, signed in or not. Unlike session?/0 it
  # never raises, and it searches nothing and asks no node, so a process started for a session's work
  # that carries none is simply not in one.
  @spec in_session?() :: boolean
  def in_session? do
    match?({:session, _user_id}, Process.get(@actor_key))
  end

  @doc """
  Returns true when the calling process is working for a session, logged in or not, or false when
  it is server code outside Hologram's request handling. Raises Hologram.MisuseError in a process
  started for a session's work that carries no session, which is neither (see
  started_by_request?/0).
  """
  @spec session?() :: boolean
  def session? do
    case Process.get(@actor_key) do
      {:session, _user_id} ->
        true

      :server ->
        false

      nil ->
        refuse_request_work!()
        false
    end
  end

  @doc """
  Returns the id of the user the calling process is working for, like actor_user_id/0, but raises
  Hologram.MisuseError in a process started for a session's work that carries no session, where
  nil would read as a logged-out visitor.
  """
  @spec user_id() :: Server.identity_id() | nil
  def user_id do
    session?()

    actor_user_id()
  end

  @doc """
  Returns true when the calling process, outside any session or without_session/1 of its own, was
  started for a session's work: by a process working for a session, or by a supervisor on behalf of
  a process that has served one, was itself started for one or has ended.

  A task a supervisor started carries only its caller's pid, and the caller may have moved on to
  other work, so a caller that has served a session counts even if it wasn't serving one then. A
  Task started by a process that has since ended is judged from the callers and the parent it
  copied from its starter at its start, so a Task.start/1 in a supervised task that has ended is
  found. A plain spawn, a GenServer or an Agent started in such a task isn't, nor a Task.start/1 in
  a stream worker of one, and Hologram.Auth.as_current_user/1 covers those. Work handed to a process
  that was already running or that a supervisor started with no record of who asked for it isn't
  found either, nor are a stream's workers when its enumeration began outside the session. A process
  with the :sensitive flag, set before or during the session, passes on no mark, so what it spawns
  isn't found either, while a task it hands to a supervisor is still judged by its record.

  Each node keeps its marks to itself, so a starter or caller on another node is asked through that
  node, which judges it as a supervised task's caller is judged: a plain spawn from another node
  counts when its parent has served a session, is in one or has ended. A node that doesn't answer
  within 5 seconds, or can't answer, counts it too. A process started by a plain spawn from another
  node that has since ended isn't found: a command that calls
  :erpc.call(node_b, MyApp.Reports, :build_in_background, [id]), where the helper calls Task.start/1
  and returns, leaves a task the search can't trace back. Hologram.Auth.as_current_user/1 covers it.

  without_session/1 clears the mark for what the process spawns inside it, except in a render, where
  what it spawns stays marked so that it's rendering too. But a supervisor's task has no mark to
  clear: a task whose caller has served a session or has ended counts, even one
  handed over inside the block, and so does what such a task spawns inside the block. Both can
  claim trust. That includes the run of a job with actor_kind :server whose worker has ended, until
  the next worker kills it, and a Task such a run started, when both the run and the worker have
  ended. No worker kills that Task, since the next one kills only the runs themselves.
  """
  @spec started_by_request?() :: boolean
  def started_by_request? do
    cond do
      Process.get(@actor_key) != nil ->
        false

      SpawnMark.marked?() ->
        true

      true ->
        kept_search_answer()
    end
  end

  @doc false
  # Answers, for another node's search, whether the given process on this node is doing a request's
  # work: it has served a session, is in one now or has ended, as a supervised task's caller is
  # judged, or its own ancestry says so.
  @spec request_work?(pid) :: boolean
  def request_work?(pid) do
    SpawnMark.served_or_ended?(pid) or supervised_for_request?([pid], [])
  end

  @doc """
  Runs the given function with the given user id set as the calling process' actor and returns its result.
  A nil user id runs it as a logged-out visitor's session.
  The actor set before the call is restored afterwards, raised exceptions included, so nested calls compose.
  Raises Hologram.MisuseError for a value no user is identified by, before the function runs and with the
  actor left as it was - so no work runs as a user id like false, which the checks testing for an actor
  would read as none.
  """
  @spec with_actor(Server.identity_id() | nil, (-> any)) :: any
  def with_actor(user_id, fun) do
    Server.validate_user_id!(user_id)

    run_in_state({:session, user_id}, fun)
  end

  @doc """
  Returns a function that runs the given one in the calling process' current state, whichever
  process calls it and whatever the calling process has moved on to by then. Captured while
  rendering, it also runs as rendering, and otherwise the process that calls it keeps its own
  rendering state, so a template can't read past it through a function captured elsewhere. Backs
  Hologram.Auth.as_current_user/1. Takes a function of arity 0 or 1 and keeps its arity.
  """
  @spec capture((-> result)) :: (-> result) when result: any
  @spec capture((arg -> result)) :: (arg -> result) when arg: any, result: any
  def capture(fun) when is_function(fun, 0) do
    state = captured_state()
    captured_in_render? = rendering?()

    fn -> run_captured(state, captured_in_render?, fun) end
  end

  def capture(fun) when is_function(fun, 1) do
    state = captured_state()
    captured_in_render? = rendering?()

    fn arg -> run_captured(state, captured_in_render?, fn -> fun.(arg) end) end
  end

  def capture(other) do
    raise Hologram.MisuseError,
      message:
        "as_current_user takes a function of no arguments or of one, got: #{inspect(other)}"
  end

  @doc """
  Runs the given function as rendering and returns its result. The renderer runs templates and
  derived functions through it: a row one reads itself would otherwise reach the HTML with
  server-only values the browser never gets. A process the function starts in a session is rendering
  for its whole life. The rendering state set before the call is restored afterwards, raised
  exceptions included, so nested calls compose. Neither with_actor/2 nor without_session/1 changes
  it, and a process started inside either in a render is rendering too.
  """
  @spec in_render((-> result)) :: result when result: any
  def in_render(fun) do
    outer_spawn_flag = SpawnMark.rendering?()
    outer = Process.put(@rendering_key, true)
    SpawnMark.put_rendering(true)

    try do
      fun.()
    after
      if outer do
        Process.put(@rendering_key, outer)
      else
        Process.delete(@rendering_key)
      end

      SpawnMark.put_rendering(outer_spawn_flag)
    end
  end

  @doc """
  Returns true when the calling process is rendering, which is evaluating a template or a derived
  function, running a function captured by a process that was, or having been started by one that
  was, in a session. A task a supervisor starts inherits nothing, so it isn't found unless it runs
  a captured function, and neither is work handed to a process that was already running.
  """
  @spec rendering?() :: boolean
  def rendering? do
    Process.get(@rendering_key, false) or SpawnMark.rendering?()
  end

  @doc """
  Runs the given function with no session, as server code outside Hologram's request handling, and
  returns its result. The session set before the call is restored afterwards, raised exceptions
  included.
  """
  @spec without_session((-> any)) :: any
  def without_session(fun) do
    run_in_state(:server, fun)
  end

  # Work with no session to carry isn't handed the server's authority by wrapping it.
  defp captured_state do
    case Process.get(@actor_key) do
      {:session, _user_id} = session ->
        session

      :server ->
        :server

      nil ->
        refuse_request_work!()
        :server
    end
  end

  # The mark goes first: when it can't be set, the process is left as it was.
  defp enter_state({:session, _user_id} = session) do
    SpawnMark.put(true)
    Process.put(@actor_key, session)
  end

  # In a render the mark is set rather than cleared, since it's what passes the rendering flag on:
  # without it, a process started here would be plain server code and read real values.
  defp enter_state(:server) do
    SpawnMark.put(rendering?())
    Process.put(@actor_key, :server)
  end

  # A node with no Hologram code serves no Hologram session. Any other failure to get a plain false,
  # like a node that can't be reached or doesn't answer in time, counts as request work.
  defp answered_by_its_node?(pid) do
    pid_node = node(pid)

    :erpc.call(pid_node, __MODULE__, :request_work?, [pid], @remote_answer_timeout) != false
  catch
    :error, {:exception, :undef, [{__MODULE__, :request_work?, [^pid], _location} | _stack]} ->
      false

    _kind, _reason ->
      true
  end

  # A caller that spawned this process itself, directly or through plain spawns like the monitor
  # of Task.async_stream/3, passed on its mark at the spawn, and the walk goes on to its own
  # callers. So a plain Task from a process no request started isn't refused for having outlived
  # it. Only a real hand-off, through a process started with proc_lib like a supervisor, is judged,
  # and by the direct caller alone: one further up says nothing about a live caller that was
  # started by a process that has since ended. An app can set $callers to anything, so a head that
  # isn't a pid is no record.
  defp handed_over_by([caller | _callers], parent) when is_pid(caller) do
    if not spawned_by?(parent, caller, []), do: caller
  end

  defp handed_over_by(_no_caller, _parent), do: nil

  defp kept_search_answer do
    case Process.get(@started_by_request_key) do
      nil ->
        answer = supervised_for_request?([self()], [])
        Process.put(@started_by_request_key, answer)

        answer

      answer ->
        answer
    end
  end

  defp put_state(nil), do: Process.delete(@actor_key)

  defp put_state(state), do: Process.put(@actor_key, state)

  # Rendering comes first, so a server state entered inside it keeps the mark.
  defp run_captured(state, true, fun) do
    in_render(fn -> run_in_state(state, fun) end)
  end

  defp run_captured(state, false, fun), do: run_in_state(state, fun)

  # The mark is put back unchecked: a tracer that ended during the function mustn't replace its
  # result or its exception, and the next session this process enters refuses to start.
  defp run_in_state(state, fun) do
    previous_state = Process.get(@actor_key)
    previous_mark = SpawnMark.marked?()
    enter_state(state)

    try do
      fun.()
    after
      put_state(previous_state)
      SpawnMark.restore(previous_mark)
    end
  end

  defp refuse_request_work! do
    if started_by_request?() do
      raise Hologram.MisuseError,
        message:
          "this process was started for a request's work, so it has no user and isn't trusted server code. To run as the request's user, wrap the function it runs in Hologram.Auth.as_current_user/1, called in the request's process. To run as the server, with no user, claim trust, like query |> trust() |> DB.read(). A task from a Task.Supervisor also lands here when its caller has served a request, has run a wrapped function or has ended, and so do a Task such a task started and a process started from another node whose process there has served a request, has ended or couldn't be asked."
    end

    :ok
  end

  defp spawned_by?(caller, caller, _seen), do: true

  defp spawned_by?(pid, caller, seen) when is_pid(pid) and node(pid) == node() do
    with false <- pid in seen,
         [{:parent, parent}, {_ancestors_item, :undefined}] <-
           Process.info(pid, [:parent, {:dictionary, :"$ancestors"}]) do
      spawned_by?(parent, caller, [pid | seen])
    else
      _not_a_plain_spawn -> false
    end
  end

  defp spawned_by?(_pid, _caller, _seen), do: false

  # Goes up through the ancestors, an ended one judged from what its Task child copied of it. It
  # never reads whether one is in a session or in without_session/1: that says what the ancestor is
  # doing now rather than when it started this process, and the answer is kept, so a moment inside
  # without_session/1 could clear request work for good.
  #
  # One list of visited processes serves the whole search, since a process can be reached both as a
  # caller and as a parent, and walking it once per path takes exponential time on nested
  # supervisors. A caller is judged before that check, since being reached as a parent says nothing
  # about what it was doing as a caller.
  #
  # A process on another node is in another trace session, so its node is asked, once per process
  # the walk reaches.
  defp supervised_for_request?([], _seen), do: false

  defp supervised_for_request?([entry | entries], seen) do
    pid = walk_pid(entry)

    cond do
      pid in seen ->
        supervised_for_request?(entries, seen)

      node(pid) != node() ->
        answered_by_its_node?(pid) or supervised_for_request?(entries, [pid | seen])

      true ->
        local_supervised_for_request?(entry, entries, seen)
    end
  end

  defp local_supervised_for_request?(entry, entries, seen) do
    pid = walk_pid(entry)

    case Process.info(pid, [:parent, {:dictionary, :"$callers"}, {:dictionary, :"$ancestors"}]) do
      [{:parent, parent}, {_callers_item, callers}, {_ancestors_item, ancestors}] ->
        caller = handed_over_by(callers, parent)
        judged_for_request?(caller, parent, callers, ancestors, entries, [pid | seen])

      nil ->
        ended_supervised_for_request?(entry, entries, seen)
    end
  end

  # A process that has ended is judged from what its Task child copied of it at the spawn, exactly
  # as it would be judged alive, except as below. With nothing copied it yields nothing, and it
  # isn't marked as seen, so the same process reached later through a child that copied it is still
  # judged.
  #
  # A process with no ancestors was a plain spawn, and so was a parent that is the last of its
  # child's ancestors, like the monitor of Task.async_stream/3. A plain spawn passes on its
  # starter's mark, and once it has ended nothing tells whether the caller is that starter, so the
  # caller isn't taken for a hand-off. The callers are only walked, since one may itself be a
  # supervised task, which has no mark to pass on. One on another node is still judged there, like
  # any the walk reaches. Any other parent that has ended or can't be found keeps the stricter side:
  # the caller is judged as a hand-off.
  defp ended_supervised_for_request?({pid, callers, ancestors}, entries, seen) do
    parent = inherited_parent(ancestors)
    caller = handed_over_by(callers, parent)
    next_seen = [pid | seen]

    # Checked after the line that reads the caller, so a plain spawn that ends in between isn't
    # taken for a hand-off.
    if ended_plain_spawn?(ancestors) do
      # The caller may have ended as well, while one further up is still there to be searched.
      next_entries = caller_pids(callers) ++ entries

      walked_for_request?(nil, parent, callers, ancestors, next_entries, next_seen)
    else
      judged_for_request?(caller, parent, callers, ancestors, entries, next_seen)
    end
  end

  defp ended_supervised_for_request?(_pid, entries, seen) do
    supervised_for_request?(entries, seen)
  end

  # An app can set $callers to anything, so what isn't a pid or a proper list is left out.
  defp caller_pids([pid | callers]) when is_pid(pid), do: [pid | caller_pids(callers)]

  defp caller_pids([_not_a_pid | callers]), do: caller_pids(callers)

  defp caller_pids(_no_callers), do: []

  defp ended_plain_spawn?([]), do: true

  defp ended_plain_spawn?([parent]) when is_pid(parent) and node(parent) == node() do
    not Process.alive?(parent)
  end

  defp ended_plain_spawn?(_ancestors), do: false

  # proc_lib records a registered starter by its name, as a GenServer or an Agent started by one
  # holds it.
  defp inherited_parent([parent | _ancestors]) when is_pid(parent), do: parent

  defp inherited_parent([name | _ancestors]) when is_atom(name), do: Process.whereis(name)

  defp inherited_parent(_no_ancestors), do: nil

  defp judged_for_request?(caller, parent, callers, ancestors, entries, seen) do
    (caller != nil and node(caller) == node() and SpawnMark.served_or_ended?(caller)) or
      walked_for_request?(caller, parent, callers, ancestors, entries, seen)
  end

  # A Task puts its starter first in both the callers and the ancestors it copies from the starter,
  # so the rest of each are the starter's own, kept for when the starter has ended.
  defp parent_entry(parent, [parent | callers], [parent | ancestors])
       when is_pid(parent) and node(parent) == node() and is_list(callers) and is_list(ancestors) do
    {parent, callers, ancestors}
  end

  defp parent_entry(parent, _callers, _ancestors) when is_pid(parent), do: parent

  defp parent_entry(_no_parent, _callers, _ancestors), do: nil

  defp walk_pid({pid, _callers, _ancestors}), do: pid

  defp walk_pid(pid), do: pid

  defp walked_for_request?(caller, parent, callers, ancestors, entries, seen) do
    next_entries =
      Enum.reject([caller, parent_entry(parent, callers, ancestors)], &is_nil/1)

    supervised_for_request?(next_entries ++ entries, seen)
  end
end
