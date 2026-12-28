defmodule Qpax.Policy do
  @moduledoc false
  def insert?(:explicit, _), do: false

  def insert?(:auto, {k, v}),
    do:
      k in [
        ":authority",
        "user-agent",
        "server",
        "accept",
        "content-type",
        "accept-language",
        "cache-control"
      ] and byte_size(v) <= 256
end

defmodule Qpax.Encoder do
  @moduledoc false
  import Qpax.Wire
  alias Qpax.{Fields, Table, Policy}

  defstruct table: %Table{},
            max: 0,
            budget: 0,
            known: 0,
            queues: %{},
            pins: %{},
            risk: %{},
            pending: 0,
            partial: nil,
            mode: :raw,
            policy: :auto,
            limit: 4096

  defp allowed(s, refs),
    do: fn i -> i < s.known and not Map.has_key?(s.pins, i) and not MapSet.member?(refs, i) end

  def capacity(s, n) when is_integer(n) and s.max > 0 and n >= 0 and n <= s.max do
    {:ok, uint(32, 5, n), %{s | table: Table.resize(s.table, n, allowed(s, MapSet.new()))}}
  catch
    :protected -> {:deferred, s}
  end

  def capacity(_, _), do: {:error, :capacity}

  def insert(s, p, refs \\ MapSet.new()) do
    t = s.table

    pair =
      case p do
        {:duplicate, i} -> Table.get(t, i)
        {_, _} -> p
      end

    next = Table.put(t, pair, allowed(s, refs))

    bytes =
      case p do
        {:duplicate, i} ->
          uint(0, 5, t.total - i - 1)

        {k, v} ->
          key =
            cond do
              i = name(k) -> uint(192, 6, i)
              i = t.names[k] -> uint(128, 6, t.total - i - 1)
              true -> literal(k, s.mode, 64, 5)
            end

          [key, literal(v, s.mode)]
      end

    {:ok, IO.iodata_to_binary(bytes), %{s | table: next}}
  catch
    :protected -> {:deferred, s}
    e -> {:error, e}
  end

  # A peer that withholds acknowledgments costs compression, not requests.
  def encode(%{pending: n, limit: limit} = s, _, fields) when n >= limit do
    lines = Enum.map(fields, &Fields.single(&1, s.mode))
    {:ok, IO.iodata_to_binary([<<0, 0>> | lines]), "", s}
  end

  def encode(s, id, fields) do
    can_risk = Map.has_key?(s.risk, id) or map_size(s.risk) < s.budget
    base = s.table.total

    {state, lines, bytes, refs} =
      Enum.reduce(fields, {s, [], [], MapSet.new()}, fn f, {acc, ls, bs, refs} ->
        {next, line, control, ref} = choose(acc, f, base, can_risk, refs)
        {next, [line | ls], [control | bs], if(ref, do: MapSet.put(refs, ref), else: refs)}
      end)

    ric = Enum.max(refs, fn -> -1 end) + 1
    state = track(state, id, ric, refs)
    section = [prefix(ric, if(ric == 0, do: 0, else: base), s.max), Enum.reverse(lines)]
    {:ok, IO.iodata_to_binary(section), IO.iodata_to_binary(Enum.reverse(bytes)), state}
  end

  defp choose(s, f, _, _, _) when tuple_size(f) == 3 or s.policy == :static or s.table.cap == 0,
    do: {s, Fields.single(f, s.mode), "", nil}

  defp choose(s, {k, v} = f, b, risk, refs) do
    cond do
      i = exact(f) ->
        {s, uint(192, 6, i), "", nil}

      true ->
        {s, bytes} =
          if !s.table.exact[f] and Policy.insert?(s.policy, f) do
            case insert(s, f, refs) do
              {:ok, ctrl, next} -> {next, ctrl}
              _ -> {s, ""}
            end
          else
            {s, ""}
          end

        i = s.table.exact[f]
        j = s.table.names[k]

        cond do
          i && (risk or i < s.known) ->
            code = if i < b, do: uint(128, 6, b - i - 1), else: uint(16, 4, i - b)
            {s, code, bytes, i}

          j && !name(k) && (risk or j < s.known) ->
            code = if j < b, do: uint(64, 4, b - j - 1), else: uint(0, 3, j - b)
            {s, [code, literal(v, s.mode)], bytes, j}

          true ->
            {s, Fields.single(f, s.mode), bytes, nil}
        end
    end
  end

  defp track(s, _, 0, _), do: s

  defp track(s, id, r, refs) do
    q = :queue.in({r, refs}, Map.get(s.queues, id, :queue.new()))
    pins = Enum.reduce(refs, s.pins, fn i, m -> Map.update(m, i, 1, &(&1 + 1)) end)
    risk = if r > s.known, do: Map.update(s.risk, id, r, &max(&1, r)), else: s.risk
    %{s | queues: Map.put(s.queues, id, q), pins: pins, risk: risk, pending: s.pending + 1}
  end

  defp advance(s, k) do
    %{s | known: max(s.known, k), risk: Map.reject(s.risk, fn {_, v} -> v <= k end)}
  end

  defp release({_, refs}, s) do
    pins =
      Enum.reduce(refs, s.pins, fn i, m ->
        if m[i] == 1, do: Map.delete(m, i), else: Map.update!(m, i, &(&1 - 1))
      end)

    %{s | pins: pins, pending: s.pending - 1}
  end

  def feedback(s, <<h, _::binary>> = bin) do
    {id, r} = read(bin, if(h >= 128, do: 7, else: 6))

    next =
      cond do
        h >= 128 ->
          q = s.queues[id] || throw(:ack)
          {{:value, {ric, _} = item}, tail} = :queue.out(q)

          queues =
            if :queue.is_empty(tail),
              do: Map.delete(s.queues, id),
              else: Map.put(s.queues, id, tail)

          advance(release(item, %{s | queues: queues}), ric)

        h >= 64 ->
          {q, queues} = Map.pop(s.queues, id, :queue.new())

          Enum.reduce(
            :queue.to_list(q),
            %{s | queues: queues, risk: Map.delete(s.risk, id)},
            &release/2
          )

        id == 0 or id + s.known > s.table.total ->
          throw(:increment)

        true ->
          advance(s, s.known + id)
      end

    {next, r}
  end
end
