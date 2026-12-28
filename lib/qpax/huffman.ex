defmodule Qpax.Huffman do
  @moduledoc false
  import Bitwise
  @external_resource Path.join(__DIR__, "codes.tsv")
  @alphabet File.stream!(@external_resource)
            |> Enum.map(fn row ->
              [sym, hex, width] = String.split(row)
              len = String.to_integer(width)
              {<<String.to_integer(hex, 16)::size(len)>>, String.to_integer(sym)}
            end)
  @bits List.to_tuple(Enum.map(@alphabet, &elem(&1, 0)))
  @spec encode(binary) :: binary
  def encode(bytes), do: write(bytes, <<>>)

  defp write(<<x, y, t::binary>>, buf),
    do: write(t, <<buf::bitstring, elem(@bits, x)::bitstring, elem(@bits, y)::bitstring>>)

  defp write(<<x>>, buf), do: write(<<>>, <<buf::bitstring, elem(@bits, x)::bitstring>>)
  defp write("", buf), do: <<buf::bitstring, 255::size(band(-bit_size(buf), 7))>>

  # Each nibble completes at most one symbol. State is the unfinished prefix.
  prefixes =
    for {code, _} <- @alphabet, i <- 0..(bit_size(code) - 1), uniq: true do
      <<p::bits-size(^i), _::bits>> = code
      p
    end

  ids = Map.new(Enum.with_index(prefixes))
  leaves = Map.new(@alphabet)

  @accept List.to_tuple(
            for p <- prefixes, do: bit_size(p) <= 7 and p == <<255::size(bit_size(p))>>
          )
  @dfa List.to_tuple(
         for p <- prefixes, n <- 0..15 do
           {rest, symbol} =
             Enum.reduce(3..0//-1, {p, nil}, fn k, {r, s} ->
               key = <<r::bits, n >>> k::1>>

               case leaves[key] do
                 nil -> {key, s}
                 x -> {<<>>, x}
               end
             end)

           {ids[rest], symbol}
         end
       )
  @spec decode(binary) :: {:ok, binary} | {:error, :invalid_huffman}
  def decode(data), do: scan(data, 0, <<>>)

  defp scan("", state, buf) do
    if elem(@accept, state), do: {:ok, buf}, else: {:error, :invalid_huffman}
  end

  defp scan(<<n::4, t::bits>>, state, buf) do
    case elem(@dfa, 16 * state + n) do
      {_, 256} -> {:error, :invalid_huffman}
      {next, nil} -> scan(t, next, buf)
      {next, b} -> scan(t, next, <<buf::binary, b>>)
    end
  end
end
