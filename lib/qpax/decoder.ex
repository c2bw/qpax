defmodule Qpax.Decoder do
  @moduledoc false
  import Qpax.Wire
  alias Qpax.Fields
  alias Qpax.DecoderTable, as: Table

  # The state holds header values, which must not reach logs.
  @derive {Inspect, only: [:max, :budget, :held, :bytes, :limits]}

  # waiting maps each blocked stream to a queue of {seq, ric, base, body}, and
  # heads orders the oldest section of each stream by {ric, seq, id}. Only a head
  # can be released, so an insert need not look at the other sections.
  defstruct table: %Table{},
            max: 0,
            budget: 0,
            partial: nil,
            waiting: %{},
            heads: :gb_sets.new(),
            held: 0,
            seq: 0,
            bytes: 0,
            limits: %{}

  def instruction(t, max, <<h, _::binary>> = data) do
    room = t.cap - 32

    cond do
      h >= 128 ->
        {i, a} = read(data, 6)
        {k, _} = if h >= 192, do: entry(i), else: Table.relative(t, i)
        {v, r} = str(a, 7, room - byte_size(k))
        {Table.named(t, k, v), r}

      h >= 64 ->
        {k, a} = str(data, 5, room)
        {v, r} = str(a, 7, room - byte_size(k))
        {Table.put(t, k, v), r}

      h >= 32 ->
        {cap, r} = read(data, 5)
        if cap > max, do: throw(:capacity)
        {Table.resize(t, cap), r}

      true ->
        {i, r} = read(data, 5)
        {Table.duplicate(t, i), r}
    end
  catch
    {:need, n} -> {:more, n}
  end

  def section(s, id, bin) do
    if byte_size(bin) > s.limits.wire, do: throw({:limit, :wire})
    {ric, base, r} = parse(bin, s.max, s.table.total)

    queue = s.waiting[id]

    if ric > s.table.total or queue != nil do
      if queue == nil and map_size(s.waiting) >= s.budget, do: throw(:blocked_streams)
      size = s.bytes + byte_size(r)
      if s.held >= s.limits.sections or size > s.limits.bytes, do: throw({:limit, :blocked})

      item = {s.seq, ric, base, :binary.copy(r)}
      heads = if queue, do: s.heads, else: :gb_sets.add({ric, s.seq, id}, s.heads)
      waiting = Map.put(s.waiting, id, :queue.in(item, queue || :queue.new()))

      {:blocked,
       %{s | waiting: waiting, heads: heads, held: s.held + 1, seq: s.seq + 1, bytes: size}}
    else
      fields = Fields.decode(r, base, ric, s.table, s.limits)
      {:ok, fields, ack(id, ric), s}
    end
  catch
    {:limit, _} = e -> e
    {:need, _} -> error(:section, :truncated)
    e -> error(:section, e)
  end

  defp ack(_, 0), do: ""
  defp ack(id, _), do: uint(128, 7, id)

  def cancel(s, id) do
    {uint(64, 6, id), drop(s, id, Map.pop(s.waiting, id))}
  end

  defp drop(s, _, {nil, _}), do: s

  defp drop(s, id, {queue, waiting}) do
    {seq, ric, _, _} = :queue.get(queue)
    items = :queue.to_list(queue)

    %{
      s
      | waiting: waiting,
        heads: :gb_sets.delete({ric, seq, id}, s.heads),
        held: s.held - length(items),
        bytes: s.bytes - Enum.sum(Enum.map(items, &byte_size(elem(&1, 3))))
    }
  end

  # Decode everything the table now satisfies, in arrival order.
  def resume(s, acc) do
    {s, due} = due(s, [])

    acc =
      Enum.reduce(Enum.sort(due), acc, fn {_, id, ric, base, r}, {ready, feedback, known} ->
        fields = resumed_fields(s, id, r, base, ric)
        {[{id, fields} | ready], [ack(id, ric) | feedback], max(known, ric)}
      end)

    {s, acc}
  end

  defp due(%{held: 0} = s, out), do: {s, out}

  defp due(s, out) do
    case :gb_sets.smallest(s.heads) do
      {ric, _, _} when ric > s.table.total ->
        {s, out}

      {ric, seq, id} = head ->
        {{:value, {_, _, base, r}}, rest} = :queue.out(Map.fetch!(s.waiting, id))
        heads = :gb_sets.delete(head, s.heads)

        {waiting, heads} =
          case :queue.peek(rest) do
            :empty ->
              {Map.delete(s.waiting, id), heads}

            {:value, {next, need, _, _}} ->
              {Map.put(s.waiting, id, rest), :gb_sets.add({need, next, id}, heads)}
          end

        s = %{s | waiting: waiting, heads: heads, held: s.held - 1, bytes: s.bytes - byte_size(r)}
        due(s, [{seq, id, ric, base, r} | out])
    end
  end

  defp resumed_fields(s, id, r, base, ric) do
    Fields.decode(r, base, ric, s.table, s.limits)
  catch
    {:limit, reason} ->
      throw({:limit, {id, reason}})

    reason ->
      {:error, details} =
        error(
          :section,
          case reason do
            {:need, _} -> :truncated
            other -> other
          end
        )

      throw({:error, Map.put(details, :stream_id, id)})
  end
end
