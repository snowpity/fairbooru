defmodule PhilomenaWeb.ArchiveMediaRange do
  @moduledoc false
  import Plug.Conn, only: [get_req_header: 2]

  def select(conn, method, size) do
    # Range only applies to GET. We don't emit a public validator, so no
    # If-Range can establish that the client already has this representation.
    case {method, get_req_header(conn, "if-range"), get_req_header(conn, "range")} do
      {"GET", [], [range]} -> parse(range, size)
      {"GET", [], [_, _ | _]} -> :unsatisfiable
      _ -> {200, 0, size - 1}
    end
  end

  defp parse(range, size) do
    case String.split(range, "=", parts: 2) do
      [unit, spec] when byte_size(unit) == 5 ->
        if String.downcase(unit) == "bytes", do: bytes(spec, size), else: {200, 0, size - 1}

      _ ->
        {200, 0, size - 1}
    end
  end

  defp bytes(spec, size) do
    case Regex.run(~r/\A([0-9]{0,19})-([0-9]{0,19})\z/, spec, capture: :all_but_first) do
      ["", suffix] when suffix not in ["", "0"] and size > 0 ->
        interval(max(0, size - String.to_integer(suffix)), size - 1)

      [first, last] when first != "" ->
        last = if last == "", do: size - 1, else: min(String.to_integer(last), size - 1)
        interval(String.to_integer(first), last)

      _ ->
        :unsatisfiable
    end
  end

  defp interval(first, last) when first <= last, do: {206, first, last}
  defp interval(_, _), do: :unsatisfiable
end
