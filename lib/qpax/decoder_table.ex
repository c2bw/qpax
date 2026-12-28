defmodule Qpax.DecoderTable do
  @moduledoc false
  alias Qpax.Table
  # Power of two so a masked distance from split gives the tuple offset.
  @page 16
  @max 4_611_686_018_427_387_903
  # Entries form one contiguous interval [first, total). The two partial
  # pages are lists in eviction and insertion order respectively. Full pages
  # between them are tuples keyed by their first absolute index.
  @derive {Inspect, only: [:cap, :bytes, :total, :first]}
  defstruct cap: 0, bytes: 0, total: 0, first: 0, front: [], pages: %{}, split: 0, back: []

  def get(%{total: total, first: first, split: split, back: back, front: front, pages: pages}, i) do
    cond do
      i < first or i >= total ->
        throw(:dynamic_index)

      i == total - 1 and back != [] ->
        hd(back)

      i == first and front != [] ->
        hd(front)

      i >= split ->
        :lists.nth(total - i, back)

      i < split - map_size(pages) * @page ->
        :lists.nth(i - first + 1, front)

      true ->
        offset = Bitwise.band(i - split, @page - 1)
        elem(Map.fetch!(pages, i - offset), offset)
    end
  end

  def relative(t, i), do: get(t, t.total - 1 - i)
  def duplicate(t, i), do: append(t, relative(t, i))
  def put(t, k, v), do: named(t, Table.compact(k), v)
  # A referenced name is already in static or compact table storage.
  def named(t, k, v), do: append(t, {k, Table.compact(v)})
  def resize(t, n), do: trim(%{t | cap: n}, n)
  defp append(t, _) when t.total >= @max, do: throw(:integer_limit)

  defp append(t, f) do
    size = Table.size(f)
    if size > t.cap, do: throw(:oversize)
    insert(t, f, t.bytes + size)
  end

  # Combine the common FIFO removal and insertion in one immutable update.
  defp insert(%{front: [{k, v} | rest]} = t, f, bytes)
       when bytes > t.cap and bytes - 32 - byte_size(k) - byte_size(v) <= t.cap and
              t.total - t.split < @page do
    %{
      t
      | first: t.first + 1,
        front: rest,
        bytes: bytes - 32 - byte_size(k) - byte_size(v),
        total: t.total + 1,
        back: [f | t.back]
    }
  end

  defp insert(t, f, bytes) when bytes > t.cap do
    size = bytes - t.bytes
    t = trim(t, t.cap - size)
    insert(t, f, t.bytes + size)
  end

  defp insert(t, f, bytes) when t.total - t.split == @page do
    page = List.to_tuple(:lists.reverse(t.back))

    %{
      t
      | total: t.total + 1,
        bytes: bytes,
        pages: Map.put(t.pages, t.split, page),
        split: t.total,
        back: [f]
    }
  end

  defp insert(t, f, bytes), do: %{t | total: t.total + 1, bytes: bytes, back: [f | t.back]}

  defp trim(t, n) when t.bytes <= n, do: t

  defp trim(%{front: [old | tail]} = t, n) do
    trim(%{t | front: tail, bytes: t.bytes - Table.size(old), first: t.first + 1}, n)
  end

  defp trim(t, n) when map_size(t.pages) > 0 do
    {page, pages} = Map.pop!(t.pages, t.first)
    trim(%{t | front: Tuple.to_list(page), pages: pages}, n)
  end

  defp trim(t, n), do: trim(%{t | front: :lists.reverse(t.back), back: [], split: t.total}, n)

  # For invariant checks outside the codec.
  def rows(t), do: Map.new(t.first..(t.total - 1)//1, fn i -> {i, get(t, i)} end)
end
