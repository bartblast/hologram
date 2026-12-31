defmodule Hologram.Compiler.SharedPageCodeTest do
  use Hologram.Test.BasicCase, async: true

  import Bitwise
  import Hologram.Compiler.SharedPageCode

  @min_size 100

  @mfa_1 {ModuleA, :fun_1, 0}
  @mfa_2 {ModuleA, :fun_2, 1}
  @mfa_3 {ModuleB, :fun_3, 0}
  @mfa_4 {ModuleC, :fun_4, 2}

  @pages [PageA, PageB, PageC, PageD, PageE, PageF, PageG, PageH]

  # Takes the groups as {pages, MFAs, size}.
  defp share_groups(groups) do
    mfas_by_page_set = Map.new(groups, fn {pages, mfas, _size} -> {MapSet.new(pages), mfas} end)
    sizes = Map.new(groups, fn {_pages, mfas, size} -> {mfas, size} end)

    share(mfas_by_page_set, sizes, @min_size)
  end

  defp shared_file(pages, mfas), do: %{pages: MapSet.new(pages), mfas: mfas}

  describe "group/2" do
    test "no pages" do
      assert group(%{}, MapSet.new()) == %{}
    end

    test "groups the functions listed by the same pages, sorted" do
      mfas_by_page = %{
        PageA => [@mfa_3, @mfa_1, @mfa_4],
        PageB => [@mfa_1, @mfa_2, @mfa_3, @mfa_4],
        PageC => [@mfa_4, @mfa_2]
      }

      assert group(mfas_by_page, MapSet.new()) == %{
               MapSet.new([PageA, PageB]) => [@mfa_1, @mfa_3],
               MapSet.new([PageA, PageB, PageC]) => [@mfa_4],
               MapSet.new([PageB, PageC]) => [@mfa_2]
             }
    end

    test "leaves out functions only one page lists" do
      mfas_by_page = %{PageA => [@mfa_1, @mfa_2], PageB => [@mfa_1, @mfa_3]}

      assert group(mfas_by_page, MapSet.new()) == %{MapSet.new([PageA, PageB]) => [@mfa_1]}
    end

    test "leaves out functions of the excluded modules" do
      mfas_by_page = %{
        PageA => [@mfa_1, @mfa_2, @mfa_3, @mfa_4],
        PageB => [@mfa_1, @mfa_2, @mfa_3, @mfa_4]
      }

      assert group(mfas_by_page, MapSet.new([ModuleA, ModuleC])) == %{
               MapSet.new([PageA, PageB]) => [@mfa_3]
             }
    end
  end

  describe "page_mfas/3" do
    test "drops the functions of the page's shared files, keeping the order of the rest" do
      shared_files = [
        shared_file([PageA, PageB, PageC], [@mfa_2]),
        shared_file([PageA, PageB], [@mfa_3])
      ]

      assert page_mfas(PageA, [@mfa_4, @mfa_3, @mfa_2, @mfa_1], shared_files) == [@mfa_4, @mfa_1]
    end

    test "keeps the functions of files the page doesn't load" do
      shared_files = [shared_file([PageB, PageC], [@mfa_1])]

      assert page_mfas(PageA, [@mfa_1, @mfa_2], shared_files) == [@mfa_1, @mfa_2]
    end
  end

  describe "share/3" do
    test "no groups" do
      assert share_groups([]) == []
    end

    test "raises when a group has no size" do
      groups = %{MapSet.new([PageA, PageB]) => [@mfa_1]}

      assert_raise KeyError, fn -> share(groups, %{}, @min_size) end
    end

    test "makes a file of a group whose size is the bound, not of one under it" do
      groups = [
        {[PageA, PageB], [@mfa_1], @min_size},
        {[PageC, PageD], [@mfa_2], @min_size - 1}
      ]

      assert share_groups(groups) == [shared_file([PageA, PageB], [@mfa_1])]
    end

    test "sorts the files by the number of pages, the biggest first, then by the page names" do
      groups = [
        {[PageB, PageC], [@mfa_1], 100},
        {[PageA, PageD], [@mfa_2], 100},
        {[PageB, PageC, PageD], [@mfa_3], 100}
      ]

      expected = [
        shared_file([PageB, PageC, PageD], [@mfa_3]),
        shared_file([PageA, PageD], [@mfa_2]),
        shared_file([PageB, PageC], [@mfa_1])
      ]

      assert share_groups(groups) == expected
    end

    test "folds a small group into a file whose pages all have it, keeping the MFAs sorted" do
      groups = [
        {[PageA, PageB], [@mfa_2, @mfa_4], 100},
        {[PageA, PageB, PageC], [@mfa_1, @mfa_3], 10}
      ]

      assert share_groups(groups) == [
               shared_file([PageA, PageB], [@mfa_1, @mfa_2, @mfa_3, @mfa_4])
             ]
    end

    test "folds a small group into several files that have no page in common" do
      groups = [
        {[PageA, PageB], [@mfa_1], 100},
        {[PageC, PageD], [@mfa_2], 100},
        {[PageA, PageB, PageC, PageD], [@mfa_3], 10}
      ]

      assert share_groups(groups) == [
               shared_file([PageA, PageB], [@mfa_1, @mfa_3]),
               shared_file([PageC, PageD], [@mfa_2, @mfa_3])
             ]
    end

    test "folds a small group into the file with the most pages when files have a page in common" do
      groups = [
        {[PageA, PageB], [@mfa_1], 100},
        {[PageB, PageC, PageD], [@mfa_2], 100},
        {[PageA, PageB, PageC, PageD], [@mfa_3], 10}
      ]

      assert share_groups(groups) == [
               shared_file([PageB, PageC, PageD], [@mfa_2, @mfa_3]),
               shared_file([PageA, PageB], [@mfa_1])
             ]
    end

    test "doesn't fold a small group into a file with a page that doesn't have it" do
      groups = [
        {[PageA, PageB, PageC], [@mfa_1], 100},
        {[PageA, PageB], [@mfa_2], 10}
      ]

      assert share_groups(groups) == [shared_file([PageA, PageB, PageC], [@mfa_1])]
    end

    test "doesn't fold small groups into each other" do
      groups = [
        {[PageA, PageB], [@mfa_1], 60},
        {[PageA, PageB, PageC], [@mfa_2], 60}
      ]

      assert share_groups(groups) == []
    end
  end

  describe "group/2, share/3 and page_mfas/3 together" do
    setup do
      # There's a function for each set of pages: the bits of its number, which is its arity here, say
      # which pages list it.
      mfas_by_page =
        @pages
        |> Enum.with_index()
        |> Map.new(fn {page_module, index} ->
          {page_module,
           for(number <- 1..255, (number &&& 1 <<< index) != 0, do: {ModuleA, :fun, number})}
        end)

      [mfas_by_page: mfas_by_page]
    end

    defp share_pages(mfas_by_page) do
      groups = group(mfas_by_page, MapSet.new())

      sizes =
        Map.new(groups, fn {_pages, [{ModuleA, :fun, number}] = mfas} ->
          {mfas, if(rem(number, 5) == 3, do: @min_size, else: 1)}
        end)

      share(groups, sizes, @min_size)
    end

    test "each page gets each function it lists once, and no other", %{mfas_by_page: mfas_by_page} do
      shared_files = share_pages(mfas_by_page)

      # PageA, PageB, PageE and PageF list this one, and get it from two files.
      assert Enum.count(shared_files, &({ModuleA, :fun, 0b110011} in &1.mfas)) == 2

      for {page_module, mfas} <- mfas_by_page do
        own_mfas = page_mfas(page_module, mfas, shared_files)

        shared_mfas =
          shared_files
          |> Enum.filter(&MapSet.member?(&1.pages, page_module))
          |> Enum.flat_map(& &1.mfas)

        assert Enum.sort(own_mfas ++ shared_mfas) == Enum.sort(mfas)
      end
    end

    test "the order of the pages' lists doesn't matter", %{mfas_by_page: mfas_by_page} do
      reversed_mfas_by_page =
        Map.new(mfas_by_page, fn {page_module, mfas} -> {page_module, Enum.reverse(mfas)} end)

      assert share_pages(reversed_mfas_by_page) == share_pages(mfas_by_page)
    end
  end
end
