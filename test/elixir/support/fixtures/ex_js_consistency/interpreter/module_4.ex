# An implementation of the Inspect protocol that gives back the options it got from its value.
defmodule Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module4 do
  defstruct [:value]

  defimpl Inspect do
    import Inspect.Algebra

    @impl Inspect
    def inspect(struct, opts) do
      {doc, new_opts} = to_doc_with_opts(struct.value, opts)

      {concat(["#Module4<", doc, ">"]), new_opts}
    end
  end
end
