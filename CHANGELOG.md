# Changelog

## 0.1.2 (2026-12-28)

Fixed

- Automatic insertion no longer stops for good once the dynamic table is full. An entry used by every section, such as `:authority`, could never be evicted and blocked all later inserts. The encoder now copies such entries to the front when needed. Once the table is full, it inserts a field only if the field repeats and the entries it displaces have fallen out of use.
- `inspect/1` on encoder and decoder states no longer shows field values, which could put cookies and other secrets in logs.
- Processing decoder feedback no longer scans every unacknowledged stream for each instruction.
- A table entry keeps at most four times its accounted size of received data in memory. Small entries used to keep whole packets of up to 4 KiB.

Added

- `policy: {:auto, names}` inserts more field names automatically, and `policy: fun` decides for each field.
- `Qpax.insert(encoder, {:duplicate, {name, value}})` duplicates an entry without its index.
- A [security policy](https://github.com/c2bw/qpax/blob/main/SECURITY.md).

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
