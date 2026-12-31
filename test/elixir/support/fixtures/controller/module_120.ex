defmodule Hologram.Test.Fixtures.Controller.Module120 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module120/:my_param"

  param :my_param, :atom

  layout Hologram.Test.Fixtures.LayoutWithRuntime

  @impl Page
  def template do
    ~HOLO""
  end
end
