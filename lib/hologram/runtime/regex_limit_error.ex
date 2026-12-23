defmodule Hologram.Runtime.RegexLimitError do
  @moduledoc false

  # Raised when a term a client sent holds more regexes than one term may. An exception of its own, so
  # that such a term can be told from a malformed one.

  defexception [:message]
end
