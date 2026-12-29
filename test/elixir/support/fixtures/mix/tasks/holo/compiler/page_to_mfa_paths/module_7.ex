# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Holo.Compiler.PageToMfaPaths.Module7 do
  use Hologram.Page

  route "/hologram-test-fixtures-mix-tasks-holo-compiler-pagetomfapaths-module7"

  layout Hologram.Test.Fixtures.LayoutFixture

  @impl Page
  def template do
    ~HOLO"""
    Module7 template
    {fun_7a(@socket)}
    """
  end

  # :gen_tcp.close/1 calls :inet.tcp_close/1 too, which makes the shorter path.
  def fun_7a(socket) do
    :gen_tcp.close(socket)
    fun_7b(socket)
  end

  def fun_7b(socket), do: fun_7c(socket)

  def fun_7c(socket), do: :inet.tcp_close(socket)
end
