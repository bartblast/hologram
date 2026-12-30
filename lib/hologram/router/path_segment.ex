defmodule Hologram.Router.PathSegment do
  @moduledoc false

  # Browsers resolve a path segment of "." or "..", percent-encoded or not, as a step in the path and
  # drop it, so a param of that text can't stand in a URL as it is. It gets a "~" in front, and so does
  # a param that already looks escaped, like "~..", so that decoding gives back every value unchanged.

  @doc """
  Decodes a path segment to the text of the route param it was built from with `encode/1`.

  ## Examples

      iex> decode("hello%20world")
      "hello world"

      iex> decode("~..")
      ".."
  """
  @spec decode(String.t()) :: String.t()
  def decode(segment) do
    segment
    |> URI.decode()
    |> unescape_dot_segment()
  end

  @doc """
  Encodes a route param value as a single path segment.

  A value whose text is "." or "..", or one of these after any number of "~" characters, gets a "~" in
  front.

  ## Examples

      iex> encode("hello world")
      "hello%20world"

      iex> encode("..")
      "~.."
  """
  @spec encode(atom | float | integer | String.t()) :: String.t()
  def encode(value) do
    # Neither "~" nor "." is percent-encoded, so the encoded text has the shape of the value's text.
    segment =
      value
      |> to_string()
      |> URI.encode(&URI.char_unreserved?/1)

    if dot_segment?(segment), do: "~" <> segment, else: segment
  end

  # Whether the text is a dot segment, escaped any number of times. Matched without a regex, since
  # encode/1 runs on the client too.
  defp dot_segment?("."), do: true

  defp dot_segment?(".."), do: true

  defp dot_segment?("~" <> rest), do: dot_segment?(rest)

  defp dot_segment?(_text), do: false

  defp unescape_dot_segment("~" <> rest = text) do
    if dot_segment?(rest), do: rest, else: text
  end

  defp unescape_dot_segment(text), do: text
end
