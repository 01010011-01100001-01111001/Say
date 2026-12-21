# Benchmarking — M8 Benchmark Report and Reproducible Methodology

Status: **M8 benchmark report** (2026-12-21). This document is both
the executable form of the G5 cost-model protocol
(`docs/architecture/g5-cost-model.md`) and the published methodology
plus measured record: workloads W1–W5 against baselines B1 (reference
interpreter), B2 (generated-Zig native), and, where a fair
hand-written equivalent exists, B3 (hand-written Zig). Every
performance claim below names its baseline and workload; nothing here
is a gate until a named baseline and workload are reproduced under the
method in this document.

## Running

```text
zig build bench -Doptimize=ReleaseSafe -- [--workload <id|all>] [--reps <n>] [--native-mode <mode>]
```

- Host build `ReleaseSafe` is recommended so interpreter timings are
  comparable to the differential harness environment.
- Default `--reps 5`: one warmup repetition is excluded; the median
  of the remaining runs is reported. `--native-mode` defaults to
  `release-fast` (Debug also available).
- Workloads run with **unbounded** logical limits (measurement
  requirement in the cost model: the program's bounds must come from
  the workload, not from a limit aborting the measurement).
- W5 measures **Debug** generated builds per program (cold
  sandboxed workspaces), matching the §13 compile-set budget basis.
- Pipelines are intentionally leaked (arena-backed HIR/ICIR); the
  bench process is short-lived and uses the page allocator.

## Workloads

| ID | Workload | Baselines |
|---|---|---|
| `w1_loop` | arithmetic loop, 10^7 iterations + print sum | B1, B2, B3 |
| `w2_fib` | `fib(20)` pure recursion + print | B1, B2, B3 |
| `w3_text` | text build loop, 10^4 single-char concatenations | B1, B2 |
| `w4_input` | input echo, 10^4 `read text` lines concatenated | B1, B2 |
| `w5_compile` | §13 six-program set, Debug build time each | build only |

B3 hand-written equivalents exist only for W1/W2. They take the
bound/input as a parameter touched with `doNotOptimizeAway`, but a
compiler may still close over simple loops — B3 numbers are
reference points, not gates (cost model §Baselines).

## Measured record (2026-12-16, this machine, Zig 0.17.1)

`zig build bench -Doptimize=ReleaseSafe -- --workload all`
(machine-specific; re-measure before quoting comparatively):

| Workload | B1 interpreter | B2 native (ReleaseFast) | B3 hand-Zig |
|---|---:|---:|---:|
| W1 loop 10^7 | 1,296 ms | 39 ms | 4.7 ms |
| W2 fib(20) | 8.8 ms | 1.8 ms (incl. process startup) | 0.05 ms (in-process) |
| W3 text 10^4 | 44.9 ms | 47.5 ms | — |
| W4 input 10^4 | 177 ms | 135 ms | — |
| W5 compile (Debug, per program) | — | 4.0–4.6 s (total ≈ 25.0 s / 6 programs) | — |

Findings recorded honestly:

- **W1**: generated native is ~33× the interpreter; the remaining
  gap to B3 is the generated state-machine + checked-runtime costs
  (accepted by the G4 backend decision).
- **W3**: the generated native is *not* faster than the interpreter
  on text concatenation (47 ms vs 45 ms — within noise, no win). The
  generated text operations copy per concatenation like the
  interpreter does; there is no algorithmic difference to exploit.
  This is a known workload where optimization headroom exists
  (accumulator-style text building) but it changes observable
  accounting and needs its own G5 amendment before any transform.
- **W5**: Debug generated builds cost ~4 s/program on this machine
  (the Zig 0.17.1 std startup baseline dominates; see the G5 record
  appendix). The budget comparisons in the cost model are therefore
  **relative** (percentage increase), never absolute seconds.
- Small workloads (W2) are dominated by process startup in B2; the
  in-process B1/B3 numbers are not directly comparable at that
  scale. Interpreting sub-10 ms native numbers requires the startup
  caveat.

## Not covered

- No CI caching/perf-regression gating yet (M8 scope in issue #19):
  this harness is a measurement tool, not a gate. CI runs do not
  invoke it.
- Optimizer-on/off native comparisons use
  `zig build native-diff -- --optimized` and the `--optimize` flags
  of the differential harness, not this tool.
