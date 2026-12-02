defmodule HologramClusterTests.TestCase do
  use ExUnit.CaseTemplate

  alias Hologram.Test.FeatureHelpers

  # Based on Wallaby.Feature.__using__/1
  using do
    quote do
      ExUnit.Case.register_attribute(__MODULE__, :sessions)

      # Kernel.tap/2 conflicts with Browser.tap/2
      import Kernel, except: [tap: 2]

      # visit/2 comes from HologramClusterTests.BrowserHelpers, which takes a page module
      # rather than a path, and waits for the page to mount.
      import HologramClusterTests.BrowserHelpers
      import HologramClusterTests.Cluster
      import Wallaby.Browser, except: [visit: 2]
      import Wallaby.Feature
      import Wallaby.Query

      alias HologramClusterTests.Proxy

      setup context do
        FeatureHelpers.start_sessions(context)
      end
    end
  end
end
