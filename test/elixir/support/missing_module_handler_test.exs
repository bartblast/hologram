defmodule Hologram.Test.MissingModuleHandlerTest do
  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.MissingModuleHandler

  @spec call_missing(module) :: {:called, term}
  def call_missing(module), do: {:called, module.my_fun(1, 2)}

  test "gives the result the default handler gives, on the first call and on later ones" do
    table = MissingModuleHandler.new_table()
    call = {:call_missing, [:my_missing_module]}
    expected = BytecodeRunner.run_beam_call(__MODULE__, call, [])

    assert {:ok, {:error, :error, :undef, _stacktrace}} = expected
    assert BytecodeRunner.run_beam_call(__MODULE__, call, missing_modules: table) == expected
    assert :ets.tab2list(table) == [{:my_missing_module}]
    assert BytecodeRunner.run_beam_call(__MODULE__, call, missing_modules: table) == expected
  end

  test "doesn't take a missing function of an existing module for a missing module" do
    table = MissingModuleHandler.new_table()

    assert {:ok, {:error, :error, :undef, _stacktrace}} =
             BytecodeRunner.run_beam_call(__MODULE__, {:call_missing, [Enum]},
               missing_modules: table
             )

    assert :ets.tab2list(table) == []
  end
end
