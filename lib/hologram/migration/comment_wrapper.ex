defmodule Hologram.Migration.CommentWrapper do
  @moduledoc false

  # Wraps the comment lines of formatted code at a line length. The formatter puts each comment
  # at its code's indentation but never touches its text, so the generator runs this on its
  # formatted output and every comment it writes fits the project's line length.
  #
  # A comment line `<indent># <text>` over the line length is split at the runs of spaces
  # between its words, each line it becomes starting with the same `<indent># `. Prose continues
  # where its text starts. A row, a comment whose text starts with two or more spaces, belongs
  # to a list, the run of rows around it at one indentation, and continues at the list's
  # description column: the smallest column right after a row's marker, a run of two or more
  # spaces followed by `- `. When no row has a marker, or that column leaves fewer than
  # @min_description_width columns, a row continues at its own indent + @row_hang instead. No
  # line breaks before a word that is exactly `-`, so no continuation line reads as a new row,
  # and a row doesn't break inside its leading indent or its marker. A padded row whose call,
  # padding and first description word don't fit on a line together has its padding cut to two
  # spaces. A word longer than the room left goes on a line of its own and overflows.

  @min_description_width 20

  @row_hang 4

  @doc """
  Returns the given code text with each comment line that starts its line and runs over the
  given line length wrapped to fit it, where its words allow. Other lines stay as they are, and
  so does text that doesn't parse.
  """
  @spec wrap(String.t(), pos_integer) :: String.t()
  def wrap(text, line_length) do
    lines = String.split(text, "\n")
    comment_lines = comment_line_numbers(text, lines)

    lines
    |> Enum.with_index(1)
    |> Enum.map(fn {line, number} ->
      if MapSet.member?(comment_lines, number), do: {:comment, parse_comment(line)}, else: line
    end)
    |> Enum.chunk_by(&list_key/1)
    |> Enum.flat_map(&wrap_chunk(&1, line_length))
    |> Enum.join("\n")
  end

  defp add_segment([], {_kind, string}, _role), do: [{"", string}]

  defp add_segment([{separator, unit} | units], {:space, run}, role) do
    if break_point?(role) do
      [{run, ""}, {separator, unit} | units]
    else
      [{separator, unit <> run} | units]
    end
  end

  defp add_segment([{separator, unit} | units], {:word, word}, _role),
    do: [{separator, unit <> word} | units]

  defp break_point?(:row_indent), do: false

  defp break_point?(:marker), do: false

  defp break_point?({:word, "-"}), do: false

  defp break_point?(_next), do: true

  # Text that doesn't parse, as a custom format can give, has no comments to find, so it's
  # written as it is and the compile that follows says what's wrong.
  defp comment_line_numbers(text, lines) do
    comments =
      case Code.string_to_quoted_with_comments(text, emit_warnings: false) do
        {:ok, _ast, comments} -> comments
        {:error, _reason} -> []
      end

    line_tuple = List.to_tuple(lines)

    for %{line: number, column: column} <- comments,
        line = elem(line_tuple, number - 1),
        column == leading_whitespace_length(line) + 1,
        into: MapSet.new(),
        do: number
  end

  # The column in the text right after the row's marker, or nil when it has none.
  defp description_column(text, row_indent) do
    {_row_indent, rest} = String.split_at(text, row_indent)

    case Regex.split(~r/ {2,}- /u, rest, parts: 2, include_captures: true) do
      [before, marker, _description] -> row_indent + String.length(before <> marker)
      [_rest] -> nil
    end
  end

  defp fill([first | rest], prefix, hang, line_length) do
    continuation = prefix <> String.duplicate(" ", hang)

    {lines, current} =
      Enum.reduce(rest, {[], prefix <> first}, fn {separator, unit}, {lines, current} ->
        joined = current <> separator <> unit

        if String.length(joined) <= line_length do
          {lines, joined}
        else
          {[current | lines], continuation <> unit}
        end
      end)

    Enum.reverse([current | lines])
  end

  defp hang(%{row_indent: nil}, _list_column, _line_length), do: 0

  defp hang(%{row_indent: row_indent}, nil, _line_length), do: row_indent + @row_hang

  defp hang(%{row_indent: row_indent, prefix: prefix}, list_column, line_length) do
    if line_length - String.length(prefix) - list_column < @min_description_width do
      row_indent + @row_hang
    else
      list_column
    end
  end

  defp leading_whitespace_length(line) do
    [whitespace] = Regex.run(~r/^[ \t]*/, line)
    String.length(whitespace)
  end

  # Rows at one indentation form a list, any other line stands alone.
  defp list_key({:comment, %{row_indent: row_indent, indent: indent}}) when row_indent != nil,
    do: {:list, indent}

  defp list_key(line), do: {:line, make_ref(), line}

  defp parse_comment(line) do
    [_line, indent, rest] = Regex.run(~r/^([ \t]*)#(.*)$/su, line)

    {prefix, text} =
      case rest do
        " " <> text -> {indent <> "# ", text}
        text -> {indent <> "#", text}
      end

    [spaces] = Regex.run(~r/^ */, text)
    row_indent = if byte_size(spaces) >= 2, do: byte_size(spaces)

    %{
      line: line,
      indent: indent,
      prefix: prefix,
      text: text,
      row_indent: row_indent,
      description_column: row_indent && description_column(text, row_indent)
    }
  end

  # What a run of spaces is to the break rule: a row's leading indent, the run right after its
  # marker's dash, or the run before the given next segment.
  defp segment_role({:word, _word}, _index, _position, _marker_start, _segments), do: nil

  defp segment_role({:space, _run}, 0, _position, _marker_start, _segments), do: :row_indent

  defp segment_role({:space, _run}, index, position, marker_start, segments) do
    if marker_start != nil and position == marker_start + 1 do
      :marker
    else
      Enum.at(segments, index + 1)
    end
  end

  # The text split into units no line breaks inside, each after the run of spaces before it,
  # the first unit holding a row's leading indent. A trailing run of spaces is dropped.
  defp units(text, comment) do
    segments =
      ~r/ +|[^ ]+/u
      |> Regex.scan(text)
      |> Enum.map(fn [segment] ->
        if String.starts_with?(segment, " "), do: {:space, segment}, else: {:word, segment}
      end)
      |> Enum.reverse()
      |> Enum.drop_while(&match?({:space, _run}, &1))
      |> Enum.reverse()

    marker_start = comment.description_column && comment.description_column - 2

    {units, _position} =
      segments
      |> Enum.with_index()
      |> Enum.reduce({[], 0}, fn {{_kind, string} = segment, index}, {units, position} ->
        role = segment_role(segment, index, position, marker_start, segments)
        {add_segment(units, segment, role), position + String.length(string)}
      end)

    [{"", first} | rest] = Enum.reverse(units)
    [first | rest]
  end

  defp wrap_chunk([{:comment, %{row_indent: row_indent}} | _rest] = rows, line_length)
       when row_indent != nil do
    list_column =
      rows
      |> Enum.map(fn {:comment, row} -> row.description_column end)
      |> Enum.reject(&is_nil/1)
      |> Enum.min(fn -> nil end)

    Enum.flat_map(rows, fn {:comment, row} ->
      wrap_comment(row, hang(row, list_column, line_length), line_length)
    end)
  end

  defp wrap_chunk([{:comment, comment}], line_length),
    do: wrap_comment(comment, hang(comment, nil, line_length), line_length)

  defp wrap_chunk([line], _line_length), do: [line]

  defp wrap_comment(%{line: line, prefix: prefix, text: text} = comment, hang, line_length) do
    if String.length(line) <= line_length or String.trim(text) == "" do
      [line]
    else
      lines = fill(units(text, comment), prefix, hang, line_length)
      unpadded = unpad(comment)

      if unpadded.text != text and overflows(lines, line_length) > 0,
        do:
          fewer_overflows(
            lines,
            fill(units(unpadded.text, unpadded), prefix, hang, line_length),
            line_length
          ),
        else: lines
    end
  end

  defp fewer_overflows(lines, unpadded_lines, line_length) do
    if overflows(unpadded_lines, line_length) < overflows(lines, line_length),
      do: unpadded_lines,
      else: lines
  end

  defp overflows(lines, line_length), do: Enum.count(lines, &(String.length(&1) > line_length))

  # The row with the run of spaces before its marker cut to two, for a padded row whose call,
  # padding and first description word don't fit on a line together.
  defp unpad(%{description_column: nil} = comment), do: comment

  defp unpad(%{text: text, row_indent: row_indent} = comment) do
    {indent, rest} = String.split_at(text, row_indent)
    unpadded_text = indent <> Regex.replace(~r/ {2,}- /u, rest, "  - ", global: false)

    %{
      comment
      | text: unpadded_text,
        description_column: description_column(unpadded_text, row_indent)
    }
  end
end
