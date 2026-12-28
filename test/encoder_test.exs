defmodule EncoderTest do
  use ExUnit.Case
  import Qpax
  alias Qpax.{DecoderTable, Wire}

  defp start(cap, blocked, opts \\ []) do
    {:ok, setup, e} = capacity(encoder([capacity: cap, blocked: blocked] ++ opts), cap)
    {:ok, [], "", d} = feed_encoder(decoder(capacity: cap, blocked: blocked), setup)
    {e, d}
  end

  # Runs n sections with feedback delayed by lag sections. Returns the average
  # octets per section and the number of the last section that inserted.
  defp run({e, d}, n, lag, fields) do
    {_, _, _, bytes, last} =
      Enum.reduce(1..n, {e, d, :queue.new(), 0, 0}, fn i, {e, d, q, bytes, last} ->
        fs = fields.(i)
        {:ok, w, c, e} = encode(e, 4 * i, fs)
        {:ok, [], a, d} = feed_encoder(d, c)
        assert {:ok, ^fs, b, d} = decode(d, 4 * i, w)
        q = :queue.in(a <> b, q)

        {e, q} =
          if :queue.len(q) > lag do
            {{:value, x}, q} = :queue.out(q)
            {:ok, e} = feed_decoder(e, x)
            {e, q}
          else
            {e, q}
          end

        {e, d, q, bytes + byte_size(w) + byte_size(c), if(c == "", do: last, else: i)}
      end)

    {bytes / n, last}
  end

  defp request(agent) do
    [{":method", "GET"}, {":authority", "www.example.com"}, {":path", "/"}] ++
      [{"user-agent", "client/#{agent} (compatible; some longer product text)"}]
  end

  test "an entry in constant use does not freeze a full table" do
    for cap <- [512, 4096], lag <- [0, 10] do
      {bytes, last} = run(start(cap, 100), 1000, lag, &request(div(&1, 10)))
      assert last > 980
      # Literals for the user agent alone would take about 57.
      assert bytes < 20
    end
  end

  test "a stable set that fills the table causes no copying" do
    more = [{"accept", "application/vnd.a+json"}, {"accept-language", "en-GB"}]

    for cap <- [200, 256, 300, 360], blocked <- [0, 100], lag <- [0, 10] do
      {_, last} = run(start(cap, blocked), 300, lag, fn _ -> request(1) ++ more end)
      assert last <= 2
    end
  end

  test "values that never repeat do not turn over a full table" do
    {_, last} = run(start(512, 100), 300, 0, &request/1)
    assert last < 10
  end

  test "random policies, delivery, cancellation and capacity stay in step" do
    :rand.seed(:exsss, {1, 2, 2027})
    names = [":authority", "user-agent", "x-a", "x-b", "x-c"]

    policies = [:auto, {:auto, ["x-a", "x-b"]}, fn {k, _} -> k != "x-c" end, :explicit]

    for policy <- policies, blocked <- [0, 2, 50], cap <- [64, 150, 600] do
      Enum.reduce(1..150, Tuple.insert_at(start(cap, blocked, policy: policy), 2, ""), fn round,
                                                                                          {e, d,
                                                                                           held} ->
        {batch, {e, control}} =
          Enum.map_reduce(1..:rand.uniform(6), {e, ""}, fn n, {e, control} ->
            {more, e} =
              case :rand.uniform(12) do
                1 -> control(capacity(e, :rand.uniform(cap + 1) - 1), e)
                2 -> control(insert(e, {"x-c", "#{:rand.uniform(4)}"}), e)
                3 -> control(insert(e, {:duplicate, {"x-a", "#{:rand.uniform(4)}"}}), e)
                _ -> {"", e}
              end

            fs =
              for _ <- 1..:rand.uniform(5) do
                f = {Enum.random(names), "#{:rand.uniform(4)}"}
                if :rand.uniform(9) == 1, do: Tuple.insert_at(f, 2, :never), else: f
              end

            id = 4 * (10 * round + n)
            {:ok, w, c, e} = encode(e, id, fs)
            assert map_size(e.risk) <= blocked and :gb_sets.size(e.order) == map_size(e.risk)
            {{id, fs, w}, {e, control <> more <> c}}
          end)

        {early, late} = Enum.split_with(batch, fn _ -> :rand.uniform(2) == 1 end)
        {d, out, back} = deliver(d, early)
        gone = for {id, _, _} <- early, :rand.uniform(6) == 1, do: id

        {d, back} =
          Enum.reduce(gone, {d, back}, fn id, {d, back} ->
            # Cancel only what still waits, as decoded sections are acknowledged.
            if Map.has_key?(out, id) do
              {x, d} = cancel(d, id)
              {d, back <> x}
            else
              {d, back}
            end
          end)

        out = Map.drop(out, gone)
        {:ok, ready, x, d} = feed_encoder(d, control)
        assert Map.new(ready) == out
        {d, none, y} = deliver(d, late)
        assert none == %{}
        assert DecoderTable.rows(d.table) == e.table.rows

        # Often let feedback pile up for later rounds.
        held = held <> back <> x <> y

        {e, held} =
          if :rand.uniform(3) == 1 do
            {:ok, e} = feed_decoder(e, held)
            assert e.pins == %{} and e.risk == %{} and e.pending == 0
            assert e.known == e.table.total
            {e, ""}
          else
            {e, held}
          end

        assert Enum.sort(Map.keys(e.used)) == Enum.sort(Map.keys(e.table.rows))
        assert map_size(e.copied) <= map_size(e.table.rows)
        {e, d, held}
      end)
    end
  end

  defp control({:ok, bytes, e}, _), do: {bytes, e}
  defp control({:deferred, e}, _), do: {"", e}
  defp control({:error, _}, e), do: {"", e}

  defp deliver(d, sections) do
    Enum.reduce(sections, {d, %{}, ""}, fn {id, fs, w}, {d, waiting, back} ->
      case decode(d, id, w) do
        {:ok, ^fs, a, d} -> {d, waiting, back <> a}
        {:blocked, d} -> {d, Map.put(waiting, id, fs), back}
      end
    end)
  end

  test "policy accepts more names or a function" do
    fields = [{"x-version", "1"}, {"x-token", "s", :never}, {"accept", "x"}]

    for {policy, inserted} <- [
          {:auto, [{"accept", "x"}]},
          {{:auto, ["x-version", "x-token"]}, [{"x-version", "1"}, {"accept", "x"}]},
          {fn {k, v} -> k == "x-version" and v == "1" end, [{"x-version", "1"}]},
          {fn _ -> true end, [{"x-version", "1"}, {"accept", "x"}]}
        ] do
      {e, d} = start(256, 1, policy: policy)
      {:ok, w, c, e} = encode(e, 0, fields)
      assert Enum.sort(Map.values(e.table.rows)) == Enum.sort(inserted)
      {:ok, [], _, d} = feed_encoder(d, c)
      assert {:ok, ^fields, _, _} = decode(d, 0, w)
    end

    long = {"x-version", String.duplicate("a", 257)}
    {e, _} = start(4096, 1, policy: {:auto, ["x-version"]})
    assert {:ok, _, "", _} = encode(e, 0, [long])

    for bad <- [{:auto, "x"}, {:auto, [:x]}, fn _, _ -> true end, {:static, []}] do
      assert_raise ArgumentError, fn -> encoder(policy: bad) end
    end
  end

  test "duplicate by field" do
    {e, d} = start(256, 1)
    {:ok, a, e} = insert(e, {"x", "1"})
    {:ok, b, e} = insert(e, {"y", "2"})
    assert {:ok, <<1>> = c, next} = insert(e, {:duplicate, {"x", "1"}})
    assert {:ok, ^c, ^next} = insert(e, {:duplicate, 0})
    assert {:error, :dynamic_index} = insert(e, {:duplicate, {"x", "2"}})
    {:ok, [], <<3>>, d} = feed_encoder(d, a <> b <> c)
    assert DecoderTable.rows(d.table) == next.table.rows

    for bad <- [{"x", "1", :never}, {"x", 1}, "x", nil] do
      assert_raise ArgumentError, fn -> insert(e, {:duplicate, bad}) end
    end
  end

  test "inspecting state does not reveal field values" do
    {e, d} = start(256, 1)
    {:ok, w, c, e} = encode(e, 0, [{":authority", "s3cret"}, {"cookie", "s3cret", :never}])
    {:blocked, waiting} = decode(d, 0, w)
    {:ok, [], _, full} = feed_encoder(d, c)
    {:ok, [], _, partial} = feed_encoder(d, <<197, 100, "s3cret">>)

    for state <- [e, e.table, waiting, full, full.table, partial] do
      text = inspect(state, limit: :infinity, printable_limit: :infinity, binaries: :as_strings)
      refute text =~ "s3cret"
      assert text =~ "cap: 256" or text =~ "max: 256"
    end
  end

  test "feedback cost stays near linear in unacknowledged sections" do
    cost = fn n ->
      {e, _} = start(262_144, 5000)

      e =
        Enum.reduce(1..n, e, fn i, e ->
          {:ok, _, _, e} = encode(e, 4 * i, [{"server", "v#{i}"}])
          e
        end)

      acks = for i <- 1..n, into: "", do: Wire.uint(128, 7, 4 * i)

      for feedback <- [:binary.copy(<<1>>, n), acks] do
        {:reductions, a} = Process.info(self(), :reductions)
        {:ok, _} = feed_decoder(e, feedback)
        {:reductions, b} = Process.info(self(), :reductions)
        b - a
      end
    end

    # Eight times the sections. Quadratic work would cost about 64 times more.
    for {small, large} <- Enum.zip(cost.(250), cost.(2000)), do: assert(large < 20 * small)
  end

  test "table entries do not keep received packets alive" do
    pad = :binary.copy(Wire.uint(32, 5, 65_536), 300)

    for size <- [1, 65, 200, 700] do
      {_, d} = start(65_536, 0)
      insert = <<65, "x">> <> Wire.uint(0, 7, size) <> :binary.copy("y", size) <> pad

      d =
        Enum.reduce(1..50, d, fn _, d ->
          {:ok, [], _, d} = feed_encoder(d, :binary.copy(insert))
          d
        end)

      held =
        for {_, {k, v}} <- DecoderTable.rows(d.table),
            do: :binary.referenced_byte_size(k) + :binary.referenced_byte_size(v)

      assert Enum.sum(held) <= 4 * d.table.bytes
    end
  end
end
