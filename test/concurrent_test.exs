defmodule ConcurrentTest do
  use ExUnit.Case
  import Qpax

  test "reordered concurrent traffic with cancellations" do
    :rand.seed(:exsss, {9204, 4, 99})

    for budget <- [0, 1, 3], mode <- [:raw, :auto, :huffman] do
      opts = [capacity: 256, blocked: budget, strings: mode]
      {:ok, c, e} = capacity(encoder(opts), 256)
      {:ok, [], _, d} = feed_encoder(decoder(Keyword.take(opts, [:capacity, :blocked])), c)

      Enum.reduce(0..99, {e, d}, fn round, {e, d} ->
        # Encode eight concurrent streams with two sections each, keeping transport
        # order only within streams. Deliver all section bytes before insertions.
        {streams, {e, ctrl}} =
          Enum.map_reduce(1..8, {e, ""}, fn offset, {e, ctrl} ->
            id = 4 * (8 * round + offset)

            fs = [
              {"server", Integer.to_string(:rand.uniform(15))},
              {"x", :rand.bytes(3)},
              {"authorization", "x", :never}
            ]

            ts = [{"user-agent", "repeat"}]
            {:ok, h, c, e} = encode(e, id, fs)
            {:ok, t, z, e} = encode(e, id, ts)
            assert map_size(e.risk) <= budget
            {{id, [{h, fs}, {t, ts}], :rand.uniform(5) == 1}, {e, ctrl <> c <> z}}
          end)

        {d, ack, pending} =
          Enum.reduce(Enum.shuffle(streams), {d, "", %{}}, fn {id, pairs, reset},
                                                              {d, ack, pending} ->
            if reset do
              {cancel, d} = cancel(d, id)
              {d, ack <> cancel, pending}
            else
              Enum.reduce(pairs, {d, ack, pending}, fn {block, fs}, {d, ack, pending} ->
                case decode(d, id, block) do
                  {:ok, ^fs, a, d} -> {d, ack <> a, pending}
                  {:blocked, d} -> {d, ack, Map.update(pending, id, [fs], &(&1 ++ [fs]))}
                end
              end)
            end
          end)

        {:ok, ready, feedback, d} = feed_encoder(d, ctrl)
        assert Enum.group_by(ready, &elem(&1, 0), &elem(&1, 1)) == pending
        {:ok, e} = feed_decoder(e, ack <> feedback)
        assert e.table.rows == Qpax.DecoderTable.rows(d.table) and e.table.bytes <= 256
        assert e.pins == %{} and e.risk == %{} and e.pending == 0 and e.known == e.table.total
        assert d.bytes == 0 and d.waiting == []
        {e, d}
      end)
    end
  end

  test "drain with explicit duplicate and cancellation of all references" do
    {:ok, _, e} = capacity(encoder(capacity: 105, blocked: 1), 105)
    {:ok, _, e} = insert(e, {"x", "a"})
    {:ok, _, e} = insert(e, {"y", "b"})
    {:ok, e} = feed_decoder(e, <<2>>)
    {:ok, <<1>>, e} = insert(e, {:duplicate, 0})
    {:ok, _, _, e} = encode(e, 4, [{"x", "a"}])
    {:ok, _, _, e} = encode(e, 4, [{"x", "a"}])
    assert e.pins == %{2 => 2}
    {:ok, _, e} = insert(e, {"z", "c"})
    refute Map.has_key?(e.table.rows, 0)
    assert e.table.exact[{"x", "a"}] == 2
    assert {:deferred, _} = capacity(e, 0)
    {:ok, e} = feed_decoder(e, <<68>>)
    assert e.pins == %{} and e.known == 2
    assert {:deferred, _} = capacity(e, 0)
    {:ok, e} = feed_decoder(e, <<2>>)
    {:ok, <<32>>, e} = capacity(e, 0)
    assert e.table.total == 4 and e.table.rows == %{}
  end
end
