defmodule QuotedVersion do
  @moduledoc false

  def raise_error(x) do
    {x, raise("raised in a dependency")}
  end
end
