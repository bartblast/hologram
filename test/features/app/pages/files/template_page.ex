defmodule HologramFeatureTests.Files.TemplatePage do
  use Hologram.Page

  route "/files/template"

  layout HologramFeatureTests.Components.DefaultLayout

  state :read?, :boolean

  def init(_params, component, _server) do
    put_state(component, :read?, false)
  end

  # The page the server renders reads no file. The render after the action gets to the code that does.
  def template do
    ~HOLO"""
    <p>
      <button $click="read_in_template"> Read in template </button>
    </p>
    <p>
      Content: <strong id="content">{%if @read?}{File.read!("/notes.txt")}{%else}none{/if}</strong>
    </p>
    """
  end

  def action(:read_in_template, _params, component) do
    put_state(component, :read?, true)
  end
end
