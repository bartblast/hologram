# Only the client exception blame page names this module, in an action. No server code may send it to
# the browser, as its blame function would then come in a chunk too.
defmodule HologramFeatureTests.ClientExceptionBlameFixture do
  defexception [:message]

  @impl Exception
  def blame(exception, stacktrace) do
    {%{exception | message: "#{exception.message}, blamed"}, stacktrace}
  end
end
