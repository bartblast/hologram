# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.Module50 do
  alias Hologram.Test.Fixtures.Policy.Readers.Module18

  @blank %Module18{}

  def attribute_struct, do: @blank

  def defaults_struct, do: %Module18{}

  def nested_attribute_struct, do: [item: {1, @blank}]

  def nested_structs(opts) do
    fun = fn %{id: id} -> %Module18{id: id} end

    case opts do
      %Module18{reviewed: false} = report -> {report, fun.(%Module18{})}
      id when is_binary(id) -> %{%Module18{id: id} | reviewed: false}
    end
  end

  def set_field_struct, do: %Module18{id: "id-1"}

  def set_server_only_struct, do: %Module18{reviewed: true}
end
