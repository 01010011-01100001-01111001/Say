# SAY Release Checklist

Use this checklist for every beta/release tag or release announcement.
Every box must be checked from the exact commit being released, with
the evidence linked in the release PR or tag notes.

## 1. Preconditions

- [ ] Milestone state is current in `docs/project/STATUS.md` and
      `docs/project/ROADMAP.md`.
- [ ] `docs/project/BETA-CRITERIA.md` has been re-evaluated and shows
      **PASS** with no open blocker-severity conformance failures.
- [ ] Version choice is recorded per `docs/project/VERSIONING.md`.
      If the version stays on an existing line (for example Agent IR
      `0.1`), the reason is stated in the release notes.
- [ ] Version values agree where applicable:
      - `build.zig.zon` package version
      - `src/root.zig` compiler version (`say --version`)
      - Agent IR schema/validator supported version (`0.1`)
      - wire protocol supported version (`"0.1"` in `src/wire.zig`)
- [ ] `docs/diagnostics-catalogue.md` is frozen for the released
      format version; any new/removed/renumbered code has the required
      tests and ADR amendment.

## 2. Required verification (clean `main` at the release commit)

- [ ] `zig fmt --check .`
- [ ] `zig build`
- [ ] `zig build conformance`
- [ ] `zig build fuzz -Doptimize=ReleaseSafe -- 100000`
- [ ] `zig build -Doptimize=ReleaseSafe --fuzz=5000 test` (Zig builtin fuzzer; ReleaseSafe avoids the Zig 0.17.1 Debug coverage-file bug)
- [ ] `zig build native-diff` (full Debug interpreter-vs-native corpus)
- [ ] `zig build native-diff -- --optimize release-fast --smoke`
- [ ] `zig build native-diff -- --optimized --smoke`
- [ ] `zig build native-diff -- --optimized` (full optimized corpus)
- [ ] `zig build wire-transcripts`
- [ ] CI is green on the release PR and on the post-merge `main` push
      (conformance, mutation fuzz, differential Debug, differential
      optimized, differential smoke).

## 3. Documentation and artifacts

- [ ] `README.md` status table, command summary, and documentation
      links are accurate.
- [ ] Release notes/tag description state:
      - the released version and what changed;
      - known limitations (Agent IR/wire `0.1` experimental unless the
        `1.0` criteria were satisfied);
      - any migration or rejection path for older document versions;
      - benchmark caveats: no performance claim without a named
        baseline and workload (`docs/benchmarking.md`).
- [ ] Benchmark report/methodology (`docs/benchmarking.md`) is current
      if the release makes any performance claim.
- [ ] No runtime dependency on an LLM or external AI service is
      introduced.
- [ ] `LICENSE` (Apache-2.0) remains present and package metadata has
      no unbounded or unlisted dependencies.

## 4. Release and cleanup

- [ ] The tag/artifact is created from the verified commit.
- [ ] The release workflow builds and attaches all platform installers
      (`docs/packaging.md`) and `SHA256SUMS`; verify checksums and at
      least the Linux x86_64 binary smoke (`say --version`).
- [ ] `say --version` reports the expected compiler version; basic
      smoke `say run`, `say validate`, and `say serve` (EOF exit 0)
      succeed from the artifact.
- [ ] Merged feature branches are deleted; only required branches
      remain.
- [ ] Post-release project state (`STATUS.md` / `ROADMAP.md` if a
      milestone closed) and issue states are updated.
