defmodule Hologram.Test.Fixtures.Router.Helpers.Module4 do
  # Unloads itself when its params are read, the way a live reload can between two calls.
  @spec __params__() :: list
  def __params__ do
    :code.purge(__MODULE__)
    :code.delete(__MODULE__)

    []
  end

  @spec __route__() :: String.t()
  def __route__, do: "/hologram-test-fixtures-router-helpers-module4"
end
