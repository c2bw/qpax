defmodule ProtocolTest do
  use ExUnit.Case
  import Qpax
  alias Qpax.{Huffman, Wire}
  @opts [capacity: 220, blocked: 1]
  @cap <<63, 189, 1>>
  @a {":authority", "www.example.com"}
  @b {":path", "/sample/path"}
  @c {"custom-key", "custom-value"}
  @ab <<192, 15, "www.example.com", 193, 12, "/sample/path">>
  @custom <<74, "custom-key", 12, "custom-value">>
  @post <<3, 129, 16, 17>>
  @relative <<3, 0, 129, 128>>
  test "exchange Appendix B.1 through B.5" do
    assert encode([{":path", "/index.html"}]) == <<0, 0, 81, 11, "/index.html">>
    assert {:ok, @cap, e} = capacity(encoder(@opts), 220)
    assert {:ok, <<192, 15, "www.example.com">>, e} = insert(e, @a)
    assert {:ok, <<193, 12, "/sample/path">>, e} = insert(e, @b)
    assert {:ok, @relative, "", e} = encode(e, 4, [@a, @b])
    assert {:blocked, d} = decode(decoder(@opts), 4, @post)
    assert {:ok, [{4, [@a, @b]}], <<132>>, d} = feed_encoder(d, @cap <> @ab)
    assert {:ok, [@a, @b], <<132>>, _} = decode(d, 4, @relative)
    assert {:ok, e} = feed_decoder(e, <<132>>)
    assert e.known == 2 and e.pending == 0
    assert {:ok, @custom, e} = insert(e, @c)
    assert {:ok, [], <<1>>, d} = feed_encoder(d, @custom)
    assert {:ok, e} = feed_decoder(e, <<1>>)
    assert {:ok, <<2>>, e} = insert(e, {:duplicate, 0})
    assert e.table.bytes == 217
    assert {:ok, <<5, 0, 128, 193, 129>>, "", e} = encode(e, 8, [@a, {":path", "/"}, @c])
    assert {:blocked, d} = decode(d, 8, <<5, 0, 128, 193, 129>>)
    assert {<<72>>, d} = cancel(d, 8)
    assert {:ok, e} = feed_decoder(e, <<72>>)
    assert e.known == 3 and e.pins == %{}

    assert {:ok, <<129, 13, "custom-value2">> = last, e} =
             insert(e, {"custom-key", "custom-value2"})

    assert {:ok, [], <<2>>, d} = feed_encoder(d, <<2>> <> last)
    assert Qpax.DecoderTable.rows(d.table) == e.table.rows
    assert d.table.bytes == 215 and e.table.exact[@a] == 3
    refute Map.has_key?(Qpax.DecoderTable.rows(d.table), 0)
  end

  test "forms and metadata" do
    assert {:ok, [{":method", "GET"}]} = decode(<<0, 0, 209>>)
    assert {:ok, [{":method", "GET"}]} = decode(<<0, 3, 209>>)
    assert {:error, %{code: 512, reason: :negative_base}} = decode(<<0, 128, 209>>)
    assert {:ok, [], _, d} = feed_encoder(decoder(@opts), @cap <> @ab)

    for {prefix, flag} <- [{<<3, 0>>, 64}, {<<3, 129>>, 1}], n <- [false, true] do
      h = flag + if(n, do: if(flag == 64, do: 32, else: 8), else: 0)
      fs = if n, do: [{":path", "x", :never}], else: [{":path", "x"}]
      assert {:ok, ^fs, <<132>>, _} = decode(d, 4, prefix <> <<h, 1, 120>>)
    end

    assert {:error, %{code: 512}} = decode(d, 4, <<2, 0, 16>>)
    assert {:error, %{code: 512}} = decode(d, 4, <<3, 0, 129>>)

    for i <- 0..98 do
      {k, _} = p = Wire.entry(i)
      assert encode([p]) == <<0, 0>> <> Wire.uint(192, 6, i)
      assert {:ok, [^p]} = decode(encode([p]))

      for tag <- [80, 112] do
        assert {:ok, [f]} = decode(<<0, 0>> <> Wire.uint(tag, 4, i) <> <<0>>)
        assert f == if(tag == 80, do: {k, ""}, else: {k, "", :never})
      end
    end

    for mode <- [:auto, :raw, :huffman] do
      fs = [{"server", "abc", :never}, {":method", "GET", :never}, {"x", "", :never}, {"x", "z"}]
      assert {:ok, ^fs} = decode(encode(fs, mode))
      {:ok, _, e} = capacity(encoder(@opts ++ [strings: mode]), 220)
      assert {:ok, b, "", _} = encode(e, 0, fs)
      assert {:ok, ^fs} = decode(b)
    end
  end

  test "primitives" do
    assert Wire.uint(0, 5, 1337) == <<31, 154, 10>>

    for {n, bytes} <- [
          {254, <<254>>},
          {255, <<255, 0>>},
          {256, <<255, 1>>},
          {512, <<255, 129, 2>>}
        ] do
      assert IO.iodata_to_binary(Wire.prefix(n - 1, n - 1, 16384)) == bytes <> <<0>>
      assert Wire.parse(bytes <> <<0>>, 16384, n - 1) == {n - 1, n - 1, ""}
    end

    for w <- 1..8, n <- [0, 1, 31, 127, 128, 255, 256, 16384, 4_611_686_018_427_387_903] do
      assert {^n, ""} = Wire.read(Wire.uint(0, w, n), w)
    end

    for {s, h} <- [
          {"www.example.com", "F1E3C2E5F23A6BA0AB90F4FF"},
          {"no-cache", "A8EB10649CBF"},
          {"custom-key", "25A849E95BA97D7F"}
        ] do
      assert Huffman.encode(s) == Base.decode16!(h)
      assert {:ok, ^s} = Huffman.decode(Base.decode16!(h))
    end

    for b <- 0..255, do: assert(Huffman.decode(Huffman.encode(<<b>>)) == {:ok, <<b>>})

    for bad <- [<<255>>, <<255, 255, 255, 255>>, <<0>>, <<30>>],
        do: assert({:error, _} = Huffman.decode(bad))
  end

  test "errors" do
    for bin <- [
          "",
          <<0>>,
          <<0, 0, 255>>,
          <<0, 0, 255, 36>>,
          <<0, 0, 128>>,
          <<0, 0, 80, 129, 255>>,
          <<1, 0>>,
          <<0, 0, 32>>
        ] do
      assert {:error, %{code: 512, scope: :connection}} = decode(bin)
    end

    huge = :binary.copy(<<255>>, 10)
    assert {:error, %{code: 512, scope: :stream}} = decode(huge)

    for b <- [<<63, 190, 1>>, <<0>>, <<255, 36, 0>>, <<64, 0>>, <<128, 0>>, huge] do
      assert {:error, %{code: 513, scope: :connection}} = feed_encoder(decoder(@opts), b)
    end

    for b <- [<<0>>, <<1>>, <<128>>, huge],
        do: assert({:error, %{code: 514}} = feed_decoder(encoder(), b))

    assert {:ok, _} = feed_decoder(encoder(), <<64>>)
    assert {:ok, [], _, d} = feed_encoder(decoder(), "")
    assert {:error, %{code: 513}} = feed_encoder(d, <<32>>)
  end

  test "limits" do
    assert {:ok, []} = decode(<<0, 0>>)
    assert {:error, :capacity} = capacity(encoder(), 0)
    assert {:ok, _, e} = capacity(encoder(capacity: 31), 31)
    assert {:error, :oversize} = insert(e, {"", ""})
    assert {:error, %{code: 512}} = decode(decoder(capacity: 31), 0, <<1, 0>>)
    assert {:error, %{code: 512}} = decode(decoder(capacity: 220), 0, @post)
    assert {:blocked, d} = decode(decoder(@opts), 0, @post)
    assert {:error, %{code: 512}} = decode(d, 1, @post)
    assert {:limit, :blocked} = decode(decoder(@opts ++ [limits: %{bytes: 1}]), 0, @post)
    assert {:limit, :size} = decode(decoder(limits: %{size: 41}), 0, <<0, 0, 209>>)
    assert {:limit, :fields} = decode(decoder(limits: %{fields: 0}), 0, <<0, 0, 209>>)
    assert {:ok, [], _, d} = feed_encoder(decoder(@opts), @cap <> <<192, 15>>)
    assert needed(d) == 15
  end

  defp chunks(""), do: []

  defp chunks(bin) do
    n = min(byte_size(bin), :rand.uniform(8))
    <<x::binary-size(^n), r::binary>> = bin
    [x | chunks(r)]
  end

  defp partitions(bin) do
    :rand.seed(:exsss, {13, 7, 9})

    [for(<<b <- bin>>, do: <<b>>) | for(_ <- 1..10, do: chunks(bin))] ++
      for i <- 0..byte_size(bin),
          do: [binary_part(bin, 0, i), binary_part(bin, i, byte_size(bin) - i)]
  end

  test "feedback queues and fragmentation" do
    {:ok, _, e} = capacity(encoder(@opts), 220)
    {:ok, _, e} = insert(e, @a)
    {:ok, _, _, e} = encode(e, 1024, [@a])
    {:ok, _, e} = insert(e, @b)
    {:ok, _, _, e} = encode(e, 1024, [@b])
    assert {:ok, <<0, 0, _::binary>>, "", _} = encode(e, 4, [@a])
    assert {:ok, e1} = feed_decoder(e, Wire.uint(128, 7, 1024))
    assert e1.known == 1 and e1.pins == %{1 => 1}
    assert {:deferred, _} = capacity(e1, 0)

    for parts <- partitions(Wire.uint(128, 7, 1024) <> Wire.uint(64, 6, 1024) <> <<1>>) do
      last =
        Enum.reduce(parts, e, fn p, s ->
          {:ok, s} = feed_decoder(s, p)
          s
        end)

      assert last.known == 2 and last.pending == 0 and last.risk == %{}
      assert {:ok, <<32>>, _} = capacity(last, 0)
    end

    bin = @cap <> @ab <> @custom <> <<2, 129, 13, "custom-value2">>
    {:ok, [], <<5>>, d} = feed_encoder(decoder(@opts), bin)

    for parts <- partitions(bin) do
      {last, n} =
        Enum.reduce(parts, {decoder(@opts), 0}, fn p, {s, n} ->
          {:ok, [], b, s} = feed_encoder(s, p)
          {s, n + if(b == "", do: 0, else: :binary.first(b))}
        end)

      assert last == d and n == 5
    end
  end

  test "ordered resumption across streams" do
    {:blocked, d} = decode(decoder(capacity: 220, blocked: 2), 8, @post)
    {:blocked, d} = decode(d, 8, <<0, 0, 209>>)
    {:blocked, d} = decode(d, 4, <<2, 0, 128>>)

    assert {:ok, [{4, [@a]}, {8, [@a, @b]}, {8, [{":method", "GET"}]}], <<132, 136>>, d} =
             feed_encoder(d, @cap <> @ab)

    assert d.waiting == [] and d.bytes == 0
  end
end
