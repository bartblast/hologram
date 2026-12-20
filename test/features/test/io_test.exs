defmodule HologramFeatureTests.IOTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.IOPage

  feature "IO.inspect/1 prints the term to the console", %{session: session} do
    session
    |> visit(IOPage)
    |> record_console("log")
    |> click(button("Inspect"))
    |> await_script_result("return globalThis.__printed;", [~s({:a, 1.5, "b"}\n)])
  end

  feature "IO.warn/1 prints iodata to the console", %{session: session} do
    session
    |> visit(IOPage)
    |> record_console("warn")
    |> click(button("Warn"))
    |> await_script_result("return globalThis.__printed;", ["abc"])
  end

  # The runtime logs its own timings to the console too, so those lines are left out.
  defp record_console(session, method) do
    execute_script(session, """
    globalThis.__printed = [];
    console.#{method} = (text) => {
      if (!String(text).startsWith("Hologram: ")) globalThis.__printed.push(text);
    };
    """)
  end
end
