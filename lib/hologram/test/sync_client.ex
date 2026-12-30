defmodule Hologram.Test.SyncClient do
  @moduledoc false

  # A sync client that is not a browser, for tests that assert on the wire itself. A browser's
  # EventSource drops every event its page registered no listener for, so it can only show what
  # the client already understands - this connects the way the browser does (session cookie,
  # handshake redemption, SSE GET with the sync greeting) and hands frames over raw.
  #
  # Consumed by the feature, cluster and sync test apps, like FeatureHelpers beside it. Built on
  # :httpc so it adds no dependency to any of them.

  alias Hologram.DB.Codec
  alias Hologram.Migration.History
  alias Hologram.Realtime.InstanceToken
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Frame

  # Every request asks for its connection to close after it. :httpc queues a request on a kept-alive
  # connection still busy with another one, where it would wait for that one to end - a stream, or
  # another tab's write batch held behind a lock - and queues none on a connection that is to
  # close. With none of this module's connections kept alive, none of them is there to queue on.
  @close_connection {~c"connection", ~c"close"}

  @post_timeout_ms 5_000

  @type session :: %{boot_data: map | nil, cookie: String.t(), csrf_token: String.t() | nil}

  defstruct base_url: nil,
            buffer: "",
            cookie: "",
            csrf_token: nil,
            frames: [],
            instance_id: nil,
            request_id: nil,
            request_number: 1,
            session_token: nil

  @type t :: %__MODULE__{
          base_url: String.t() | nil,
          buffer: String.t(),
          cookie: String.t(),
          csrf_token: String.t() | nil,
          frames: list(map),
          instance_id: String.t() | nil,
          request_id: reference | nil,
          request_number: pos_integer,
          session_token: String.t() | nil
        }

  @doc """
  Returns the next frame of the given SSE event kind, with the client to keep reading from.

  Frames of other kinds arriving first are passed over and dropped, but for the token a
  `sync_session` one names, which the client keeps (see `subscribe/5`). Raises when the stream ends,
  or when nothing of the kind arrives within `timeout_ms` - a test waiting on a frame that never
  comes should say so rather than time the suite out.
  """
  @spec await_frame(t, String.t(), non_neg_integer) :: {map, t}
  def await_frame(client, event_name, timeout_ms \\ 5_000) do
    case next_frame(client, event_name, timeout_ms) do
      {:ok, frame, client} -> {frame, client}
      {:timeout, _client} -> raise "no #{inspect(event_name)} frame arrived within the timeout"
    end
  end

  @doc """
  Closes the client's stream.

  Worth doing rather than leaving to the test's exit: the server holds a session open for as long
  as the connection is, and it would go on being told the next test's writes.
  """
  @spec close(t) :: :ok
  def close(client) do
    :httpc.cancel_request(client.request_id)
  end

  @doc """
  Opens a syncing SSE connection to the given base URL and returns the client to read frames
  from.

  What the browser does, done directly: GET `:cookie_path` for the session cookie, and the CSRF
  token when it is a Hologram page, POST the handshake, then GET the SSE stream carrying the sync
  greeting. The greeting's `:data_model_digest` and `:protocol_version` default to this build's
  own - a test speaking as a stale client overrides them - and `:page` names the page the client
  claims to be on. `:cursor` is the place a returning client hands back, absent for a first visit,
  and `:policy_digest` the rules a bundle was built with, absent for a client the server is to
  take as current. `:synced_types` are the entity types the bundle names, as a list of modules or
  labels, absent for a bundle naming none, and `:lazy_types` those of them it syncs lazily, absent
  for a client the server is to take as current. `:replica_id` and `:replica_token` are the
  replica pair a tab holds, absent for one holding none.

  A `:session` from `load_page/2` is used instead of loading `:cookie_path`, the way a tab that
  reconnects keeps the page it already loaded.
  """
  @spec connect(String.t(), keyword) :: t
  def connect(base_url, opts) do
    %{cookie: cookie, csrf_token: csrf_token} =
      Keyword.get_lazy(opts, :session, fn ->
        load_page(base_url, Keyword.get(opts, :cookie_path, "/"))
      end)

    instance_id = "sync-client-#{System.unique_integer([:positive])}"
    handshake_id = redeem_handshake(base_url, cookie, instance_id)

    query =
      URI.encode_query(
        greeting_params(opts) ++ [handshake_id: handshake_id, instance_id: instance_id]
      )

    %{open_stream(base_url, cookie, query) | csrf_token: csrf_token}
  end

  @doc """
  Returns the sync greeting the given options spell, as query parameters.

  The `:data_model_digest` and `:protocol_version` default to this build's own, so a client built
  here claims what is true of it. A `:cursor` travels only when given, the same as the browser's
  first visit, and so does a `:policy_digest` - a client naming no rules is served as one holding
  the current ones - and `:synced_types` and `:lazy_types`, joined by commas as the browser joins
  them. The replica pair travels only when given, as a tab holding none sends none.
  """
  @spec greeting_params(keyword) :: keyword
  def greeting_params(opts) do
    base = [
      data_model_digest: Keyword.get(opts, :data_model_digest, History.client_digest()),
      page: Keyword.fetch!(opts, :page),
      protocol_version: Keyword.get(opts, :protocol_version, Frame.protocol_version())
    ]

    base
    |> put_given(opts, :policy_digest)
    |> put_given(opts, :cursor)
    |> put_given(opts, :replica_id)
    |> put_given(opts, :replica_token)
    |> put_types(:synced_types, Keyword.get(opts, :synced_types))
    |> put_types(:lazy_types, Keyword.get(opts, :lazy_types))
  end

  defp put_given(params, opts, key) do
    case Keyword.get(opts, key) do
      nil -> params
      value -> [{key, value} | params]
    end
  end

  # Spelled and joined as the browser spells and joins them (see `assets/js/sync_stream.mjs`), so a
  # test may name the types by their modules.
  defp put_types(params, _key, nil), do: params

  defp put_types(params, key, types) do
    labels = Enum.map(types, &label/1)

    [{key, Enum.join(labels, ",")} | params]
  end

  defp label(type) when is_atom(type), do: Codec.encode_enum_value(type)

  defp label(label) when is_binary(label), do: label

  @doc """
  Loads the page at the given path and returns the session it gave: its cookie, and its boot data
  and CSRF token, both nil when the path is no Hologram page.

  What a tab holds from its page load on: `connect/2` takes it as `:session` to reconnect without
  loading the page again, and `post_write_batch/4` sends batches with it.
  """
  @spec load_page(String.t(), String.t()) :: session
  def load_page(base_url, path) do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    {:ok, {{_version, 200, _reason}, headers, html}} =
      :httpc.request(:get, {~c"#{base_url}#{path}", [@close_connection]}, [],
        body_format: :binary
      )

    cookies =
      for {~c"set-cookie", value} <- headers do
        value
        |> List.to_string()
        |> String.split(";")
        |> hd()
      end

    boot_data = boot_data(html)

    %{
      boot_data: boot_data,
      cookie: Enum.join(cookies, "; "),
      csrf_token: boot_data && Map.fetch!(boot_data, "csrfToken")
    }
  end

  @doc """
  Returns the next frame of the given SSE event kind, or says that none arrived in time.

  What `await_frame/3` is built on, for the tests that want counting rather than waiting: nothing
  arriving is an answer here rather than a failure, which is how a test says a SECOND frame never
  came.
  """
  @spec next_frame(t, String.t(), non_neg_integer) :: {:ok, map, t} | {:timeout, t}
  def next_frame(client, event_name, timeout_ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    take_frame(client, event_name, deadline)
  end

  @doc """
  Opens an SSE connection with the given cookie and query string, sent as they are, and returns the
  client to read frames from.

  What `connect/2` ends with, for the tests that hold a query a browser sent. The query names a
  handshake (see `redeem_handshake/3`) and its instance. The client has no CSRF token, so it can't
  `subscribe/5`.
  """
  @spec open_stream(String.t(), String.t(), String.t()) :: t
  def open_stream(base_url, cookie, query) do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    stream_url = ~c"#{base_url}/hologram/sse?#{query}"
    headers = [@close_connection, {~c"cookie", ~c"#{cookie}"}]

    {:ok, request_id} =
      :httpc.request(:get, {stream_url, headers}, [], sync: false, stream: :self)

    %__MODULE__{
      base_url: base_url,
      cookie: cookie,
      instance_id: URI.decode_query(query)["instance_id"],
      request_id: request_id
    }
  end

  @doc """
  Returns the complete SSE frames the given buffer holds and the partial remainder.

  A frame is the lines up to a blank one, each spelled `name: value` - what arrives over the
  wire in chunks split anywhere, which is why the remainder is kept rather than dropped: the
  next chunk completes it.
  """
  @spec parse_frames(String.t()) :: {list(map), String.t()}
  def parse_frames(buffer) do
    parts = String.split(buffer, "\n\n")
    {complete, [rest]} = Enum.split(parts, -1)

    frames =
      complete
      |> Enum.map(&parse_frame/1)
      |> Enum.reject(&(&1 == %{}))

    {frames, rest}
  end

  @doc """
  Posts the given write batch to `/hologram/write` with the given page session, as a tab does, and
  returns the answer's status with its body, decoded when it is JSON.

  The batch is spelled by `write_batch_body/2`. A transport error, or no answer within `timeout_ms`,
  is `{:error, reason}`, which a tab takes as a batch to send again. The request is synchronous and
  receives nothing in the caller's mailbox, so a process holding other messages may run it.
  """
  @spec post_write_batch(String.t(), session, map, non_neg_integer) ::
          {:ok, pos_integer, any} | {:error, any}
  def post_write_batch(base_url, session, batch, timeout_ms) do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    body =
      session
      |> write_batch_body(batch)
      |> Jason.encode!()

    request = {
      ~c"#{base_url}/hologram/write",
      [
        @close_connection,
        {~c"cookie", ~c"#{session.cookie}"},
        {~c"x-csrf-token", ~c"#{session.csrf_token}"}
      ],
      # The browser sends the batch with no content type, so the host's Plug.Parsers leaves the body
      # for the write route to read (see Hologram.WriteBatch.Body). :httpc always sends one, so it's
      # one no parser takes: a JSON one would have the host's JSON parser read the body first.
      ~c"application/octet-stream",
      body
    }

    case :httpc.request(:post, request, [timeout: timeout_ms], body_format: :binary) do
      {:ok, {{_version, status, _reason}, _headers, response_body}} ->
        {:ok, status, decode_body(response_body)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Posts the handshake of the given instance with the given cookie, and a token issued here for the
  instance, and returns the id of the handshake, which a stream request names.
  """
  @spec redeem_handshake(String.t(), String.t(), String.t()) :: String.t()
  def redeem_handshake(base_url, cookie, instance_id) do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    instance_token = InstanceToken.issue(instance_id)

    body =
      Jason.encode!([
        2,
        %{
          "t" => "m",
          "d" => [
            ["ainstance_id", serialize_string(instance_id)],
            ["areceipts", %{"t" => "l", "d" => []}],
            [serialize_string("instance_token"), serialize_string(instance_token)]
          ]
        }
      ])

    request = {
      ~c"#{base_url}/hologram/sse/handshake",
      [@close_connection, {~c"cookie", ~c"#{cookie}"}],
      ~c"application/json",
      body
    }

    {:ok, {{_version, 200, _reason}, _headers, response_body}} =
      :httpc.request(:post, request, [], [])

    response_body
    |> List.to_string()
    |> Jason.decode!()
    |> Map.fetch!("handshakeId")
  end

  @doc """
  Asks the client's sync session to answer the lazy query with the given key, as the browser does,
  and returns the client to read the answer from: the rows as `sync_deltas` frames, then a
  `sync_query` one.

  The query is named the way the browser names it (see `subscribe_body/5`). A client that has not
  read its session's token yet reads up to it first. Raises when the client was connected with a
  `:cookie_path` that is no Hologram page, which gives it no CSRF token, and when the server refuses
  the request.
  """
  @spec subscribe(t, String.t(), module | String.t(), atom | String.t(), list(any)) :: t
  def subscribe(%{csrf_token: nil}, _key, _module, _field, _args) do
    raise "the client has no CSRF token, since its :cookie_path is no Hologram page"
  end

  def subscribe(%{session_token: nil} = client, key, module, field, args) do
    {_frame, client} = await_frame(client, "sync_session")

    subscribe(client, key, module, field, args)
  end

  def subscribe(client, key, module, field, args) do
    body =
      client
      |> subscribe_body(key, module, field, args)
      |> Jason.encode!()

    request = {
      ~c"#{client.base_url}/hologram/sync",
      [
        @close_connection,
        {~c"cookie", ~c"#{client.cookie}"},
        {~c"x-csrf-token", ~c"#{client.csrf_token}"}
      ],
      # As for a write batch: the browser sends no content type, and this one is one no parser takes.
      ~c"application/octet-stream",
      body
    }

    {:ok, {{_version, 204, _reason}, _headers, _body}} =
      :httpc.request(:post, request, [timeout: @post_timeout_ms], [])

    %{client | request_number: client.request_number + 1}
  end

  @doc """
  Returns the body of the client's next request to its sync session, asking it to answer the lazy
  query with the given key (see `Hologram.Sync.Carry.spell_query/1`).

  The query is named by the component or page module and the derived field that ran it, with the
  values of the field's arguments. A module is spelled as the browser spells it, so a test may give
  it as it is or by its label.
  """
  @spec subscribe_body(t, String.t(), module | String.t(), atom | String.t(), list(any)) :: map
  def subscribe_body(client, key, module, field, args) do
    spelled_args =
      args
      |> Serializer.serialize!()
      |> Jason.decode!()

    %{
      instance_id: client.instance_id,
      instance_token: InstanceToken.issue(client.instance_id),
      number: client.request_number,
      ops: [["subscribe", key, label(module), to_string(field), spelled_args]],
      replaces: [],
      token: client.session_token
    }
  end

  @doc """
  Returns the body of a request posting the given write batch with the given page session, spelled
  as a tab spells it.

  The batch names its `:batch_id`, `:seq` and `:writes`, the writes spelled as on the wire. Its
  `:instance_id` names the stream the tab has open (a client's `instance_id`), the page's own when
  not given, and its `:data_model_digest` is this build's own when not given. The actor key and the
  replica pair are the page's. Raises for a session whose path is no Hologram page, which holds none
  of them.
  """
  @spec write_batch_body(session, map) :: map
  def write_batch_body(%{boot_data: nil}, _batch) do
    raise "the session has no boot data, since its page is no Hologram page"
  end

  def write_batch_body(%{boot_data: boot_data}, batch) do
    {instance_id, instance_token} =
      case Map.get(batch, :instance_id) do
        nil -> {boot_data["instanceId"], boot_data["instanceToken"]}
        instance_id -> {instance_id, InstanceToken.issue(instance_id)}
      end

    %{
      "actor_key" => boot_data["actorKey"],
      "batch_id" => Map.fetch!(batch, :batch_id),
      "data_model_digest" => Map.get_lazy(batch, :data_model_digest, &History.client_digest/0),
      "instance_id" => instance_id,
      "instance_token" => instance_token,
      "replica_id" => boot_data["replicaId"],
      "replica_token" => boot_data["replicaToken"],
      "seq" => Map.fetch!(batch, :seq),
      "writes" => Map.fetch!(batch, :writes)
    }
  end

  defp boot_data(html) do
    case Regex.run(~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s, html) do
      [_element, boot_data_json] -> Jason.decode!(boot_data_json)
      nil -> nil
    end
  end

  defp decode_body(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _reason} -> body
    end
  end

  # The session's token is in its first frame, which a test waiting for another kind passes over.
  defp keep_session_token(client, %{"event" => "sync_session", "data" => data}) do
    %{client | session_token: Jason.decode!(data)["token"]}
  end

  defp keep_session_token(client, _frame), do: client

  defp parse_frame(frame) do
    frame
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      case String.split(line, ": ", parts: 2) do
        [name, value] -> [{name, value}]
        _not_a_field -> []
      end
    end)
    |> Map.new()
  end

  # A string in Hologram's term format.
  defp serialize_string(string), do: "b0" <> Base.encode16(string, case: :lower)

  defp take_frame(%{frames: [frame | rest]} = client, event_name, deadline) do
    next_client = keep_session_token(%{client | frames: rest}, frame)

    if frame["event"] == event_name do
      {:ok, frame, next_client}
    else
      take_frame(next_client, event_name, deadline)
    end
  end

  defp take_frame(%{frames: []} = client, event_name, deadline) do
    timeout = deadline - System.monotonic_time(:millisecond)

    if timeout <= 0 do
      {:timeout, client}
    else
      wait_for_frame(client, event_name, deadline, timeout)
    end
  end

  defp wait_for_frame(client, event_name, deadline, timeout) do
    request_id = client.request_id

    receive do
      {:http, {^request_id, :stream_start, _headers}} ->
        take_frame(client, event_name, deadline)

      {:http, {^request_id, :stream, chunk}} ->
        {frames, rest} = parse_frames(client.buffer <> chunk)

        take_frame(%{client | buffer: rest, frames: frames}, event_name, deadline)

      {:http, {^request_id, :stream_end, _headers}} ->
        raise "the stream ended before a #{inspect(event_name)} frame arrived"
    after
      timeout -> {:timeout, client}
    end
  end
end
