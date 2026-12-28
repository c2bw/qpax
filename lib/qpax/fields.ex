defmodule Qpax.Fields do
  @moduledoc false
  import Bitwise
  import Qpax.Wire
  alias Qpax.Table
  @static entries()
  def raw(fields), do: append(fields, <<0, 0>>)
  defp append([], buf), do: buf

  for {{k, v}, idx} <- Enum.with_index(Tuple.to_list(@static)) do
    bytes = uint(192, 6, idx)

    defp append([{unquote(k), unquote(v)} | xs], buf),
      do: append(xs, <<buf::binary, unquote(bytes)::binary>>)
  end

  for k <- Enum.uniq(Enum.map(Tuple.to_list(@static), &elem(&1, 0))) do
    bytes = uint(80, 4, name(k))

    defp append([{unquote(k), v} | xs], buf) when byte_size(v) < 127,
      do: append(xs, <<buf::binary, unquote(bytes)::binary, byte_size(v), v::binary>>)
  end

  defp append([{k, v} | xs], buf) when byte_size(k) in 7..134 and byte_size(v) < 127,
    do: append(xs, <<buf::binary, 39, byte_size(k) - 7, k::binary, byte_size(v), v::binary>>)

  defp append([x | xs], buf),
    do: append(xs, <<buf::binary, IO.iodata_to_binary(single(x, :raw))::binary>>)

  def single({k, v, :never}, mode), do: plain(k, v, true, mode)

  def single({k, v} = p, mode) do
    case exact(p) do
      nil -> plain(k, v, false, mode)
      i -> uint(192, 6, i)
    end
  end

  defp plain(k, v, n, mode) do
    key =
      case name(k) do
        nil -> literal(k, mode, if(n, do: 48, else: 32), 3)
        i -> uint(if(n, do: 112, else: 80), 4, i)
      end

    [key, literal(v, mode)]
  end

  def decode(body, base, ric, table, limits),
    do: loop(body, base, ric, table, limits.fields, limits.size, 0, [])

  defp loop(_, _, _, _, _, left, _, _) when left < 0, do: throw({:limit, :size})
  defp loop("", _, ric, _, _, _, ric, out), do: Enum.reverse(out)
  defp loop("", _, _, _, _, _, _, _), do: throw(:ric)
  defp loop(_, _, _, _, 0, _, _, _), do: throw({:limit, :fields})

  # Keep the byte and field budgets on every recursive step, including fast paths.
  defp loop(<<i, tail::binary>>, b, r, t, count, left, seen, out) when i in 192..254 do
    f = elem(@static, i - 192)
    loop(tail, b, r, t, count - 1, left - Table.size(f), seen, [f | out])
  end

  defp loop(<<2::2, i::6, tail::binary>>, b, r, t, count, left, seen, out)
       when i < 63 and b - i <= r do
    f = Qpax.DecoderTable.get(t, b - i - 1)
    loop(tail, b, r, t, count - 1, left - Table.size(f), max(seen, b - i), [f | out])
  end

  defp loop(<<1::4, i::4, tail::binary>>, b, r, t, count, left, seen, out)
       when i < 15 and b + i < r do
    f = Qpax.DecoderTable.get(t, b + i)
    loop(tail, b, r, t, count - 1, left - Table.size(f), max(seen, b + i + 1), [f | out])
  end

  defp loop(
         <<39, x, k::binary-size(x + 7), l, v::binary-size(l), tail::binary>>,
         b,
         r,
         t,
         count,
         left,
         seen,
         out
       )
       when x < 128 and l < 127 do
    loop(tail, b, r, t, count - 1, left - 39 - x - l, seen, [{k, v} | out])
  end

  defp loop(bin, b, r, t, count, left, seen, out) do
    {field, rest, ref} = line(bin, b, t)
    if ref > r, do: throw(:ric)
    cost = 32 + byte_size(elem(field, 0)) + byte_size(elem(field, 1))
    loop(rest, b, r, t, count - 1, left - cost, max(seen, ref), [field | out])
  end

  # Static fields have a known expansion cost. Charge it before recursing.
  def quick(_, _, _, n) when n < 0, do: throw({:limit, :size})
  def quick("", acc, _, _), do: :lists.reverse(acc)
  def quick(_, _, 0, _), do: throw({:limit, :fields})
  @costs List.to_tuple(Enum.map(Tuple.to_list(@static), &Table.size/1))
  def quick(<<i, t::binary>>, a, c, n) when i in 192..254,
    do: quick(t, [elem(@static, i - 192) | a], c - 1, n - elem(@costs, i - 192))

  def quick(<<255, x, t::binary>>, a, c, n) when x < 36,
    do: quick(t, [elem(@static, x + 63) | a], c - 1, n - elem(@costs, x + 63))

  def quick(<<h, l, v::binary-size(l), t::binary>>, a, c, n) when h in 80..94 and l < 127 do
    k = elem(elem(@static, h - 80), 0)
    quick(t, [{k, v} | a], c - 1, n - 32 - byte_size(k) - l)
  end

  def quick(<<95, x, l, v::binary-size(l), t::binary>>, a, c, n) when x < 84 and l < 127 do
    k = elem(elem(@static, x + 15), 0)
    quick(t, [{k, v} | a], c - 1, n - 32 - byte_size(k) - l)
  end

  def quick(<<39, x, k::binary-size(x + 7), l, v::binary-size(l), t::binary>>, a, c, n)
      when x < 128 and l < 127, do: quick(t, [{k, v} | a], c - 1, n - 39 - x - l)

  def quick(bin, a, c, n) do
    {f, t, 0} = line(bin, 0, %Qpax.DecoderTable{})
    quick(t, [f | a], c - 1, n - 32 - byte_size(elem(f, 0)) - byte_size(elem(f, 1)))
  end

  def line(<<h, _::binary>> = bin, b, t) do
    cond do
      h >= 128 ->
        {i, r} = read(bin, 6)
        if h >= 192, do: {entry(i), r, 0}, else: {Qpax.DecoderTable.get(t, b - i - 1), r, b - i}

      h >= 64 ->
        {i, r} = read(bin, 4)

        {p, ref} =
          if band(h, 16) > 0,
            do: {entry(i), 0},
            else: {Qpax.DecoderTable.get(t, b - i - 1), b - i}

        value(elem(p, 0), r, ref, band(h, 32))

      h >= 32 ->
        {k, r} = str(bin, 3)
        value(k, r, 0, band(h, 16))

      h >= 16 ->
        {i, r} = read(bin, 4)
        {Qpax.DecoderTable.get(t, b + i), r, b + i + 1}

      true ->
        {i, r} = read(bin, 3)
        value(elem(Qpax.DecoderTable.get(t, b + i), 0), r, b + i + 1, band(h, 8))
    end
  end

  defp value(k, r, ref, n) do
    {v, tail} = str(r)
    {if(n == 0, do: {k, v}, else: {k, v, :never}), tail, ref}
  end
end
