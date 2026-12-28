defmodule ModelTest do
  use ExUnit.Case
  import Qpax

  test "churn against FIFO list with wrap and duplicate" do
    :rand.seed(:exsss, {9204, 3, 7})

    for mode <- [:raw, :huffman, :auto] do
      opts = [capacity: 256, blocked: 1, strings: mode]
      {:ok, c, e} = capacity(encoder(opts), 140)
      {:ok, [], _, d} = feed_encoder(decoder(Keyword.take(opts, [:capacity, :blocked])), c)

      Enum.reduce(1..1500, {e, d, []}, fn i, {e, d, list} ->
        pair = {"k#{rem(i, 4)}", :rand.bytes(:rand.uniform(20))}
        {op, pair} = if rem(i, 6) == 0, do: {{:duplicate, i - 2}, hd(list)}, else: {pair, pair}
        {:ok, ctrl, e} = insert(e, op)
        {:ok, wire, "", e} = encode(e, 4, [pair])
        {:blocked, d} = decode(d, 4, wire)
        {:ok, [{4, [^pair]}], <<132>>, d} = feed_encoder(d, ctrl)
        {:ok, e} = feed_decoder(e, <<132>>)

        {list, n} =
          Enum.reduce_while([pair | list], {[], 0}, fn {k, v} = f, {xs, n} ->
            cost = n + 32 + byte_size(k) + byte_size(v)
            if cost > 140, do: {:halt, {xs, n}}, else: {:cont, {[f | xs], cost}}
          end)

        assert e.table.rows == Qpax.DecoderTable.rows(d.table) and d.table.bytes == n and
                 e.table.bytes == n and
                 e.table.total == i

        assert Enum.map(Enum.sort(e.table.rows), &elem(&1, 1)) == list
        assert e.pins == %{} and d.waiting == []
        {e, d, Enum.reverse(list)}
      end)
    end
  end

  test "fast and checked parser differential including malformed flags" do
    :rand.seed(:exsss, {7541, 9204, 1})
    d = decoder()

    for h <- 0..255, _ <- 1..40 do
      s = <<0, 0, h, :rand.bytes(:rand.uniform(24))::binary>>

      same = fn b ->
        case decode(d, 0, b) do
          {:ok, fs, _, _} -> decode(b) == {:ok, fs}
          e -> decode(b) == e
        end
      end

      unless same.(s) do
        minimal = Enum.find(for(n <- 0..byte_size(s), do: binary_part(s, 0, n)), &(not same.(&1)))
        flunk("minimal failing prefix #{Base.encode16(minimal)}")
      end

      feed_encoder(decoder(capacity: 4096), binary_part(s, 2, byte_size(s) - 2))
      feed_decoder(encoder(), binary_part(s, 2, byte_size(s) - 2))
    end
  end

  test "zero risk, shrink, growth and protection in current section" do
    opts = [capacity: 256]
    {:ok, _, e} = capacity(encoder(opts), 50)
    fs = [{"server", "first"}]
    {:ok, <<0, 0, _::binary>>, _, e} = encode(e, 0, fs)
    assert {:deferred, _} = capacity(e, 0)
    {:ok, e} = feed_decoder(e, <<1>>)
    {:ok, <<2, 0, 128, _::binary>>, "", e} = encode(e, 0, fs ++ [{"server", "next"}])
    assert {:deferred, _} = insert(e, {"server", "next"})
    {:ok, e} = feed_decoder(e, <<128>>)
    {:ok, _, e} = capacity(e, 0)
    {:ok, _, e} = capacity(e, 256)
    {:ok, _, e} = insert(e, {"server", "next"})
    assert e.table.total == 2 and map_size(e.table.rows) == 1
  end

  test "compact retained slices" do
    data = :binary.copy("a", 65536)
    small = binary_part(data, 1, 100)
    {:ok, _, e} = capacity(encoder(capacity: 256), 256)
    {:ok, _, e} = insert(e, {"x", small})
    assert :binary.referenced_byte_size(elem(e.table.rows[0], 1)) == 100
  end
end
