defmodule Hologram.Server.Metadata do
  @moduledoc false

  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.Session

  defstruct command_started_at: nil, cookie_ops: %{}, session_ops: %{}, subscription_ops: %{}

  # command_started_at is the system time in milliseconds at which a command request came in, nil
  # outside a command. The subscription registry refuses the command's subscription changes when
  # the tab's page moved on after it.
  @type t :: %__MODULE__{
          command_started_at: integer | nil,
          cookie_ops: %{String.t() => Cookie.op()},
          session_ops: %{String.t() => Session.op()},
          subscription_ops: %{{any, String.t()} => :put | :delete}
        }
end
