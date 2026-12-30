# A page with a middleware.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module17 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module18

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module17"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  middleware Module18

  @impl Page
  def template do
    ~HOLO""
  end
end
