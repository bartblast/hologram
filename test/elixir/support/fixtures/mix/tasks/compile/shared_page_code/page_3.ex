# A page that shares only code too small for a file of its own.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Page3 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.OwnHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.SmallHelper

  route "/hologram-test-fixtures-mix-tasks-compile-shared-page-code-page3"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    <p>{SmallHelper.text()} {OwnHelper.text()}</p>
    """
  end
end
