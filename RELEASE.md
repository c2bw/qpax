# qpax 0.1.0 release candidate

Licensed under MIT. See [LICENSE](LICENSE) and [third-party notices](NOTICE). `scripts/release-check` writes the package and docs archives with their checksums to `dist/`.

## Local verification

* `scripts/release-check` passed on Elixir 1.20.2 and OTP 29. Formatting, warnings as errors, tests, example, stress run, locked ExDoc build and package checks passed. The archive declares MIT and zero dependencies. Its LICENSE and NOTICE match the repository. A separate offline production consumer compiled the unpacked dependency, ran the exchange and round-tripped a Huffman-coded sensitive literal.
* Before the license change, network-disabled containers compiled the library, ran 28 tests and one doctest with zero failures, and completed the exchange on each pair below. The [workflow](.github/workflows/test.yml) requests the same minor series. In the first hosted run every job passed except Elixir 1.16 on OTP 25, where the runner image had no OTP 25 build. That job now uses Ubuntu 24.04. Confirm that hosted CI passes on the release commit.

Elixir | OTP
---|---
1.16.3 | 25
1.17.3 | 27
1.18.4 | 27
1.19.5 | 27
1.20.5 | 29

* `MIX_ENV=prod mix run scripts/stress.exs` exercised one connection with 4096 bytes of capacity and one blocked stream allowed. It inserted 500,000 entries, resumed 400,000 blocked sections, cancelled 100,000 and decoded another 500,000 immediately. Queues and pins cleared on every iteration. Across ten checkpoints the state occupied 2,056–2,112 BEAM words and the process reported 143,064 bytes after collection. These samples cover one workload and cannot exclude leaks in other scenarios.
* The [RFC table check](test/tables.py) matched all 99 static entries and 257 Huffman codes. See the reproduction commands below for input downloads.
* Before the license change, `interop/run` matched all 112 [recorded rows](interop/results.txt) and 100,544 ordered comparisons with nghttp3 and ls-qpack. The nghttp3 connection exercise passed. Of 12 draft error fixtures, ten were rejected and two decoded as valid RFC 9204 static fields. See [interop scope](interop/README.md).

## Scope and publication

The [matrix](MATRIX.md) documents coverage and caller obligations. Live QUIC deployments and independent certification remain outside the evidence. The [performance data](bench/README.md) predates final packaging and option validation. Uniform dynamic table reads regressed relative to the prior qpax storage layout. Invalid upstream wire output prevents a general dynamic speed comparison.

Before publishing, review the intended Git snapshot, confirm package ownership and project links, and repeat the checks above on the release commit. Keep credentials, build output and external source checkouts out of Git. The local checks do not publish or create tags.

Once CI passes on the release commit, tag it `v0.1.0`, push the tag, then run `mix hex.publish`. The documentation source links depend on that tag. `mix.exs` selects the docs environment for `mix hex.publish`. If `MIX_ENV` is already set, unset it or set it to `docs`.

## Reproduce from a source checkout

Tested with Elixir 1.20.2 and OTP 29 on Linux. Offline commands require only Mix and the BEAM.

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test --warnings-as-errors
mix run examples/exchange.exs
```

With Git, GCC, GNU patch, Python 3, curl, a Linux build environment and network access, run the following from the root.

```sh
for i in 7541 9204; do curl -fsSL "https://www.rfc-editor.org/rfc/rfc$i.txt" -o "/tmp/$i"; done
python3 test/tables.py /tmp
interop/run
bench/run
bench/dynamic
bench/storage
bench/storage --reads
```

The repository includes `interop/README.md` and `bench/README.md` with pins, raw results, exclusions and limitations. See the [changelog](CHANGELOG.md) for release notes.

## Local release checks

From the source repository, run `scripts/release-check` on Linux with Hex installed and network access for the locked documentation dependencies. The script runs the offline checks above, exercises a million sections on one connection, builds the docs and package, and compiles a separate production consumer from the unpacked archive. It writes the package, browsable documentation archive and SHA-256 checksums under `dist/`. It does not publish. Run `interop/run` separately to verify external implementations.

To generate just the docs, run `MIX_ENV=docs mix deps.get --check-locked` followed by `mix docs --warnings-as-errors`. ExDoc is only needed in the docs environment.
