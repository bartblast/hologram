# A page whose action compiles a regex pattern from a string.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module18 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-compile-hologram-module18"

  layout Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module2

  state :value, :boolean

  @impl Page
  def action(:my_action, params, component) do
    regex = Regex.compile!(params.source)

    put_state(component, :value, Regex.match?(regex, params.text))
  end

  @impl Page
  def template do
    ~HOLO""
  end
end
