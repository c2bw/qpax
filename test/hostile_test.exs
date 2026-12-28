defmodule HostileTest do
  use ExUnit.Case
  import Qpax
  alias Qpax.{Huffman, Wire}

  # Reductions rather than time, so that a busy machine cannot fail the test.
  defp cost(f) do
    :erlang.garbage_collect()
    {:reductions, a} = Process.info(self(), :reductions)
    result = f.()
    {:reductions, b} = Process.info(self(), :reductions)
    {b - a, result}
  end

  defp ready_decoder(cap, blocked) do
    {:ok, [], _, d} =
      feed_encoder(decoder(capacity: cap, blocked: blocked), Wire.uint(32, 5, cap) <> <<64, 0>>)

    d
  end

  defp section(ric, cap), do: IO.iodata_to_binary([Wire.prefix(ric, ric, cap), <<128>>])

  defp block(d, id, bin) do
    {:blocked, d} = decode(d, id, bin)
    d
  end

  test "inserts do not rescan sections that cannot be released" do
    d = ready_decoder(65_536, 100)
    far = section(2049, 65_536)
    inserts = :binary.copy(<<0>>, 2047)
    {one, _} = cost(fn -> {:ok, [], _, _} = feed_encoder(block(d, 0, far), inserts) end)
    full = Enum.reduce(0..1023, d, fn i, d -> block(d, 4 * rem(i, 100), far) end)
    {many, _} = cost(fn -> {:ok, [], _, _} = feed_encoder(full, inserts) end)
    assert many < 2 * one
  end

  test "queuing and releasing sections one by one stays near linear" do
    run = fn n, streams ->
      d = ready_decoder(65_536, 100)

      {used, _} =
        cost(fn ->
          d =
            Enum.reduce(0..(n - 1), d, fn i, d ->
              block(d, 4 * rem(i, streams), section(i + 2, 65_536))
            end)

          {:ok, ready, _, _} = feed_encoder(d, :binary.copy(<<0>>, n))
          assert length(ready) == n
        end)

      used
    end

    # Eight times the sections. Quadratic work would cost about 64 times more.
    for streams <- [1, 100], do: assert(run.(1024, streams) < 20 * run.(128, streams))
  end

  test "release order matches a full scan in arrival order" do
    :rand.seed(:exsss, {1, 1, 2027})

    for _ <- 1..200 do
      d = ready_decoder(1024, 8)
      sent = for n <- 1..20, do: {4 * :rand.uniform(6), 1 + :rand.uniform(12), n}
      d = Enum.reduce(sent, d, fn {id, ric, _}, d -> block(d, id, section(ric, 1024)) end)
      gone = 4 * :rand.uniform(6)
      {_, d} = cancel(d, gone)
      waiting = Enum.reject(sent, &(elem(&1, 0) == gone))

      {d, waiting} =
        Enum.reduce(2..13, {d, waiting}, fn total, {d, waiting} ->
          {released, kept, _} =
            Enum.reduce(waiting, {[], [], []}, fn {id, ric, _} = x, {out, kept, held} ->
              if ric > total or id in held,
                do: {out, [x | kept], [id | held]},
                else: {[x | out], kept, held}
            end)

          released = Enum.reverse(released)
          {:ok, ready, feedback, d} = feed_encoder(d, <<0>>)
          assert Enum.map(ready, &elem(&1, 0)) == Enum.map(released, &elem(&1, 0))
          acks = for {id, _, _} <- released, into: "", do: Wire.uint(128, 7, id)
          assert feedback == acks <> if(released == [], do: <<1>>, else: rest(released, total))
          {d, Enum.reverse(kept)}
        end)

      assert waiting == [] and d.bytes == 0
      assert {:ok, [{"", ""}], _, _} = decode(d, 0, section(13, 1024))
    end
  end

  # Entries received since the last feedback and not covered by an ack.
  defp rest(released, total) do
    top = released |> Enum.map(&elem(&1, 1)) |> Enum.max()
    if top == total, do: "", else: <<total - max(top, total - 1)>>
  end

  test "strings that cannot fit the table fail before they are buffered" do
    start = Wire.uint(32, 5, 4096)
    room = 4096 - 32

    for prefix <- [
          # Name, raw and Huffman coded.
          Wire.uint(64, 5, room + 1),
          Wire.uint(96, 5, 16_000_000),
          # Value after a literal, static and dynamic name.
          <<65, "x">> <> Wire.uint(0, 7, room),
          <<65, "x">> <> Wire.uint(128, 7, 16_000_000),
          <<192>> <> Wire.uint(0, 7, room),
          <<65, "x", 0, 128>> <> Wire.uint(0, 7, room)
        ] do
      assert {:error, %{code: 513, scope: :connection, reason: :oversize}} =
               feed_encoder(decoder(capacity: 4096), start <> prefix)
    end
  end

  test "the largest entry that fits is accepted in any coding and fragmentation" do
    # Byte 10 has a 30-bit code, the longest, so it expands the most on the wire.
    for cap <- [32, 33, 40, 512, 4096],
        byte <- ["a", <<10>>],
        n <- Enum.uniq([0, min(1, cap - 32), div(cap - 32, 2), cap - 32]),
        huffman <- [false, true] do
      str = fn s, tag, w ->
        if huffman do
          h = Huffman.encode(s)
          Wire.uint(tag + 2 ** w, w, byte_size(h)) <> h
        else
          Wire.uint(tag, w, byte_size(s)) <> s
        end
      end

      {k, v} = {:binary.copy(byte, n), :binary.copy(byte, cap - 32 - n)}
      data = Wire.uint(32, 5, cap) <> str.(k, 64, 5) <> str.(v, 0, 7)
      assert {:ok, [], <<1>>, whole} = feed_encoder(decoder(capacity: 4096), data)
      assert Qpax.DecoderTable.rows(whole.table) == %{0 => {k, v}}

      split =
        for <<b <- data>>, reduce: decoder(capacity: 4096) do
          d ->
            {:ok, [], _, d} = feed_encoder(d, <<b>>)
            d
        end

      assert split == whole
    end
  end

  test "encoding falls back to literals when the peer never acknowledges" do
    fields = [{"server", "x"}, {"x", "y"}, {"authorization", "z", :never}]
    opts = [capacity: 256, blocked: 100]
    {:ok, setup, e} = capacity(encoder(opts ++ [outstanding: 2]), 256)
    {:ok, a, control, e} = encode(e, 0, fields)
    {:ok, b, "", e} = encode(e, 4, fields)
    assert {:ok, c, "", ^e} = encode(e, 8, fields)
    assert c == encode(fields)

    {:ok, [], _, d} = feed_encoder(decoder(opts), setup <> control)
    assert {:ok, ^fields, ack, d} = decode(d, 0, a)
    assert {:ok, ^fields, _, d} = decode(d, 4, b)
    assert {:ok, ^fields, "", _} = decode(d, 8, c)

    # One acknowledgment makes the dynamic table usable again.
    {:ok, e} = feed_decoder(e, ack)
    assert {:ok, ^b, "", _} = encode(e, 12, fields)
  end

  test "random input never raises" do
    :rand.seed(:exsss, {7, 28, 12})
    opts = [capacity: 256, blocked: 4]
    {:ok, cap, e} = capacity(encoder(opts), 256)
    {:ok, wait, control, e} = encode(e, 4, [{"server", "demo"}, {"accept", "x"}])
    {:blocked, d} = decode(decoder(opts), 4, wait)
    {:ok, [_], _, open} = feed_encoder(d, cap <> control)

    for _ <- 1..5_000 do
      b = :rand.bytes(:rand.uniform(40))
      assert elem(decode(b), 0) in [:ok, :error, :limit]
      assert elem(decode(<<0, 0, b::binary>>), 0) in [:ok, :error, :limit]
      assert elem(decode(open, 8, b), 0) in [:ok, :blocked, :error, :limit]
      assert elem(feed_encoder(open, b), 0) in [:ok, :error, :limit]
      assert elem(feed_encoder(d, cap <> b), 0) in [:ok, :error, :limit]
      assert elem(feed_decoder(e, b), 0) in [:ok, :error]
    end
  end
end
