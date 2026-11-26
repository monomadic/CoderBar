# CoderBar performance tasks

## Baseline

Measured on 2026-11-26 at `1a4c324` with an optimized harness calling
`DesktopSessionDiscovery.scan` repeatedly in one process. The dataset had
749 Claude record files, 494 of them unarchived with transcripts, 18 Codex
lock files, and 22 visible sessions.

| Build | First pass | Warm passes |
| --- | ---: | ---: |
| `dfb92c5` | 3.35 s | 2.39–2.48 s |
| `1a4c324` | 0.66 s | 0.28–0.29 s |

Both builds reported the same 22 sessions with no warnings. A sampled
profile of warm passes at `1a4c324` put about 80% of scan time in Codex,
nearly all of it waiting on the `lsof` and `sqlite3` subprocesses, and
about 40 ms per pass in Claude, mostly file-attribute lookups for the
record files.

The desktop monitor sleeps 1.5 seconds after each scan, even with the
panel collapsed. These are scan wall times. Live app CPU, memory, wakeups,
and WindowServer cost remain unmeasured.

## Done

- [x] Apply Claude's two-hour idle cutoff before transcript decoding
  (`1a4c324`). Transcript parsing for sessions that were then discarded
  was 97% of Claude discovery time.

## P0 — Finish covering the age gate

- [ ] Extend the discovery regression checks. Cover archived records, the
  cutoff boundary, and the imported-transcript fallback. Expired records
  and a recent transcript keeping an older record visible are covered.

## P1 — Reduce recurring work

- [ ] Replace the Codex subprocesses. Query metadata through in-process
  read-only SQLite. Time the lock check on its own, then either replace
  `lsof` with a verified in-process check or run it on a slower cadence.
  Preserve lock ownership semantics and bound subprocess duration where a
  fallback remains.
- [ ] Add adaptive discovery cadence. Keep the current 1.5 s delay while
  work is active or the panel is expanded. Start with a 10 s idle ceiling,
  and trigger an immediate, coalesced scan on expand, wake, or a relevant
  hook. Check that sessions discovered only through polling appear within
  the idle delay plus one scan. Record idle scan and wakeup rates.
- [ ] Replace global mouse-move delivery with panel tracking where it can
  preserve the current activation zone. Check hover entry, expansion and
  collapse, display changes, and the no-notch fallback. If a global
  fallback remains necessary, limit it to the modes that need it.
- [ ] Profile the collapsed app with the pointer stationary and moving
  outside the notch. Aim for under 0.5% average app-plus-helper CPU
  (0.3 CPU seconds per minute) on the reference Mac during settled idle,
  with zero periodic UI ticks for a static panel. Treat these as initial
  acceptance targets and record the workload and observed results.

## P2 — Follow the remaining costs

- [ ] Give providers independent publication and scheduling if one delays
  the other's updates or they need different cadences. Preserve the last
  good state on transient errors and retain hook precedence.
- [ ] Add filesystem-driven indexing or incremental transcript tailing
  only if directory traversal or active parsing dominates measured work
  again. Include recovery for missed events, replacement, and sleep/wake.
- [ ] Gate visible timers and profile panel animation, redundant view
  invalidations, and main-thread persistence as the profiles warrant.
  Benchmark history replay with a populated log before prioritizing it.

Use the [shared profiling protocol](PROFILING.md) when comparing the Swift
and Rust apps. A focused discovery benchmark is sufficient for scan work.
