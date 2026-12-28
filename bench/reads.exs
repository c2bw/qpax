defmodule Reads do
  alias Qpax.Wire
  defp loop(0, _, _), do: :ok

  defp loop(n, inputs, d) do
    Enum.each(inputs, fn b -> Qpax.decode(d, 4, b) end)
    loop(n - 1, inputs, d)
  end

  def run(cap, kind) do
    # Fill to steady state and cross at least one RIC wrap even at 16 KiB.
    inserts = for i <- 1..2048, into: "", do: <<65, 120, 2, i::16>>

    {:ok, [], _, d} =
      Qpax.feed_encoder(Qpax.decoder(capacity: cap), Wire.uint(32, 5, cap) <> inserts)

    :rand.seed(:exsss, {9204, cap, 32})

    inputs =
      for _ <- 1..256 do
        distance =
          case kind do
            :latest -> 0
            :oldest -> div(cap, 35) - 1
            :uniform -> :rand.uniform(div(cap, 35)) - 1
          end

        ric = 2048 - distance
        b = IO.iodata_to_binary([Wire.prefix(ric, ric, cap), 128])
        {:ok, [{"x", <<^ric::16>>}], <<132>>, ^d} = Qpax.decode(d, 4, b)
        b
      end

    loop(20, inputs, d)

    for i <- 1..9 do
      :erlang.garbage_collect()
      {us, _} = :timer.tc(fn -> loop(64, inputs, d) end)
      IO.puts(Enum.join([cap, kind, i, us / 16384], "\t"))
    end
  end
end

for cap <- [256, 4096, 16384], kind <- [:latest, :oldest, :uniform], do: Reads.run(cap, kind)
