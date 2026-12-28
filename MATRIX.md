# Conformance ledger

Entries group requirements sharing a check. Pass means that the named local check ran on the recorded build. Caller means an integration obligation with documentation only. Test names are unique prefixes under test/. This is a working checklist, not a certification.

[RFC 9204](https://www.rfc-editor.org/rfc/rfc9204.html) | Behavior | Owner | Evidence and result
---|---|---|---
2.1, 2.2 | Emit and return representations in order including duplicates | Encoder, Fields | forms, ordered resumption, QIF pass
2.1.1, 3.2.2, 4.3.1 | No insert, duplicate or shrink evicts unknown or referenced entries, including current selections | Encoder, Table | zero risk, feedback queues, exchange pass
2.1.1.1 | Eviction policy may drain or duplicate | Encoder | explicit duplication and deferral in exchange, zero risk pass. explicit draining tested in drain with explicit duplicate. Automatic copying and draining in EncoderTest pass
2.1.2 | Proactively cap distinct potentially blocked streams | Encoder | feedback queues, zero risk, reordered concurrent traffic pass
2.1.2, 2.2.1 | Excess distinct blocked streams fail 0x200 | Decoder | limits pass
2.1.3 | Wait for whole instruction flow credit on stream and connection | HTTP/3 | caller
2.1.4, 2.2.2 | Track known inserts and outstanding references across feedback | Encoder | exchange, feedback queues pass
2.2.1 | Keep blocked data charged to flow control until used | HTTP/3 | caller, bounded copies in Decoder
2.2.1 | Block until RIC, reject low RIC, choose to reject high RIC too | Decoder, Fields | forms, ordered resumption pass
2.2.2.1 | Acknowledge every successful section using dynamic references, in stream order | Decoder | exchange, ordered resumption pass
2.2.2.2 | Cancel abandoned stream, release all references without increasing known count | Decoder, Encoder | exchange, feedback queues pass. Caller reports resets
2.2.2.3 | Signal newly received inserts without counting acks twice | Control | exchange, feedback queues, fragmented long pass
2.2.3, 3.1 | Reject invalid or evicted dynamic and invalid static references with context code, reject absolute index at or beyond RIC | Table, Wire, Fields | source may evict, forms, errors pass
3.2, 3.2.1 | Start empty, allow duplicate entries, account decoded lengths plus 32 | Table | exchange, churn pass
3.2.2 | FIFO trim, resolve source first, reject oversized insert with 0x201 | Table | source may evict, errors pass
3.2.3, 5 | Default maximum and blocked settings zero, current capacity zero, cannot exceed maximum, send no encoder instructions at maximum zero | Encoder, Decoder | limits, errors pass. Caller maps settings
3.2.3 | Accepted 0-RTT remembered nonzero capacity must recur exactly, missing or different is 0x202. Otherwise start at zero pending SETTINGS | HTTP/3 | caller
3.2.4–6 | Absolute indices survive eviction, relative indices count back from insert count or Base, post-base adds | Table, Fields | exchange, forms, churn pass
4.1.1 | Prefix widths through 8, 62-bit values and saturated continuation | Wire | primitives, fragmented long pass
4.1.2, RFC 7541 §§5.1–2 and B | Encoded-octet lengths, reject EOS and invalid padding, accept binary alphabet | Wire, Huffman | primitives, fragmented long, QIF pass
4.2 | Permit both stream types at any capacity. Open at most one each. Reject duplicates with H3_STREAM_CREATION_ERROR | HTTP/3 | caller
4.2 | Never close or request closure, treat closure as H3_CLOSED_CRITICAL_STREAM | HTTP/3 | caller
4.3.1–4 | Set capacity, both name references, literal name and Duplicate, preserve order across incomplete input | Control, Decoder | exchange, feedback queues, fragmented long pass
4.4.1 | Ack oldest dynamic section, error 0x202 for absent section | Encoder | feedback queues, errors pass
4.4.2 | Unknown cancellation allowed | Encoder | errors pass
4.4.3 | Reject zero or excessive increment with 0x202 | Encoder | errors pass
4.5.1.1 | Reconstruct using negotiated maximum after shrink and wrap, reject impossible encodings | Wire | RIC normalization, churn, primitives pass
4.5.1.2 | S=0 adds delta, S=1 subtracts delta plus one. Negative Base fails 0x200 | Wire | forms, exchange pass
4.5.2–6 | Five representations, all static choices, relative and post-base name references with N | Fields | forms, explicit and static, exchange pass
4.5.4–6, 7.1.3 | Never substitute indexed value for N, preserve N when forwarding | Fields, Encoder | forms pass. HPACK translation is caller
6, 7.4 | 0x200, 0x201, 0x202 in correct contexts, excessive primitive on request stream has stream scope | Wire, Control | errors, blocked stream error pass
7.1–4 | Bound integer values and encoded lengths, string sizes and pending data, configure limits large enough for HTTP fields | Wire, Decoder, HTTP/3 | limits, compact retained, fragmented long pass. Caller aligns limits
Appendix A | Preserve all 99 standardized entries | Wire | test/tables.py vs RFC text, forms pass
Appendix B | B.1–5 in order, sizes and feedback, equivalent Base 2 | Encoder, Decoder | exchange pass

The [errata register](https://www.rfc-editor.org/errata/rfc9204) was checked via the RFC Editor JSON export. 7277 (Appendix A) is Held for Document Update. Preserve entries 73 and 74 and their uppercase values for wire compatibility. 8410 (Appendix C) is Verified. The encoder fixes Base at the starting insert count and computes the required count as one plus the largest referenced absolute index when any are present.

[RFC 9114](https://www.rfc-editor.org/rfc/rfc9114.html) §§4.2, 6, 7.2 and 8 leave field validity, SETTINGS parsing and duplicates, critical stream enforcement, frame boundaries, size advertisement and transport error signaling with the caller. The nghttp3 connection test covers HTTP framing, response decoding and peer feedback in memory. QUIC transport is untested.

### Additional evidence

* §§2.1.1, 2.1.1.1, 4.3.4, 7.1 — EncoderTest checks that a full table keeps turning over when one entry is in constant use, that stable or never-repeating fields cause no churn, and that random policies, explicit inserts, capacity changes, cancellation and delayed feedback keep both tables equal. It also bounds feedback work and retained packet memory and checks that inspecting state hides values. All pass.
* §§2.1.2, 2.2.1, 3.2.2, 7.1–4 — HostileTest bounds the work per insert and per blocked section, checks release order against a full scan, rejects inserts that cannot fit before buffering them while accepting the largest that does, and covers encoding without acknowledgments. Seeded random input raises no exceptions. All pass.
* §§3.2.3, 4.2, 5 and RFC 9114 §§4.2, 6, 7.2 — caller tests “peer SETTINGS” and “critical stream accounting” pass for the example. They include simultaneous FIN, remembered capacity and field size. The transport must still enforce these rules.
* §§2.2, 4.2, 4.4, 4.5, 7.1.3 — the nghttp3 connection fixture passes delayed inserts, N propagation, trailers, feedback and a response plus four critical stream checks. See interop/README.md for the separate simultaneous FIN limitation.
* §§4.1, 4.3, 4.5 — FastTest passes 9,216 dynamic parser comparisons and 792 whole versus incremental insert comparisons. The pinned QIF error corpus yields ten protocol errors and two valid final RFC fields.

DecoderTableTest adds a seeded 6,000-step FIFO comparison for §§3.2 and 4.3. It checks every live absolute and relative index at checkpoints across page changes, duplicates, shrinking, clearing and growth. Additional tests cover release of retained slices, 165 raw name/value length combinations against the checked parser, and resuming a blocked section before subsequent evictions in a chunk ending with an incomplete instruction. All pass.
