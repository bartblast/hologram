defmodule Hologram.Test.Fixtures.Template.Renderer.Module138 do
  use Hologram.Page

  alias Hologram.Test.Fixtures.Template.Renderer.Module134

  route "/hologram-test-fixtures-template-renderer-module138"

  layout Hologram.Test.Fixtures.Template.Renderer.Module137

  @impl Page
  def template do
    ~HOLO"""
    <p>intro</p>
    <table>
      <tbody>
        <tr>
          <td><Module134 /></td>
        </tr>
      </tbody>
    </table>
    """
  end
end
