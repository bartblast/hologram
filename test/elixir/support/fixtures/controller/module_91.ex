# Raises an exception whose message would end the script element it is put in.
defmodule Hologram.Test.Fixtures.Controller.Module91 do
  use Hologram.Page

  route "/hologram-test-fixtures-controller-module91"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises in init/3; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    raise "expected </script><script>alert(1)</script> error"
  end

  @impl Page
  def template do
    ~HOLO"Module91"
  end
end
