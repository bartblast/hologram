defmodule Hologram.JSError do
  @moduledoc """
  Raised in the browser when JavaScript code that the app calls, like with `Hologram.JS.call/3`,
  throws. JavaScript code can throw any value, not only an error.

    * `:name` - the error's name, like `"TypeError"`. It's `nil` when the thrown value isn't an error,
      or when its name isn't a string.
    * `:message` - the error's message, without the name. It's empty when the error's message isn't
      a string. For a thrown value that isn't an error, it's the value as text.
    * `:value` - the thrown value, converted like any other JavaScript value. An instance of `Error` is
      a `Hologram.JS.NativeValue`, so its other properties can be read with `Hologram.JS.get/2`. A plain
      object is a map with string keys, also when it counts as an error because its name and message
      are strings. One that can't be converted, like an object that contains itself, is
      a `Hologram.JS.NativeValue` too.

  Its kind is `:error`, like the kind of any other exception, so `rescue` and `catch :error, e` catch
  it, but a `catch e` without a kind doesn't.
  """

  @type t :: %__MODULE__{message: String.t(), name: String.t() | nil, value: any}

  defexception [:message, :name, :value]

  @impl Exception
  def message(%__MODULE__{message: message, name: name}) when name in [nil, ""], do: message

  def message(%__MODULE__{message: "", name: name}), do: name

  def message(%__MODULE__{message: message, name: name}), do: "#{name}: #{message}"
end
