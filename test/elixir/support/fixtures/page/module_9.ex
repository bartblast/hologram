defmodule Hologram.Test.Fixtures.Page.Module9 do
  use Hologram.Page

  route "/hologram-test-fixtures-page-module9/:a"

  param :a, :string
  param :b, :integer, default: 1
  param :c, :string, default: nil
  param :d, :integer

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO""
  end
end
