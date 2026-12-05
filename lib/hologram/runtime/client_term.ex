defmodule Hologram.Runtime.ClientTerm do
  @moduledoc false

  # What a term from a browser may hold once it reaches server code. Anything the browser sends can
  # be forged, so a value that would give it authority on the server is dropped or refused here.
  #
  # Clauses match on the :__struct__ key rather than the struct pattern, since a forged struct can
  # miss keys.

  alias Hologram.Entity.Metadata

  @doc """
  Returns the given map or struct, built from what a browser sent, fit for server code.

  An entity's metadata loses its claim and its stamp, so the rules judge the write it carries,
  whatever it claims. The rest of it, like recorded changes, is kept. A `%Hologram.File{}`, a
  `%Hologram.Query{}` or a `%Hologram.Template.TrustedHTML{}` raises `Hologram.MisuseError`.
  Anything else is returned as is.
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

  def sanitize(map), do: map
end
