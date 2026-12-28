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

  @doc """
  Static section with explicit string coding.

  `:auto` uses Huffman coding only where it is shorter. An unknown mode raises
  `ArgumentError`.
  """
  @spec encode([field], mode) :: binary
  def encode(fields, :raw), do: encode(fields)

  def encode(fields, m) when m in [:auto, :huffman],
    do: IO.iodata_to_binary([<<0, 0>>, Enum.map(fields, &Fields.single(&1, m))])

  def encode(_, _), do: raise(ArgumentError, "invalid string coding mode")

  @doc "Decode one complete static section. Never-indexed fields retain :never."
  @spec decode(binary) :: {:ok, [field]} | failure
  def decode(data), do: static(data, @limits)

  @doc """
  Decode one complete static section with custom resource limits.

  `:limits` takes the same map as `decoder/1`. Only `:fields`, `:size` and
  `:wire` apply, because a static section never waits. Invalid options raise
  `ArgumentError`.

      iex> Qpax.decode(<<0, 0, 209, 193>>, limits: %{fields: 1})
      {:limit, :fields}
  """
  @spec decode(binary, keyword) :: {:ok, [field]} | failure
  def decode(data, opts) when is_binary(data) do
    opts = Keyword.validate!(opts, limits: %{})
    static(data, limits!(opts[:limits]))
  end

  defp static(<<0, 0, body::binary>>, %{wire: wire} = limits) when byte_size(body) + 2 <= wire do
    {:ok, Fields.quick(body, [], limits.fields, limits.size)}
  catch
    {:need, _} -> Qpax.Wire.error(:section, :truncated)
    {:limit, _} = e -> e
    e -> Qpax.Wire.error(:section, e)
  end

  defp static(data, limits) do
    case Decoder.section(%Decoder{limits: limits}, 0, data) do
      {:ok, fs, _, _} -> {:ok, fs}
      e -> e
    end
  end

  @doc """
  Creates an encoder with peer settings. Active capacity starts at zero.

  Set `:capacity` and `:blocked` to the peer's advertised limits (both default
  to zero). Choose `:strings` from `:raw` (the default), `:auto` and `:huffman`.

  `:policy` decides which fields `encode/3` adds to the dynamic table:

    * `:auto` (the default) adds a few common names with values up to 256 bytes
    * `{:auto, names}` also adds the given names, with the same size limit
    * a function takes `{name, value}` and returns whether to add the field
    * `:explicit` adds only what `insert/2` is given
    * `:static` does not use the dynamic table for fields

  Never-indexed fields are not added under any policy. Do not add fields that
  hold secrets.

      iex> e = Qpax.encoder(capacity: 256, blocked: 1, policy: {:auto, ["x-version"]})
      iex> {:ok, _, e} = Qpax.capacity(e, 256)
      iex> {:ok, _, instructions, _} = Qpax.encode(e, 0, [{"x-version", "1"}])
      iex> instructions
      <<73, "x-version", 1, "1">>

  `:outstanding` bounds the unacknowledged sections that use
  the dynamic table and defaults to 4096. At the bound, `encode/3` falls back to
  literals until the peer sends feedback.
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

    unless Qpax.Policy.valid?(opts[:policy]),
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

    %Decoder{
      max: limit!(:capacity, opts[:capacity]),
      budget: limit!(:blocked, opts[:blocked]),
      limits: limits!(opts[:limits])
    }
  end

  defp limits!(limits) when is_map(limits) do
    for {key, value} <- limits do
      unless Map.has_key?(@limits, key),
        do: raise(ArgumentError, "unknown decoder limit #{inspect(key)}")

      limit!(key, value)
    end

    Map.merge(@limits, limits)
  end

  defp limits!(_), do: raise(ArgumentError, "limits must be a map")

  defp limit!(_, n) when n in 0..4_611_686_018_427_387_903, do: n
  defp limit!(key, _), do: raise(ArgumentError, "#{key} must be a nonnegative 62-bit integer")

  @doc "Set active capacity. Send returned encoder bytes first."
  @spec capacity(encoder, non_neg_integer) ::
          {:ok, binary, encoder} | {:deferred, encoder} | failure
  defdelegate capacity(e, n), to: Encoder

  @doc """
  Insert a field, or duplicate an entry already in the table.

  Give the entry to duplicate as a field or as an absolute index. A missing
  entry returns `{:error, :dynamic_index}`. Deferred operations have no effect.

  Never-indexed fields cannot be inserted. Passing one, or anything else that is
  not a pair of binaries or a duplicate, raises `ArgumentError`.
  """
  @spec insert(
          encoder,
          {binary, binary} | {:duplicate, non_neg_integer | {binary, binary}}
        ) ::
          {:ok, binary, encoder} | {:deferred, encoder} | failure
  def insert(e, {:duplicate, i} = source) when is_integer(i), do: Encoder.insert(e, source)

  def insert(e, {:duplicate, {k, v}} = source) when is_binary(k) and is_binary(v),
    do: Encoder.insert(e, source)

  def insert(e, {k, v} = pair) when is_binary(k) and is_binary(v), do: Encoder.insert(e, pair)

  # Leave the field out of the message, since it may hold a secret.
  def insert(_, {_, _, :never}),
    do: raise(ArgumentError, "never-indexed fields cannot be inserted")

  def insert(_, _), do: raise(ArgumentError, "expected a pair of binaries or {:duplicate, entry}")

  @doc """
  Returns section, ordered encoder instructions and replacement state.

  Falls back to literals when blocked-stream credit, eviction rules or the
  `:outstanding` bound prevent use of the dynamic table. A stream ID outside
  0..2^62-1 raises `ArgumentError`.
  """
  @spec encode(encoder, non_neg_integer, [field]) :: {:ok, binary, binary, encoder}
  def encode(e, id, fields), do: Encoder.encode(e, limit!(:stream_id, id), fields)

  @doc """
  Returns fields and decoder bytes, or retains the blocked section.

  A stream ID outside 0..2^62-1 raises `ArgumentError`.
  """
  @spec decode(decoder, non_neg_integer, binary) ::
          {:ok, [field], binary, decoder} | {:blocked, decoder} | failure
  def decode(d, id, data), do: Decoder.section(d, limit!(:stream_id, id), data)

  @doc """
  Drop all pending sections on the stream and emit cancellation.

  A stream ID outside 0..2^62-1 raises `ArgumentError`.
  """
  @spec cancel(decoder, non_neg_integer) :: {binary, decoder}
  def cancel(d, id), do: Decoder.cancel(d, limit!(:stream_id, id))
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
