defmodule ControlTest do
  use ExUnit.Case
  import Qpax
  alias Qpax.Wire

  test "fragmented long literals and increment saturation" do
    for mode <- [:raw, :huffman] do
      opts = [capacity: 16384, blocked: 1, strings: mode]
      {:ok, c, e} = capacity(encoder(opts), 16384)
      f = {:binary.copy("a", 135), :binary.copy("b", 4096)}
      {:ok, b, e} = insert(e, f)
      data = c <> b

      {:ok, [], <<1>>, expected} =
        feed_encoder(decoder(Keyword.take(opts, [:capacity, :blocked])), data)

      actual =
        for <<byte <- data>>, reduce: decoder(Keyword.take(opts, [:capacity, :blocked])) do
          d ->
            {:ok, [], _, d} = feed_encoder(d, <<byte>>)
            d
        end

      assert expected == actual
      {:ok, e} = feed_decoder(e, <<1>>)
      {:ok, w, "", _} = encode(e, 4_611_686_018_427_387_903, [f])
      assert {:ok, [^f], ack, _} = decode(actual, 4_611_686_018_427_387_903, w)
      assert byte_size(ack) == 10
    end

    opts = [capacity: 8192]

    {:ok, [], inc, d} =
      feed_encoder(
        decoder(Keyword.take(opts, [:capacity, :blocked])),
        Wire.uint(32, 5, 8192) <> :binary.copy(<<64, 0>>, 128)
      )

    assert inc == <<63, 65>>
    assert d.table.total == 128
    assert {:ok, [], <<1>>, _} = feed_encoder(d, <<31, 96>>)
  end

  test "blocked stream error can be canceled and chunk retried" do
    opts = [capacity: 64, blocked: 1]

    {:blocked, d} =
      decode(
        decoder(Keyword.take(opts, [:capacity, :blocked])),
        4,
        <<2, 0, 128>> <> :binary.copy(<<255>>, 10)
      )

    ctrl = <<63, 33, 64, 0>>
    assert {:error, %{code: 512, scope: :stream, stream_id: 4}} = feed_encoder(d, ctrl)
    {<<68>>, d} = cancel(d, 4)
    assert {:ok, [], <<1>>, _} = feed_encoder(d, ctrl)
  end

  test "RIC normalization and negotiated range after shrink" do
    for m <- 1..12, total <- 0..100, ric <- max(1, total - m + 1)..(total + m) do
      b = IO.iodata_to_binary(Wire.prefix(ric, ric, m * 32))
      assert {^ric, ^ric, ""} = Wire.parse(b, m * 32, total)
    end

    assert catch_throw(Wire.parse(<<1, 0>>, 32, 0)) == :ric
    assert catch_throw(Wire.parse(<<3, 0>>, 32, 1)) == :ric
  end

  test "source may evict itself and old indices fail" do
    {:ok, [], <<3>>, d} =
      feed_encoder(decoder(capacity: 64), <<63, 3, 65, 120, 1, 121, 128, 1, 122, 0>>)

    assert Qpax.DecoderTable.rows(d.table) == %{2 => {"x", "z"}}
    assert {:error, %{code: 513}} = feed_encoder(d, <<1>>)
    assert {:error, %{code: 512}} = decode(d, 0, <<4, 0, 129>>)
  end

  test "explicit and static modes" do
    f = {"x", "abc"}

    for mode <- [:static, :explicit] do
      {:ok, _, e} = capacity(encoder(capacity: 256, blocked: 1, policy: mode), 256)
      {:ok, _, e} = insert(e, f)
      {:ok, b, "", _} = encode(e, 8, [f])
      assert b == if(mode == :static, do: encode([f]), else: <<2, 0, 128>>)
    end
  end
end
