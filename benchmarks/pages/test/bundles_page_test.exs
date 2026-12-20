defmodule HologramPagesBenchmark.BundlesPageTest do
  use ExUnit.Case, async: true

  alias Hologram.Component
  alias HologramPagesBenchmark.BundlesPage
  alias HologramPagesBenchmark.Entities.Product

  @state %{
    discount: "",
    editing_id: nil,
    errors: %{},
    name: "",
    picks: [],
    sample_ids: [],
    saved_links: []
  }

  defp component(state), do: %Component{state: Map.merge(@state, state)}

  describe "action/3, create_samples" do
    test "shows what's wrong with an empty form and creates nothing" do
      result = BundlesPage.action(:create_samples, %{}, component(%{}))

      assert %{discount: _discount, lead_id: _lead, name: _name} = result.state.errors
      assert result.state.sample_ids == []
    end

    test "refuses a name that's too long with a sample's number" do
      state = %{discount: "10", name: String.duplicate("a", 37), picks: [Product.new().id]}
      result = BundlesPage.action(:create_samples, %{}, component(state))

      assert result.state.errors == %{name: "takes at most 40 characters"}
      assert result.state.sample_ids == []
    end
  end

  describe "action/3, delete" do
    test "does nothing when the form has no bundle" do
      result = BundlesPage.action(:delete, %{}, component(%{}))

      assert result.state == @state
    end
  end
end
