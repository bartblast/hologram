# Function names that used to break the compiled JS: a quote or line break made it invalid,
# a trailing backslash left a string literal open, and a backslash before a letter
# turned into an escape sequence, so a dynamic call missed the function.

defmodule HologramFeatureTests.FunctionNames do
  def unquote(:"a\"b")(), do: "quote"

  def unquote(:"a\nb")(), do: "line break"

  def unquote(:"a\\")(), do: "trailing backslash"

  def unquote(:"a\\bc")(), do: "backslash"
end
