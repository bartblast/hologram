ExUnit.start()

# Under mix test, Hologram.env() is :test unless HOLOGRAM_ENV or MIX_ENV names another env.
Hologram.Test.setup()
