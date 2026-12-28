defmodule Qpax.Control do
  @moduledoc false
  alias Qpax.{Wire, Encoder, Decoder}

  def feed(s, "", _), do: {:ok, [], "", s}

  # Complete raw inserts with a static name need neither buffering nor a
  # readiness scan when no sections are waiting. Keep the general parser for
  # continuations, partial instructions, other representations and batches.
  def feed(
        %Decoder{partial: nil, waiting: [], max: max} = s,
        <<3::2, i::6, l, v::binary-size(l)>>,
        :encoder
      )
      when max > 0 and i < 63 and l < 127, do: static_insert(s, i, v)

  def feed(
        %Decoder{partial: nil, waiting: [], max: max} = s,
        <<255, x, l, v::binary-size(l)>>,
        :encoder
      )
      when max > 0 and x < 36 and l < 127, do: static_insert(s, x + 63, v)

  def feed(s, data, context) do
    {state, {ready, out, k}} = collect(s, data, {[], [], s.table.total})
    inc = state.table.total - k
    bytes = if inc > 0, do: Wire.uint(0, 6, inc), else: ""
    {:ok, Enum.reverse(ready), IO.iodata_to_binary(Enum.reverse(out, [bytes])), state}
  catch
    {:error, _} = e -> e
    {:limit, _} = e -> e
    e -> Wire.error(context, e)
  end

  defp static_insert(s, i, v) do
    {k, _} = Wire.entry(i)
    t = Qpax.DecoderTable.named(s.table, k, v)
    {:ok, [], <<1>>, %{s | table: t}}
  catch
    e -> Wire.error(:encoder, e)
  end

  defp collect(s, "", acc), do: {s, acc}
  defp collect(%{partial: nil} = s, data, acc), do: run(s, data, acc)

  # Group tiny fragments to bound list overhead even for byte-at-a-time input.
  defp collect(%{partial: {chunks, need, {batch, count}}} = s, data, acc)
       when byte_size(data) < need do
    batch = [:binary.copy(data) | batch]

    {chunks, group} =
      if count == 255,
        do: {[IO.iodata_to_binary(Enum.reverse(batch)) | chunks], {[], 0}},
        else: {chunks, {batch, count + 1}}

    {%{s | partial: {chunks, need - byte_size(data), group}}, acc}
  end

  defp collect(%{partial: {chunks, need, {batch, _}}} = s, data, acc) do
    <<part::binary-size(^need), tail::binary>> = data
    bin = IO.iodata_to_binary(Enum.reverse(chunks, Enum.reverse(batch, [part])))
    {s, acc} = run(%{s | partial: nil}, bin, acc)
    collect(s, tail, acc)
  end

  defp feedback(s, bin) do
    Encoder.feedback(s, bin)
  catch
    {:need, n} -> {:more, n}
  end

  defp run(s, "", acc), do: {s, acc}

  defp run(%Decoder{max: 0}, _, _), do: throw(:disabled)
  defp run(%Decoder{} = s, bin, acc), do: instructions(s, s.table, bin, acc)

  defp run(%Encoder{} = s, bin, acc) do
    case feedback(s, bin) do
      {:more, n} -> partial(s, bin, n, acc)
      {next, tail} -> run(next, tail, acc)
    end
  end

  # Keep the outer state unchanged until we need to process a waiter or
  # return to the caller. A chunk may contain many table changes.
  defp instructions(s, t, "", acc), do: {%{s | table: t}, acc}

  # Complete raw literals and short duplicates can consume the match
  # context directly. With waiters every insert must pass through resume.
  defp instructions(%{waiting: []} = s, t, <<i, tail::binary>>, acc) when i < 31 do
    instructions(s, Qpax.DecoderTable.duplicate(t, i), tail, acc)
  end

  defp instructions(
         %{waiting: []} = s,
         t,
         <<2::3, n::5, k::binary-size(n), l, v::binary-size(l), tail::binary>>,
         acc
       )
       when n < 31 and l < 127 do
    instructions(s, Qpax.DecoderTable.put(t, k, v), tail, acc)
  end

  defp instructions(s, t, bin, acc) do
    case Decoder.instruction(t, s.max, bin) do
      {:more, n} ->
        partial(%{s | table: t}, bin, n, acc)

      {next, tail} when s.waiting != [] and next.total > t.total ->
        {s, acc} = Decoder.resume(%{s | table: next}, acc)
        instructions(s, next, tail, acc)

      {next, tail} ->
        instructions(s, next, tail, acc)
    end
  end

  defp partial(s, bin, n, acc) do
    if n + byte_size(bin) > 33_554_452, do: throw(:string_limit)
    {%{s | partial: {[:binary.copy(bin)], n, {[], 0}}}, acc}
  end
end
