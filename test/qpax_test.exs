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
end
