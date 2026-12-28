defmodule Qpax.Policy do
  @moduledoc false
  @names [
    ":authority",
    "user-agent",
    "server",
    "accept",
    "content-type",
    "accept-language",
    "cache-control"
  ]

  def valid?(p) when p in [:auto, :static, :explicit] or is_function(p, 1), do: true
  def valid?({:auto, names}) when is_list(names), do: Enum.all?(names, &is_binary/1)
  def valid?(_), do: false

  def insert?(:explicit, _), do: false
  def insert?(:auto, f), do: insert?({:auto, []}, f)
  def insert?({:auto, more}, {k, v}), do: byte_size(v) <= 256 and (k in @names or k in more)
  def insert?(choose, f), do: choose.(f)
end

defmodule Qpax.Encoder do
  @moduledoc false
  import Qpax.Wire, except: [entry: 1]
  alias Qpax.{Fields, Table, Policy}

  # The state holds header values, which must not reach logs.
  @derive {Inspect, only: [:max, :budget, :known, :pending, :limit]}

  defstruct table: %Table{},
            max: 0,
            budget: 0,
            known: 0,
            queues: %{},
            pins: %{},
            risk: %{},
            # The entries of risk as {ric, id}, to release them in order.
            order: :gb_sets.new(),
            # These only guide automatic insertion. Time is counted in sections.
            # used holds when each entry was added, when it was first and last used
            # and by how many sections, counting copies as one entry. copied maps a
            # copy to its original, and drain is an entry to leave unused.
            now: 0,
            lag: 0,
            used: %{},
            copied: %{},
            missed: {%{}, %{}},
            drain: nil,
            pending: 0,
            partial: nil,
            mode: :raw,
            policy: :auto,
            limit: 4096

  defp allowed(s, refs),
    do: fn i -> i < s.known and not Map.has_key?(s.pins, i) and not MapSet.member?(refs, i) end

  def capacity(s, n) when is_integer(n) and s.max > 0 and n >= 0 and n <= s.max do
    {:ok, uint(32, 5, n), tidy(s, Table.resize(s.table, n, allowed(s, MapSet.new())))}
  catch
    :protected -> {:deferred, s}
  end

  def capacity(_, _), do: {:error, :capacity}

  # Replace the table and forget what was known about evicted entries.
  defp tidy(s, t) do
    gone = Enum.to_list(first(s.table)..(first(t) - 1)//1)
    drain = if s.drain not in gone, do: s.drain
    %{s | table: t, used: Map.drop(s.used, gone), copied: Map.drop(s.copied, gone), drain: drain}
  end

  def insert(s, p, refs \\ MapSet.new()) do
    t = s.table

    p =
      case p do
        {:duplicate, {_, _} = f} -> {:duplicate, t.exact[f] || throw(:dynamic_index)}
        _ -> p
      end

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

    s = tidy(s, next)

    {:ok, IO.iodata_to_binary(bytes),
     %{s | used: Map.put(s.used, t.total, {s.now, s.now, s.now, 1})}}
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
    s = %{s | now: s.now + 1}
    can_risk = Map.has_key?(s.risk, id) or map_size(s.risk) < s.budget
    base = s.table.total

    {state, lines, bytes, refs} =
      Enum.reduce(fields, {s, [], [], MapSet.new()}, fn f, {acc, ls, bs, refs} ->
        {next, line, control, ref} = choose(acc, f, base, can_risk, refs)
        {next, [line | ls], [control | bs], if(ref, do: MapSet.put(refs, ref), else: refs)}
      end)

    used =
      Enum.reduce(refs, state.used, fn i, used ->
        Map.update!(used, i, fn
          {added, first, last, uses} when last < s.now -> {added, first, s.now, uses + 1}
          same -> same
        end)
      end)

    state = %{state | used: used}
    ric = Enum.max(refs, fn -> -1 end) + 1
    state = track(state, id, ric, refs)
    section = [prefix(ric, if(ric == 0, do: 0, else: base), s.max), Enum.reverse(lines)]
    {:ok, IO.iodata_to_binary(section), IO.iodata_to_binary(Enum.reverse(bytes)), state}
  end

  defp choose(s, f, _, _, _) when tuple_size(f) == 3 or s.policy == :static or s.table.cap == 0,
    do: {s, Fields.single(f, s.mode), "", nil}

  defp choose(s, {k, v} = f, b, risk, refs) do
    if i = exact(f) do
      {s, uint(192, 6, i), "", nil}
    else
      {s, bytes, i} = entry(s, f, risk, refs)
      j = s.table.names[k]

      cond do
        i ->
          code = if i < b, do: uint(128, 6, b - i - 1), else: uint(16, 4, i - b)
          {s, code, bytes, i}

        j && !name(k) && (risk or j < s.known) && (j != s.drain or MapSet.member?(refs, j)) ->
          code = if j < b, do: uint(64, 4, b - j - 1), else: uint(0, 3, j - b)
          {s, [code, literal(v, s.mode)], bytes, j}

        true ->
          {s, Fields.single(f, s.mode), bytes, nil}
      end
    end
  end

  # Finds or adds the entry for a field. The index is nil when this section
  # must not refer to an entry.
  defp entry(s, f, risk, refs) do
    i = s.table.exact[f]

    cond do
      i == nil -> if Policy.insert?(s.policy, f), do: admit(s, f, risk, refs), else: {s, "", nil}
      i == s.drain and not MapSet.member?(refs, i) -> renew(s, i, risk, refs)
      true -> {s, "", usable(s, i, risk)}
    end
  end

  defp usable(s, i, risk) do
    old = s.copied[i]

    cond do
      risk or i < s.known -> i
      # Until a copy is acknowledged, the original serves if it is still there.
      old != nil and old < s.known and Map.has_key?(s.table.rows, old) -> old
      true -> nil
    end
  end

  # Any field may use free space. Once the table is full, a field must repeat,
  # and may only displace entries that have been idle for at least twice as long
  # as it took to repeat. A working set that does not fit thus stays as it is.
  defp admit(s, f, risk, refs) do
    cost = Table.size(f)
    key = :erlang.phash2(f)
    {young, old} = s.missed
    seen = young[key] || old[key]

    cond do
      cost > s.table.cap ->
        {s, "", nil}

      s.table.bytes + cost <= s.table.cap ->
        add(s, f, cost, risk, refs, 2, "")

      seen == nil or elem(seen, 1) == s.now ->
        {missed(s, key, s.now, 1), "", nil}

      true ->
        {since, last, count} = seen
        s = missed(s, key, since, count + 1)
        idle = 2 * (s.now - last)

        need = s.table.bytes + cost - s.table.cap

        # Costs that may not pay off must first be matched by what the misses
        # have cost. Without blocked-stream credit even the insert is such a
        # cost, and the field should last until its entry can be used.
        lost = count * cost
        worthwhile = risk or (count > 2 and s.now - since >= lag(s))

        if worthwhile and fits?(s, first(s.table), refs, idle, need, 256),
          do: clear(s, f, cost, risk, refs, idle, lost, 4, ""),
          else: {s, "", nil}
    end
  end

  # Remember when recent misses began, when they last occurred and their number,
  # by hash, in two generations of bounded size.
  defp missed(%{missed: {young, _}} = s, key, since, n) when map_size(young) >= 64,
    do: %{s | missed: {%{key => {since, s.now, n}}, young}}

  defp missed(%{missed: {young, old}} = s, key, since, n),
    do: %{s | missed: {Map.put(young, key, {since, s.now, n}), old}}

  # Sections encoded between an insert and its acknowledgment.
  defp lag(s) do
    case s.used[s.known] do
      {added, _, _, _} -> max(s.lag, s.now - added)
      nil -> s.lag
    end
  end

  defp add(s, f, cost, risk, refs, idle, ctrl) do
    case insert(s, f, refs) do
      {:ok, more, next} ->
        i = next.table.total - 1
        refs = MapSet.put(refs, i)
        {next, extra} = reserve(next, cost, refs, idle)
        {next, ctrl <> more <> extra, if(risk, do: i)}

      _ ->
        {s, ctrl, nil}
    end
  end

  # Copy the oldest entry in use while there is still room, since that is much
  # cheaper than draining it once another insert has filled the table. A table
  # filled by a single section shows no turnover, so leave its space alone.
  defp reserve(s, cost, refs, idle) do
    with {room, i} when i != nil <- room(s, refs, idle, cost),
         size = Table.size(s.table.rows[i]),
         true <-
           elem(s.used[i], 0) < s.now and size <= room and room < size + cost and
             not idle?(s, i, refs, idle),
         {:ok, ctrl, s} <- copy(s, i, refs) do
      {s, ctrl}
    else
      _ -> {s, ""}
    end
  end

  # Entries leave in insertion order, so one in constant use would block every
  # later insert. RFC 9204 section 2.1.1.1 suggests copying it to the front. If
  # sections in flight prevent that, stop using it until they are acknowledged.
  defp clear(s, f, cost, risk, refs, idle, lost, copies, ctrl) do
    {room, next} = room(s, refs, idle, cost)

    cond do
      room >= cost ->
        add(s, f, cost, risk, refs, idle, ctrl)

      next == nil or idle?(s, next, refs, idle) or copies == 0 ->
        {s, ctrl, nil}

      true ->
        case copy(s, next, refs) do
          {:ok, more, s} -> clear(s, f, cost, risk, refs, idle, lost, copies - 1, ctrl <> more)
          _ -> {drain(s, next, lost), ctrl, nil}
        end
    end
  end

  # Sections use literals for the entry until acknowledgments release it.
  defp drain(s, i, lost) do
    if lost >= 2 * lag(s) * Table.size(s.table.rows[i]), do: %{s | drain: i}, else: s
  end

  defp renew(s, i, risk, refs) do
    case copy(s, i, refs) do
      {:ok, ctrl, next} -> {next, ctrl, usable(next, next.table.total - 1, risk)}
      _ -> {s, "", nil}
    end
  end

  defp copy(s, i, refs) do
    with {:ok, ctrl, next} <- insert(s, {:duplicate, i}, refs) do
      n = s.table.total
      copied = Map.put(next.copied, n, i)
      used = Map.put(next.used, n, put_elem(s.used[i], 0, s.now))
      {:ok, ctrl, %{next | copied: copied, used: used, drain: if(s.drain != i, do: s.drain)}}
    end
  end

  defp first(t), do: t.total - map_size(t.rows)

  # Octets available without evicting an entry in use, and the first entry in
  # use, or nil if there is ample room before reaching one.
  defp room(s, refs, idle, cost) do
    free = allowed(s, refs)
    start = s.table.cap - s.table.bytes
    room(s, first(s.table), start, cost, &(free.(&1) and idle?(s, &1, refs, idle)))
  end

  defp room(%{table: %{total: i}}, i, n, _, _), do: {n, nil}

  defp room(s, i, n, cost, free) do
    size = Table.size(s.table.rows[i])

    cond do
      n >= cost + size -> {n, nil}
      free.(i) -> room(s, i + 1, n + size, cost, free)
      true -> {n, i}
    end
  end

  # Whether removing idle entries anywhere in the table would make enough room.
  # The bound keeps a miss cheap when a large table is in full use.
  defp fits?(_, _, _, _, need, _) when need <= 0, do: true
  defp fits?(_, _, _, _, _, 0), do: false
  defp fits?(%{table: %{total: i}}, i, _, _, _, _), do: false

  defp fits?(s, i, refs, idle, need, left) do
    size = if idle?(s, i, refs, idle), do: Table.size(s.table.rows[i]), else: 0
    fits?(s, i + 1, refs, idle, need - size, left - 1)
  end

  # A replaced original is idle at once. Other entries must have been unused for
  # the given time and for three times their own average interval between uses,
  # so that a chance repeat does not displace an entry in regular use.
  defp idle?(s, i, refs, idle) do
    {_, first, last, uses} = s.used[i]
    unused = s.now - last

    not MapSet.member?(refs, i) and
      (s.table.exact[s.table.rows[i]] != i or
         (unused >= idle and unused * (uses - 1) >= 3 * (last - first)))
  end

  defp track(s, _, 0, _), do: s

  defp track(s, id, r, refs) do
    q = :queue.in({r, refs}, Map.get(s.queues, id, :queue.new()))
    pins = Enum.reduce(refs, s.pins, fn i, m -> Map.update(m, i, 1, &(&1 + 1)) end)
    s = %{s | queues: Map.put(s.queues, id, q), pins: pins, pending: s.pending + 1}
    if r > max(s.known, Map.get(s.risk, id, 0)), do: risk(s, id, r), else: s
  end

  defp risk(s, id, r) do
    s = safe(s, id)
    %{s | risk: Map.put(s.risk, id, r), order: :gb_sets.add({r, id}, s.order)}
  end

  defp safe(s, id) do
    case Map.pop(s.risk, id) do
      {nil, _} -> s
      {r, risk} -> %{s | risk: risk, order: :gb_sets.delete({r, id}, s.order)}
    end
  end

  defp advance(s, k) when k <= s.known, do: s

  defp advance(s, k) do
    {added, _, _, _} = s.used[k - 1]
    settle(%{s | known: k, lag: s.now - added})
  end

  defp settle(s) when map_size(s.risk) == 0, do: s

  defp settle(s) do
    case :gb_sets.smallest(s.order) do
      {r, id} when r <= s.known -> settle(safe(s, id))
      _ -> s
    end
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
            safe(%{s | queues: queues}, id),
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
