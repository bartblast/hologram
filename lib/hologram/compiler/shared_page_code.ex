defmodule Hologram.Compiler.SharedPageCode do
  @moduledoc """
  Decides which functions of the page bundles go into files that several pages share.

  The functions are grouped by the pages that list them, so each function is in one group (see
  `group/2`). A group of two or more pages becomes a file of its own when it's big enough to be worth
  a request, and a smaller one is folded into those files (see `share/3`). What's left stays in the
  pages' own bundles (see `page_mfas/3`).

  A page never gets a function that it doesn't list, and gets each one it lists once. The result
  depends only on the pages' lists and the sizes given.
  """

  @typedoc """
  A file that the given pages, and no others, load, with the functions it holds.
  """
  @type shared_file :: %{pages: MapSet.t(module), mfas: [mfa]}

  @doc """
  Groups the functions that two or more pages list by the set of those pages, given each page's list,
  which holds a function once. The MFAs of each group are sorted.

  The functions of the given modules are left out. These have to be the modules whose code can differ
  between pages or must not be split over files, like protocols, whose dispatchers name only the
  implementations the page reaches.

  ## Examples

      iex> group(
      ...>   %{
      ...>     PageA => [{ModuleA, :fun_1, 0}, {ModuleB, :fun_2, 0}, {ModuleC, :fun_3, 0}],
      ...>     PageB => [{ModuleA, :fun_1, 0}, {ModuleC, :fun_3, 0}]
      ...>   },
      ...>   MapSet.new([ModuleC])
      ...> )
      %{MapSet.new([PageA, PageB]) => [{ModuleA, :fun_1, 0}]}
  """
  @spec group(%{module => [mfa]}, MapSet.t(module)) :: %{MapSet.t(module) => [mfa]}
  def group(mfas_by_page, excluded_modules) do
    mfas_by_page
    # Each function's pages are collected in the same order, so the functions of the same pages have
    # equal lists.
    |> Enum.sort()
    |> Enum.reduce(%{}, fn {page_module, mfas}, acc ->
      put_page(acc, page_module, mfas, excluded_modules)
    end)
    |> Enum.group_by(
      fn {_mfa, page_modules} -> page_modules end,
      fn {mfa, _page_modules} -> mfa end
    )
    |> Enum.filter(fn {page_modules, _mfas} ->
      match?([_page_1, _page_2 | _rest], page_modules)
    end)
    |> Map.new(fn {page_modules, mfas} -> {MapSet.new(page_modules), Enum.sort(mfas)} end)
  end

  @doc """
  Returns the functions of the given list of a page's functions that stay in the page's own bundle:
  the ones that none of the given shared files brings to the page. Keeps their order.
  """
  @spec page_mfas(module, [mfa], [shared_file]) :: [mfa]
  def page_mfas(page_module, mfas, shared_files) do
    shared_mfas =
      for %{pages: pages, mfas: file_mfas} <- shared_files,
          MapSet.member?(pages, page_module),
          mfa <- file_mfas,
          into: MapSet.new(),
          do: mfa

    Enum.reject(mfas, &MapSet.member?(shared_mfas, &1))
  end

  @doc """
  Returns the files the pages share, given the groups of functions (see `group/2`), the size of each
  group, keyed by its MFAs, and the size from which a group becomes a file.

  A smaller group is folded: its functions are added to each file whose pages all have the group and
  haven't got it from another file yet, going from the file with the most pages to the one with the
  fewest. The pages that no file covers keep the group in their own bundles.

  The files are in that same order, the ones with as many pages sorted by the pages' names. The MFAs
  of each file are sorted.
  """
  @spec share(%{MapSet.t(module) => [mfa]}, %{[mfa] => non_neg_integer}, non_neg_integer) ::
          [shared_file]
  def share(groups, sizes, min_size) do
    {big_groups, small_groups} =
      Enum.split_with(groups, fn {_pages, mfas} -> Map.fetch!(sizes, mfas) >= min_size end)

    file_page_sets =
      big_groups
      |> Enum.map(fn {pages, _mfas} -> pages end)
      |> Enum.sort_by(&{-MapSet.size(&1), Enum.sort(&1)})

    mfas_by_file_page_set =
      Enum.reduce(small_groups, Map.new(big_groups), fn {pages, mfas}, acc ->
        pages
        |> list_covering_page_sets(file_page_sets)
        |> Enum.reduce(acc, fn file_pages, acc ->
          Map.update!(acc, file_pages, &(mfas ++ &1))
        end)
      end)

    Enum.map(file_page_sets, fn pages ->
      %{pages: pages, mfas: Enum.sort(mfas_by_file_page_set[pages])}
    end)
  end

  # The page sets of the files a small group of the given pages is folded into.
  defp list_covering_page_sets(pages, file_page_sets) do
    {covering_page_sets, _uncovered_pages} =
      Enum.flat_map_reduce(file_page_sets, pages, fn file_pages, uncovered_pages ->
        if MapSet.subset?(file_pages, uncovered_pages),
          do: {[file_pages], MapSet.difference(uncovered_pages, file_pages)},
          else: {[], uncovered_pages}
      end)

    covering_page_sets
  end

  defp put_page(page_modules_by_mfa, page_module, mfas, excluded_modules) do
    for {module, _function, _arity} = mfa <- mfas,
        not MapSet.member?(excluded_modules, module),
        reduce: page_modules_by_mfa do
      acc -> Map.update(acc, mfa, [page_module], &[page_module | &1])
    end
  end
end
