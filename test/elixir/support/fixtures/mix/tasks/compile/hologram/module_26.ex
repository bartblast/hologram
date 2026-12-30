# A middleware that checks a permission on what a helper module returns.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module26 do
  use Hologram.Middleware

  alias Hologram.Auth
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module27

  @impl Hologram.Middleware
  def call(server, _opts) do
    if Auth.can?(nil, :read, Module27.entity()) do
      server
    else
      put_status(server, :forbidden)
    end
  end
end
