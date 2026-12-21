# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.Module52 do
  @moduledoc false

  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2

  @compile {:inline, my_fun_2: 1, my_fun_3: 1}

  def __my_fun_5__(row), do: {:generated, my_fun_2(row)}

  def my_fun_1(row), do: my_fun_2(row)

  def my_fun_4(row), do: Map.get(row, :unrelated)

  defp my_fun_2(row), do: {Map.get(row, :first_helper), my_fun_3(row)}

  defp my_fun_3(row), do: {Map.get(row, :second_helper), filter(Entity2, a == true)}
end
