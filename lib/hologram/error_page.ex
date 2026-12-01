defmodule Hologram.ErrorPage do
  @moduledoc """
  Makes a module a page that is shown in place of an error response, for the statuses it names with
  the status/1 macro. It's a page in every other way, except that it has no route and no declared
  params. The status of the response is its only param.
  """

  alias Hologram.Page
  alias Hologram.Server.Status

  defmacro __using__(_opts) do
    [
      Page.build_using(__CALLER__.file, layout: 1, layout: 2),
      quote do
        import Hologram.ErrorPage, only: [status: 1]

        @before_compile Hologram.ErrorPage

        @__params__ {:status, :integer, []}
      end
    ]
  end

  defmacro __before_compile__(env) do
    statuses = Module.get_attribute(env.module, :__error_statuses__)

    if is_nil(statuses) do
      raise Hologram.CompileError,
        message:
          "error page #{inspect(env.module)} doesn't have a status specified (use the status/1 macro to fix it)"
    end

    quote do
      @doc """
      Returns the statuses the error page is shown for: a sorted list of codes, or :any.
      """
      @spec __error_statuses__() :: list(pos_integer) | :any
      def __error_statuses__, do: unquote(statuses)
    end
  end

  @doc """
  Puts the given statuses in the __error_statuses__ attribute of the given module, as codes. Raises
  if the module has them already or any of them is invalid.
  """
  @spec put_statuses!(module, any) :: :ok
  def put_statuses!(module, value) do
    if Module.has_attribute?(module, :__error_statuses__) do
      raise Hologram.CompileError,
        message:
          "error page #{inspect(module)} calls the status/1 macro more than once, give it a list of statuses instead"
    end

    Module.put_attribute(module, :__error_statuses__, normalize_statuses!(value, module))
  end

  @doc """
  Defines the statuses the error page is shown for: a code (404), an alias (:not_found), a list of
  those, or :any for every error status no other error page names.
  """
  @spec status(pos_integer | atom | list(pos_integer | atom)) :: Macro.t()
  defmacro status(value) do
    quote do
      Hologram.ErrorPage.put_statuses!(__MODULE__, unquote(value))
    end
  end

  defp normalize_status!(status, _module) when is_integer(status) and status in 400..599 do
    status
  end

  defp normalize_status!(status, module) when is_atom(status) and status != :any do
    code =
      try do
        Status.code(status)
      rescue
        ArgumentError -> raise_invalid_status!(status, module)
      end

    if code in 400..599, do: code, else: raise_invalid_status!(status, module)
  end

  defp normalize_status!(status, module), do: raise_invalid_status!(status, module)

  defp normalize_statuses!(:any, _module), do: :any

  defp normalize_statuses!([], module) do
    raise Hologram.CompileError,
      message: "the list of statuses in error page #{inspect(module)} is empty"
  end

  defp normalize_statuses!(statuses, module) when is_list(statuses) do
    codes = Enum.map(statuses, &normalize_status!(&1, module))
    duplicates = Enum.uniq(codes -- Enum.uniq(codes))

    if duplicates != [] do
      raise Hologram.CompileError,
        message:
          "error page #{inspect(module)} names the same status more than once: #{Enum.join(duplicates, ", ")}"
    end

    Enum.sort(codes)
  end

  defp normalize_statuses!(status, module), do: [normalize_status!(status, module)]

  defp raise_invalid_status!(status, module) do
    raise Hologram.CompileError,
      message:
        "invalid status #{inspect(status)} in error page #{inspect(module)}, expected " <>
          "an error status code (400..599), an alias of one (e.g. :not_found), a list of those, or :any on its own"
  end
end
