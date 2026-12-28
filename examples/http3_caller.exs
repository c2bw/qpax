defmodule Qpax.Example.HTTP3Caller do
  @moduledoc """
  Integration boundary for a caller that has already parsed QUIC integers,
  stream types, SETTINGS pairs and complete field sections. This example
  sends only static fields before SETTINGS, even for accepted early data.
  The transport checks frame placement and sends each returned binary once.
  """
  defstruct [:decoder, :encoder, :peer_limit, streams: %{}]

  def new(local), do: %__MODULE__{decoder: Qpax.decoder(local)}

  # Call exactly once per newly identified inbound critical stream.
  def open(s, id, type, fin) when type in [0, 2, 3] do
    cond do
      Map.has_key?(s.streams, type) -> fatal(0x103)
      fin -> fatal(0x104)
      true -> {:ok, %{s | streams: Map.put(s.streams, type, id)}}
    end
  end

  def closed(s, id) do
    if id in Map.values(s.streams), do: fatal(0x104), else: :other_stream
  end

  # Pass a list so repeated identifiers remain visible. Remembered applies
  # only when early data was accepted, otherwise supply zero.
  def settings(%{encoder: nil} = s, pairs, remembered) do
    settings = Map.new(pairs)
    max = Map.get(settings, 1, 0)

    cond do
      length(pairs) != map_size(settings) or Enum.any?([2, 3, 4, 5], &Map.has_key?(settings, &1)) ->
        fatal(0x109)

      remembered > 0 and max != remembered ->
        fatal(0x202)

      true ->
        e = Qpax.encoder(capacity: max, blocked: Map.get(settings, 7, 0))
        {:ok, %{s | encoder: e, peer_limit: settings[6]}}
    end
  end

  def settings(_, _, _), do: fatal(0x105)

  def send_fields(s, id, fs) do
    size =
      Enum.reduce(fs, 0, fn f, n -> n + 32 + byte_size(elem(f, 0)) + byte_size(elem(f, 1)) end)

    cond do
      s.peer_limit != nil and size > s.peer_limit ->
        {:limit, :peer_field_section_size}

      is_nil(s.encoder) ->
        {:ok, Qpax.encode(fs), "", s}

      true ->
        with {:ok, b, ctrl, e} <- Qpax.encode(s.encoder, id, fs),
             do: {:ok, b, ctrl, %{s | encoder: e}}
    end
  end

  defp fatal(code), do: {:error, %{scope: :connection, code: code}}
end
