# Not named *_test.exs, so that mix test doesn't run it.

Code.require_file("test_helper.exs", __DIR__)
Code.require_file("required.exs", __DIR__)

# A compiler tracer doesn't see a module created this way.
Code.eval_string("""
defmodule Hologram.Test.Fixtures.Stdlib.Evaluated do
  def value, do: :evaluated
end
""")

defmodule Hologram.Test.Fixtures.Stdlib.SecondByName do
  use ExUnit.Case, async: true

  alias Hologram.Test.Fixtures.Stdlib.Helper
  alias Hologram.Test.Fixtures.Stdlib.Required

  test "top level" do
    assert Helper.value() == :fixture
  end

  describe "block" do
    test "described", context do
      assert is_map(context)
    end
  end

  # Compiling the file must not run it, which would give a failure.
  test "failing" do
    assert Required.value() == Helper.value()
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.FirstByName do
  use ExUnit.Case, async: true

  test "in the other module" do
    assert true
  end
end
