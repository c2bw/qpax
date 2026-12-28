# Changelog

## 0.1.0

First release of qpax for HTTP/3 under the MIT License.

- Encode and decode ordered field sections with static references, raw strings, strict Huffman coding and never-index metadata.
- Manage immutable, connection-local dynamic tables with automatic or explicit insertion, duplication, acknowledgments, cancellation and ordered resumption.
- Process fragmented encoder and decoder streams with configurable resource limits and structured QPACK errors.
- Include runnable examples for a bidirectional exchange and HTTP/3 caller responsibilities.

The API may change before 1.0. HTTP/3 framing, QUIC transport and field validity checks remain caller responsibilities. See the [coverage matrix](MATRIX.md) for tested behavior and limitations.
