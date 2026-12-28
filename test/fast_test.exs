defmodule FastTest do
  use ExUnit.Case
  alias Qpax.{Wire, Fields}

  # Use the general field parser directly, bypassing both specialized loops.
  defp reference("", _, ric, _, seen, out) do
    if seen != ric, do: throw(:ric)
    Enum.reverse(out)
  end

  defp reference(data, b, ric, t, seen, out) do
    {field, r, ref} = Fields.line(data, b, t)
    if ref > ric, do: throw(:ric)
    reference(r, b, ric, t, max(ref, seen), [field | out])
  end

  defp result(f) do
    {:ok, f.()}
  catch
    e -> {:error, e}
  end

  test "all initial field octets against general parser with dynamic entries" do
    :rand.seed(:exsss, {32, 99, 9204})
    d = Qpax.decoder(capacity: 4096)

    {:ok, [], _, d} =
      Qpax.feed_encoder(d, Wire.uint(32, 5, 4096) <> :binary.copy(<<65, 120, 1, 118>>, 64))

    for b <- [0, 32, 64], h <- 0..255, _ <- 1..12 do
      s = <<h, :rand.bytes(:rand.uniform(14))::binary>>
      expected = result(fn -> reference(s, b, 64, d.table, 0, []) end)
      assert result(fn -> Fields.decode(s, b, 64, d.table, d.limits) end) == expected
    end
  end

  test "all short static name inserts agree with incremental parser" do
    for cap <- [32, 256], i <- 0..98, n <- [0, 1, 126, 127] do
      {:ok, [], _, d} = Qpax.feed_encoder(Qpax.decoder(capacity: 256), Wire.uint(32, 5, cap))
      data = Wire.uint(192, 6, i) <> Wire.uint(0, 7, n) <> :binary.copy("a", n)
      <<first, tail::binary>> = data
      {:ok, [], _, part} = Qpax.feed_encoder(d, <<first>>)
      assert Qpax.feed_encoder(d, data) == Qpax.feed_encoder(part, tail)
    end
  end

  test "integer continuation changes at every prefix boundary" do
    for w <- 1..8, delta <- [0, 127, 128, 16383, 16384] do
      n = 2 ** w - 1 + delta
      assert {^n, ""} = Wire.read(Wire.uint(0, w, n), w)
    end
  end
end
