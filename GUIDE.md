# HTTP/3 integration

Names and values are binaries. Order and duplicates survive. Both APIs preserve N as a third element, e.g. `{"authorization", token, :never}`. A pair permits indexing. A triple always uses a literal value and bypasses insertion. Keep this metadata through intermediaries, including HPACK never-indexed forwarding. Both APIs leave HTTP field validation to HTTP/3.

## Connection state

Run `mix run examples/exchange.exs` for a complete exchange including trailers, cancellation and the response direction. See `Qpax` for the public types and a shorter doctest.

Keep encoder-only options such as `:policy` and `:strings` out of decoder configuration. The constructors raise `ArgumentError` on unknown options or invalid limits, as do operations given an invalid stream ID.

* Create `e = Qpax.encoder(capacity: max, blocked: count)` with **peer** settings and `d = Qpax.decoder(capacity: max, blocked: count)` with **local** settings. Map SETTINGS_QPACK_MAX_TABLE_CAPACITY (0x01) to capacity in bytes and SETTINGS_QPACK_BLOCKED_STREAMS (0x07) to blocked streams. Both default to zero. Validate settings and QUIC stream IDs as nonnegative integers below 2^62 in the transport. Start fresh states on every connection. Until SETTINGS, use stateless encoding unless applying remembered 0-RTT settings.
* Active capacity begins at zero. `{:ok, bytes, e} = Qpax.capacity(e, n)` changes it within a positive maximum. Queue bytes on the encoder stream. At maximum zero emit no instructions. A shrink or insertion can return `{:deferred, e}` if it would evict protected entries. Retry after feedback. Local invalid requests return an error atom.

## Encoding

* `{:ok, section, instructions, e} = Qpax.encode(e, stream_id, fields)`. Queue every instruction in order even if the request is subsequently reset. The section can arrive first. The default `:auto` policy admits selected common names with values up to 256 bytes. It avoids automatic insertion of cookies, authorization, paths and arbitrary custom fields. Use `policy: {:auto, names}` to admit more names, or a function from `{name, value}` to a boolean to decide for each field. A function has no size limit. Never-indexed fields do not reach it. Use `policy: :explicit` for manual inserts only or `policy: :static` to skip dynamic use for field encoding. Explicit control operations remain available. `Qpax.insert(e, {name, value})` and `Qpax.insert(e, {:duplicate, entry})` return the same shape as capacity. The entry is a `{name, value}` pair or an absolute index. Index zero is the first insertion. Automatic inserts and copies also take an index, so prefer the pair unless the policy is explicit. The encoder falls back to literals if blocked-stream credit or eviction rules prevent use. Once the table is full, automatic insertion admits only a field that repeats, and only in place of entries that have been idle well beyond their usual interval. It copies old entries that are still in use with Duplicate instructions, or stops using them until acknowledgments release them. The explicit policy never copies or drains entries.
* Choose `strings: :raw` (default), `:huffman` or `:auto` for the encoder, or pass the mode to `Qpax.encode(fields, mode)`. Automatic coding compares complete prefixed strings and chooses raw on ties.

## Decoding and feedback

* Frame a whole HEADERS or PUSH_PROMISE field section before `Qpax.decode(d, stream_id, section)`. Truncation here is an error. Success returns `{:ok, fields, feedback, d}`. On `{:blocked, d}`, save the state. Do not resubmit. Subsequent sections on this stream queue behind it. The decoder fixes Base and RIC on arrival and rejects both understatements and overstatements when processing fields.
* `{:ok, ready, feedback, d} = Qpax.feed_encoder(d, chunk)` accepts arbitrary encoder stream chunks. Deliver each `{stream_id, fields}` in ready order. Each insert releases newly available sections in arrival order, preserving per-stream order. Send all returned feedback in order exactly once, including feedback from decode. Acknowledgments cover received inserts first, then an increment covers the remainder. Chunking can change feedback grouping.
* `{:ok, e} = Qpax.feed_decoder(e, chunk)` applies all complete feedback instructions. On either control stream `Qpax.needed(state)` is zero at instruction boundaries or the minimum bytes to retry. Supply only new data. For reset or abandoned reads, send the bytes from `{bytes, d} = Qpax.cancel(d, stream_id)` and stop submitting that stream. Cancellation releases all references without confirming any inserts.

## HTTP/3 and resource policy

See `examples/http3_caller.exs` for handling parsed SETTINGS, peer field limits, duplicate streams and FIN including closure with the type byte. The connection fixture in the repository (`interop/http3.exs`) sends framed requests to a real nghttp3 connection without a QUIC socket.

The caller handles stream types 0x02 and 0x03, SETTINGS, stream lifetimes, QUIC flow control and framing. Allow one of each critical stream even at zero capacity. A second is H3_STREAM_CREATION_ERROR. Never close or request closure. Closure is H3_CLOSED_CRITICAL_STREAM. Reserve stream and connection credit for a whole instruction before sending. Charge queued bytes against flow control until consumption. See [RFC 9114](https://www.rfc-editor.org/rfc/rfc9114.html) and [RFC 9204](https://www.rfc-editor.org/rfc/rfc9204.html). For accepted 0-RTT, require a remembered nonzero capacity to be repeated exactly or fail the connection with 0x202.

On `{:error, %{scope: :connection, code: code}}`, terminate the connection. Codes 0x200, 0x201 and 0x202 denote invalid sections, encoder instructions and decoder instructions respectively. For integer or string implementation limits on request streams, scope is `:stream` with 0x200. A failed operation commits nothing. For a stream-scoped failure while resuming, cancel the returned error's `:stream_id` on the original decoder, send cancellation, and retry the original control chunk. No events from the failed call were delivered. The caller handles push-stream error mapping.

Local `{:limit, reason}` is separate. Apply backpressure or reject with the appropriate HTTP/3 policy. A resumed limit includes `{stream_id, reason}` and supports the same cancel-and-retry procedure. Decoder `limits:` accepts a map with the following keys.

| Key | Default | Accounting |
|---|---:|---|
| fields | 4096 | Fields per section |
| size | 16 MiB | Sum of uncompressed name and value bytes plus 32 per field |
| wire | 16 MiB | Complete section including prefix |
| sections | 1024 | Queued sections |
| bytes | 8 MiB | Queued bodies after prefix parsing |

The encoder option `:outstanding` bounds unacknowledged dynamic sections at 4096 by default. At the bound the encoder uses literals until feedback arrives. Stateless `Qpax.decode(section, limits: map)` applies the first three limits. Bound local send queues and input sizes independently. Respect peer SETTINGS_MAX_FIELD_SECTION_SIZE (0x06) before encoding. Choose local limits consistent with the advertised HTTP maximum. Individual encoded strings have a hard 16 MiB ceiling and integers a 10-octet ceiling including the prefix. On the encoder stream, a string too long for the current table capacity fails with 0x201 when its length arrives, so an incomplete insert retains at most about 3.75 times the capacity (the longest Huffman codes take 30 bits per octet). Limit transport chunk size and negotiated capacity. Decoded binaries can share input storage. Copy slices before retaining them long term. The table copies slices so that an entry keeps at most four times its accounted size alive. Inspecting a state hides field values, but tools that print raw terms, such as `:io.format` with `~p`, still show them.

Compression reveals lengths and reuse. Mark secrets explicitly, isolate distrustful origins, and consider zero capacity and raw coding for sensitive contexts. Never-indexing alone does not hide lengths. No peer bytes become atoms.
