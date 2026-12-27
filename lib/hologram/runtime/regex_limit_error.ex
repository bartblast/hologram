defmodule Hologram.Runtime.RegexLimitError do
  @moduledoc false

  # Raised when a term a client sent holds more regexes, or more bytes of regex source, than one term
  # may. An exception of its own, so that such a term can be told from a malformed one. The reason
  # tells which limit it is: :too_many_regexes or :too_many_regex_bytes.

  defexception [:message, :reason]
end
