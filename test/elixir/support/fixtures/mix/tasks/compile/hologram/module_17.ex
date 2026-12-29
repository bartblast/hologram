# A page whose action makes a regex pattern with a Unicode property.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module17 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module17"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  state :value, :boolean

  @impl Page
  def action(:my_action, params, component) do
    put_state(component, :value, Regex.match?(~r/\p{Lu}/u, params.text))
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
