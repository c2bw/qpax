# Changelog

## 0.1.1 (2026-12-28)

Fixes two ways a hostile peer could exhaust CPU or memory. Upgrading is recommended for anyone using a decoder with nonzero capacity.

Security

- Each table insert rescanned every blocked section, so a few kilobytes from a peer could cost hundreds of milliseconds of CPU. Queuing a blocked section had a similar cost. Inserts now visit only sections they can release.
- The decoder buffered encoder stream strings of up to 16 MiB even when they could not fit the dynamic table. It now fails with 0x201 as soon as the declared length shows that the entry is too large.

Changed

- `Qpax.encode/3` falls back to literals at the `:outstanding` bound. It used to return `{:limit, :outstanding}`, so a peer that never acknowledged could stop requests.
- `Qpax.encode/2` raises `ArgumentError` for an unknown mode. It used to return a section.
- `Qpax.encode/3`, `Qpax.decode/3` and `Qpax.cancel/2` raise `ArgumentError` for stream IDs outside 0..2^62-1.
- `Qpax.insert/2` raises `ArgumentError` for never-indexed fields and other invalid input.

Added

- `Qpax.decode/2` decodes a static section with custom `:limits`.

## 0.1.0

First release of qpax for HTTP/3 under the MIT License.

- Encode and decode ordered field sections with static references, raw strings, strict Huffman coding and never-index metadata.
- Manage immutable, connection-local dynamic tables with automatic or explicit insertion, duplication, acknowledgments, cancellation and ordered resumption.
- Process fragmented encoder and decoder streams with configurable resource limits and structured QPACK errors.
- Include runnable examples for a bidirectional exchange and HTTP/3 caller responsibilities.

The API may change before 1.0. HTTP/3 framing, QUIC transport and field validity checks remain caller responsibilities. See the [coverage matrix](MATRIX.md) for tested behavior and limitations.
