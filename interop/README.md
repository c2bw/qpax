# Offline interop

Run `interop/run` from the root with Linux, Git, GCC, libc headers, Bash and Mix. It fetches and verifies Git HEADs under .external. Override QR with an absolute scratch directory dedicated to the runner. The tools write temporary files there. Only run the C adapters on trusted fixtures.

Project | Revision | License
---|---|---
[qifs](https://github.com/qpackers/qifs) | da52cd936b3e34dac7ac12aa8066fc57676af106 | MIT
[nghttp3](https://github.com/ngtcp2/nghttp3) | c7fb4b38bb8d8ff2745a6bf1234d39d7236a74b2 | MIT, sfparse gitlink 4b313cfd2e1b389ae632b36dcd50402307289af2
[ls-qpack](https://github.com/litespeedtech/ls-qpack) | a80aaa1a0292c1bc6c47259b29828a3cf1e67120 | MIT, bundled xxHash

Use original QIF text, ignoring comment lines and separating blocks on blank lines. Split only on the first tab. Offline records have big-endian uint64 stream ID, uint32 length and payload. ID zero carries encoder instructions. No HTTP framing or stream type. Compare ordered name/value lists within and across blocks. QIF cannot express N, which is covered in ExUnit. Historical positive draft encodings are excluded. Both independent tools freshly encode all seven text inputs.

[results.txt](results.txt) columns are file, capacity, blocked limit, immediate ack flag, sections and qpax inserts. All 112 rows passed with four comparisons per row. Each of nghttp3 → qpax, qpax → nghttp3, ls-qpack → qpax and qpax → ls-qpack checked 25,136 sections, totaling 100,544. No final failing fixtures. Settings span 0/256/512/4096 bytes, 0/100 streams and both ack modes.

* In immediate mode each offline encoder simulates receipt. With acknowledgments withheld, nghttp3's real decoder feedback is fed into qpax and checked for full receipt and cleanup. The opposite direction replays nghttp3 encoding with the same input, checks identical output, then applies qpax feedback and checks no blocked streams remain. This covers 12,568 input sections per direction including static sections. ls-qpack's CLI does not exchange real feedback in this runner.
* ls-qpack interop-encode initializes at the target size and discards its initial capacity bytes. Without setup, draft-examples at 256 produced an insert into a zero-capacity table and qpax returned 0x201. For positive capacities use its annotation interface to set zero then the target before the first block. This makes the external tool emit capacity on the wire. The decoder uses -S for ordered delivery. No output bytes are rewritten.
* ng.c uses public QPACK functions and a local version header placeholder for the direct GCC build. The revision is identified by Git. External sources and fixture data stay outside the Mix package.

## HTTP/3 connection and negative fixtures

The same command builds [http3.c](http3.c) and runs [http3.exs](http3.exs). An nghttp3 server consumes client SETTINGS, a decoder stream, blocked request HEADERS, late encoder instructions and trailers one byte at a time. Its callbacks verify every field and the N bit. qpax consumes its decoder feedback and decodes the response. Four fresh connections check duplicate encoder and decoder streams and FIN after identification. QUIC packet delivery, TLS and congestion control are outside this in-memory test.

A separate probe delivered the type byte and FIN in a single nghttp3_conn_read_stream2 call. This revision returned 1 for both types without reporting immediate closure. The example caller explicitly rejects that case with 0x104. The connection test asserts closure after stream identification and does not count the simultaneous FIN probe as a pass.

The runner also checks all twelve qifs/encoded/errors inputs with a 4096-byte maximum against RFC 9204. err1–8 fail with 0x200, err11–12 with 0x201. Draft err9 (0000c0) and err10 (0000fe) are valid final static indexes 0 and 62. These classifications are separate from the positive QIF counts.
