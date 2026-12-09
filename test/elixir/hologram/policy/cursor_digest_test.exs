defmodule Hologram.Policy.CursorDigestTest do
  # async: false - the secret key base is an environment variable of the whole node.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Policy, only: [cursor_digest: 1]

  alias Hologram.Policy
  alias Hologram.Test.Fixtures.Entity.Module2

  setup do
    secret_key_base = System.get_env("SECRET_KEY_BASE")

    on_exit(fn ->
      if secret_key_base,
        do: System.put_env("SECRET_KEY_BASE", secret_key_base),
        else: System.delete_env("SECRET_KEY_BASE")
    end)

    :ok
  end

  # Hashed over a fixture type rather than through cursor_digest/0: hashing the suite's whole model
  # reads derived field definitions no test puts.
  test "gives the same rules a new digest under another secret key base" do
    System.put_env("SECRET_KEY_BASE", String.duplicate("a", 64))
    under_one_secret = cursor_digest([Module2])

    System.put_env("SECRET_KEY_BASE", String.duplicate("b", 64))
    under_another_secret = cursor_digest([Module2])

    assert under_one_secret != under_another_secret
  end

  # A compile resets the model facts, and the rules it compiled are hashed anew.
  test "answers the cached digest until the model facts are reset" do
    on_exit(&Policy.reset_model_facts_cache/0)

    :persistent_term.put({Policy, :cursor_digest}, "0123456789abcdef0123456789abcdef")

    assert Policy.cursor_digest() == "0123456789abcdef0123456789abcdef"

    Policy.reset_model_facts_cache()

    assert :persistent_term.get({Policy, :cursor_digest}, nil) == nil
  end
end
