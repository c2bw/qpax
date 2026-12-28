# Measure end-to-end decoder control costs on data constructed outside the timed region.
defmodule Storage do
  def input(cap, kind) do
    {:ok, [], _, d} = Qpax.feed_encoder(Qpax.decoder(capacity: cap), Qpax.Wire.uint(32, 5, cap))

    wire =
      for i <- 1..2048, into: "" do
        case kind do
          :duplicate when i > 1 ->
            <<0>>

          :mixed ->
            name = "name-#{rem(i, 29)}"
            value = :binary.copy(<<i>>, rem(i * 37, 110))
            <<64 + byte_size(name), name::binary, byte_size(value), value::binary>>

          _ ->
            <<65, 120, 2, i::16>>
        end
      end

    {d, wire}
  end

  def loop(0, _, _), do: :ok

  def loop(n, d, b) do
    {:ok, [], _, _} = Qpax.feed_encoder(d, b)
    loop(n - 1, d, b)
  end

  def profile(d, b) do
    pid = self()
    mods = [Qpax, Qpax.Control, Qpax.Table, Qpax.Decoder, Qpax.Wire, Qpax.DecoderTable]
    :erlang.trace(pid, true, [:call])
    for m <- mods, do: :erlang.trace_pattern({m, :_, :_}, true, [:call_memory])
    loop(1, d, b)

    counts =
      for m <- mods,
          Code.ensure_loaded?(m),
          {f, a} <- m.module_info(:functions),
          {:call_memory, list} = :erlang.trace_info({m, f, a}, :call_memory),
          is_list(list),
          {^pid, _, words} <- list,
          do: words

    for m <- mods, do: :erlang.trace_pattern({m, :_, :_}, false, [:call_memory])
    :erlang.trace(pid, false, [:call])
    Enum.sum(counts) / 2048
  end

  def run(cap, kind) do
    {d, b} = input(cap, kind)
    {:ok, [], inc, final} = Qpax.feed_encoder(d, b)
    2048 = final.table.total
    true = inc == Qpax.Wire.uint(0, 6, 2048)
    true = final.table.bytes <= cap
    loop(3, d, b)
    words = profile(d, b)
    live = :erts_debug.size(final)

    for i <- 1..9 do
      :erlang.garbage_collect()
      {:reductions, r} = Process.info(self(), :reductions)
      {us, _} = :timer.tc(fn -> loop(6, d, b) end)
      {:reductions, r2} = Process.info(self(), :reductions)
      IO.puts(Enum.join([cap, kind, i, us / 12288, (r2 - r) / 12288, words, live], "\t"))
    end
  end
end

for cap <- [256, 4096, 16384], kind <- [:insert, :duplicate, :mixed], do: Storage.run(cap, kind)
