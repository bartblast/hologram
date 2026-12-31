# A page that shares the code of the big helper with Page2.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Page1 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.BigHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.Describer
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.JSHelper
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.SmallHelper

  route "/hologram-test-fixtures-mix-tasks-compile-shared-page-code-page1"

  layout Hologram.Test.Fixtures.LayoutFixture

  state :value, :integer, default: 1

  @impl Page
  def template do
    ~HOLO"""
    <p>{BigHelper.text(@value)} {SmallHelper.text()} {JSHelper.text()}</p>
    <p>{Describer.describe(@value)}</p>
    """
  end
end
