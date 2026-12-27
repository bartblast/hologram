defmodule Hologram.Realtime.InstanceToken do
  @moduledoc false

  # The server's signed statement that it created an instance id. The page a tab first loads carries
  # it beside the id, and the tab sends the two together, so a request can speak for an instance
  # only when it comes from the tab the id was created for. Any node can check it, without knowing
  # which one holds the tab's stream.
  #
  # The id itself is public: apps read it as `server.instance_id` and may show it to other tabs. The
  # token is for Hologram's own endpoints only, so it never goes into a URL, a log, a broadcast or the
  # server struct. The browser keeps it with the tab's saved pages, as it keeps the receipts.

  alias Hologram.Commons.CryptographicUtils

  @salt "hologram instance"

  @doc """
  Returns the token of the given instance id.

  Only for an id the server has just created, never for one a request carries.
  """
  @spec issue(String.t()) :: String.t()
  def issue(instance_id) do
    CryptographicUtils.sign_token(Hologram.secret_key_base(), @salt, instance_id)
  end

  @doc """
  Returns whether the given term is the token of the given instance id.
  """
  @spec valid?(term, term) :: boolean
  def valid?(token, instance_id) when is_binary(token) and is_binary(instance_id) do
    # No expiry, since a tab can stay open for days.
    Phoenix.Token.verify(Hologram.secret_key_base(), @salt, token, max_age: :infinity) ==
      {:ok, instance_id}
  end

  def valid?(_token, _instance_id), do: false
end
