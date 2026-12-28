defmodule Qpax.Decoder do
  @moduledoc false
  import Qpax.Wire
  alias Qpax.Fields
  alias Qpax.DecoderTable, as: Table
  defstruct table: %Table{}, max: 0, budget: 0, partial: nil, waiting: [], bytes: 0, limits: %{}

  def instruction(t, max, <<h, _::binary>> = data) do
    cond do
      h >= 128 ->
        {i, a} = read(data, 6)
        {k, _} = if h >= 192, do: entry(i), else: Table.relative(t, i)
        {v, r} = str(a)
        {Table.named(t, k, v), r}

      h >= 64 ->
        {k, a} = str(data, 5)
        {v, r} = str(a)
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

    if ric > s.table.total or (s.waiting != [] and Enum.any?(s.waiting, &(elem(&1, 0) == id))) do
      ids = MapSet.new(s.waiting, &elem(&1, 0))
      if MapSet.size(MapSet.put(ids, id)) > s.budget, do: throw(:blocked_streams)
      size = s.bytes + byte_size(r)

      if length(s.waiting) >= s.limits.sections or size > s.limits.bytes,
        do: throw({:limit, :blocked})

      item = {id, ric, base, :binary.copy(r)}
      {:blocked, %{s | waiting: [item | s.waiting], bytes: size}}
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
    waiting = Enum.reject(s.waiting, &(elem(&1, 0) == id))

    {uint(64, 6, id),
     %{s | waiting: waiting, bytes: Enum.sum(Enum.map(waiting, &byte_size(elem(&1, 3))))}}
  end

  def resume(%{waiting: []} = s, acc), do: {s, acc}

  def resume(s, acc) do
    {waiting, _, bytes, acc} =
      Enum.reduce(Enum.reverse(s.waiting), {[], MapSet.new(), 0, acc}, fn item, state ->
        {id, ric, base, r} = item
        {pending, held, n, {ready, feedback, known}} = state

        if ric > s.table.total or MapSet.member?(held, id) do
          {[item | pending], MapSet.put(held, id), n + byte_size(r), {ready, feedback, known}}
        else
          fields = resumed_fields(s, id, r, base, ric)
          {pending, held, n, {[{id, fields} | ready], [ack(id, ric) | feedback], max(known, ric)}}
        end
      end)

    {%{s | waiting: waiting, bytes: bytes}, acc}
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
