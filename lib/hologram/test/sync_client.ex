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
  alias Hologram.Runtime.Serializer
  alias Hologram.Sync.Frame

  @post_timeout_ms 5_000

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
  for a client the server is to take as current.
  """
  @spec connect(String.t(), keyword) :: t
  def connect(base_url, opts) do
    {:ok, _apps} = Application.ensure_all_started(:inets)

    {cookie, csrf_token} = load_page(base_url, Keyword.get(opts, :cookie_path, "/"))

    instance_id = "sync-client-#{System.unique_integer([:positive])}"
    handshake_id = redeem_handshake(base_url, cookie, instance_id)

    params =
      URI.encode_query(
        greeting_params(opts) ++ [handshake_id: handshake_id, instance_id: instance_id]
      )

    stream_url = ~c"#{base_url}/hologram/sse?#{params}"

    # :httpc queues a request on a connection still busy with another one, where it would wait for
    # the stream to end. It queues none on a connection that is to close.
    headers = [{~c"connection", ~c"close"}, {~c"cookie", ~c"#{cookie}"}]

    {:ok, request_id} =
      :httpc.request(:get, {stream_url, headers}, [], sync: false, stream: :self)

    %__MODULE__{
      base_url: base_url,
      cookie: cookie,
      csrf_token: csrf_token,
      instance_id: instance_id,
      request_id: request_id
    }
  end

  @doc """
  Returns the sync greeting the given options spell, as query parameters.

  The `:data_model_digest` and `:protocol_version` default to this build's own, so a client built
  here claims what is true of it. A `:cursor` travels only when given, the same as the browser's
  first visit, and so does a `:policy_digest` - a client naming no rules is served as one holding
  the current ones - and `:synced_types` and `:lazy_types`, joined by commas as the browser joins
  them.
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
      [{~c"cookie", ~c"#{client.cookie}"}, {~c"x-csrf-token", ~c"#{client.csrf_token}"}],
      ~c"application/json",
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
      number: client.request_number,
      ops: [["subscribe", key, label(module), to_string(field), spelled_args]],
      replaces: [],
      token: client.session_token
    }
  end

  defp csrf_token(html) do
    case Regex.run(~r'<script[^>]* id="hologram-boot-data"[^>]*>(.*?)</script>'s, html) do
      [_element, boot_data_json] ->
        boot_data_json
        |> Jason.decode!()
        |> Map.fetch!("csrfToken")

      nil ->
        nil
    end
  end

  # The session's token is in its first frame, which a test waiting for another kind passes over.
  defp keep_session_token(client, %{"event" => "sync_session", "data" => data}) do
    %{client | session_token: Jason.decode!(data)["token"]}
  end

  defp keep_session_token(client, _frame), do: client

  # The session's cookie and the CSRF token, nil when the path is no Hologram page.
  defp load_page(base_url, path) do
    {:ok, {{_version, 200, _reason}, headers, html}} =
      :httpc.request(:get, {~c"#{base_url}#{path}", []}, [], body_format: :binary)

    cookies =
      for {~c"set-cookie", value} <- headers do
        value
        |> List.to_string()
        |> String.split(";")
        |> hd()
      end

    {Enum.join(cookies, "; "), csrf_token(html)}
  end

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

  defp redeem_handshake(base_url, cookie, instance_id) do
    instance_id_hex = Base.encode16(instance_id, case: :lower)

    body =
      Jason.encode!([
        2,
        %{
          "t" => "m",
          "d" => [
            ["ainstance_id", "b0#{instance_id_hex}"],
            ["areceipts", %{"t" => "l", "d" => []}]
          ]
        }
      ])

    request = {
      ~c"#{base_url}/hologram/sse/handshake",
      [{~c"cookie", ~c"#{cookie}"}],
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
