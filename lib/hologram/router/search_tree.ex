defmodule Hologram.Router.SearchTree do
  @moduledoc false

  alias Hologram.Router.SearchTree

  defmodule Node do
    @moduledoc false

    defstruct value: nil, children: %{}

    @type t :: %__MODULE__{value: module | nil, children: %{String.t() => __MODULE__.t()}}
  end

  @doc """
  Adds route info for the given URL path to the search tree by creating all nodes related to that URL path.
  """
  @spec add_route(SearchTree.Node.t(), String.t(), module) :: SearchTree.Node.t()
  def add_route(search_tree, url_path, page_module) do
    url_path_segments = url_path_segments(url_path)
    insert_node(search_tree, url_path_segments, page_module)
  end

  @doc """
  Matches the given URL path against the search tree.

  A leading slash and a single trailing slash are ignored. A path with any other empty segment,
  like "/users//alice", matches no route.

  Static segments are tried before param segments. When the static branch has no route for the path,
  the param branch is tried instead.
  """
  @spec match_route(SearchTree.Node.t(), String.t()) :: atom | false
  def match_route(search_tree, url_path) do
    url_path_segments =
      url_path
      |> String.split("/")
      |> drop_leading_empty_segment()
      |> drop_trailing_empty_segment()

    if "" in url_path_segments do
      false
    else
      find_node(search_tree, url_path_segments) || false
    end
  end

  defp drop_leading_empty_segment(["" | tail]), do: tail

  defp drop_leading_empty_segment(segments), do: segments

  defp drop_trailing_empty_segment([]), do: []

  defp drop_trailing_empty_segment(segments) do
    if List.last(segments) == "" do
      List.delete_at(segments, -1)
    else
      segments
    end
  end

  defp find_node(current_node, tree_path)

  defp find_node(%{value: nil}, []), do: false

  defp find_node(%{value: value}, []), do: value

  defp find_node(%{children: children}, ["*" | tail]) do
    find_in_child(children["*"], tail)
  end

  defp find_node(%{children: children}, [head | tail]) do
    find_in_child(children[head], tail) || find_in_child(children["*"], tail)
  end

  defp find_in_child(nil, _tree_path), do: nil

  defp find_in_child(child, tree_path), do: find_node(child, tree_path)

  defp insert_node(current_node, tree_path, value)

  defp insert_node(current_node, [], value) do
    %{current_node | value: value}
  end

  defp insert_node(%{children: children} = current_node, [head | tail], value) do
    child = children[head] || %SearchTree.Node{}
    new_children = Map.put(children, head, insert_node(child, tail, value))
    %{current_node | children: new_children}
  end

  defp url_path_segments(url_path) do
    url_path
    |> String.split("/")
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn segment ->
      if String.starts_with?(segment, ":") do
        "*"
      else
        segment
      end
    end)
  end
end
