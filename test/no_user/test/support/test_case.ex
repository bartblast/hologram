defmodule HologramNoUserTests.TestCase do
  use ExUnit.CaseTemplate

  alias Hologram.Test.FeatureHelpers

  # Based on Wallaby.Feature.__using__/1
  using do
    quote do
      ExUnit.Case.register_attribute(__MODULE__, :sessions)

      # Kernel.tap/2 conflicts with Browser.tap/2
      import Kernel, except: [tap: 2]

      # visit/2 comes from Hologram.Test.FeatureHelpers, which takes a page module rather than a
      # path, and assert_text/3 from HologramNoUserTests.Helpers, which takes a regex.
      import Hologram.Test.FeatureHelpers
      import HologramNoUserTests.Helpers
      import Wallaby.Browser, except: [assert_text: 3, visit: 2]
      import Wallaby.Feature
      import Wallaby.Query

      setup context do
        FeatureHelpers.start_sessions(context)
      end
    end
  end
end
