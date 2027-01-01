# Processes set this module as their error handler, so it gets their calls of missing functions.
defmodule HologramFeatureTests.ErrorHandlerFixture do
  def undefined_function(module, :missing_waiting, args) do
    owner = self()
    spawn(fn -> send(owner, {:answer, args}) end)

    receive do
      {:answer, answer} -> {:handled_after_wait, module, answer}
    end
  end

  def undefined_function(module, name, args), do: {:handled, module, name, args}

  def undefined_lambda(module, _fun, args), do: {:handled_fun, module, args}
end
