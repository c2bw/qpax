defmodule Qpax.Table do
  @moduledoc false
  @derive {Inspect, only: [:cap, :bytes, :total]}
  defstruct cap: 0, bytes: 0, total: 0, rows: %{}, exact: %{}, names: %{}
  def size({k, v}), do: 32 + byte_size(k) + byte_size(v)
  def get(t, i), do: Map.get(t.rows, i) || throw(:dynamic_index)

  # A slice keeps the whole received buffer alive. Copying past this bound limits
  # an entry to four times its accounted size, which includes 32 octets overhead.
  def compact(b) do
    if :binary.referenced_byte_size(b) > 4 * byte_size(b) + 64, do: :binary.copy(b), else: b
  end

  def put(t, {k, v} = pair, guard) do
    cost = size(pair)
    if cost > t.cap, do: throw(:oversize)
    if t.total >= 4_611_686_018_427_387_903, do: throw(:integer_limit)
    t = trim(t, cost, guard)
    i = t.total
    k = compact(k)
    item = {k, compact(v)}

    %{
      t
      | total: i + 1,
        bytes: t.bytes + cost,
        rows: Map.put(t.rows, i, item),
        exact: Map.put(t.exact, item, i),
        names: Map.put(t.names, k, i)
    }
  end

  def resize(t, n, guard), do: trim(%{t | cap: n}, 0, guard)
  defp trim(t, n, _) when t.bytes + n <= t.cap, do: t

  defp trim(t, n, guard) do
    i = t.total - map_size(t.rows)
    if not guard.(i), do: throw(:protected)
    {k, _} = old = get(t, i)

    trim(
      %{
        t
        | bytes: t.bytes - size(old),
          rows: Map.delete(t.rows, i),
          names: forget(t.names, k, i),
          exact: forget(t.exact, old, i)
      },
      n,
      guard
    )
  end

  defp forget(m, k, i), do: if(m[k] == i, do: Map.delete(m, k), else: m)
end
