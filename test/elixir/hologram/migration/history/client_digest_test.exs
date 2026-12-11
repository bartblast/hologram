defmodule Hologram.Migration.History.ClientDigestTest do
  # async: false - the client digest is kept in a persistent term, shared by the whole node.
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Entity.Model
  alias Hologram.Migration.History
  alias Hologram.Migration.Loader

  setup do
    History.reset_cache()
    on_exit(&History.reset_cache/0)

    :ok
  end

  test "answers the client digest of the running data model and the release's files, and keeps it" do
    versions = Enum.map(Loader.list!(), & &1.version)
    expected = History.client_digest(Model.digest(), versions)

    assert History.client_digest() == expected
    assert :persistent_term.get({History, :client_digest, Model.digest()}) == expected
  end

  test "answers the client digest kept for the running data model" do
    :persistent_term.put({History, :client_digest, Model.digest()}, "kept")

    assert History.client_digest() == "kept"
  end

  test "drops the kept client digest on reset" do
    :persistent_term.put({History, :client_digest, Model.digest()}, "kept")

    History.reset_cache()

    assert :persistent_term.get({History, :client_digest, Model.digest()}, nil) == nil
  end
end
