# Compare the cost of the same precomputed results using two dispatch strategies.
pairs = Tuple.to_list(Qpax.Wire.entries())
exact = Map.new(Enum.with_index(pairs), fn {p, i} -> {p, Qpax.Wire.uint(192, 6, i)} end)
names = Map.new(pairs, fn {k, _} -> {k, Qpax.Wire.uint(80, 4, Qpax.Wire.name(k))} end)

clauses =
  quote do
    unquote_splicing(
      for {{k, v}, bytes} <- exact do
        quote do
          def find({unquote(k), unquote(v)}), do: unquote(bytes)
        end
      end
    )

    unquote_splicing(
      for {k, bytes} <- names do
        quote do
          def find({unquote(k), _}), do: unquote(bytes)
        end
      end
    )

    def find(_), do: nil
  end

maps =
  quote do
    def find({k, _} = p),
      do: Map.get(unquote(Macro.escape(exact)), p) || Map.get(unquote(Macro.escape(names)), k)
  end

for {m, ast} <- [{ClauseLookup, clauses}, {MapLookup, maps}] do
  {us, {:module, _, beam, _}} =
    :timer.tc(fn -> Module.create(m, ast, Macro.Env.location(__ENV__)) end)

  IO.puts("compile #{m} #{us} #{byte_size(beam)}")
end

corpus = pairs ++ Enum.map(pairs, fn {k, _} -> {k, "different"} end) ++ [{"unknown", "1"}]
for p <- corpus, do: true = ClauseLookup.find(p) == MapLookup.find(p)

for i <- 0..9,
    m <- if(rem(i, 2) == 0, do: [ClauseLookup, MapLookup], else: [MapLookup, ClauseLookup]) do
  f = Function.capture(m, :find, 1)
  {us, _} = :timer.tc(fn -> Enum.each(1..2000, fn _ -> Enum.each(corpus, f) end) end)
  if i > 0, do: IO.puts("lookup #{m} #{i} #{us / 2000 / length(corpus)}")
end
