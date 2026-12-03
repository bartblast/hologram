defmodule Hologram.Test.Fixtures.Controller.Module84 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Controller.Module79
  alias Plug.Conn.WrapperError

  route "/hologram-test-fixtures-controller-module84"

  layout Hologram.Test.Fixtures.LayoutFixture

  # Fixture intentionally raises; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, init: 3}

  @impl Page
  def init(_params, _component, _server) do
    WrapperError.reraise(%Plug.Conn{}, :error, %Module79{}, [])
  end

  @impl Page
  def template do
    ~HOLO"Module84"
  end
end
