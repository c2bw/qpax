# Security policy

## Supported versions

Security fixes go into a new release of the latest version. Older versions are not patched.

| Version | Supported |
|---|---|
| Latest 0.1.x | Yes |
| 0.1.0 | No, a peer can exhaust CPU and memory. Fixed in 0.1.1 |

## Reporting a vulnerability

Please report it privately through [GitHub](https://github.com/c2bw/qpax/security/advisories/new), not in a public issue. Include the qpax version, the encoder or decoder options in use, and the bytes or steps that show the problem.

## Scope

These are in scope:

- Peer input that raises an exception, or that costs CPU or memory out of proportion to its size and the configured limits
- Decoding to the wrong fields, or losing a never-indexed flag
- Field values exposed where the documentation says they are not

QUIC transport, HTTP/3 framing and HTTP field validation belong to the calling application. The [integration guide](GUIDE.md) covers limits and compression side channels.
