defmodule HologramFeatureTests.DataModelBundleTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.DB
  alias HologramFeatureTests.Entities.Product
  alias HologramFeatureTests.Queries.Page2

  # The app's data model comes in a bundle of its own, which the runtime waits for before it boots.
  # The checks after the visit rest on it waiting for the page to mount, which comes after that.

  feature "a page loads the data model from its own bundle", %{session: session} do
    %{name: "abacus"}
    |> Product.new()
    |> DB.create!()

    session =
      session
      |> visit(Page2)
      |> assert_text(css("#live_products"), ~r/^abacus$/)

    # A row the browser gets through sync, which its data layer can only take in with the model.
    %{name: "armchair"}
    |> Product.new()
    |> DB.create!()

    assert_text(session, css("#live_products"), ~r/^abacus,armchair$/)

    # The first render patches the script elements away, so the test asks the browser what it
    # fetched instead.
    assert script_result(session, """
           return performance
             .getEntriesByType("resource")
             .some((entry) => new URL(entry.name).pathname.startsWith("/hologram/data-model-"));
           """)

    data_model_digest =
      script_result(session, "return globalThis.Hologram.sync?.dataModelDigest;")

    assert is_binary(data_model_digest) and data_model_digest != ""
  end
end
