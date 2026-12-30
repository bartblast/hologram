# A page with a middleware.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module25 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module26

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module25"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  middleware Module26

  @impl Page
  def template do
    ~HOLO""
  end
end
