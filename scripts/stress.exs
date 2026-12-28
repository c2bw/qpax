import Qpax
settings = [capacity: 4096, blocked: 1]
{:ok, cap, e} = capacity(encoder(settings ++ [policy: :explicit]), 4096)
{:ok, [], "", d} = feed_encoder(decoder(settings), cap)

for i <- 0..999_999, reduce: {e, d} do
  {e, d} ->
    id = i * 4
    fields = [{"server", Integer.to_string(div(i, 2))}]
    {:ok, control, e} = if rem(i, 2) == 0, do: insert(e, hd(fields)), else: {:ok, "", e}
    {:ok, wire, "", e} = encode(e, id, fields)

    {feedback, d} =
      case rem(i, 10) do
        0 ->
          {:blocked, d} = decode(d, id, wire)
          {reset, d} = cancel(d, id)
          {:ok, [], inc, d} = feed_encoder(d, control)
          {reset <> inc, d}

        x when rem(x, 2) == 0 ->
          {:blocked, d} = decode(d, id, wire)
          {:ok, [{^id, ^fields}], ack, d} = feed_encoder(d, control)
          {ack, d}

        _ ->
          "" = control
          {:ok, ^fields, ack, d} = decode(d, id, wire)
          {ack, d}
      end

    {:ok, e} = feed_decoder(e, feedback)
    true = e.known == e.table.total and e.known == div(i, 2) + 1
    true = e.pending == 0 and e.queues == %{} and e.pins == %{} and e.risk == %{}
    true = d.bytes == 0 and d.held == 0 and e.partial == nil and d.partial == nil

    if rem(i + 1, 100_000) == 0 do
      true = e.table.rows == Qpax.DecoderTable.rows(d.table)
      true = e.table.bytes == d.table.bytes and e.table.bytes <= 4096
      :erlang.garbage_collect()

      IO.inspect({i + 1, :erts_debug.size({e, d}), Process.info(self(), :memory)},
        label: "sections, state words, process bytes"
      )
    end

    {e, d}
end
