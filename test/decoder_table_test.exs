defmodule DecoderTableTest do
  use ExUnit.Case
  alias Qpax.{DecoderTable, Wire}

  # A newest-first list serves as the oracle. Drop the whole suffix starting
  # at the first entry that would exceed capacity.
  defp fit(rows, cap) do
    Enum.reduce_while(rows, {[], 0}, fn {k, v} = f, {acc, n} ->
      cost = 32 + byte_size(k) + byte_size(v)
      if n + cost > cap, do: {:halt, {acc, n}}, else: {:cont, {[f | acc], n + cost}}
    end)
  end

  test "absolute and relative indexes survive page rollover, duplication, resize and clear" do
    :rand.seed(:exsss, {9204, 16, 2048})

    Enum.reduce(1..6000, {DecoderTable.resize(%DecoderTable{}, 65536), [], 0}, fn step,
                                                                                  {t, rows, total} ->
      {next, items, total} =
        cond do
          step > 1200 and rem(step, 233) == 0 ->
            {DecoderTable.resize(t, Enum.random([0, 31, 96, 255, 4096, 16384])), rows, total}

          t.cap < 128 ->
            {DecoderTable.resize(t, 8192), rows, total}

          rows != [] and rem(step, 3) == 0 ->
            i = Enum.random([0, length(rows) - 1, :rand.uniform(length(rows)) - 1])
            {DecoderTable.duplicate(t, i), [Enum.at(rows, i) | rows], total + 1}

          true ->
            k = <<step::16>>
            v = :rand.bytes(:rand.uniform(80))
            {DecoderTable.put(t, k, v), [{k, v} | rows], total + 1}
        end

      {oldest_first, bytes} = fit(items, next.cap)
      rows = Enum.reverse(oldest_first)
      assert next.total == total and next.bytes == bytes
      assert next.first == total - length(rows)
      assert catch_throw(DecoderTable.get(next, next.first - 1)) == :dynamic_index
      assert catch_throw(DecoderTable.get(next, total)) == :dynamic_index

      if rem(step, 17) == 0 or next.cap != t.cap do
        assert DecoderTable.rows(next) ==
                 Map.new(Enum.with_index(oldest_first, next.first), fn {f, i} -> {i, f} end)

        for {f, i} <- Enum.with_index(rows), do: assert(DecoderTable.relative(next, i) == f)
      end

      {next, rows, total}
    end)
  end

  test "batched inserts resume a waiter before later evictions and retain incomplete suffix" do
    d = Qpax.decoder(capacity: 64, blocked: 1)
    {:blocked, d} = Qpax.decode(d, 4, <<2, 128, 16>>)

    data =
      Wire.uint(32, 5, 64) <>
        <<65, 120, 1, 121>> <> :binary.copy(<<0>>, 80) <> <<65, 107, 3, 118>>

    {:ok, [{4, [{"x", "y"}]}], feedback, d} = Qpax.feed_encoder(d, data)
    assert feedback == <<132>> <> Wire.uint(0, 6, 80)
    assert Qpax.needed(d) == 2
    {:ok, [], <<1>>, d} = Qpax.feed_encoder(d, "al")
    assert DecoderTable.rows(d.table) == %{81 => {"k", "val"}}
  end

  test "short raw inserts match checked parser at both prefix boundaries" do
    {:ok, [], _, d} = Qpax.feed_encoder(Qpax.decoder(capacity: 256), Wire.uint(32, 5, 256))

    for n <- 0..32, l <- [0, 1, 126, 127, 128] do
      bin =
        Wire.uint(64, 5, n) <> :binary.copy("a", n) <> Wire.uint(0, 7, l) <> :binary.copy("b", l)

      {t, ""} = Qpax.Decoder.instruction(d.table, 256, bin)
      assert {:ok, [], <<1>>, next} = Qpax.feed_encoder(d, bin)
      assert next.table == t
    end
  end

  test "eviction releases a whole page and compacted slices cannot pin large receive buffers" do
    data = :binary.copy(<<65, 120, 100>> <> :binary.copy("a", 100), 100)

    {:ok, [], _, d} =
      Qpax.feed_encoder(Qpax.decoder(capacity: 16384), Wire.uint(32, 5, 16384) <> data)

    for {_, {_, v}} <- DecoderTable.rows(d.table),
        do: assert(:binary.referenced_byte_size(v) == 100)

    {:ok, [], _, d} = Qpax.feed_encoder(d, <<32>>)
    assert %{pages: pages, front: [], back: [], first: 100, total: 100, bytes: 0} = d.table
    assert map_size(pages) == 0
  end
end
