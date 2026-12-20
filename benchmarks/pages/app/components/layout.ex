defmodule HologramPagesBenchmark.Components.Layout do
  use Hologram.Component

  alias Hologram.UI.Link
  alias Hologram.UI.Runtime
  alias HologramPagesBenchmark.AnimationPage
  alias HologramPagesBenchmark.BigListPage
  alias HologramPagesBenchmark.BigStatePage
  alias HologramPagesBenchmark.BundlesPage
  alias HologramPagesBenchmark.CatalogPage
  alias HologramPagesBenchmark.DeepTreePage
  alias HologramPagesBenchmark.FeaturedPage
  alias HologramPagesBenchmark.FormPage
  alias HologramPagesBenchmark.HomePage
  alias HologramPagesBenchmark.InventoryPage
  alias HologramPagesBenchmark.ManyComponentsPage
  alias HologramPagesBenchmark.MathPage
  alias HologramPagesBenchmark.SortedListPage
  alias HologramPagesBenchmark.StringsPage
  alias HologramPagesBenchmark.TreeWalkPage

  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Hologram pages benchmark</title>
        <style>
          {%raw}
            body { font: 14px/1.4 sans-serif; margin: 0 }
            nav { background: #eee; display: flex; flex-wrap: wrap; gap: 12px; padding: 8px 16px }
            main { padding: 16px }
            table { border-collapse: collapse }
            td { border: 1px solid #ccc; padding: 2px 6px }
            .card { border: 1px solid #ccc; display: inline-block; margin: 2px; padding: 4px }
            .highlighted { background: #ffd }
            .marked { color: #c00 }
            .node { border-left: 1px solid #ccc; padding-left: 4px }
          {/raw}
        </style>
        <Runtime />
      </head>
      <body>
        <nav>
          <Link to={HomePage}>Home</Link>
          <Link to={BigListPage}>Big list</Link>
          <Link to={SortedListPage}>Sorted list</Link>
          <Link to={DeepTreePage}>Deep tree</Link>
          <Link to={ManyComponentsPage}>Many components</Link>
          <Link to={StringsPage}>Strings</Link>
          <Link to={BigStatePage}>Big state</Link>
          <Link to={TreeWalkPage}>Tree walk</Link>
          <Link to={MathPage}>Math</Link>
          <Link to={AnimationPage}>Animation</Link>
          <Link to={FormPage}>Form</Link>
          <Link to={CatalogPage}>Catalog</Link>
          <Link to={FeaturedPage}>Featured</Link>
          <Link to={InventoryPage}>Inventory</Link>
          <Link to={BundlesPage}>Bundles</Link>
        </nav>
        <main>
          <slot />
        </main>
      </body>
    </html>
    """
  end
end
