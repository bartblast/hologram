defmodule Hologram.DB.Instance.Request do
  @moduledoc false

  # Binds the process of a request to the instance of the test the request is made for, while
  # Hologram.DB.Instance.Store runs. The process then is a process of that test: it has the instance
  # put in it and prints through the instance's relay, so the processes it starts have it too.
  #
  # A request that carries no token (see Hologram.Test.RequestToken) is bound to the instance its
  # process may use at that time, or else to none. It's looked up once, so that the topics of a stream
  # stay those of one instance for as long as it's open.
  #
  # A web server can answer many requests in one process, and what one of them left, like a task under
  # a supervisor of the app, is known by that process alone. So over HTTP/1.x the connection is closed
  # after the response, and no process answers requests of two tests. Over HTTP/2 each request has a
  # process of its own, and the header that closes the connection isn't allowed.
  #
  # A test that calls the app's endpoint itself does so in one process. What a call was bound to is
  # cleared by the next one. Nothing clears it earlier, since the app's own routes run after Hologram's
  # router.
  #
  # A process that is a test's without any of this, as that of a test calling the router itself, is
  # left as it is.

  alias Hologram.DB.Instance
  alias Hologram.DB.Instance.Store
  alias Hologram.Test.RequestToken

  @unsent [:set, :set_chunked, :set_file, :unset]

  @doc """
  Binds the calling process to the instance of the given request, or to none when the request belongs
  to no test, and returns the conn to answer it with. Returns `{:ended, conn}` when the request carries a
  token and no running test has it.

  Works only while a `Hologram.DB.Instance.Store` runs.
  """
  @spec bind(Plug.Conn.t()) :: {:ended | :ok, Plug.Conn.t()}
  def bind(conn) do
    group_leader = unbind()

    case {Instance.lookup(), RequestToken.get(conn)} do
      {{:lease, _instance}, _token} -> {:ok, conn}
      {found, nil} -> bind_unmarked(conn, found, group_leader)
      {_found, token} -> bind_marked(conn, token, group_leader)
    end
  end

  defp bind_marked(conn, token, group_leader) do
    instance = Store.leased(token)

    if instance && not Store.ended?(token) do
      {:ok, put(conn, instance, group_leader)}
    else
      {:ended, close_after_response(conn)}
    end
  end

  # The default instance is the process's by how it was started, and has no relay.
  defp bind_unmarked(conn, {:passing, %Instance{id: nil}}, _group_leader), do: {:ok, conn}

  defp bind_unmarked(conn, {:passing, instance}, group_leader) do
    {:ok, put(conn, instance, group_leader)}
  end

  defp bind_unmarked(conn, :none, group_leader), do: {:ok, put(conn, nil, group_leader)}

  defp bind_unmarked(conn, nil, group_leader) do
    {:ok, put(conn, Store.shared(), group_leader)}
  end

  # Once the app has answered, so that its own header doesn't win. A process that upgrades to a
  # WebSocket answers no further request. A plug before the router may have answered already.
  defp close_after_response(conn) do
    if conn.state in @unsent and
         Plug.Conn.get_http_protocol(conn) in [:"HTTP/1.0", :"HTTP/1.1"] do
      Plug.Conn.register_before_send(conn, fn
        %{status: 101} = conn -> conn
        conn -> Plug.Conn.put_resp_header(conn, "connection", "close")
      end)
    else
      conn
    end
  end

  # A test may have put another group leader in its process for the time of a call, as ExUnit.CaptureIO
  # does, so one that has ended isn't put back.
  defp lasting(group_leader) do
    if node(group_leader) == node() and not Process.alive?(group_leader) do
      Process.whereis(:user)
    else
      group_leader
    end
  end

  defp put(conn, instance, group_leader) do
    Store.put_bound(self(), group_leader, instance)

    if instance do
      Instance.put_current(instance)

      if relay = Store.relay(instance.id), do: Process.group_leader(self(), relay)
    end

    close_after_response(conn)
  end

  defp put_back(group_leader) do
    Process.group_leader(self(), group_leader)

    group_leader
  end

  # Returns the group leader that is put back by the next call. The one the process had is put back only
  # when it has a relay now, so not while the process has another one for a time. That one goes back to
  # the relay itself, so the next call still has the same one to put back.
  defp unbind do
    case Store.bound(self()) do
      nil ->
        Process.group_leader()

      {group_leader, instance} ->
        Store.delete_bound(self())
        Instance.delete_current()

        cond do
          Store.relayed(Process.group_leader()) ->
            put_back(lasting(group_leader))

          instance ->
            lasting(group_leader)

          true ->
            Process.group_leader()
        end
    end
  end
end
