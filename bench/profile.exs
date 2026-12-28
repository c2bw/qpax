defmodule Profile do
  def stream(0, e, d), do: {e, d}

  def stream(i, e, d) do
    {:ok, w, c, e} =
      Qpax.encode(e, i * 4, [{"server", "srv#{div(i, 3)}"}, {"user-agent", "test"}, {"x", "abc"}])

    {d, ack} =
      case Qpax.decode(d, i * 4, w) do
        {:blocked, d} -> {d, ""}
        {:ok, _, ack, d} -> {d, ack}
      end

    {:ok, e} = Qpax.feed_decoder(e, ack)

    {e, d} =
      for <<b <- c>>, reduce: {e, d} do
        {e, d} ->
          {:ok, _, a, d} = Qpax.feed_encoder(d, <<b>>)
          {:ok, e} = Qpax.feed_decoder(e, a)
          {e, d}
      end

    stream(i - 1, e, d)
  end

  def run do
    opts = [capacity: 4096, blocked: 1]
    {:ok, c, e} = Qpax.capacity(Qpax.encoder(opts), 4096)
    {:ok, [], _, d} = Qpax.feed_encoder(Qpax.decoder(opts), c)
    stream(3000, e, d)
  end
end

Profile.run()

mods = [
  Profile,
  Qpax,
  Qpax.Control,
  Qpax.Encoder,
  Qpax.Decoder,
  Qpax.Wire,
  Qpax.Fields,
  Qpax.Table,
  Qpax.DecoderTable,
  Qpax.Policy
]

pid = self()

for flag <- [:call_time, :call_memory] do
  :erlang.trace(pid, true, [:call])
  for m <- mods, do: :erlang.trace_pattern({m, :_, :_}, true, [flag])
  {e, d} = Profile.run()

  rows =
    for m <- mods,
        {f, a} <- m.module_info(:functions),
        {^flag, list} = :erlang.trace_info({m, f, a}, flag),
        is_list(list),
        row <- list,
        elem(row, 0) == pid do
      cost =
        if flag == :call_time, do: elem(row, 2) * 1_000_000 + elem(row, 3), else: elem(row, 2)

      {cost, elem(row, 1), m, f, a}
    end

  for m <- mods, do: :erlang.trace_pattern({m, :_, :_}, false, [flag])
  :erlang.trace(pid, false, [:call])
  IO.puts(flag)
  for row <- Enum.sort(rows, :desc), do: IO.inspect(row)
  IO.inspect({:live_words, :erts_debug.size({e, d}), e.table.bytes, e.pending, d.bytes})
end
