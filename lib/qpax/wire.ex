defmodule Qpax.Wire do
  @moduledoc false
  import Bitwise
  alias Qpax.Huffman
  @external_resource Path.join(__DIR__, "static.tsv")
  @entries File.stream!(@external_resource)
           |> Enum.map(fn line ->
             String.split(String.trim_trailing(line, "\n"), "\t") |> List.to_tuple()
           end)
           |> List.to_tuple()
  @exact Map.new(Enum.with_index(Tuple.to_list(@entries)))
  @names Map.new(Enum.reverse(Enum.with_index(Tuple.to_list(@entries))), fn {{k, _}, i} ->
           {k, i}
         end)
  def entries, do: @entries
  def exact(pair), do: @exact[pair]
  def name(k), do: @names[k]
  def entry(i) when i in 0..98, do: elem(@entries, i)
  def entry(_), do: throw(:static_index)
  @max (1 <<< 62) - 1
  def uint(tag, width, n) when n in 0..@max do
    mask = (1 <<< width) - 1

    cond do
      n < mask -> <<tag + n>>
      n < mask + 128 -> <<tag + mask, n - mask>>
      n < mask + 16384 -> <<tag + mask, bor(n - mask, 128), (n - mask) >>> 7>>
      true -> <<tag + mask, tail(n - mask)::binary>>
    end
  end

  defp tail(n) when n < 128, do: <<n>>
  defp tail(n), do: <<bor(n, 128), tail(n >>> 7)::binary>>

  def read(<<b, r::binary>>, width) do
    mask = (1 <<< width) - 1

    case band(b, mask) do
      ^mask -> extend(r, mask, 0)
      n -> {n, r}
    end
  end

  def read("", _), do: throw({:need, 1})
  defp extend(_, _, 63), do: throw(:integer_limit)
  defp extend("", _, _), do: throw({:need, 1})

  defp extend(<<more::1, x::7, r::binary>>, n, k) do
    if x > (@max - n) >>> k, do: throw(:integer_limit)
    v = n + (x <<< k)
    if more == 1, do: extend(r, v, k + 7), else: {v, r}
  end

  # room is the space left in the table for this string, if it is destined for one.
  # Checking the declared length avoids buffering an insert that must fail.
  def str(bin, width \\ 7, room \\ nil) do
    {len, data} = read(bin, width)
    if len > 16_777_216, do: throw(:string_limit)
    huffman = band(:binary.first(bin), 1 <<< width) != 0
    if room != nil and shortest(len, huffman) > room, do: throw(:oversize)
    if len > byte_size(data), do: throw({:need, len - byte_size(data)})
    <<payload::binary-size(^len), r::binary>> = data

    if huffman do
      case Huffman.decode(payload) do
        {:ok, s} -> {s, r}
        {:error, e} -> throw(e)
      end
    else
      {payload, r}
    end
  end

  # Fewest octets a string can decode to. Huffman codes have at most 30 bits,
  # and up to 7 bits are padding.
  defp shortest(len, false), do: len
  defp shortest(0, true), do: 0
  defp shortest(len, true), do: div(8 * len - 7 + 29, 30)

  def literal(s, mode, tag \\ 0, w \\ 7) do
    prefix = uint(tag, w, byte_size(s))

    if mode == :raw do
      [prefix, s]
    else
      h = Huffman.encode(s)
      hp = uint(tag + (1 <<< w), w, byte_size(h))

      if mode == :huffman or byte_size(hp) + byte_size(h) < byte_size(prefix) + byte_size(s),
        do: [hp, h],
        else: [prefix, s]
    end
  end

  def prefix(ric, base, max_size) do
    encoded = if ric == 0, do: 0, else: rem(ric, 2 * div(max_size, 32)) + 1

    [
      uint(0, 8, encoded),
      if(base >= ric, do: uint(0, 7, base - ric), else: uint(128, 7, ric - base - 1))
    ]
  end

  def parse(<<e, sign::1, d::7, body::binary>>, max_size, total) when e < 255 and d < 127 do
    ric = reconstruct(e, div(max_size, 32), total)
    base = if sign == 0, do: ric + d, else: ric - d - 1
    if base < 0, do: throw(:negative_base)
    {ric, base, body}
  end

  def parse(bin, max_size, total) do
    {encoded, t} = read(bin, 8)
    {delta, body} = read(t, 7)
    ric = reconstruct(encoded, div(max_size, 32), total)
    base = if :binary.first(t) < 128, do: ric + delta, else: ric - delta - 1
    if base < 0, do: throw(:negative_base)
    {ric, base, body}
  end

  defp reconstruct(0, _, _), do: 0

  defp reconstruct(e, m, total) do
    range = 2 * m
    if e > range, do: throw(:ric)
    upper = total + m
    guess = upper - rem(upper, range) + e - 1
    value = if guess > upper, do: guess - range, else: guess
    if value <= 0, do: throw(:ric)
    value
  end

  def error(context, reason) do
    code = Map.fetch!(%{section: 512, encoder: 513, decoder: 514}, context)

    scope =
      if context == :section and reason in [:integer_limit, :string_limit],
        do: :stream,
        else: :connection

    {:error, %{code: code, scope: scope, context: context, reason: reason}}
  end
end
