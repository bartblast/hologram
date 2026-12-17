# A page that calls a protocol on an integer.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module15 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module14

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module15"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  @impl Page
  def template do
    ~HOLO"{Module14.label(1)}"
  end
end
