defmodule HologramSyncTests.Consistency.Client do
  @moduledoc false

  # A simulated browser tab: a process holding a sync stream and a store it keeps the way the
  # browser keeps its local database, so the consistency checks can compare what it holds with
  # what its user may read. It mirrors `assets/js/deltas.mjs`, the frame handling of
  # `assets/js/sync_stream.mjs` and the refill, the sweep and the numbers held back of
  # `assets/js/local_database.mjs`, the sending of write batches of `assets/js/batches.mjs`, and
  # nothing else of the browser: it renders nothing and holds no tab group. A reload starts the page
  # again from what the browser writes down after a frame: the rows, and the place with the final
  # limit as it stood after the last frame naming a place. A store with no place is cleared and the
  # page fills from nothing - `Durability.persistFrame` and `Durability.restore`.
  #
  # A client with a user loads its page once, at its first connect, and keeps what the load gave -
  # the session cookie, the CSRF token, the actor key and the replica pair - for every connect and
  # reload after, the way a browser keeps its cookie and `Replica` its pair. Its greetings carry the
  # pair. An anonymous client loads the page at every connect, and never writes.
  #
  # A write seals a batch at once and queues it. The queue goes out one batch at a time, in seq
  # order, and only while the stream is open, each send posted from a process of its own so the
  # stream's frames keep arriving meanwhile. A send that gets no answer is sent again. An answer is
  # kept beside its batch and not applied: the store stays what the frames built, which is what the
  # checks compare with the server. A cut or a reload loses the send in flight: its answer, when it
  # comes, gives the history its time and nothing else, and the next open sends the same batch
  # again - while the lost send can still be running on the server. A deltas frame saying how far the
  # client's batches are applied records what the client then holds in each field such a batch wrote
  # on a row the frame wrote, for the checks to judge.
  #
  # The stream is `Hologram.Test.SyncClient`'s, started from this process so its messages arrive
  # here, and read as they come rather than waited on - a frame changes the store the moment it
  # arrives, the way it does in a browser.

  # Temporary: a client that crashed is a failure to see, not one to restart empty.
  use GenServer, restart: :temporary

  alias Hologram.Entity
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Cursor
  alias Hologram.Sync.Frame
  alias Hologram.Test.SyncClient
  alias HologramSyncTests.Consistency.History
  alias HologramSyncTests.Consistency.Model
  alias HologramSyncTests.Entities.Board
  alias HologramSyncTests.Entities.Card

  @page "HologramSyncTests.ConsistencyPage"

  # What the browser waits before reconnecting a stream that ended (`assets/js/sse.mjs`).
  @reconnect_delay_ms 250

  # How long a send of a write batch waits for its answer - well above any wait behind the commit
  # lock the writers and the batches take.
  @post_timeout_ms 30_000

  # What the client waits before sending again a batch whose send got no answer.
  @resend_delay_ms 250

  # The numbers a save gives a row, which the browser holds back until they're final.
  @numbers ["server_created_seq", "server_updated_seq"]

  @typedoc """
  A put or a patch of one of the model's rows, or a pair added under one, as the client received
  it: the monotonic time read before the connect that carried it started, the time the chunk
  completing its frame arrived, the serial bounding it, the declared fields it carried, the rows
  its sets or its pair named, each `{type, id}`, and whether the client applied it - a patch for a
  row it doesn't hold is passed over, and is a row the server sent all the same.

  The bound is the seq of the frame's cursor, or, for a frame carrying none, of the place the
  client held when it arrived: only a batch's last frame carries one, and the server read the
  batch's rows after every save holding a serial at or below the client's place had ended - a
  client cut off right there comes back from it. Nil when the client held no place either.
  """
  @type received :: %{
          applied?: boolean,
          carried: map,
          cursor_seq: non_neg_integer | nil,
          id: String.t(),
          named: list({module, String.t()}),
          pair?: boolean,
          opened_at: integer,
          received_at: integer,
          type: module
        }

  @typedoc """
  What the client showed once a frame was in, when it held a final limit for a type: the time the
  chunk completing the frame arrived, the limit each type's numbers are final to - the one every
  type has, or the higher one a type's marker gave it in the fill running then - for every type
  holding one, the highest limit an earlier fill's marker gave each type, which the numbers it
  filed are final to, and the numbers each row of every type shows, `{server_created_seq,
  server_updated_seq}` by type and id, nil for one held back.
  """
  @type view :: %{
          at: integer,
          finals: %{module => non_neg_integer},
          proven: %{module => non_neg_integer},
          rows: %{module => %{String.t() => {integer | nil, integer | nil}}}
        }

  @typedoc """
  A field of a row a deltas frame wrote, which the frame names as holding the client's own batches
  that wrote it: the time the chunk completing the frame arrived, the row, the field, every batch the
  client sent at or below the frame's `applied_seq` that wrote the field on the row, `{replica_id,
  seq}`, highest first, and the value the client held in the field once the frame was in.

  A row the frame wrote is one `Deltas.apply` counts as written - a put, a patch of a held row, or
  the row a pair is added under or taken from - and the client still holds once the frame is in.
  """
  @type landing :: %{
          batches: list({String.t(), pos_integer}),
          field: String.t(),
          held: term,
          id: String.t(),
          received_at: integer,
          type: module
        }

  @typedoc """
  A write batch the client sealed: its seq, batch id, the instance id it names, the writes, the
  monotonic times each of its sends started, oldest first, and its answer, nil until one came - the
  status, the body, the number of sends it took and the monotonic time it arrived. A send lost to a
  cut or a reload counts among the sends.
  """
  @type batch :: %{
          answer:
            %{
              answered_at: integer,
              attempts: pos_integer,
              body: map,
              status: :confirmed | :rejected
            }
            | nil,
          batch_id: String.t(),
          instance_id: String.t() | nil,
          sent_at: list(integer),
          seq: pos_integer,
          writes: list(map)
        }

  @doc """
  Starts a client of the given `:user_id` (nil for an anonymous session) against `:base_url`,
  holding nothing and not connected. Each answer a write batch gets that the server gave from its
  record of the batch is put in the `:history` given, if any (see `History.put_answered/3`).
  """
  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc """
  Returns the client's replica id, nil before its page loaded, and every write batch it sealed,
  oldest first.
  """
  @spec batches(pid) :: %{batches: list(batch), replica_id: String.t() | nil}
  def batches(client), do: GenServer.call(client, :batches)

  @doc """
  Returns whether the client's stream has told it, since it last connected, that it holds
  everything.
  """
  @spec complete?(pid) :: boolean
  def complete?(client), do: GenServer.call(client, :complete?)

  @doc """
  Opens the client's stream, coming back from its cursor when it has one. Without one it begins a
  refill first, the way a browser greeting with no place does, so the marker ending the fill sweeps
  whatever the server no longer sends. Does nothing when the stream is already open.

  `:cut_when` is a function given the client's events, newest first, after each frame this
  connection carries: the first time it answers true the client cuts the stream there, passing
  over the rest of the chunk the way a connection dropping would - for a cut at one point of a fill
  or a catch-up. It goes with the connection, so one that never fires doesn't carry over to the
  next, and a connect finding the stream open takes it back.
  """
  @spec connect(pid, keyword) :: :ok
  def connect(client, opts \\ []), do: GenServer.call(client, {:connect, opts}, 30_000)

  @doc """
  Returns the final limit the client holds, or nil when it was told none since it last started
  over.
  """
  @spec final_seq(pid) :: non_neg_integer | nil
  def final_seq(client), do: GenServer.call(client, :final_seq)

  @doc """
  Returns the place the client would come back from, or nil.
  """
  @spec cursor(pid) :: String.t() | nil
  def cursor(client), do: GenServer.call(client, :cursor)

  @doc """
  Closes the client's stream, the way a tab losing its connection does, and keeps it closed until
  `connect/1`. The store, the cursor and the queue of write batches stay, and the answer to a send
  in flight is lost: the next open sends the batch again.
  """
  @spec cut(pid) :: :ok
  def cut(client), do: GenServer.call(client, :cut)

  @doc """
  Returns what the client recorded, oldest first, each with its `:kind`: a `:connect`, a `:closed`
  stream (its `:cause` a cut, a stream end or an error), a `:frame` summary (its `:frame` the SSE
  event kind), and a `:failure` (its `:failure` naming it) - a frame no browser of this build should
  get, an op the browser doesn't know, a refused connection, or a cursor this client can't read.
  """
  @spec events(pid) :: list(map)
  def events(client), do: GenServer.call(client, :events)

  @doc """
  Puts the given place in the client, as one it would come back from - for a test of a client
  holding a place the server can't read, the way a tab of another build can.
  """
  @spec put_cursor(pid, String.t() | nil) :: :ok
  def put_cursor(client, cursor), do: GenServer.call(client, {:put_cursor, cursor})

  @doc """
  Returns the failures among the client's events.
  """
  @spec failures(pid) :: list(map)
  def failures(client) do
    client
    |> events()
    |> Enum.filter(&(&1.kind == :failure))
  end

  @doc """
  Returns every landing of the client's own batches its frames named, oldest first (see
  `t:landing/0`).
  """
  @spec landings(pid) :: list(landing)
  def landings(client), do: GenServer.call(client, :landings)

  @doc """
  Returns every put and patch of the model's rows, and every pair added under one, the client
  received, oldest first.
  """
  @spec records(pid) :: list(received)
  def records(client), do: GenServer.call(client, :records)

  @doc """
  Reloads the client, the way a browser reloading the tab does: the stream closes, the page starts
  again from what the store wrote down - every row, the place and the final limit written with
  it - with no completeness marker yet, and connects from that place. A store with no place is
  cleared, so the page fills from nothing. The queue of write batches stays and a send in flight is
  lost, as with `cut/1`.
  """
  @spec reload(pid) :: :ok
  def reload(client), do: GenServer.call(client, :reload, 30_000)

  @doc """
  Returns whether every write batch the client sealed has its answer.
  """
  @spec settled?(pid) :: boolean
  def settled?(client), do: GenServer.call(client, :settled?)

  @doc """
  Stops the client, closing its stream, waiting at most the given milliseconds.
  """
  @spec stop(pid, timeout) :: :ok
  def stop(client, timeout \\ :infinity), do: GenServer.stop(client, :normal, timeout)

  @doc """
  Returns what the client holds of the model's types, in the shape `Model.expected/2` answers: the
  rows of each type by id, with their declared fields, their sets as sorted ids, and the server's
  verdicts, under `"$verdicts"`, for a row holding any - whether or not the build should send them.
  """
  @spec store(pid) :: %{module => %{String.t() => map}}
  def store(client), do: GenServer.call(client, :store)

  @doc """
  Returns whether the client's stream has told it, since it last connected, that it holds
  everything, and what it holds (see `store/1`) - read in one go, so both describe one moment.
  """
  @spec view(pid) :: {boolean, %{module => %{String.t() => map}}}
  def view(client), do: GenServer.call(client, :view)

  @doc """
  Returns what the client showed after each frame that changed it, oldest first (see `t:view/0`).
  """
  @spec views(pid) :: list(view)
  def views(client), do: GenServer.call(client, :views)

  @doc """
  Writes the given values, the way a browser tab's write does, and returns the seq of the batch it
  sealed. Each spec names a row, `{Board, id, name}` or `{Card, id, title}`, and one the client
  doesn't hold is left out, since a browser writes only rows it holds. Nothing is sealed, and nil
  returned, when no spec is left, or for an anonymous client.

  The batch is sent once those before it are answered and the stream is open.

  `cut: true` cuts the stream right after the write, as `cut/1` does, whether it sealed a batch or
  not: the send it started, if any, is lost, so the batch is cut off between its send and its
  answer.
  """
  @spec write(pid, list({module, String.t(), String.t()}), keyword) :: pos_integer | nil
  def write(client, specs, opts \\ []), do: GenServer.call(client, {:write, specs, opts})

  @doc """
  Returns the client's views with the final limit it holds, read together so that no frame lands
  between them.
  """
  @spec final_views(pid) :: {list(view), non_neg_integer | nil}
  def final_views(client), do: GenServer.call(client, :final_views)

  @impl GenServer
  def init(opts) do
    # So a supervisor stopping it runs terminate/2, which closes the stream: :httpc keeps a stream
    # open after the process that asked for it is gone, and the server would go on serving it.
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       awaiting: MapSet.new(),
       base_url: Keyword.fetch!(opts, :base_url),
       batches: %{},
       buffer: "",
       clock: 0,
       complete?: false,
       cursor: nil,
       cut_when: nil,
       events: [],
       facts: %{},
       final_seq: nil,
       history: Keyword.get(opts, :history),
       landings: [],
       opened_at: nil,
       proven: %{},
       reconnect: nil,
       records: [],
       sending: nil,
       seq: 0,
       session: nil,
       stored_final: nil,
       stream: nil,
       synced_all: false,
       synced_types: MapSet.new(),
       tables: %{},
       type_finals: %{},
       user_id: Keyword.get(opts, :user_id),
       views: [],
       waiting: %{}
     }}
  end

  @impl GenServer
  def handle_call(:batches, _from, state) do
    replica_id = if state.session, do: state.session.boot_data["replicaId"]

    batches =
      state.batches
      |> Map.values()
      |> Enum.sort_by(& &1.seq)
      |> Enum.map(fn batch -> Map.update!(batch, :sent_at, &Enum.reverse/1) end)

    {:reply, %{batches: batches, replica_id: replica_id}, state}
  end

  def handle_call(:complete?, _from, state), do: {:reply, state.complete?, state}

  def handle_call({:connect, opts}, _from, %{stream: nil} = state) do
    {:reply, :ok, open(%{state | cut_when: Keyword.get(opts, :cut_when)})}
  end

  # Already connected: a cut armed for the connection that never fired goes, so it can't cut the
  # stream later, when nothing is left to reconnect it.
  def handle_call({:connect, _opts}, _from, state), do: {:reply, :ok, %{state | cut_when: nil}}

  def handle_call(:cursor, _from, state), do: {:reply, state.cursor, state}

  def handle_call(:final_seq, _from, state), do: {:reply, state.final_seq, state}

  def handle_call(:cut, _from, state), do: {:reply, :ok, cut_stream(state)}

  def handle_call({:put_cursor, cursor}, _from, state),
    do: {:reply, :ok, %{state | cursor: cursor}}

  def handle_call(:events, _from, state), do: {:reply, Enum.reverse(state.events), state}

  def handle_call(:landings, _from, state), do: {:reply, Enum.reverse(state.landings), state}

  def handle_call(:records, _from, state), do: {:reply, Enum.reverse(state.records), state}

  # The page loading again holds no awaiting mark and no completeness marker: the browser keeps
  # neither in the store.
  def handle_call(:reload, _from, state) do
    reloaded =
      state
      |> close(:reload)
      |> lose_send(:reload)
      |> cancel_reconnect()
      |> restore()
      |> Map.merge(%{awaiting: MapSet.new(), synced_all: false, synced_types: MapSet.new()})

    {:reply, :ok, open(%{reloaded | cut_when: nil})}
  end

  def handle_call(:settled?, _from, state), do: {:reply, queue(state) == [], state}

  def handle_call(:store, _from, state), do: {:reply, comparable_store(state), state}

  def handle_call(:view, _from, state) do
    {:reply, {state.complete?, comparable_store(state)}, state}
  end

  def handle_call(:views, _from, state), do: {:reply, Enum.reverse(state.views), state}

  def handle_call(:final_views, _from, state),
    do: {:reply, {Enum.reverse(state.views), state.final_seq}, state}

  def handle_call({:write, specs, opts}, _from, state) do
    {seq, sealed} = seal(state, specs)
    sent = send_batch(sealed)

    {:reply, seq, if(Keyword.get(opts, :cut, false), do: cut_stream(sent), else: sent)}
  end

  @impl GenServer
  # Only the reconnect the client still waits for: a cut or a connect since then took it back, even
  # when its message was already on the way.
  def handle_info({:reconnect, ref}, %{reconnect: ref} = state) do
    {:noreply, open(%{state | reconnect: nil})}
  end

  def handle_info({:reconnect, _ref}, state), do: {:noreply, state}

  def handle_info(
        {:batch_answer, seq, attempt, result, answered_at},
        %{sending: {seq, attempt}} = state
      ) do
    {:noreply, handle_answer(%{state | sending: nil}, seq, attempt, result, answered_at)}
  end

  # A send lost to a cut or a reload: the client never reads its answer, but the history keeps the
  # time it came, as the batch committed before it.
  def handle_info({:batch_answer, seq, _attempt, result, answered_at}, state) do
    case result do
      {:ok, 200, %{"status" => status} = body} when status in ["confirmed", "rejected"] ->
        if claimed?(body), do: put_answered(state, seq, answered_at)

      _no_answer ->
        :ok
    end

    {:noreply, state}
  end

  def handle_info(:send_batch, state), do: {:noreply, send_batch(state)}

  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  def handle_info(
        {:http, {request_id, kind, payload}},
        %{stream: %{request_id: request_id}} = state
      ) do
    {:noreply, handle_stream({kind, payload}, state)}
  end

  def handle_info({:http, {request_id, result}}, %{stream: %{request_id: request_id}} = state) do
    {:noreply, handle_stream(result, state)}
  end

  # A message of a request the client no longer reads - a stream it cut, whose chunks were already
  # on their way. Applying them would write old frames over what came since.
  def handle_info({:http, _message}, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, state) do
    if state.stream, do: SyncClient.close(state.stream)

    :ok
  end

  defp handle_stream({:stream_start, _headers}, state), do: state

  defp handle_stream({:stream, chunk}, state) do
    received_at = System.monotonic_time()
    {frames, rest} = SyncClient.parse_frames(state.buffer <> chunk)

    Enum.reduce_while(frames, %{state | buffer: rest}, fn frame, acc ->
      handled =
        frame
        |> handle_frame(acc, received_at)
        |> keep_view(received_at)

      if cut_now?(handled) do
        {:halt, close(handled, :cut)}
      else
        {:cont, handled}
      end
    end)
  end

  defp handle_stream({:stream_end, _headers}, state), do: ended(state, :stream_end)

  defp handle_stream({:error, reason}, state), do: ended(state, {:error, reason})

  # A response that isn't a stream - the server refusing the connection outright, which it never
  # should a client of this build.
  defp handle_stream({status_line, _headers, body}, state) do
    state
    |> event(:failure, %{failure: "refused", body: body, status: status_line})
    |> ended({:refused, status_line})
  end

  defp cut_now?(%{cut_when: nil}), do: false

  defp cut_now?(state), do: state.cut_when.(state.events)

  defp ended(state, reason) do
    ref = make_ref()
    Process.send_after(self(), {:reconnect, ref}, @reconnect_delay_ms)

    %{close(state, reason) | reconnect: ref}
  end

  defp cancel_reconnect(state), do: %{state | reconnect: nil}

  # A cut while the client waits to reconnect takes that reconnect back, so it's recorded too: the
  # run reads a client's return as the first connect after its cut.
  defp cut_stream(%{stream: nil} = state),
    do: event(lose_send(cancel_reconnect(state), :cut), :closed, %{cause: :cut})

  defp cut_stream(state), do: cancel_reconnect(close(state, :cut))

  defp open(%{stream: nil} = state) do
    opened_at = System.monotonic_time()
    resuming? = state.cursor != nil
    refilling = if resuming?, do: state, else: begin_refill(state)
    session = page_session(state)

    stream =
      SyncClient.connect(
        state.base_url,
        [cursor: state.cursor, page: @page] ++ session_opts(state.user_id, session)
      )

    refilling
    |> Map.merge(%{
      buffer: "",
      complete?: false,
      opened_at: opened_at,
      reconnect: nil,
      session: session,
      stream: stream
    })
    |> event(:connect, %{cursor: state.cursor, request_id: stream.request_id})
    |> send_batch()
  end

  defp open(state), do: state

  defp close(%{stream: nil} = state, _reason), do: state

  defp close(state, reason) do
    SyncClient.close(state.stream)

    closed = %{state | buffer: "", complete?: false, cut_when: nil, stream: nil}

    event(lose_send(closed, reason), :closed, %{cause: reason})
  end

  # A cut or a reload loses the send in flight, which the next open makes again, whether or not the
  # stream had already ended. A stream ending on its own leaves it, as a browser's post outlives its
  # stream. A stalled queue stays stalled.
  defp lose_send(%{sending: {_seq, _attempt}} = state, reason) when reason in [:cut, :reload],
    do: %{state | sending: nil}

  defp lose_send(state, _reason), do: state

  # Loaded at the first connect of a client with a user and kept from then on. An anonymous client
  # keeps none, loading its page at every connect.
  defp page_session(%{user_id: nil}), do: nil

  defp page_session(%{session: nil} = state) do
    SyncClient.load_page(state.base_url, cookie_path(state.user_id))
  end

  defp page_session(state), do: state.session

  defp session_opts(user_id, nil), do: [cookie_path: cookie_path(user_id)]

  # `SyncClient.connect/2` given a session doesn't read the pair from it, so it's passed on here.
  defp session_opts(_user_id, session) do
    [
      replica_id: session.boot_data["replicaId"],
      replica_token: session.boot_data["replicaToken"],
      session: session
    ]
  end

  defp cookie_path(nil), do: "/plain"

  defp cookie_path(user_id), do: "/consistency/#{user_id}"

  # A batch takes the writes of the specs naming rows the client holds, each based on the revision
  # its row holds for the field it sets, and stamped above every revision the client holds and every
  # stamp it gave before - the browser's clock. It names the stream open as it's sealed, or the
  # page's instance when none is.
  defp seal(%{user_id: nil} = state, _specs), do: {nil, state}

  defp seal(state, specs) do
    {writes, clock} =
      Enum.flat_map_reduce(specs, max(state.clock, held_revision(state)), fn {type, id, value},
                                                                             clock ->
        case get_in(state.tables, [wire_type(type), id]) do
          nil -> {[], clock}
          row -> stamped_write(type, row, value, clock)
        end
      end)

    if writes == [] do
      {nil, state}
    else
      seq = state.seq + 1

      batch = %{
        answer: nil,
        batch_id: Entity.generate_id(),
        instance_id: if(state.stream, do: state.stream.instance_id),
        sent_at: [],
        seq: seq,
        writes: writes
      }

      {seq, %{state | batches: Map.put(state.batches, seq, batch), clock: clock, seq: seq}}
    end
  end

  defp stamped_write(type, row, value, clock) do
    field = written_field(type)
    stamp = max(System.os_time(:microsecond), clock + 1)

    base_revisions =
      case get_in(row, ["$revisions", field]) do
        nil -> %{}
        revision -> %{field => revision}
      end

    write = %{
      "base_revisions" => base_revisions,
      "entity_id" => row["id"],
      "entity_type" => wire_type(type),
      "new_data" => %{field => value},
      "op" => "update",
      "stamp" => stamp
    }

    {[write], stamp}
  end

  defp written_field(Board), do: "name"

  defp written_field(Card), do: "title"

  defp held_revision(state) do
    revisions =
      for {_type, rows} <- state.tables,
          {_id, row} <- rows,
          {_name, revision} <- row["$revisions"] || %{},
          is_integer(revision),
          do: revision

    Enum.max(revisions, fn -> 0 end)
  end

  # The batches waiting for an answer, in seq order.
  defp queue(state) do
    state.batches
    |> Map.values()
    |> Enum.filter(&(&1.answer == nil))
    |> Enum.sort_by(& &1.seq)
  end

  # The head of the queue goes out when nothing is in flight and the stream is open. The send runs
  # in a process of its own, not linked, so the client - which stops on any exit it traps - goes on
  # reading its stream meanwhile and gets the answer as a message.
  defp send_batch(%{sending: nil, stream: stream} = state) when stream != nil do
    case queue(state) do
      [] -> state
      [batch | _queue] -> send_head(state, batch)
    end
  end

  defp send_batch(state), do: state

  defp send_head(state, batch) do
    seq = batch.seq
    attempt = length(batch.sent_at) + 1
    client = self()
    base_url = state.base_url
    session = state.session
    sent = Map.take(batch, [:batch_id, :instance_id, :seq, :writes])

    spawn(fn ->
      result = SyncClient.post_write_batch(base_url, session, sent, @post_timeout_ms)
      send(client, {:batch_answer, seq, attempt, result, System.monotonic_time()})
    end)

    sent_batch = %{batch | sent_at: [System.monotonic_time() | batch.sent_at]}

    %{state | batches: Map.put(state.batches, seq, sent_batch), sending: {seq, attempt}}
  end

  # A confirmation or a refusal settles the batch and the next one goes. A send that got no answer
  # is sent again, a moment later, as the browser keeps a batch whose send failed. Any other answer
  # is one no browser of this build should get, and the batch stays where it is, unsent.
  defp handle_answer(state, seq, attempt, {:ok, 200, %{"status" => status} = body}, answered_at)
       when status in ["confirmed", "rejected"] do
    answer = %{
      answered_at: answered_at,
      attempts: attempt,
      body: body,
      status: answer_status(status)
    }

    if claimed?(body), do: put_answered(state, seq, answered_at)

    send_batch(%{state | batches: Map.update!(state.batches, seq, &%{&1 | answer: answer})})
  end

  defp handle_answer(state, _seq, _attempt, {:error, _reason}, _answered_at) do
    Process.send_after(self(), :send_batch, @resend_delay_ms)

    state
  end

  defp handle_answer(state, seq, attempt, result, _answered_at) do
    event(%{state | sending: :stalled}, :failure, %{
      attempt: attempt,
      failure: "write batch answer",
      result: result,
      seq: seq
    })
  end

  # Spelled out, as no loaded module may have the answer's atom yet.
  defp answer_status("confirmed"), do: :confirmed
  defp answer_status("rejected"), do: :rejected

  # A refusal for the clock or the build comes before the batch is claimed, so it can come before
  # another send of the batch commits, while every other answer comes after the batch's commit or
  # has none: it's read from the batch's record, or decided in the transaction holding the claim.
  defp claimed?(%{"status" => "confirmed"}), do: true

  defp claimed?(%{"rejection_reason" => reason}) do
    reason not in [
      Serializer.serialize!(:invalid_stamp),
      Serializer.serialize!(:unknown_data_model)
    ]
  end

  defp put_answered(%{history: nil}, _seq, _answered_at), do: :ok

  defp put_answered(state, seq, answered_at) do
    History.put_answered(state.history, {state.session.boot_data["replicaId"], seq}, answered_at)
  end

  defp handle_frame(%{"event" => "sync_deltas", "data" => data}, state, received_at) do
    frame = Jason.decode!(data, objects: :ordered_objects)
    cursor = field(frame, "cursor")
    bound = cursor || state.cursor

    applied =
      frame
      |> field("deltas")
      |> pairs()
      |> Enum.reduce(state, fn {op, by_type}, acc ->
        by_type
        |> pairs()
        |> Enum.reduce(acc, fn {type, items}, type_acc ->
          apply_group(type_acc, op, type, plain(items), {bound, received_at})
        end)
      end)

    final_seq = field(frame, "final_seq")

    landed = land(applied, frame, received_at)

    # The frame's rows are in first, so a number the frame itself makes final waits for it a moment
    # - as `SyncStream.receiveFrame` raises the limit after `Deltas.apply`.
    landed
    |> raise_final(final_seq)
    |> keep_cursor(cursor)
    |> event(:frame, %{
      cursor: cursor,
      final_seq: final_seq,
      frame: "sync_deltas",
      ops: ops_summary(frame)
    })
  end

  defp handle_frame(%{"event" => "synced", "data" => data}, state, _received_at) do
    frame = Jason.decode!(data)

    # Ahead of the sweep, which goes by the rows rather than their numbers. A type's marker makes
    # the fill's limit only that type's - `SyncStream.receiveFrame`.
    raised =
      if frame["scope"] == "types",
        do: raise_type_final(state, frame["types"], frame["final_seq"]),
        else: raise_final(state, frame["final_seq"])

    marked =
      case frame["scope"] do
        "all" -> %{mark_all_synced(prove_type_finals(raised)) | complete?: true, type_finals: %{}}
        "types" -> mark_types_synced(raised, frame["types"])
        _unknown_scope -> raised
      end

    marked
    |> keep_cursor(frame["cursor"])
    |> event(:frame, %{
      cursor: frame["cursor"],
      final_seq: frame["final_seq"],
      frame: "synced",
      scope: frame["scope"]
    })
  end

  defp handle_frame(%{"event" => "sync_resync", "data" => data}, state, _received_at) do
    %{"reason" => reason} = Jason.decode!(data)

    # A refill keeps the final limit, unless the log the numbers came from is gone, the place
    # naming it can't be read or a rebuild says the limit and the numbers can be wrong.
    refilled =
      cond do
        reason == "identity" -> reset(state)
        reason in ["retention", "cursor", "rebuild"] -> forget_final(begin_refill(state))
        true -> begin_refill(state)
      end

    # The held verdicts can come from rules the server no longer enforces, or be what a rebuild
    # repairs - `SyncStream.receiveFrame`.
    judged =
      if reason in ["policy_digest", "cursor", "rebuild"],
        do: forget_verdicts(refilled),
        else: refilled

    # The store goes with the place, so nothing written down names a final limit until a frame
    # names a place again - `SyncStream.listen`.
    event(%{judged | complete?: false, cursor: nil, stored_final: nil}, :frame, %{
      frame: "sync_resync",
      reason: reason
    })
  end

  # The model and the rules this client greets with are the server's own, so neither of these may
  # ever come.
  defp handle_frame(%{"event" => kind, "data" => data}, state, _received_at)
       when kind in ["sync_reload", "sync_rules"] do
    event(state, :failure, %{data: data, failure: kind})
  end

  defp handle_frame(_frame, state, _received_at), do: state

  # The frame's `applied_seq` says the rows it carries hold every batch of this client's up to that
  # seq, so each field such a batch wrote on a row the frame wrote is recorded with the value the
  # client holds there now - `Batches.land`. Counted from the frame rather than while applying it: a
  # row the client still holds once the frame is in was written by a put, a patch or a pair, while a
  # patch of a row it didn't hold left it unheld, and a drop leaves the row unheld too.
  defp land(state, frame, received_at) do
    applied_seq = field(frame, "applied_seq")

    if is_integer(applied_seq) and state.session != nil do
      covered =
        state.batches
        |> Map.values()
        |> Enum.filter(&(&1.sent_at != [] and &1.seq <= applied_seq))
        |> Enum.sort_by(& &1.seq, :desc)

      landings =
        for {type, id} <- written_rows(frame),
            row = get_in(state.tables, [type, id]),
            {field, batches} <- landed_fields(covered, type, id),
            do: landing(state, type, id, field, batches, row, received_at)

      %{state | landings: Enum.reverse(landings, state.landings)}
    else
      state
    end
  end

  defp written_rows(frame) do
    frame
    |> field("deltas")
    |> pairs()
    |> Enum.flat_map(fn {op, by_type} ->
      for {type, items} <- pairs(by_type),
          item <- plain(items),
          op in ["patch_entity", "put_entity", "put_relationship", "unsync_relationship"],
          do: {type, item["id"]}
    end)
    |> Enum.uniq()
  end

  # Each field the given batches wrote on the row, with the seqs of the batches that wrote it, in
  # the batches' order.
  defp landed_fields(batches, type, id) do
    written =
      for batch <- batches,
          %{"entity_id" => ^id, "entity_type" => ^type, "new_data" => data} <- batch.writes,
          field <- Map.keys(data),
          do: {field, batch.seq}

    written
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
  end

  defp landing(state, type, id, field, seqs, row, received_at) do
    replica_id = state.session.boot_data["replicaId"]

    %{
      batches: Enum.map(seqs, &{replica_id, &1}),
      field: field,
      held: row[field],
      id: id,
      received_at: received_at,
      type: model_type(type)
    }
  end

  # An op the browser doesn't know throws there, so it's a failure here.
  defp apply_group(state, op, type, _items, _origin)
       when op not in ~w(keep_hashed patch_entity put_entity put_relationship unsync_entity
                         unsync_hashed unsync_relationship) do
    event(state, :failure, %{failure: "unknown op", op: op, type: type})
  end

  defp apply_group(state, op, type, items, origin) when op in ["keep_hashed", "unsync_hashed"] do
    Enum.reduce(items, state, fn %{"digests" => digests, "salt" => salt}, acc ->
      named = MapSet.new(digests)

      dropped =
        for id <- held_or_named_ids(acc, type),
            MapSet.member?(named, Frame.drop_digest(salt, id)) == (op == "unsync_hashed"),
            do: id

      drop_rows(acc, type, dropped, origin)
    end)
  end

  defp apply_group(state, op, type, items, origin) do
    Enum.reduce(items, state, &apply_one(&2, op, type, &1, origin))
  end

  # A pair names a row the user may read too, so it's recorded beside the rows - under the row it's
  # filed under, carrying no fields.
  defp apply_one(state, "put_relationship", type, item, origin) do
    pair = %{"id" => item["id"], item["relationship"] => [item["target_id"]]}

    state
    |> update_fact({type, item["relationship"]}, item["id"], &MapSet.put(&1, item["target_id"]))
    |> record(type, pair, origin, true, true)
  end

  defp apply_one(state, "unsync_relationship", type, item, _origin) do
    update_fact(
      state,
      {type, item["relationship"]},
      item["id"],
      &MapSet.delete(&1, item["target_id"])
    )
  end

  # A row leaving takes the pairs naming it too - `Deltas.apply`.
  defp apply_one(state, "unsync_entity", type, id, _origin) do
    state
    |> delete_row(type, id)
    |> delete_facts_naming(type, [id])
  end

  # The numbers a patch carries are held back as a put's are, against the row as it's held.

  # A patch merges into the row the client holds, and is passed over for one it doesn't: it
  # names a row the client was told about, so an unheld one is a row it was already told to let go.
  # Recorded either way, since the server sent the row's values.
  #
  # A patch carries the revisions of the columns it names and nothing else, so they're written over
  # the held ones rather than taking their place - `Deltas.#patchRow`.
  defp apply_one(state, "patch_entity", type, changes, origin) do
    case get_in(state.tables, [type, changes["id"]]) do
      nil ->
        record(state, type, changes, origin, false)

      held ->
        {filed, held_back} = hold_numbers(state, type, changes)

        revisions = Map.merge(held["$revisions"] || %{}, changes["$revisions"] || %{})

        merged =
          held
          |> Map.merge(filed)
          |> Map.put("$revisions", revisions)

        held_back
        |> file_row(type, merged)
        |> record(type, changes, origin, true)
    end
  end

  defp apply_one(state, "put_entity", type, row, origin) do
    {filed, held_back} = hold_numbers(state, type, row)

    held_back
    |> file_row(type, filed)
    |> Map.update!(:awaiting, &MapSet.delete(&1, {type, row["id"]}))
    |> record(type, row, origin, true)
  end

  # A row's sets go to the facts, replacing what was filed under it, and the rest of it to its
  # type's table - what `Deltas.#fileRow` does.
  defp file_row(state, type, row) do
    set_names = set_names(model_type(type))
    {sets, attributes} = Map.split(row, set_names)

    filed = put_in(state, [Access.key(:tables), Access.key(type, %{}), row["id"]], attributes)

    Enum.reduce(sets, filed, fn {name, ids}, acc ->
      update_fact(acc, {type, name}, row["id"], fn _filed -> MapSet.new(ids) end)
    end)
  end

  # A row dropped by hash also takes every pair filed under a held row naming it, since the server,
  # not knowing the client held it, tells nothing of those pairs. An id the client holds no row of,
  # which a stream cut inside a batch or a catch-up can leave in a set, loses only those pairs -
  # `Deltas.#dropRows`.
  defp drop_rows(state, _type, [], _origin), do: state

  defp drop_rows(state, type, ids, _origin) do
    held =
      state
      |> held_ids(type)
      |> MapSet.new()

    dropped =
      ids
      |> Enum.filter(&MapSet.member?(held, &1))
      |> Enum.reduce(state, &delete_row(&2, type, &1))

    delete_facts_naming(dropped, type, ids)
  end

  # `LocalDatabase.deleteFactsNaming`.
  defp delete_facts_naming(state, type, ids) do
    named = MapSet.new(ids)

    for {holder_type, name} <- facts_naming(type), reduce: state do
      acc ->
        acc
        |> held_ids(holder_type)
        |> Enum.reduce(acc, fn holder_id, holder_acc ->
          update_fact(holder_acc, {holder_type, name}, holder_id, &MapSet.difference(&1, named))
        end)
    end
  end

  defp delete_row(state, type, id) do
    facts =
      Map.new(state.facts, fn
        {{^type, _name} = key, by_source} -> {key, Map.delete(by_source, id)}
        other -> other
      end)

    # The row's awaiting mark stays, as the browser's carried mark does: a sweep takes it, and the
    # pairs an edge filed under the id since, along with it. The numbers it waited for go.
    %{
      state
      | facts: facts,
        tables: Map.update(state.tables, type, %{}, &Map.delete(&1, id)),
        waiting: Map.delete(state.waiting, {type, id})
    }
  end

  # The given row or patch as the store files it, with every number above the final limit held
  # back: the row keeps the number it already holds in its place, or nil, and the number waits
  # beside it. A number at or below the limit is filed as it came, leaving one waiting for the
  # same field to wait - `LocalDatabase.holdNumbers`.
  defp hold_numbers(state, type, item) do
    held = get_in(state.tables, [type, item["id"]]) || %{}

    Enum.reduce(@numbers, {item, state}, fn name, {filed, acc} ->
      with {:ok, number} <- Map.fetch(item, name),
           false <- final?(acc, type, number) do
        waiting =
          Map.update(
            acc.waiting,
            {type, item["id"]},
            %{name => number},
            &Map.put(&1, name, number)
          )

        {Map.put(filed, name, Map.get(held, name)), %{acc | waiting: waiting}}
      else
        _final_or_absent -> {filed, acc}
      end
    end)
  end

  # At or below the limit every type has, or the one the type's marker gave it in the fill running
  # now - `LocalDatabase.#isFinal`.
  defp final?(_state, _type, nil), do: true

  defp final?(state, type, number) do
    Enum.any?([state.final_seq, Map.get(state.type_finals, type)], &(&1 != nil and number <= &1))
  end

  # Moves the limit up to the given one and files every waiting number it now reaches into a held
  # row, over a lower one or none. A limit at or below the one held moves nothing: another node
  # can be behind this one - `LocalDatabase.raiseFinal`.
  defp raise_final(state, nil), do: state

  defp raise_final(%{final_seq: held} = state, final_seq) when held != nil and final_seq <= held,
    do: state

  defp raise_final(state, final_seq), do: file_final(%{state | final_seq: final_seq})

  # Moves the limit of each given type up to the given one, for the rest of the fill, and files
  # every waiting number of theirs it now reaches - `LocalDatabase.raiseTypeFinal`.
  defp raise_type_final(state, _types, nil), do: state

  defp raise_type_final(state, types, final_seq) do
    type_finals =
      types
      |> Enum.reject(&final?(state, &1, final_seq))
      |> Enum.reduce(state.type_finals, &Map.put(&2, &1, final_seq))

    file_final(%{state | type_finals: type_finals})
  end

  # A waiting number of a row the client no longer holds stays, as the browser's does, until a
  # delete or a start over takes it - `LocalDatabase.#fileFinal`.
  defp file_final(state) do
    Enum.reduce(state.waiting, state, fn {{type, id} = key, numbers}, acc ->
      case get_in(acc.tables, [type, id]) do
        nil ->
          acc

        held ->
          file_reached(acc, key, held, numbers)
      end
    end)
  end

  defp file_reached(state, {type, id} = key, held, numbers) do
    {reached, waiting} = Map.split_with(numbers, fn {_name, n} -> final?(state, type, n) end)

    waiting_left =
      if waiting == %{},
        do: Map.delete(state.waiting, key),
        else: Map.put(state.waiting, key, waiting)

    row = Enum.reduce(reached, held, &file_number/2)

    %{state | tables: put_in(state.tables, [type, id], row), waiting: waiting_left}
  end

  # A waiting number doesn't take the place of a higher one the row got since, in a frame whose
  # number was final already.
  defp file_number({name, number}, row) do
    current = Map.get(row, name)

    if current == nil or number > current, do: Map.put(row, name, number), else: row
  end

  # The log the numbers came from is gone or the numbers can be wrong, so the limit, the numbers
  # waiting for it and the numbers the rows hold go - `LocalDatabase.forgetFinal`.
  defp forget_final(state) do
    tables =
      Map.new(state.tables, fn {type, rows} ->
        {type, Map.new(rows, fn {id, row} -> {id, unnumbered(row)} end)}
      end)

    %{state | final_seq: nil, proven: %{}, tables: tables, type_finals: %{}, waiting: %{}}
  end

  defp unnumbered(row) do
    Enum.reduce(@numbers, row, fn name, acc ->
      if Map.has_key?(acc, name), do: Map.put(acc, name, nil), else: acc
    end)
  end

  # `LocalDatabase.forgetVerdicts`.
  defp forget_verdicts(state) do
    tables =
      Map.new(state.tables, fn {type, rows} ->
        {type, Map.new(rows, fn {id, row} -> {id, Map.delete(row, "$verdicts")} end)}
      end)

    %{state | tables: tables}
  end

  # Every held row goes back to awaiting the server's word, and the completeness marks go, so the
  # marker ending the fill sweeps whatever it never delivered - `LocalDatabase.beginRefill`. The
  # type limits go too, but not the numbers they filed.
  defp begin_refill(state) do
    held = for {type, rows} <- state.tables, id <- Map.keys(rows), do: {type, id}

    %{
      prove_type_finals(state)
      | awaiting: MapSet.union(state.awaiting, MapSet.new(held)),
        synced_all: false,
        synced_types: MapSet.new(),
        type_finals: %{}
    }
  end

  # The type limits about to go stay as the proof the numbers they filed were final when filed.
  defp prove_type_finals(state) do
    %{state | proven: Map.merge(state.proven, state.type_finals, fn _type, a, b -> max(a, b) end)}
  end

  # Swept only the first time after a refill - `LocalDatabase.markAllSynced`.
  defp mark_all_synced(%{synced_all: true} = state), do: state

  defp mark_all_synced(state) do
    state.awaiting
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.reduce(sweep(%{state | synced_all: true}, fn _type -> true end), fn {type, ids},
                                                                                acc ->
      delete_facts_naming(acc, type, ids)
    end)
  end

  # Each type marked for the first time sweeps its awaiting rows, and the pairs naming them, unless
  # everything already came - `LocalDatabase.markTypesSynced`.
  defp mark_types_synced(state, types) do
    marked =
      types
      |> MapSet.new()
      |> MapSet.difference(state.synced_types)

    synced = %{state | synced_types: MapSet.union(state.synced_types, marked)}

    if state.synced_all do
      synced
    else
      swept = Enum.filter(synced.awaiting, fn {type, _id} -> MapSet.member?(marked, type) end)

      swept
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.reduce(sweep(synced, &MapSet.member?(marked, &1)), fn {type, ids}, acc ->
        delete_facts_naming(acc, type, ids)
      end)
    end
  end

  defp sweep(state, picks?) do
    state.awaiting
    |> Enum.filter(fn {type, _id} -> picks?.(type) end)
    |> Enum.reduce(state, fn {type, id} = key, acc ->
      acc
      |> delete_row(type, id)
      |> Map.update!(:awaiting, &MapSet.delete(&1, key))
    end)
  end

  defp reset(state) do
    %{
      state
      | awaiting: MapSet.new(),
        facts: %{},
        final_seq: nil,
        proven: %{},
        synced_all: false,
        synced_types: MapSet.new(),
        stored_final: nil,
        tables: %{},
        type_finals: %{},
        waiting: %{}
    }
  end

  # A store with no place is refused and cleared, so the page fills from nothing. One with a place
  # gives the page its rows under the limit written with that place, which a frame naming no place
  # can have raised since: a number the page filed above it waits beside its row again, as
  # `LocalDatabase.restore` moves a stored one back - `Durability.restore`.
  defp restore(%{cursor: nil} = state), do: event(reset(state), :reload, %{from: :nothing})

  defp restore(state) do
    # The page starts again, and has been told of no type's marker yet. A number a type's marker
    # filed above the stored limit waits again, so no proof of it is left to keep.
    started = %{state | final_seq: state.stored_final, proven: %{}, type_finals: %{}}

    restored =
      Enum.reduce(state.tables, started, fn {type, rows}, acc ->
        Enum.reduce(rows, acc, fn {id, row}, row_acc -> unfile(row_acc, type, id, row) end)
      end)

    event(restored, :reload, %{from: :store, final_seq: restored.final_seq})
  end

  # A number already waiting for the same field is the newer one, so it stays.
  defp unfile(state, type, id, row) do
    above = for name <- @numbers, not final?(state, type, Map.get(row, name)), do: name

    if above == [] do
      state
    else
      numbers = Map.take(row, above)
      waiting = Map.update(state.waiting, {type, id}, numbers, &Map.merge(numbers, &1))
      filed = Map.merge(row, Map.new(above, &{&1, nil}))

      %{state | tables: put_in(state.tables, [type, id], filed), waiting: waiting}
    end
  end

  # Kept only when the client holds a limit for some type or shows a number anyway, and only when it
  # differs from the last one kept: the checks judge each by the rows readable when its frame
  # arrived. The proof is how far an earlier fill's type markers filed numbers, which no shown
  # number at or below is above.
  defp keep_view(state, received_at) do
    view = %{
      at: received_at,
      finals: finals(state),
      proven: proven(state),
      rows: shown_numbers(state)
    }

    case state.views do
      [last | _views]
      when last.finals == view.finals and last.proven == view.proven and last.rows == view.rows ->
        state

      _changed ->
        if view.finals == %{} and not shows_number?(view),
          do: state,
          else: %{state | views: [view | state.views]}
    end
  end

  defp shows_number?(view) do
    Enum.any?(view.rows, fn {_type, rows} ->
      Enum.any?(rows, fn {_id, numbers} -> numbers != {nil, nil} end)
    end)
  end

  defp finals(state) do
    for module <- Model.types(),
        point = type_final(state, wire_type(module)),
        into: %{},
        do: {module, point}
  end

  defp proven(state) do
    for module <- Model.types(),
        point = Map.get(state.proven, wire_type(module)),
        into: %{},
        do: {module, point}
  end

  defp type_final(state, type) do
    case Enum.reject([state.final_seq, Map.get(state.type_finals, type)], &is_nil/1) do
      [] -> nil
      points -> Enum.max(points)
    end
  end

  defp shown_numbers(state) do
    Map.new(Model.types(), fn module ->
      rows =
        state.tables
        |> Map.get(wire_type(module), %{})
        |> Map.new(fn {id, row} ->
          {id, {Map.get(row, "server_created_seq"), Map.get(row, "server_updated_seq")}}
        end)

      {module, rows}
    end)
  end

  # Kept as the browser keeps it, and checked the way the server reads one back: one its decoding
  # can't read fails the run, whether a deltas frame or a marker carried it.
  defp keep_cursor(state, nil), do: state

  # The limit goes down with the place, as it stands once the frame is in: the browser writes both
  # only for a frame naming a place - `Durability.persistFrame`.
  defp keep_cursor(state, cursor) do
    kept = %{state | cursor: cursor, stored_final: state.final_seq}

    case cursor_seq(cursor) do
      {:ok, _seq} -> kept
      :error -> event(kept, :failure, %{cursor: cursor, failure: "unreadable cursor"})
    end
  end

  # A pair's record is marked, so check 2 judges it as a pair rather than as a row's values.
  defp record(state, type, data, {cursor, received_at}, applied?, pair? \\ false) do
    case model_type(type) do
      nil ->
        state

      module ->
        record = %{
          applied?: applied?,
          carried: Map.take(data, Model.fields(module)),
          cursor_seq: bound_seq(cursor),
          id: data["id"],
          named: named(module, data),
          opened_at: state.opened_at,
          pair?: pair?,
          received_at: received_at,
          type: module
        }

        %{state | records: [record | state.records]}
    end
  end

  # The rows the sets the data carries name - only the sets it carries, so a patch naming none names
  # nothing.
  defp named(module, data) do
    for {name, target} <- Model.sets(module),
        ids = Map.get(data, name),
        is_list(ids),
        id <- ids,
        do: {target, id}
  end

  # A bound check 2 can't read is a failure where the cursor was kept, so the record goes without
  # one and is still checked against the other two bounds.
  defp bound_seq(cursor) do
    case cursor_seq(cursor) do
      {:ok, seq} -> seq
      :error -> nil
    end
  end

  # The seq of the place a cursor names - opaque to a browser, read here because check 2 bounds what
  # a frame may carry by it, and read the way the server reads one back, so a change to the format
  # shows up as a failure where the cursor is kept rather than quietly switching the bound off.
  defp cursor_seq(nil), do: {:ok, nil}

  defp cursor_seq(cursor) do
    case Cursor.decode(cursor) do
      {:ok, {seq, _tx, _at}, _sync_tokens_digest, _policy_digest, _types_digest, _rebuild_seq} ->
        {:ok, seq}

      :error ->
        :error
    end
  end

  defp comparable_store(state) do
    Map.new(Model.types(), fn module ->
      type = wire_type(module)

      rows =
        state.tables
        |> Map.get(type, %{})
        |> Map.new(fn {id, attributes} -> {id, comparable_row(state, module, id, attributes)} end)

      {module, rows}
    end)
  end

  defp comparable_row(state, module, id, attributes) do
    type = wire_type(module)

    sets =
      module
      |> Model.sets()
      |> Map.new(fn {name, _target} -> {name, filed_ids(state, type, name, id)} end)

    attributes
    |> Map.take(["$verdicts" | Model.fields(module)])
    |> Map.merge(sets)
  end

  defp event(state, kind, details) do
    entry = Map.merge(details, %{at: System.monotonic_time(), kind: kind})

    %{state | events: [entry | state.events]}
  end

  # The facts a dropped row of the given type can be named by: a to-many of that type, and an
  # inverse of a to-many from it - a card's tags for a tag, a tag's cards for a card.
  defp facts_naming(type) do
    for module <- Model.types(),
        {name, target} <- Model.sets(module),
        wire_type(target) == type,
        do: {wire_type(module), name}
  end

  defp field(%Jason.OrderedObject{values: values}, name) do
    case List.keyfind(values, name, 0) do
      {^name, value} -> value
      nil -> nil
    end
  end

  defp filed_ids(state, type, name, id) do
    state.facts
    |> Map.get({type, name}, %{})
    |> Map.get(id, MapSet.new())
    |> Enum.sort()
  end

  defp held_ids(state, type) do
    state.tables
    |> Map.get(type, %{})
    |> Map.keys()
  end

  # The rows of the type the client holds and the ids the sets of its held rows name -
  # `LocalDatabase.heldOrNamedIds`.
  defp held_or_named_ids(state, type) do
    named =
      for {holder_type, name} <- facts_naming(type),
          holder_id <- held_ids(state, holder_type),
          id <- filed_ids(state, holder_type, name, holder_id),
          do: id

    Enum.uniq(held_ids(state, type) ++ named)
  end

  defp model_type(type) do
    Enum.find(Model.types(), &(wire_type(&1) == type))
  end

  defp ops_summary(frame) do
    for {op, by_type} <- pairs(field(frame, "deltas")),
        {type, items} <- pairs(by_type),
        do: {op, type, length(items)}
  end

  defp pairs(nil), do: []

  defp pairs(%Jason.OrderedObject{values: values}), do: values

  # An item as a map, its nested objects too - only a frame's groups keep their order.
  defp plain(%Jason.OrderedObject{values: values}),
    do: Map.new(values, fn {key, value} -> {key, plain(value)} end)

  defp plain(values) when is_list(values), do: Enum.map(values, &plain/1)

  defp plain(value), do: value

  defp set_names(nil), do: []

  defp set_names(module) do
    module
    |> Model.sets()
    |> Map.keys()
  end

  defp update_fact(state, key, source_id, fun) do
    update_in(
      state,
      [Access.key(:facts), Access.key(key, %{}), Access.key(source_id, MapSet.new())],
      fun
    )
  end

  defp wire_type(module) do
    module
    |> Module.split()
    |> Enum.join(".")
  end
end
