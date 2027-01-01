defmodule Hologram.File do
  @moduledoc """
  A file or folder the browser holds, named by its path, like one dropped on a page.

  The path is under `/$hologram/drops/<id>/` and ends with the original name. It names the file only
  in the browser tab it was dropped in, for as long as the page stays open.

  In an action, the functions of Elixir's `File` module that read files take the path, like
  `File.read(file.path)`, or `File.ls(file.path)` for a folder. What was dropped is read-only.
  """

  # TODO: sending the file to the server in a command comes with file uploads (#228). The
  # deserializer refuses it until then.

  @enforce_keys [:path]
  defstruct [:path]

  @type t :: %__MODULE__{path: String.t()}
end
