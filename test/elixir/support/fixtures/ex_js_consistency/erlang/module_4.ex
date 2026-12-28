# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module4 do
  @moduledoc """
  Gives the error itself as its text, for the consistency tests of :file.format_error/1.
  """

  def format_error(text), do: text
end
