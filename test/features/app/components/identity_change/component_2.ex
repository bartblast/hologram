defmodule HologramFeatureTests.Components.IdentityChange.Component2 do
  use Hologram.Component

  alias HologramFeatureTests.Entities.User

  prop :current_user, User, from_context: {Hologram, :user}

  # Raises with no user, the way a page only signed-in users can open does.
  def template do
    ~HOLO"""
    <p>
      Session user: <strong id="session_user"><code>{@current_user.email}</code></strong>
    </p>
    """
  end
end
