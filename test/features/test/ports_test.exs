defmodule HologramFeatureTests.PortsTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.PortsPage

  feature "Port.open/2 raises as for a missing program", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Open port"))
    |> assert_text(css("#result"), ~s("Erlang error: :enoent"))
  end

  feature "Port.list/0 and Port.info/1 know no open port", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("List and describe ports"))
    |> assert_text(css("#result"), "{[], nil}")
  end

  feature "Port.command/2 raises as for a closed port", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Send data to port"))
    |> assert_text(css("#result"), ~s("argument error"))
  end

  feature "Port.info/1 refuses a port sent from the server", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Describe server port"))
    |> assert_text(css("#result"), ~S(* 1st argument: not a local port\n"))
  end

  feature ":os.cmd/1 raises as without a shell", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Run OS command"))
    |> assert_text(
      css("#result"),
      ~s["errors were found at the given arguments: no such file or directory (enoent)"]
    )
  end

  feature "System.cmd/2 raises for a missing program given by path", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Run program by path"))
    |> assert_text(css("#result"), ~s("Erlang error: :enoent"))
  end

  feature "System.cmd/2 raises for a missing program given by name", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Run program by name"))
    |> assert_text(css("#result"), ~s("Erlang error: :enoent"))
  end

  feature "System.find_executable/1 finds no program", %{session: session} do
    session
    |> visit(PortsPage)
    |> click(button("Find program"))
    |> assert_text(css("#result"), "nil")
  end
end
