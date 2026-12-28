# Pre-release measurements

The stored results describe the source hashes in each run, before final 0.1.0 packaging and constructor validation. Re-run the suites before attributing these numbers to a release build.

Run `bench/run` from the root with Git, Bash, Python 3, Linux and the Elixir/OTP toolchain. Optionally set BASELINE to a clean local erlang_qpack checkout at ae3743a1a4f2e44c9c1f729997a4cfb05a7a90ec. This was also upstream HEAD when tested. The script compiles the baseline with erlc in an isolated path and qpax with MIX_ENV=prod. It replaces the recorded results. The workspace started without commits, so [environment](results/environment) records source hashes.

## Findings

The [predeclared score](PLAN.md) exceeded parity for both historical static suites on this host. The median time ratios are Erlang time divided by qpax time. Encoding compares bodies because upstream emits an invalid prefix. Decoding uses identical valid bytes. These results establish neither general speedup nor equal validation on malformed traffic.

Suite | Geometric mean | Conditional 95% interval | Three VM scores
---|---:|---:|---
Historical raw encode | 4.916× | 4.656–5.046 | 4.87, 4.87, 4.70
Historical raw decode | 2.396× | 2.248–2.461 | 2.40, 2.43, 2.40
Duplicate processing | 1.883× | 1.688–2.017 | 1.78, 1.78, 1.64
Literal insertion processing | 3.397× | 3.258–3.805 | 3.75, 3.44, 3.45

[Full summary](results/summary) includes individual medians, throughput, MAD, reductions and memory proxies. The five historical pairs, then the held-out synthetic set, gave the following results.

Input | qpax encode µs | Ratio | qpax decode µs | Ratio
---|---:|---:|---:|---:
Simple | 0.530 | 3.98× | 0.250 | 2.24×
Typical | 0.869 | 6.53× | 0.586 | 2.84×
Response | 0.686 | 4.52× | 0.341 | 2.65×
50 custom | 6.565 | 5.54× | 6.786 | 1.31×
Varied | 1.589 | 4.40× | 1.115 | 3.56×
Held out | 3.213 | 3.24× | 2.188 | 3.60×

**Regressions and uncertainty.** Duplicate at 256, 4096 and 16384 bytes yielded 1.31×, 4.59× and 1.11×. Literal insertion yielded 2.71×, 5.41× and 2.68×. These six cases all exceeded parity by median, including the three [previous regressions](results/pre-storage/summary). Short Huffman encoding yielded 1.03×, inconclusive. Treat differences below 5% and noisy rows as inconclusive. Strict short Huffman decoding yielded 1.23×. See separate Erlang-only permissive rows. qpax always validates padding and EOS.

**Dynamic target remains open.** Control tests measure 256 inserts or one insert plus 255 duplicates with one count increment. They check final table rows, size, total and increment bytes. The Erlang benchmark wrapper produces the increment from the known count. These are exploratory operations. Full dynamic field encode/decode lacks a valid matched comparison because the baseline disagrees on Base. No dynamic output was repaired. qpax-only flows thread both states across 128 sections from empty tables, deliver sections first, sometimes cancel, and feed encoder instructions one byte at a time. At capacity 4096 and budget 1 the auto policy used 15.04 bytes per section including both control streams versus 22.80 for static policy. It blocked 33.6% versus zero and took 14.38 versus 4.72 µs. The budget-16 traces have only one stream in flight at a time. Concurrency is tested separately in ExUnit.

## Decoder storage experiment

Run `bench/storage` and `bench/storage --reads` with GNU patch. Each run extracts the library from the `v0.1.0` tag into two temporary Mix projects. Later releases changed the decoder, so the patch no longer applies to them. One copy gets the [reverse diff](results/storage/map.patch) to restore the previous qpax decoder. Its hashes match the [previous source manifest](results/pre-storage/environment). The workspace and external codecs are unchanged. This comparison measures the combined changes to storage, parsing and state updates.

The encoder retains its exact and name indexes. The decoder uses two lists of up to 16 entries at the FIFO ends and tuples of 16 for intervening pages. It adds or removes map keys only when crossing a page boundary. Evicted entries leave the oldest list immediately. A one-entry eviction can share the insertion's immutable state update. A batch threads only the table until a section might be ready or the caller needs state back. All waiting sections are reconsidered after each insert.

[All nine storage cases](results/storage/summary) use 2,048 instructions delivered in a single chunk after capacity setup. They cover fixed-size raw literals, one insert followed by duplicates, and varying names and value lengths. Four fresh VMs per implementation alternate order. Each warms three traces, profiles one separately, and runs nine batches of six traces. Timings are medians over 36 batches per case on the same host. There is no paired confidence interval for these separate-VM ratios. The five unnumbered files map, pages, batch, raw and fused are sequential single-VM pilots, excluded from these medians.

At 4096 bytes | Before µs/op | After µs/op | Before → after traced words/op | Before → after live words
---|---:|---:|---:|---:
Literal | 1.408 | 0.422 | 173.2 → 32.6 | 1525 → 1269
Duplicate | 0.827 | 0.308 | 83.2 → 23.6 | 481 → 225
Mixed | 1.480 | 0.626 | 170.7 → 42.0 | 817 → 726

Raw storage rows give capacity, kind, batch, µs/op, reductions/op, allocated words/op attributed to traced qpax functions by BEAM call_memory and live decoder words from erts_debug.size. The latter two are per-VM probes repeated across batch rows. Neither measures off-heap payload bytes. The 256-byte table retained the same number of live words as before. [Lookup samples](results/storage/reads-summary) exercise newest, oldest and uniformly selected live references after 2,048 inserts. They include section parsing and acknowledgment creation. Each VM preflights every decoded value, warms 20 batches of 256 sections, and measures nine samples of 64 such batches.

**Read tradeoff.** The [first page implementation](results/storage/first/reads-summary) made oldest-entry reads slower at every capacity. Checking the first entry directly and using a mask to calculate the offset within a full page helped oldest-entry reads. In the final run the ratios (old time divided by new) for the oldest entry were 0.95×, 0.99× and 1.03× in ascending capacity order. Newest-entry ratios were 0.96×, 1.03× and 1.12×. Uniform reads regressed at all three capacities (0.94×, 0.88× and 0.88×). At 4096 bytes this means 0.406 → 0.462 µs per section. The 16-entry lists bound traversal, but interior hits require more index arithmetic. These results favor the new layout for insertion-heavy workloads. Read-dominated traffic with little locality deserves separate testing. The production BEAM files grew from 188,904 to 206,396 bytes in total.

## Additional dynamic decoder benchmark

Run `bench/dynamic` separately. The [six matched cases](results/dynamic-summary) use [Cowlib](https://github.com/ninenines/cowlib/tree/09ab7bdee5ec27176df1c90f8f52f59e3f71a268) (ISC, revision 09ab7bdee5ec27176df1c90f8f52f59e3f71a268), an independent Erlang decoder. The original erlang_qpack comparison above remains unchanged in scope. This additional comparator does not satisfy the original full dynamic target.

Each trace starts empty at blocked budget 1. Precompute 96 raw three-field sections, updating server every eight sections or every section. Both jobs consume exactly the same controls before sections, thread real state, and return identical expected fields and concatenated feedback on preflight. There is no blocking. Total bytes including controls are 2,062 and 3,154 respectively. The replay excludes encoding, feedback application and transport. One separate Cowlib encoder probe failed with 02 00 10 after inserting server=demo. At RIC 1, Base 1, post-base zero refers to absent index 1. The runner reproduces that error and excludes the encoder.

Capacity | Repeat every eight, Cowlib/qpax | Fresh inserts, Cowlib/qpax
---|---:|---:
256 | 1.086× | 0.885×
4096 | 1.040× | 1.025×
16384 | 1.054× | 1.074×

The geometric mean **1.025×** (conditional interval 0.984–1.061, VMs 1.046, 1.071 and 0.929) is inconclusive. The [previous map run](results/pre-storage/dynamic-summary) measured 0.948×. The [first page run](results/storage/first/dynamic-summary) gave 1.047×, also inside the 5% noise band. At 256 bytes qpax still trails Cowlib when every section inserts. Each trace feeds control bytes separately per section, limiting the savings from batching. These results cannot establish an overall dynamic win.

The three dynamic-N.tsv files contain capacity, period, batch, implementation, bytes per trace, µs and reductions per section. Each fresh VM warmed for 30 traces and alternated nine batches of 100 traces. The same paired bootstrap approach applies. The dynamic-before, fields, prefix, insert and uint pilot files record successive changes. For fresh inserts, median reductions across pilot capacities went from 114 to 93 with checked field patterns, 85 after short prefix and empty control handling, 57 after direct complete static-name inserts and 55 with short integer encoding. The table-rejected experiment split decoder storage paths and increased pilot time from 1.49 to 1.54 µs, so it was reverted. Single VM pilots are diagnostic only. New differential tests cover all first octets, short insert fragmentation and integer boundaries.

## Method and limitations

Intel Xeon Gold 5118, Linux x86-64, Elixir 1.20.2, OTP 29 JIT, +S 2:2. No core pinning or isolation. [time.exs](time.exs) uses nine batches per fresh VM, alternating paired order after warming each job for one third of a batch. Each body and ordered decode is checked before its test. Synthetic held-out fields include long paths, cookies, responses, repeated trailer names, unknown fields and binary data. Seeds and definitions are in the scripts. Raw files [1](results/1.tsv), [2](results/2.tsv), [3](results/3.tsv) include corpus hashes and rows in this order.

```
case implementation batch iterations operations_per_call wire_bytes_per_op plain_bytes_per_op blocked_fraction us_per_op reductions_per_op minor_gcs process_bytes after_gc_bytes
```

Tail rows hold 101 separately timed calls per job per VM in microseconds. The reported p99 is for a whole call, including an entire corpus or exchange for multi-operation jobs. Timing overhead matters for short calls. Compression divides by plain name and value bytes without HTTP overhead. Control-only wire ratios count the repeated decoded entry as plain bytes. GC is the process minor count since its last full sweep. Process memory before and after a forced collection includes harness state and excludes off-heap storage. For example, the small duplicate run retained 14,200 vs 14,200 process bytes. These proxies cannot isolate live table memory. [profile](results/profile) records BEAM call time in microseconds and allocated words in separate traced 3,000-section runs. Live encoder and decoder terms ended at 2,093 words with 4,078 table bytes per direction and no queued sections.

[report.py](report.py) pools 27 samples per job, divides medians and takes equal-weight geometric means. Seed 9204, 3,000 paired batch resamples stratified by VM with common indices across cases. Intervals describe within-host batch sampling only. VM scores expose variation between runs. They do not predict performance on another host or traffic mix.

## Initial tuning experiments

The figures below for the initial build and variants refer to the [archived run](results/initial/summary). Current measurements above use the optimized decoder.

* [before](results/before.tsv), [quick](results/quick.tsv) and [indexes](results/indexes.tsv) are single-VM pilots, excluded from scores. Bypassing general section state and charging static entry costs directly reduced simple decode from 0.765 to 0.227 µs. Skipping decoder reverse indexes changed 4096-byte Duplicate from 1.036 to 0.982 µs. Sharing already compacted entries and consuming short duplicates directly brought the first final VM to 0.709 µs. Pilot effects are directional and include noise.
* [variants](results/initial/variants.tsv) times alternate algorithms with output equality guards. On all 99 static entries, append took 6.19 µs, precomputed clauses with one flatten 6.32, map lookup with prefix construction 20.57 and stateful encoding 28.62. This comparison combines lookup and prefix costs. On two 64 KB literals the one-flatten version won 59.28 to 65.74 µs. Large literal copying remains a tradeoff.
* Pairwise short encoding took 0.647 µs versus 0.847 for one symbol and 1.099 for an explicit carry. Nibble DFA decoding took 0.646 versus 0.831 and 0.822 for 8- and 12-bit lookahead. On binary input the DFA took 87.6 versus 273.7 and 279.5 µs. Lookahead-only modules compiled in 306 and 445 ms to 20,312 and 43,492 bytes. Production Huffman including encoding is 47,540 bytes and Fields is 32,312. The [full build](results/initial/compile-time) took 1.91 s. In a separate [lookup experiment](results/initial/lookup) both implementations return precomputed bytes. Generated exact and name clauses took 0.044 µs per lookup versus 0.147 for maps. The clause module took 92.6 ms to compile and occupied 11,924 bytes versus 18.2 ms and 8,712 bytes for maps. Compile times are single observations.
* Top traced costs include Control.feed, Encoder.choose and Control.collect. Control.feed allocated the most words among traced functions. The next experiment is storing the parsed instruction phase instead of revisiting name data at length continuations. Avoid giving up eviction checks or increasing retained binary lifetime.

## Upstream failures

[baseline](results/baseline) records raw probes. The pinned [qpack.erl](https://github.com/benoitc/erlang_qpack/blob/ae3743a1a4f2e44c9c1f729997a4cfb05a7a90ec/src/qpack.erl) writes S=1 with zero delta and reverses the sign on input. GET becomes 0080D1, implying Base −1. At counts 253, 254, 255, 256 and 300 the emitted first bytes are FE, FF, 00, 01 and 2D. Correct encoded counts are FE, FF00, FF01, FF02 and FF2E. Section 4.5.1 requires continuation at 255. Upstream also decodes 0000C0 to an undefined value and 0000C2 to a colon-prefixed age. Appendix A requires an empty binary and age. The 2,000 cross-checks exclude these known differences, inspect historical bodies with the prefix explicitly replaced, and check 2,000 independent Huffman encodings. These count as compatibility diagnostics only. [upstream](results/upstream) is the original unmodified Erlang harness run separately.

The upstream benchmark examples are credited in the repository NOTICE. Their Apache 2.0 license is reproduced in [Apache-2.0.txt](Apache-2.0.txt).
