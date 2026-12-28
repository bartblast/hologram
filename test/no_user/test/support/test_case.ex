defmodule HologramNoUserTests.TestCase do
  use ExUnit.CaseTemplate

  alias Hologram.Test.FeatureHelpers

  # Based on Wallaby.Feature.__using__/1
  using opts do
    quote do
      # Every test needs a database of its own, since the page it opens reads the app's rows. The case
      # comes first, since the sessions the setup below starts take the test's marker from its context.
      use Hologram.Test.E2ECase, unquote(opts)

      # A session start that gets no answer is retried.
      @moduletag create_session_fn: &Hologram.Test.BrowserSession.create_session/2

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
