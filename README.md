# qpax

[![Hex.pm](https://img.shields.io/hexpm/v/qpax.svg)](https://hex.pm/packages/qpax)
[![Documentation](https://img.shields.io/badge/hex-docs-blue.svg)](https://hexdocs.pm/qpax)

QPACK ([RFC 9204](https://www.rfc-editor.org/rfc/rfc9204.html)) header compression for HTTP/3, in pure Elixir with no runtime dependencies.

qpax is a codec for people building HTTP/3 clients, servers and proxies. It does not open sockets or start processes: encoder and decoder states are immutable values that your connection process owns.

- Static table, dynamic table and strict Huffman coding
- Blocked sections, acknowledgments and stream cancellation
- Encoder and decoder stream input in chunks of any size
- Field order, duplicates and never-indexed flags preserved
- Configurable resource limits, with QPACK error codes returned as data

## Installation

Add qpax to your dependencies in `mix.exs`. It requires Elixir 1.16 or later.

```elixir
def deps do
  [
    {:qpax, "~> 0.1.2"}
  ]
end
```

## Quick start

Without a dynamic table, encoding and decoding need no state:

```elixir
fields = [
  {":method", "GET"},
  {":path", "/"},
  {"authorization", "Bearer secret", :never}
]

section = Qpax.encode(fields)
{:ok, ^fields} = Qpax.decode(section)
```

`:never` marks a field that must not be indexed, by qpax or by any intermediary that forwards it. Use it for secrets.

When decoding untrusted input, `Qpax.decode(section, limits: %{fields: 100, size: 16_384})` tightens the default limits.

Strings are sent raw by default. `Qpax.encode(fields, :auto)` uses Huffman coding where it saves space.

## Using the dynamic table

The dynamic table lets later sections refer to fields sent earlier. Each direction of a connection has an encoder on one side and a decoder on the other. This example plays both sides:

```elixir
# The decoder advertises these limits in its HTTP/3 SETTINGS.
settings = [capacity: 4096, blocked: 16]
encoder = Qpax.encoder(settings)
decoder = Qpax.decoder(settings)

{:ok, setup, encoder} = Qpax.capacity(encoder, 4096)

headers = [{":method", "GET"}, {":authority", "example.org"}]
{:ok, section, instructions, encoder} = Qpax.encode(encoder, 0, headers)

# The section arrives before the table entries it needs, so it blocks.
{:blocked, decoder} = Qpax.decode(decoder, 0, section)

# The encoder stream catches up and the section is released.
{:ok, [{0, ^headers}], feedback, _decoder} =
  Qpax.feed_encoder(decoder, setup <> instructions)

# The decoder's feedback tells the encoder which entries are safe to use.
{:ok, _encoder} = Qpax.feed_decoder(encoder, feedback)
```

By default the encoder adds only a few common headers to the table, such as `:authority` and `user-agent`. Name any others that repeat on your connections, but leave out secrets such as cookies:

```elixir
encoder =
  Qpax.encoder(
    capacity: 4096,
    blocked: 16,
    policy: {:auto, ["accept-encoding", "x-client-version"]}
  )
```

Always keep the returned state, and send the returned bytes once and in order:

| Bytes from | Send on |
|---|---|
| `capacity/2`, `insert/2`, and the instructions from `encode/3` | QPACK encoder stream |
| `decode/3`, `feed_encoder/2` and `cancel/2` | QPACK decoder stream |
| The section from `encode/3` | The request or push stream, in a HEADERS or PUSH_PROMISE frame |

## Errors

| Result | Meaning |
|---|---|
| `{:error, %{scope: :connection, code: code}}` | The peer broke the protocol. Close the connection with `code`. |
| `{:error, %{scope: :stream, code: code}}` | A string or integer exceeded an implementation limit. Only that stream needs to fail. |
| `{:limit, reason}` | A local resource limit was reached. |
| `{:deferred, encoder}` | The change would evict entries still in use. Retry after more feedback. |
| `{:error, reason}` with an atom | The local call was invalid, such as a capacity above the maximum. |

Arguments of the wrong kind, such as a negative stream ID or an unknown option, raise `ArgumentError`.

A failed call does not change any state, so you can continue from the state you passed in.

## What your HTTP/3 stack handles

qpax covers QPACK only. Your code is responsible for QUIC transport, HTTP/3 framing, SETTINGS, opening the QPACK streams and validating HTTP fields. qpax has been tested against nghttp3 and ls-qpack, but not over a live QUIC connection.

## Learn more

- [Integration guide](GUIDE.md): settings, feedback, limits and security
- [RFC coverage](MATRIX.md): what is tested and what is left to the caller
- [Examples](https://github.com/c2bw/qpax/tree/main/examples): a full exchange and an HTTP/3 caller
- [Changelog](CHANGELOG.md)

The API may change before 1.0. To report a vulnerability, see the [security policy](https://github.com/c2bw/qpax/blob/main/SECURITY.md).

## License

MIT. See [LICENSE](https://github.com/c2bw/qpax/blob/main/LICENSE), and [NOTICE](https://github.com/c2bw/qpax/blob/main/NOTICE) for the terms covering the RFC tables.
