Code.prepend_path(Path.expand(".external/beam"))
alias Qpax.Wire
get = [{":method", "GET"}]
<<0, 128, 209>> = bad = :qpack.encode(get)
IO.inspect({bad, Qpax.decode(bad)})

for n <- [1, 253, 254, 255, 256, 300] do
  data = :binary.copy(<<65, 120, 1, 121>>, n)
  {:ok, s} = :qpack.process_encoder_instructions(data, :qpack.new(%{max_dynamic_size: 16384}))
  {:ok, s} = :qpack.process_decoder_instructions(Wire.uint(0, 6, n), s)
  {b, _} = :qpack.encode([{"x", "y"}], s)

  {:ok, [], _, d} =
    Qpax.feed_encoder(Qpax.decoder(capacity: 16384), Wire.uint(32, 5, 16384) <> data)

  valid = IO.iodata_to_binary([Wire.prefix(n, n, 16384), 128])
  {:ok, [{"x", "y"}], _, _} = Qpax.decode(d, 0, valid)
  IO.inspect({n, Base.encode16(b), Base.encode16(valid), elem(Qpax.decode(d, 0, b), 0)})
end

IO.inspect({:empty_static, :qpack.decode(<<0, 0, 192>>), Qpax.decode(<<0, 0, 192>>)})
IO.inspect({:age, :qpack.decode(<<0, 0, 194>>), Qpax.decode(<<0, 0, 194>>)})
:rand.seed(:exsss, {9204, 7541, 3})

for _ <- 1..2000 do
  bytes = :rand.bytes(:rand.uniform(300))
  coded = :qpack_huffman.encode(bytes)
  ^coded = Qpax.Huffman.encode(bytes)
  {:ok, ^bytes} = Qpax.Huffman.decode(coded)

  fields =
    for _ <- 1..:rand.uniform(12) do
      {k, v} = Wire.entry(:rand.uniform(96) + 2)
      Enum.random([if(v == "", do: {k, bytes}, else: {k, v}), {k, bytes}, {"x-random", bytes}])
    end

  {:ok, ^fields} = :qpack.decode(Qpax.encode(fields))
  <<0, 128, body::binary>> = :qpack.encode(fields)
  {:ok, ^fields} = Qpax.decode(<<0, 0, body::binary>>)
end

IO.puts("2000 historical prefix-adjusted body checks and Huffman samples")
