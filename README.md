# qpax

**QPACK for HTTP/3, written in pure Elixir.** Zero runtime dependencies. Your connection process owns the compression state.

## Four bytes for GET /

```elixir
fields = [{":method", "GET"}, {":path", "/"}]

wire = Qpax.encode(fields)
<<0x00, 0x00, 0xD1, 0xC1>> = wire

{:ok, ^fields} = Qpax.decode(wire)
```

The first two bytes are the section prefix. The next two select entries from the QPACK static table.

qpax preserves field order, duplicates and never-index flags. Mark sensitive values with `{"authorization", token, :never}`. For Huffman coding when it saves space, use `Qpax.encode(fields, :auto)`.

## Install

Requires Elixir 1.16 or later in the 1.x series. Add qpax to `deps/0` in `mix.exs`.

```elixir
{:qpax, path: "../qpax"}  # local checkout
# {:qpax, "~> 0.1.0"}     # once published on Hex
```

## Try a full exchange

Run `mix run examples/exchange.exs` from the repository to see a field section arrive before its dynamic table entries, resume on insertion and send feedback. The example also covers trailers and cancellation.

[HTTP/3 integration](GUIDE.md) · [RFC coverage](MATRIX.md) · [Changelog](CHANGELOG.md)

MIT License · See `NOTICE` for RFC table credits and terms.
