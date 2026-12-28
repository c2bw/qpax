Code.prepend_path(Path.expand(".external/beam"))

defmodule Dynamic do
  def input(cap, period) do
    opts = [capacity: cap, blocked: 1]
    {:ok, capacity, e} = Qpax.capacity(Qpax.encoder(opts ++ [policy: :explicit]), cap)

    {rows, _} =
      Enum.map_reduce(1..96, e, fn i, e ->
        id = i * 4

        fields = [
          {":status", "200"},
          {"server", "server-#{div(i - 1, period)}"},
          {"x-counter", Integer.to_string(i)}
        ]

        # Insert explicitly so that the trace does not depend on the policy.
        {:ok, c, e} =
          if rem(i - 1, period) == 0,
            do: Qpax.insert(e, Enum.at(fields, 1)),
            else: {:ok, "", e}

        {:ok, b, "", e} = Qpax.encode(e, id, fields)
        true = :binary.first(b) > 0
        ctrl = if i == 1, do: capacity <> c, else: c
        {:ok, e} = Qpax.feed_decoder(e, Qpax.Wire.uint(128, 7, id))
        {{id, ctrl, b, fields}, e}
      end)

    rows
  end

  def qp(d, id, c, b) do
    {:ok, [], inc, d} = Qpax.feed_encoder(d, c)
    {:ok, fs, ack, d} = Qpax.decode(d, id, b)
    {fs, inc <> ack, d}
  end

  def cow(d, id, c, b) do
    {:ok, inc, d} = :cow_qpack.execute_encoder_instructions(c, d)
    {:ok, fs, ack, d} = :cow_qpack.decode_field_section(b, id, d)
    {fs, inc <> ack, d}
  end

  def check(rows, q, c) do
    {_, _, size} =
      Enum.reduce(rows, {q, c, 0}, fn {id, instr, b, expected}, {q, c, size} ->
        {^expected, feedback, q} = qp(q, id, instr, b)
        {^expected, ^feedback, c} = cow(c, id, instr, b)
        {q, c, size + byte_size(feedback) + byte_size(instr) + byte_size(b)}
      end)

    size
  end

  def batch(0, _, _, _), do: :ok

  def batch(n, rows, d, fun) do
    Enum.reduce(rows, d, fn {id, c, b, _}, s ->
      {_, _, next} = fun.(s, id, c, b)
      next
    end)

    batch(n - 1, rows, d, fun)
  end

  def run(cap, period) do
    rows = input(cap, period)
    q = Qpax.decoder(capacity: cap, blocked: 1)
    c = :cow_qpack.init(:decoder, cap, 1)
    bytes = check(rows, q, c)
    jobs = [{:qp, q, &qp/4}, {:cow, c, &cow/4}]
    for {_, state, f} <- jobs, do: batch(30, rows, state, f)

    for i <- 1..9, {impl, state, f} <- if(rem(i, 2) == 0, do: jobs, else: Enum.reverse(jobs)) do
      :erlang.garbage_collect()
      {:reductions, r} = Process.info(self(), :reductions)
      {us, _} = :timer.tc(fn -> batch(100, rows, state, f) end)
      {:reductions, r2} = Process.info(self(), :reductions)
      IO.puts(Enum.join([cap, period, i, impl, bytes, us / 9600, (r2 - r) / 9600], "\t"))
    end
  end
end

# Independent preflight of cowlib's first dynamic section.
e = :cow_qpack.encoder_set_settings(4096, 1, :cow_qpack.init(:encoder, 4096, 1))
{:ok, b, c, _} = :cow_qpack.encode_field_section([{"server", "demo"}], 4, e, %{huffman: false})

{:ok, [], _, d} =
  Qpax.feed_encoder(Qpax.decoder(capacity: 4096, blocked: 1), IO.iodata_to_binary(c))

<<2, 0, 16>> = bad = IO.iodata_to_binary(b)
{:error, %{code: 512, reason: :dynamic_index}} = Qpax.decode(d, 4, bad)
for cap <- [256, 4096, 16384], period <- [8, 1], do: Dynamic.run(cap, period)
