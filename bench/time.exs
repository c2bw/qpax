Code.prepend_path(Path.expand(".external/beam"))

defmodule Timing do
  def loop(0, _), do: :ok

  def loop(n, f) do
    f.()
    loop(n - 1, f)
  end

  def stats do
    d = Process.info(self(), [:memory, :reductions, :garbage_collection])
    {d[:memory], d[:reductions], d[:garbage_collection][:minor_gcs]}
  end

  def sample(f, n, m) do
    :erlang.garbage_collect()
    {_, r, _} = stats()
    start = System.monotonic_time(:nanosecond)
    loop(n, f)
    elapsed = System.monotonic_time(:nanosecond) - start
    {mem, red, gc} = stats()
    :erlang.garbage_collect()
    {ret, _, _} = stats()
    [elapsed / n / m / 1000, (red - r) / n / m, gc, mem, ret]
  end

  def run(label, jobs, n, m, wire, raw, blocked) do
    for {_, f} <- jobs, do: loop(max(1, div(n, 3)), f)

    for i <- 1..9, {impl, f} <- if(rem(i, 2) == 0, do: jobs, else: Enum.reverse(jobs)) do
      row = sample(f, n, m)
      IO.puts(Enum.join([label, impl, i, n, m, wire, raw, blocked | row], "\t"))
    end

    for {impl, f} <- jobs do
      times =
        for _ <- 1..101 do
          t = System.monotonic_time(:nanosecond)
          f.()
          (System.monotonic_time(:nanosecond) - t) / 1000
        end

      IO.puts(Enum.join(["tail", label, impl | times], "\t"))
    end
  end

  def raw(fs), do: Enum.sum(for {k, v} <- fs, do: byte_size(k) + byte_size(v))

  def corpus(name, sets) do
    blocks =
      for fs <- sets do
        <<0, 128, body::binary>> = :qpack.encode(fs)
        <<0, 0, ^body::binary>> = wire = Qpax.encode(fs)
        {:ok, ^fs} = Qpax.decode(wire)
        {:ok, ^fs} = :qpack.decode(wire)
        wire
      end

    m = length(sets)
    bytes = Enum.sum(Enum.map(blocks, &byte_size/1)) / m
    plain = Enum.sum(Enum.map(sets, &raw/1)) / m
    n = max(3, div(6000, m * if(name in [:large, :held], do: 6, else: 1)))

    IO.puts(
      "hash\t#{name}\t#{Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(sets)))}"
    )

    for {op, inputs, a, b} <- [
          {:enc, sets, &:qpack.encode/1, &Qpax.encode/1},
          {:dec, blocks, &:qpack.decode/1, &Qpax.decode/1}
        ] do
      wrap = fn f ->
        if m == 1 do
          x = hd(inputs)
          fn -> f.(x) end
        else
          fn -> Enum.each(inputs, f) end
        end
      end

      run("#{name}-#{op}", [erl: wrap.(a), qp: wrap.(b)], n, m, bytes, plain, 0)
    end
  end

  def exchange({e, d}, inputs, verify) do
    Enum.reduce(inputs, {e, d, 0, 0}, fn {id, fs, cancel}, {e, d, n, b} ->
      {:ok, w, c, e} = Qpax.encode(e, id, fs)

      {d, ack, blocked} =
        case Qpax.decode(d, id, w) do
          {:blocked, d} when cancel ->
            {a, d} = Qpax.cancel(d, id)
            {d, a, 1}

          {:blocked, d} ->
            {d, "", 1}

          {:ok, got, a, d} ->
            if verify, do: ^fs = got
            {d, a, 0}
        end

      {d, a} =
        for <<byte <- c>>, reduce: {d, ack} do
          {d, a} ->
            {:ok, ready, fb, d} = Qpax.feed_encoder(d, <<byte>>)
            if verify and ready != [], do: [{^id, ^fs}] = ready
            {d, a <> fb}
        end

      {:ok, e} = Qpax.feed_decoder(e, a)

      if verify and
           (d.waiting != [] or e.pending != 0 or e.table.rows != Qpax.DecoderTable.rows(d.table)),
         do: raise("desync")

      {e, d, n + byte_size(w) + byte_size(a) + byte_size(c), b + blocked}
    end)
  end

  def dynamic(cap, risk, inputs, policy) do
    opts = [capacity: cap, blocked: risk, policy: policy]
    e = Qpax.encoder(opts)
    {:ok, c, e} = if cap > 0, do: Qpax.capacity(e, cap), else: {:ok, "", e}

    {:ok, [], _, d} =
      Qpax.feed_encoder(Qpax.decoder(Keyword.take(opts, [:capacity, :blocked])), c)

    m = length(inputs)
    {_, _, n, b} = exchange({e, d}, inputs, true)
    plain = Enum.sum(for {_, fs, _} <- inputs, do: raw(fs))

    run(
      "#{policy}-#{cap}-#{risk}",
      [qp: fn -> exchange({e, d}, inputs, false) end],
      10,
      m,
      (n + byte_size(c)) / m,
      plain / m,
      b / m
    )
  end
end

base = [{":method", "GET"}, {":path", "/"}, {":scheme", "https"}, {":authority", "example.com"}]

typical = [
  {":method", "GET"},
  {":path", "/api/v1/users"},
  {":scheme", "https"},
  {":authority", "api.example.com"},
  {"accept", "application/json"},
  {"accept-encoding", "gzip, deflate, br"},
  {"user-agent", "Mozilla/5.0"},
  {"authorization", "Bearer token123"}
]

response = [
  {":status", "200"},
  {"content-type", "application/json"},
  {"content-length", "1234"},
  {"cache-control", "no-cache"},
  {"date", "Mon, 01 Jan 2024 00:00:00 GMT"}
]

:rand.seed(:exsss, {9204, 8, 2})

varied =
  for i <- 1..256,
      do:
        List.replace_at(typical, 1, {":path", "/items/#{i}"}) ++
          [{"x-trace-id", :binary.copy("a", i)}]

held =
  for i <- 1..96 do
    case rem(i, 3) do
      0 ->
        List.replace_at(base, 1, {":path", :binary.copy("/long", 10 * i)}) ++
          [{"cookie", "a=b"}, {"cookie", "r=#{i}"}, {"x-payload", :rand.bytes(i * 5)}]

      1 ->
        response ++
          [{"x-meta", :rand.bytes(128)}] ++ for(j <- 1..20, do: {"x-extra-#{j}", "v#{i}"})

      _ ->
        [{"x-trailer", :rand.bytes(64)}, {"x-trailer", "ok"}]
    end
  end

for {label, sets} <- [
      simple: [base],
      typical: [typical],
      response: [response],
      large: [for(i <- 1..50, do: {"x-header-#{i}", "value-#{i}"})],
      varied: varied,
      held: held
    ],
    do: Timing.corpus(label, sets)

for {name, s, n} <- [
      {"short", "www.example.com", 8000},
      {"long", :binary.copy("www.example.com", 256), 40},
      {"binary", :rand.bytes(1024), 80}
    ] do
  h = :qpack_huffman.encode(s)
  ^h = Qpax.Huffman.encode(s)
  {:ok, ^s} = :qpack_huffman.decode_safe(h)
  {:ok, ^s} = Qpax.Huffman.decode(h)
  ^s = :qpack_huffman.decode(h)

  Timing.run(
    "#{name}-permissive",
    [erl: fn -> :qpack_huffman.decode(h) end],
    n,
    1,
    byte_size(h),
    byte_size(s),
    0
  )

  Timing.run(
    "#{name}-henc",
    [erl: fn -> :qpack_huffman.encode(s) end, qp: fn -> Qpax.Huffman.encode(s) end],
    n,
    1,
    byte_size(h),
    byte_size(s),
    0
  )

  Timing.run(
    "#{name}-hdec",
    [erl: fn -> :qpack_huffman.decode_safe(h) end, qp: fn -> Qpax.Huffman.decode(h) end],
    n,
    1,
    byte_size(h),
    byte_size(s),
    0
  )
end

inputs =
  for i <- 1..128,
      do:
        {4 * i, [{"server", "srv#{div(i, 3)}"}, {"user-agent", "test"}, {"x", "abc"}],
         rem(i, 5) == 0}

for cap <- [0, 256, 4096, 16384],
    risk <- [0, 1, 16],
    policy <- [:auto, :static],
    do: Timing.dynamic(cap, risk, inputs, policy)

for {kind, body} <- [
      {"duplicates", <<65, 120, 1, 121>> <> :binary.copy(<<0>>, 255)},
      {"insertions", for(i <- 0..255, into: "", do: <<65, 120, 1, i>>)}
    ],
    cap <- [256, 4096, 16384] do
  data = Qpax.Wire.uint(32, 5, cap) <> body
  s = :qpack.new(%{max_dynamic_size: cap})
  d = Qpax.decoder(capacity: cap)

  f = fn ->
    {:ok, s} = :qpack.process_encoder_instructions(data, s)
    {s, :qpack.encode_insert_count_increment(256)}
  end

  g = fn ->
    {:ok, [], inc, d} = Qpax.feed_encoder(d, data)
    {d, inc}
  end

  {last, inc} = f.()
  {last2, ^inc} = g.()
  256 = :qpack.get_insert_count(last)
  256 = last2.table.total
  true = elem(last, 5) == last2.table.bytes
  true = Map.new(elem(last, 4), fn {i, p, _} -> {i, p} end) == Qpax.DecoderTable.rows(last2.table)

  Timing.run(
    "#{kind}-#{cap}",
    [erl: f, qp: g],
    20,
    256,
    (byte_size(data) + byte_size(inc)) / 256,
    2,
    0
  )
end
