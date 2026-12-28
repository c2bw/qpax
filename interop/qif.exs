defmodule Qif do
  def parse(s) do
    s
    |> String.split("\n")
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.chunk_by(&(&1 == ""))
    |> Enum.reject(&(hd(&1) == ""))
    |> Enum.map(fn lines ->
      Enum.map(lines, fn l ->
        [k, v] = :binary.split(l, "\t")
        {k, v}
      end)
    end)
  end

  def record(_, ""), do: ""
  def record(i, b), do: <<i::64, byte_size(b)::32, b::binary>>
  def records(path), do: unpack(File.read!(path), [])
  defp unpack("", acc), do: Enum.reverse(acc)
  defp unpack(<<i::64, n::32, b::binary-size(n), r::binary>>, acc), do: unpack(r, [{i, b} | acc])

  def encode(fields, opts, ack) do
    e = Qpax.encoder([strings: :auto] ++ opts)

    {:ok, cap, e} =
      if opts[:capacity] > 0, do: Qpax.capacity(e, opts[:capacity]), else: {:ok, "", e}

    {bytes, e} =
      Enum.map_reduce(Enum.with_index(fields, 1), e, fn {fs, i}, e ->
        id = i * 4
        {:ok, b, c, e} = Qpax.encode(e, id, fs)

        e =
          if ack == 1 and :binary.first(b) > 0 do
            {:ok, next} = Qpax.feed_decoder(e, Qpax.Wire.uint(128, 7, id))
            next
          else
            e
          end

        {[record(0, c), record(id, b)], e}
      end)

    File.write!("qp.bin", [record(0, cap), bytes])
    e
  end

  def decode(opts) do
    {results, d} =
      Enum.map_reduce(records("ext.bin"), Qpax.decoder(opts), fn
        {0, data}, d ->
          {:ok, [], feedback, d} = Qpax.feed_encoder(d, data)
          {{nil, feedback}, d}

        {i, data}, d ->
          {:ok, fs, feedback, d} = Qpax.decode(d, i, data)
          {{Enum.map(fs, &{elem(&1, 0), elem(&1, 1)}), feedback}, d}
      end)

    0 = Qpax.needed(d)
    {fs, feedback} = Enum.unzip(results)
    File.write!("qp.feedback", feedback)
    Enum.reject(fs, &is_nil/1)
  end

  def cmd(tool, args) do
    {s, 0} = System.cmd(Path.expand(tool), Enum.map(args, &to_string/1))
    s
  end

  def run(file, cap, budget, ack) do
    opts = [capacity: cap, blocked: budget]
    src = File.read!(file) <> "\n\n"
    fields = parse(src)
    e = encode(fields, opts, ack)
    args = ["-s", budget, "-t", cap]
    File.write!("input", if(cap > 0, do: "## t 0\n## t #{cap}\n", else: "") <> src)
    cmd("ls-qpack/encode", args ++ ["-n", "-a", ack, "-i", "input", "-o", "ext.bin"])
    ^fields = decode(opts)
    ^fields = parse(cmd("ls-qpack/decode", args ++ ["-S", "-i", "qp.bin"]))
    File.write!("input", src)
    cmd("ngtool", ["encode", cap, budget, ack, "input", "ext.bin"])
    ^fields = decode(opts)
    ^fields = parse(cmd("ngtool", ["decode", cap, budget, ack, "qp.bin", "feedback"]))

    if ack == 0 do
      cmd("ngtool", ["encode", cap, budget, ack, "input", "replay.bin", "qp.feedback"])
      true = File.read!("ext.bin") == File.read!("replay.bin")

      {:ok, final} =
        Qpax.feed_decoder(e, IO.iodata_to_binary(Enum.map(records("feedback"), &elem(&1, 1))))

      true = final.known == e.table.total
      0 = final.pending
      0 = Qpax.needed(final)
    end

    IO.puts("#{Path.basename(file)} #{cap} #{budget} #{ack} #{length(fields)} #{e.table.total}")
  end
end

File.cd!(System.fetch_env!("QR"))

for f <- Path.wildcard("qifs/qifs/*.qif"),
    cap <- [0, 256, 512, 4096],
    b <- [0, 100],
    a <- [0, 1],
    do: Qif.run(f, cap, b, a)

# Draft-era negative fixtures must be classified against the final static table.
for i <- 1..12 do
  [{id, b}] = Qif.records("qifs/encoded/errors/err#{i}")
  d = Qpax.decoder(capacity: 4096)

  case {id, i} do
    {0, _} -> {:error, %{code: 513}} = Qpax.feed_encoder(d, b)
    {_, 9} -> {:ok, [{":authority", ""}], "", _} = Qpax.decode(d, id, b)
    {_, 10} -> {:ok, [{"x-xss-protection", "1; mode=block"}], "", _} = Qpax.decode(d, id, b)
    _ -> {:error, %{code: 512}} = Qpax.decode(d, id, b)
  end
end

IO.puts("Draft errors classified: 10 rejected and two valid RFC 9204 static fields")
