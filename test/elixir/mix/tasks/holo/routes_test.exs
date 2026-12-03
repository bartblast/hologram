defmodule Mix.Tasks.Holo.RoutesTest do
  # An error page's beam is put in the app's ebin directory, which every listing of the app's pages reads.
  use Hologram.Test.BasicCase, async: false
  import ExUnit.CaptureIO

  alias Hologram.Reflection
  alias Mix.Tasks.Holo.Routes, as: Task

  # Leaves an error page's beam on disk only, as the task finds the pages it has not loaded. It is
  # compiled here rather than taken from a file fixture, because a file fixture would be an error
  # page of the app the compile.hologram Mix task tests compile.
  defp write_error_page_to_ebin(module) do
    [{^module, bytecode}] =
      Code.compile_string("""
      defmodule #{inspect(module)} do
        use Hologram.ErrorPage

        status 404

        layout Hologram.Test.Fixtures.LayoutFixture

        @impl Page
        def template, do: ~HOLO""
      end
      """)

    :code.purge(module)
    :code.delete(module)

    beam_path = Path.join([:code.lib_dir(:hologram), "ebin", "#{module}.beam"])
    File.write!(beam_path, bytecode)

    on_exit(fn ->
      File.rm!(beam_path)
      :code.purge(module)
      :code.delete(module)
    end)
  end

  test "run/1" do
    expected_header_output =
      normalize_newlines("""
      --------------------------------------------------------------------------------
      ROUTE / MODULE / SOURCE FILE
      --------------------------------------------------------------------------------\
      """)

    expected_page_module_file_path =
      Path.join([@fixtures_dir, "mix", "tasks", "holo", "routes", "module_1.ex"])

    expected_route_output =
      normalize_newlines("""
      --------------------------------------------------------------------------------
      /hologram-test-fixtures-mix-tasks-holo-routes-module1
      Hologram.Test.Fixtures.Mix.Tasks.Holo.Routes.Module1
      #{expected_page_module_file_path}
      --------------------------------------------------------------------------------\
      """)

    output = capture_io(fn -> Task.run([]) end)

    assert String.contains?(output, expected_header_output)
    assert String.contains?(output, expected_route_output)
  end

  test "run/1 skips error pages" do
    error_page = Hologram.Test.Fixtures.Mix.Tasks.Holo.Routes.ErrorPage
    write_error_page_to_ebin(error_page)
    assert error_page in Reflection.list_pages()

    output = capture_io(fn -> Task.run([]) end)

    refute String.contains?(output, Reflection.module_name(error_page))
  end
end
