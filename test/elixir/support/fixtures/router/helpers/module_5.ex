defmodule Hologram.Test.Fixtures.Router.Helpers.Module5 do
  use Hologram.Page

  route "/hologram-test-fixtures-router-helpers-module5/:id"

  param :page, :integer, default: 1
  param :id, :integer
  param :q, :string
  param :category, :string, default: nil
  param :"sort by&x", :string, default: "name"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template, do: ~HOLO""
end
