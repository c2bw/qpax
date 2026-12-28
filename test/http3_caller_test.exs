Code.require_file("../examples/http3_caller.exs", __DIR__)

defmodule HTTP3CallerTest do
  use ExUnit.Case
  alias Qpax.Example.HTTP3Caller, as: H3

  test "critical stream accounting including FIN with type" do
    for type <- [0, 2, 3] do
      s = H3.new([])
      assert {:error, %{code: 0x104}} = H3.open(s, 2, type, true)
      {:ok, opened} = H3.open(s, 2, type, false)
      assert {:error, %{code: 0x103}} = H3.open(opened, 6, type, false)
      assert {:error, %{code: 0x104}} = H3.closed(opened, 2)
    end
  end

  test "peer SETTINGS, early data and field size" do
    s = H3.new([])
    assert {:ok, <<0, 0, 209>>, "", ^s} = H3.send_fields(s, 4, [{":method", "GET"}])
    assert {:error, %{code: 0x109}} = H3.settings(s, [{7, 0}, {7, 1}], 0)
    assert {:error, %{code: 0x109}} = H3.settings(s, [{2, 0}], 0)
    assert {:error, %{code: 0x202}} = H3.settings(s, [], 256)
    assert {:error, %{code: 0x202}} = H3.settings(s, [{1, 512}], 256)
    {:ok, s} = H3.settings(s, [{1, 256}, {7, 1}, {6, 42}], 256)
    assert {:error, %{code: 0x105}} = H3.settings(s, [], 0)
    assert {:ok, <<0, 0, 209>>, "", _} = H3.send_fields(s, 4, [{":method", "GET"}])

    assert {:limit, :peer_field_section_size} =
             H3.send_fields(s, 4, [{":method", "POST", :never}])

    {:ok, _, e} = Qpax.capacity(s.encoder, 256)
    assert {:ok, _, _, _} = H3.send_fields(%{s | encoder: e}, 8, [{"server", "demo"}])
  end
end
