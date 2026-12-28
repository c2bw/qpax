# Isolated algorithms. All jobs must agree on output before sampling.
defmodule Variants do
  import Bitwise

  @codes File.stream!("lib/qpax/codes.tsv")
         |> Enum.map(fn row ->
           [_, x, n] = String.split(row)
           {String.to_integer(x, 16), String.to_integer(n)}
         end)
         |> List.to_tuple()
  def one("", buf), do: <<buf::bits, 255::size(band(-bit_size(buf), 7))>>

  def one(<<i, t::binary>>, buf) do
    {x, n} = elem(@codes, i)
    one(t, <<buf::bits, x::size(n)>>)
  end

  def carry(s, bits, n, a) when n >= 8,
    do: carry(s, band(bits, (1 <<< (n - 8)) - 1), n - 8, <<a::binary, bits >>> (n - 8)>>)

  def carry("", bits, n, a), do: one("", <<a::binary, bits::size(n)>>)

  def carry(<<i, r::binary>>, bits, n, a) do
    {x, k} = elem(@codes, i)
    carry(r, (bits <<< k) + x, n + k, a)
  end

  def clauses([], out), do: IO.iodata_to_binary(Enum.reverse(out))

  for {pair, i} <- Enum.with_index(Tuple.to_list(Qpax.Wire.entries())) do
    code = Qpax.Wire.uint(192, 6, i)
    def clauses([unquote(pair) | r], out), do: clauses(r, [unquote(code) | out])
  end

  def clauses([f | r], out), do: clauses(r, [Qpax.Fields.single(f, :raw) | out])
  def map([], out), do: IO.iodata_to_binary(Enum.reverse(out))
  def map([f | r], out), do: map(r, [Qpax.Fields.single(f, :raw) | out])
  def loop(0, _), do: nil

  def loop(n, f) do
    f.()
    loop(n - 1, f)
  end

  def compare(name, n, jobs) do
    [value] = Enum.uniq(for {_, f} <- jobs, do: f.())
    true = is_binary(value)
    for {_, f} <- jobs, do: loop(div(n, 5), f)

    for i <- 1..9, {impl, f} <- Enum.shuffle(jobs) do
      :erlang.garbage_collect()
      {us, _} = :timer.tc(fn -> loop(n, f) end)
      IO.puts("#{name}\t#{impl}\t#{i}\t#{us / n}")
    end
  end
end

:rand.seed(:exsss, {9, 2, 4})

codes =
  File.stream!("lib/qpax/codes.tsv")
  |> Enum.take(256)
  |> Enum.map(fn row ->
    [b, x, n] = String.split(row)
    {String.to_integer(x, 16), String.to_integer(n), String.to_integer(b)}
  end)

for width <- [8, 12] do
  mod = Module.concat([Variants, "Look#{width}"])

  lookup =
    for i <- 0..(2 ** width - 1) do
      Enum.find_value(codes, fn {v, n, c} ->
        if n <= width and Bitwise.bsr(i, width - n) == v, do: {c, n}
      end)
    end
    |> List.to_tuple()

  ast =
    quote do
      def read(<<i::size(unquote(width)), _::bits>> = bin, buf) do
        case elem(unquote(Macro.escape(lookup)), i) do
          nil ->
            long(bin, buf)

          {c, n} ->
            <<_::size(^n), r::bits>> = bin
            read(r, <<buf::binary, c>>)
        end
      end

      def read(bin, buf), do: long(bin, buf)

      unquote_splicing(
        for {v, n, c} <- codes do
          quote do
            defp long(<<unquote(v)::size(unquote(n)), t::bits>>, buf),
              do: read(t, <<buf::binary, unquote(c)>>)
          end
        end
      )

      unquote_splicing(
        for n <- 0..7 do
          quote do
            defp long(<<unquote(2 ** n - 1)::size(unquote(n))>>, buf), do: buf
          end
        end
      )

      defp long(_, _), do: :error
    end

  {us, {:module, _, beam, _}} =
    :timer.tc(fn -> Module.create(mod, ast, Macro.Env.location(__ENV__)) end)

  IO.puts("compile\t#{width}\t#{us}\t#{byte_size(beam)}")
end

for {label, s, n} <- [
      {:tail, "ai", 20000},
      {:short, "www.example.com", 8000},
      {:long, :binary.copy("https://example.net", 128), 70},
      {:binary, :rand.bytes(1024), 80}
    ] do
  h = Qpax.Huffman.encode(s)

  Variants.compare("#{label}-encode", n,
    pair: fn -> Qpax.Huffman.encode(s) end,
    one: fn -> Variants.one(s, "") end,
    carry: fn -> Variants.carry(s, 0, 0, "") end
  )

  Variants.compare("#{label}-decode", n,
    dfa: fn -> elem(Qpax.Huffman.decode(h), 1) end,
    look8: fn -> Variants.Look8.read(h, "") end,
    look12: fn -> Variants.Look12.read(h, "") end
  )
end

for {label, fs, n} <- [
      {:static, Tuple.to_list(Qpax.Wire.entries()), 1000},
      {:large, [{"custom-header", :rand.bytes(64000)}, {"another-field", :rand.bytes(64000)}],
       100}
    ] do
  e = Qpax.encoder()

  Variants.compare(label, n,
    append: fn -> Qpax.encode(fs) end,
    clauses: fn -> Variants.clauses(fs, [<<0, 0>>]) end,
    map: fn -> Variants.map(fs, [<<0, 0>>]) end,
    state: fn -> elem(Qpax.encode(e, 0, fs), 1) end
  )
end
