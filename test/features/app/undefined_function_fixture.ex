defmodule HologramFeatureTests.UndefinedFunctionFixture do
  # The BEAM calls it in place of a function that the module doesn't export.
  def unquote(:"$handle_undefined_function")(:missing_waiting, args) do
    owner = self()
    spawn(fn -> send(owner, {:answer, args}) end)

    receive do
      {:answer, answer} -> {:handled_after_wait, answer}
    end
  end

  def unquote(:"$handle_undefined_function")(name, args), do: {:handled, name, args}

  def call_private(value), do: private_fun(value)

  defp private_fun(value), do: {:private, value}
end
