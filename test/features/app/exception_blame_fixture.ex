# No client code names this module: the server exception callbacks page puts a struct of it into the
# state in init/3, so its blame function reaches the browser only in a chunk of its own. Naming the
# module in client code would silently stop testing that.
defmodule HologramFeatureTests.ExceptionBlameFixture do
  defexception [:message]

  @impl Exception
  def blame(exception, stacktrace) do
    {%{exception | message: "#{exception.message}, blamed"}, stacktrace}
  end
end
