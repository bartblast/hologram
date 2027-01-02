defmodule Hologram.Compiler.Bytecode.Differential.KeyErrorTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [
      prepared_other_modules:
        prepare_other_modules(
          [:elixir_utils, Exception | elixir_modules(KeyError)],
          main: KeyError
        )
    ]
  end

  # The maps have a single key, since the error's text lists several atom keys in an order that the
  # BEAM and the client each choose.
  test "KeyError.blame/2", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    exceptions = [
      # a close key
      %KeyError{key: :nmae, term: %{name: 1}},
      %KeyError{key: :nmae, term: [name: 1, nam: 2, age: 3]},
      # no close key
      %KeyError{key: :xyz, term: %{name: 1}},
      %KeyError{key: :xyz, term: [name: 1, age: 2]},
      %KeyError{key: :xyz, term: %{}},
      %KeyError{key: :xyz, term: []},
      # keys that get no hint
      %KeyError{key: "nmae", term: %{"name" => 1}},
      %KeyError{key: :nmae, term: %{"name" => 1}},
      %KeyError{key: "nmae", term: [name: 1]},
      # terms with no keys
      %KeyError{key: :name, term: 123},
      %KeyError{key: :name, term: [1, 2]},
      %KeyError{key: :name, term: String},
      %KeyError{key: :name, term: nil},
      # a message of its own
      %KeyError{key: :nmae, term: %{name: 1}, message: "my message"}
    ]

    run =
      assert_module_runs_like_beam(KeyError, tmp_dir,
        args: %{{:blame, 2} => Enum.map(exceptions, &[&1, []])},
        on_beam_limit: :flunk,
        only: [blame: 2],
        prepared_other_modules: prepared_other_modules
      )

    assert run.skipped_calls == %{}
    assert run.passed >= length(exceptions)
  end
end
