defmodule Hologram.Server.Metadata do
  @moduledoc false

  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.Session

  defstruct command_started_at: nil,
            cookie_ops: %{},
            own_subscription_removals: %{},
            session_ops: %{},
            subscription_ops: %{},
            unreadable_cookies: []

  # command_started_at is the system time in milliseconds at which a command request came in, nil
  # outside a command. The subscription registry refuses the command's subscription changes when
  # the tab's page moved on after it.
  #
  # own_subscription_removals holds, per subscription key, the removals the handler made itself with
  # Hologram.Realtime before it subscribed: the time of each in milliseconds, by the
  # {identity, channel, cid} or {identity, channel} it removed. Those don't count against the
  # subscription, while any other removal since the start of the request does.
  #
  # unreadable_cookies are the names of the request's cookies that were left out of the server
  # struct's cookies, since they can't be decoded or hold a refused value. They can still be deleted.
  @type t :: %__MODULE__{
          command_started_at: integer | nil,
          cookie_ops: %{String.t() => Cookie.op()},
          own_subscription_removals: %{{any, String.t()} => %{tuple => integer}},
          session_ops: %{String.t() => Session.op()},
          subscription_ops: %{{any, String.t()} => :put | :delete},
          unreadable_cookies: [String.t()]
        }
end
