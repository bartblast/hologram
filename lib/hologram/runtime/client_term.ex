defmodule Hologram.Runtime.ClientTerm do
  @moduledoc false

  # What a term from a browser may hold once it reaches server code. Anything the browser sends can
  # be forged, so a value that would give it authority on the server is dropped or refused here.
  #
  # Clauses match on the :__struct__ key rather than the struct pattern, since a forged struct can
  # miss keys.

  require Hologram.NativeRecord

  alias Hologram.Entity.Metadata
  alias Hologram.NativeRecord

  # Structs that stand for a file, a device, a process or a database connection of the server and hold
  # no data of their own. Named by their atoms, since an app can lack the deps some of them come from.
  @server_resource_structs [
    DBConnection.PrepareStream,
    DBConnection.Stream,
    Ecto.Adapters.SQL.Stream,
    File.Stream,
    GenEvent.Stream,
    IO.Stream,
    Postgrex.Stream
  ]

  @doc """
  Raises `Hologram.MisuseError` for a function capture a browser sent.
  """
  @spec refuse_capture!() :: no_return
  def refuse_capture! do
    # Which function runs on the server is for the server's code to pick.
    raise Hologram.MisuseError,
      message:
        "a function can't be sent to the server - send an atom instead and choose the function for it in the command"
  end

  @doc """
  Returns the given map or struct, built from what a browser sent, fit for server code.

  An entity's metadata loses its claim and its stamp, so the rules judge the write it carries,
  whatever it claims. The rest of it, like recorded changes, is kept. A `%Hologram.File{}`, a
  `%Hologram.Query{}` or a `%Hologram.Template.TrustedHTML{}` raises `Hologram.MisuseError`, and so
  does a stream over something the server holds, like a `%File.Stream{}`. Anything else is returned
  as is.
  """
  @spec sanitize(map) :: map
  def sanitize(map)

  # Reset rather than refused: an entity the server sent with a claim on it can come back honestly,
  # and then the rules judge the write.
  def sanitize(%{__struct__: Metadata} = metadata) do
    Map.merge(metadata, %{claim: nil, stamp: nil})
  end

  # A dropped file lives only in the browser, so a %Hologram.File{} the client sends names nothing
  # on the server. Refusing it keeps a crafted path from reaching the server's File functions.
  # TODO: once commands upload dropped files (#228), let a %Hologram.File{} through as the uploaded
  # file instead of refusing it.
  def sanitize(%{__struct__: Hologram.File}) do
    raise Hologram.MisuseError,
      message:
        "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action"
  end

  # A query can claim trust, and its operator and paging values reach the SQL text, so a browser
  # can't send one. Queries the browser builds itself never reach the server as this struct.
  def sanitize(%{__struct__: Hologram.Query}) do
    raise Hologram.MisuseError,
      message:
        "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command"
  end

  # Trusted HTML renders unescaped on any page a command passes it to, so a browser can't send it.
  def sanitize(%{__struct__: Hologram.Template.TrustedHTML}) do
    raise Hologram.MisuseError,
      message:
        "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote"
  end

  # Such a struct means something only on the server that made it.
  def sanitize(%{__struct__: module}) when module in @server_resource_structs do
    raise Hologram.MisuseError,
      message:
        "a %#{inspect(module)}{} can't be sent to the server - it names something only the server can read, so send the data itself instead"
  end

  def sanitize(map), do: map

  @doc """
  Returns the given term, decoded from a cookie a browser sent, fit for server code.

  Walks maps (keys and values), structs, lists, tuples and native records bottom-up and passes each map through
  `sanitize/1`. A function anywhere in the term raises `Hologram.MisuseError`.
  """
  @spec sanitize_deep(any) :: any
  def sanitize_deep(term)

  # A cookie is decoded with :erlang.binary_to_term/2, which accepts functions, and server code can
  # call a function it doesn't expect to be one, so a cookie can't hold any.
  def sanitize_deep(term) when is_function(term) do
    raise Hologram.MisuseError,
      message: "a cookie can't hold a function - store the data it works on instead"
  end

  # Structs are walked as plain maps, through their pairs, since a forged one can miss keys or name
  # a module whose protocols shouldn't run on it. Keys are walked as well as values - any term can
  # key a map.
  def sanitize_deep(term) when is_map(term) do
    term
    |> :maps.to_list()
    |> Enum.map(fn {key, value} -> {sanitize_deep(key), sanitize_deep(value)} end)
    |> :maps.from_list()
    |> sanitize()
  end

  def sanitize_deep(term) when is_list(term), do: sanitize_deep_list(term)

  def sanitize_deep(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.map(&sanitize_deep/1)
    |> List.to_tuple()
  end

  if NativeRecord.supported?() do
    def sanitize_deep(term) when :erlang.is_record(term) do
      NativeRecord.map_values(term, &sanitize_deep/1)
    end
  end

  def sanitize_deep(term), do: term

  # Walks the list cell by cell rather than through Enum, which raises on an improper list: one
  # whose last tail is not an empty list.
  defp sanitize_deep_list([head | tail]), do: [sanitize_deep(head) | sanitize_deep_list(tail)]

  defp sanitize_deep_list([]), do: []

  defp sanitize_deep_list(tail), do: sanitize_deep(tail)
end
