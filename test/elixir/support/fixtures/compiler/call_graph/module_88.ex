# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Warning.IoInspect
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module88 do
  def heavy_by_name(module, term, opts), do: module.inspect(term, opts)

  def heavy_capture, do: &inspect/2

  def heavy_colors(term), do: inspect(term, syntax_colors: [atom: :cyan])

  def heavy_empty_colors(term), do: inspect(term, syntax_colors: [])

  def heavy_io_inspect(term, opts), do: IO.inspect(term, opts)

  def heavy_io_inspect(device, term, opts), do: IO.inspect(device, term, opts)

  def heavy_new_opts(opts), do: Inspect.Opts.new(opts)

  def heavy_new_opts_by_name(module, opts), do: module.new(opts)

  def heavy_opts(term, opts), do: inspect(term, opts)

  def heavy_struct_update(opts, colors), do: %{opts | syntax_colors: colors}

  def light_by_name(module, term), do: module.inspect(term, [])

  def light_computed_label(term, id), do: IO.inspect(term, label: "term #{id}")

  def light_computed_limit(term, limit), do: inspect(term, limit: limit, pretty: true)

  def light_label(term), do: IO.inspect(term, label: "term")

  def light_no_opts(term), do: inspect(term)

  def light_opts(term), do: inspect(term, limit: 5, pretty: true)
end
