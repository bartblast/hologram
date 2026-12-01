defmodule Hologram.Component.Metadata do
  @moduledoc false

  # The names of the props and derived fields that aren't ready are the keys of unready, each with
  # true (see Hologram.Component.ready?/2).
  defstruct unready: %{}

  @type t :: %__MODULE__{unready: %{atom => true}}
end
