defmodule QpaxTest do
  use ExUnit.Case
  doctest Qpax

  test "rejects invalid limits and policies before consuming peer data" do
    for opts <- [
          [blocked: -1],
          [capacity: 4_611_686_018_427_387_904],
          [capacity: 0.1],
          [unknown: true]
        ] do
      assert_raise ArgumentError, fn -> Qpax.encoder(opts) end
      assert_raise ArgumentError, fn -> Qpax.decoder(opts) end
    end

    for opts <- [[policy: :unknown], [strings: false], [outstanding: nil]] do
      assert_raise ArgumentError, fn -> Qpax.encoder(opts) end
    end

    for limits <- [nil, %{size: :infinity}, %{unknown: 1}, %{fields: -1}] do
      assert_raise ArgumentError, fn -> Qpax.decoder(limits: limits) end
    end

    assert {:error, :capacity} = Qpax.capacity(Qpax.encoder(capacity: 256), 1.5)
  end

  test "rejects invalid arguments with ArgumentError" do
    e = Qpax.encoder(capacity: 256, blocked: 1)
    {:ok, _, e} = Qpax.capacity(e, 256)

    for mode <- [:bogus, nil, "raw"] do
      assert_raise ArgumentError, fn -> Qpax.encode([{"a", "b"}], mode) end
    end

    for id <- [-1, 4_611_686_018_427_387_904, 1.0, nil] do
      assert_raise ArgumentError, fn -> Qpax.encode(e, id, [{"server", "b"}]) end
      assert_raise ArgumentError, fn -> Qpax.decode(Qpax.decoder(), id, <<0, 0>>) end
      assert_raise ArgumentError, fn -> Qpax.cancel(Qpax.decoder(), id) end
    end

    error = assert_raise ArgumentError, fn -> Qpax.insert(e, {"a", "s3cret", :never}) end
    refute error.message =~ "s3cret"
    assert_raise ArgumentError, fn -> Qpax.insert(e, {"a", :b}) end
    assert {:error, :dynamic_index} = Qpax.insert(e, {:duplicate, 9})
  end

  test "stateless decoding accepts the decoder limits" do
    wire = Qpax.encode([{":method", "GET"}, {"x", "yz"}])
    assert {:ok, fields} = Qpax.decode(wire)

    # 42 for the static field, then 32 + 3.
    for {limits, reason} <- [
          {%{fields: 1}, :fields},
          {%{size: 76}, :size},
          {%{wire: byte_size(wire) - 1}, :wire},
          {%{wire: 0}, :wire}
        ] do
      assert {:limit, ^reason} = Qpax.decode(wire, limits: limits)
      assert {:limit, ^reason} = Qpax.decode(Qpax.decoder(limits: limits), 0, wire)
    end

    exact = %{fields: 2, size: 77, wire: byte_size(wire)}
    assert {:ok, ^fields} = Qpax.decode(wire, limits: exact)
    assert {:ok, ^fields} = Qpax.decode(wire, [])
    assert {:error, %{code: 0x200}} = Qpax.decode(<<0>>, limits: exact)

    for opts <- [[limits: %{unknown: 1}], [limits: nil], [limits: %{size: -1}], [capacity: 1]] do
      assert_raise ArgumentError, fn -> Qpax.decode(wire, opts) end
    end
  end
end
