defmodule Qpax do
  @moduledoc """
  QPACK for one HTTP/3 connection. The caller frames complete sections and owns
  both ordered critical streams, including their type bytes. See the [integration guide](GUIDE.md) for limits.

      iex> fields = [{":method","GET"},{"x","one"},{"x","two",:never}]
      iex> Qpax.decode(Qpax.encode(fields))
      {:ok, fields}
      iex> opts = [capacity: 256, blocked: 1]
      iex> {:ok, cap, e} = Qpax.capacity(Qpax.encoder(opts),256)
      iex> {:ok, block, insert, e} = Qpax.encode(e,4,[{"server","demo"}])
      iex> {:blocked,d} = Qpax.decode(Qpax.decoder(opts),4,block)
      iex> {:ok,[{4,[{"server","demo"}]}],ack,_} = Qpax.feed_encoder(d,cap<>insert)
      iex> {:ok,_} = Qpax.feed_decoder(e,ack)
      iex> ack
      <<132>>
  """
  alias Qpax.{Encoder, Decoder, Fields, Control}
  @opaque encoder :: %Encoder{}
  @opaque decoder :: %Decoder{}
  @type field :: {binary, binary} | {binary, binary, :never}
  @type protocol_error :: %{
          required(:scope) => :stream | :connection,
          required(:code) => 0x200 | 0x201 | 0x202,
          required(:context) => :section | :encoder | :decoder,
          required(:reason) => atom,
          optional(:stream_id) => non_neg_integer
        }
  @type failure :: {:limit, atom | {non_neg_integer, atom}} | {:error, protocol_error | atom}
  @type mode :: :raw | :auto | :huffman
  @limits %{fields: 4096, size: 16_777_216, wire: 16_777_216, sections: 1024, bytes: 8_388_608}
  @doc "Static section with raw strings by default."
  @spec encode([field]) :: binary
  def encode(fields), do: Fields.raw(fields)
  @doc "Static section with explicit string coding."
  @spec encode([field], mode) :: binary
  def encode(fields, :raw), do: encode(fields)

  def encode(fields, m),
    do: IO.iodata_to_binary([<<0, 0>>, Enum.map(fields, &Fields.single(&1, m))])

  @doc "Decode one complete static section. Never-indexed fields retain :never."
  @spec decode(binary) :: {:ok, [field]} | failure
  def decode(<<0, 0, body::binary>>) when byte_size(body) <= 16_777_214 do
    {:ok, Fields.quick(body, [], 4096, 16_777_216)}
  catch
    {:need, _} -> Qpax.Wire.error(:section, :truncated)
    {:limit, _} = e -> e
    e -> Qpax.Wire.error(:section, e)
  end

  def decode(data) do
    case Decoder.section(%Decoder{limits: @limits}, 0, data) do
      {:ok, fs, _, _} -> {:ok, fs}
      e -> e
    end
  end

  @doc """
  Creates an encoder with peer settings. Active capacity starts at zero.

  Set `:capacity` and `:blocked` to the peer's advertised limits (both default
  to zero). Choose `:policy` from `:auto`, `:explicit` and `:static`, and
  `:strings` from `:raw`, `:auto` and `:huffman`. Defaults are `:auto` policy
  and `:raw` strings. The `:outstanding` limit defaults to 4096 sections.
  Invalid configuration raises `ArgumentError`.
  """
  @spec encoder(keyword) :: encoder
  def encoder(opts \\ []) do
    opts =
      Keyword.validate!(opts,
        capacity: 0,
        blocked: 0,
        strings: :raw,
        policy: :auto,
        outstanding: 4096
      )

    unless opts[:strings] in [:raw, :auto, :huffman],
      do: raise(ArgumentError, "invalid string coding mode")

    unless opts[:policy] in [:auto, :static, :explicit],
      do: raise(ArgumentError, "invalid insertion policy")

    %Encoder{
      max: limit!(:capacity, opts[:capacity]),
      budget: limit!(:blocked, opts[:blocked]),
      mode: opts[:strings],
      policy: opts[:policy],
      limit: limit!(:outstanding, opts[:outstanding])
    }
  end

  @doc """
  Creates a decoder with local `:capacity` and `:blocked` settings.

  Both settings default to zero. The optional `:limits` map accepts
  `:fields`, `:size`, `:wire`, `:sections` and `:bytes`. See the [integration guide](GUIDE.md) for
  defaults and accounting. Invalid configuration raises `ArgumentError`.
  """
  @spec decoder(keyword) :: decoder
  def decoder(opts \\ []) do
    opts = Keyword.validate!(opts, capacity: 0, blocked: 0, limits: %{})
    limits = opts[:limits]
    unless is_map(limits), do: raise(ArgumentError, "limits must be a map")

    for {key, value} <- limits do
      unless Map.has_key?(@limits, key),
        do: raise(ArgumentError, "unknown decoder limit #{inspect(key)}")

      limit!(key, value)
    end

    %Decoder{
      max: limit!(:capacity, opts[:capacity]),
      budget: limit!(:blocked, opts[:blocked]),
      limits: Map.merge(@limits, limits)
    }
  end

  defp limit!(_, n) when n in 0..4_611_686_018_427_387_903, do: n
  defp limit!(key, _), do: raise(ArgumentError, "#{key} must be a nonnegative 62-bit integer")

  @doc "Set active capacity. Send returned encoder bytes first."
  @spec capacity(encoder, non_neg_integer) ::
          {:ok, binary, encoder} | {:deferred, encoder} | failure
  defdelegate capacity(e, n), to: Encoder
  @doc "Explicit insert or duplicate by absolute index. Deferred operations have no effect."
  @spec insert(encoder, {binary, binary} | {:duplicate, non_neg_integer}) ::
          {:ok, binary, encoder} | {:deferred, encoder} | failure
  defdelegate insert(e, pair), to: Encoder
  @doc "Returns section, ordered encoder instructions and replacement state."
  @spec encode(encoder, non_neg_integer, [field]) :: {:ok, binary, binary, encoder} | failure
  defdelegate encode(e, id, fields), to: Encoder
  @doc "Returns fields and decoder bytes, or retains the blocked section."
  @spec decode(decoder, non_neg_integer, binary) ::
          {:ok, [field], binary, decoder} | {:blocked, decoder} | failure
  def decode(d, id, data), do: Decoder.section(d, id, data)
  @doc "Drop all pending sections on the stream and emit cancellation."
  @spec cancel(decoder, non_neg_integer) :: {binary, decoder}
  defdelegate cancel(d, id), to: Decoder
  @doc "Process encoder instructions, returning resumed sections and decoder feedback."
  @spec feed_encoder(decoder, binary) ::
          {:ok, [{non_neg_integer, [field]}], binary, decoder} | failure
  def feed_encoder(d, data), do: Control.feed(d, data, :encoder)
  @doc "Process decoder feedback in order."
  @spec feed_decoder(encoder, binary) :: {:ok, encoder} | failure
  def feed_decoder(e, data) do
    case Control.feed(e, data, :decoder) do
      {:ok, [], _, e} -> {:ok, e}
      err -> err
    end
  end

  @doc "Number of additional bytes needed to attempt the incomplete instruction, or zero."
  @spec needed(encoder | decoder) :: non_neg_integer
  def needed(%{partial: nil}), do: 0
  def needed(%{partial: {_, n, _}}), do: n
end
