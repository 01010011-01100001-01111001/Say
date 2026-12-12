# SAY v0.1 M0 Audit Resolution Report

Maps every finding of the independent architecture audit (AUD-01…AUD-21)
to its resolution in the M0 corrections. “Resolved” means the cited
documentation now specifies the behavior normatively; it does not mean
code exists. Deferred items are gates on later milestones, named here so
they cannot be silently dropped.

| ID | Disposition | Evidence (document §) | Notes / gate |
|---|---|---|---|
| AUD-01 Approval gate | **Resolved (M0)** | ADR-0001…0007 status lines + M0 decision text; roadmap Milestone 0 marked complete; README status | ADR-0001 Accepted; ADR-0004/0005/0006/0007 Amended-accepted for v0.1 scope; ADR-0002/0003 Deferred. No decision is silently treated as approved. |
| AUD-02 Lexer/indentation | **Resolved** | Core §2.1–2.4 (normative indentation-stack algorithm, EOF, blank/comment lines, empty blocks, tabs, CRLF/LF, final newline); vectors LEX-01…20 | Lexer is now independently implementable deterministically. |
| AUD-03 Grammar ambiguity | **Resolved** | Core §4 deterministic parsing rules (call lookahead, longest phrase, chained-comparison rejection, negation binding); vectors GR-01…13 | All representative programs re-checked against the rules; no example changed meaning. |
| AUD-04 INT64_MIN % -1 | **Resolved** | Core §7.2 boundary table; type-system §2.1; vectors INT-01…08 | `INT64_MIN % -1 = 0` by explicit special case; `INT64_MIN / -1` and unary negation trap. |
| AUD-05 Sequential scope | **Resolved** | Core §5.3 sequential-visibility rule + two worked examples (outer-before-shadow, initializer shadowing); M2 corpus requirement | Rule retained deliberately and now demonstrated; conformance cases required at M2. |
| AUD-06 Agent IR schema not normative | **Deferred — Gate G1** | Agent IR §14 gate table; ADR-0003 deferred status; roadmap M3 entry gates | Format stays experimental. Machine-readable schema required before M3 implementation. |
| AUD-07 Identifier stability | **Deferred — Gate G2** | Agent IR §14; ADR-0003 | Policy decision recorded as mandatory: valid ids preserved through import/export; merge policy due before M3/merge features. |
| AUD-08 HIR vs ICIR interpreter | **Resolved** | Overview §2 pipeline + §3 contract table; Execution Flows §§1,3,4,6,7; ADR-0004, ADR-0005; Roadmap M2/M4 | One decision everywhere: reference interpreter executes Typed HIR in v0.1; ICIR is M4/native-only. |
| AUD-09 Resource accounting | **Resolved** | Type-system §8.1–8.5 (logical steps, loop/call charges, input/text/output bytes, precedence, boundary examples); Core §§10, 12.2; vectors RES-01…08 | Limit *values* remain host configuration (confirmed at M2); accounting is normative. Physical usage explicitly not claimed identical. |
| AUD-10 Verification overclaim | **Resolved (policy)** | Overview §6 (structural vs. semantic), §7 contract rules; ADR-0007 amended text; Execution Flows §6 fallback split | Absolute “can never” claim removed. Per-transform contracts + differential tests required at M6. |
| AUD-11 Agent host protocol/permissions | **Deferred — Gate G3** | Agent IR §§8.2, 14; ADR-0003 | No public agent API until the local contract, permissions, and report schema are defined. |
| AUD-12 Diagnostic catalogue | **Resolved (taxonomy)** | Overview §9 taxonomy (phases, `SAY-XXX-###` codes, severity, ordering); Agent envelopes unchanged in shape | Per-code catalogue is drafted at M1 and frozen per format version; taxonomy/ordering are settled now. |
| AUD-13 Intent Graph premature | **Resolved (deferred)** | Overview §5; ADR-0004; Roadmap M4 (graph removed; revisit at M6 on demonstrated need) | Analysis annotations live on HIR/ICIR nodes in v0.1. |
| AUD-14 Generated-Zig risks | **Deferred — Gate G4** | Overview §8; ADR-0002 deferred status; Roadmap M5 entry gate | Mangling, optimized-mode checked helpers, sandboxed invocation, stack strategy required before M5. |
| AUD-15 Host stack / early fuzzing | **Resolved (plan)** | Type-system §§6.2, 9; Roadmap M1 (fuzz targets in CI from M1), M2 (depth-limit crash-safety acceptance) | Evaluator must not mirror SAY recursion onto an unbounded host stack. |
| AUD-16 I/O failure precedence | **Resolved** | Core §10 precedence list; Type-system §8.2–8.3 | Input-budget → consume → validate → text-budget; captured output is all-or-nothing per `say`; allocator failure maps to `limit_exceeded`. |
| AUD-17 Cost model absent | **Deferred — Gate G5** | ADR-0002/0007; Roadmap M5/M6 entry gates, M7 benchmarks | No transform accepted without measured benefit within budget. |
| AUD-18 Version governance | **Deferred** | Agent IR §§1, 9, 14; ADR-0003 | Format explicitly experimental; stability criteria due when G1–G3 close. |
| AUD-19 Strategic scope | **Deferred (by design)** | Core §1/§14 unchanged; Roadmap M7 deferrals | v0.1 is a reference-semantics subset; features need their own proposals. |
| AUD-20 Stale repository-state notes | **Resolved** | Overview repository-state note replaced; Roadmap prerequisites updated (bootstrap merged; M0 complete) | Bootstrap + architecture PRs are merged; docs say so. |
| AUD-21 Minor schema/editorial defects | **Resolved** | Agent IR §4.2.1 integer regex corrected (`-0` excluded by construction); §4.4 schematic fragment no longer fenced as JSON; ADR-0007 typo fixed | Full schema validity remains Gate G1 (AUD-06). |

## M0 exit criteria

- **M0 is complete** for the Milestones 1–2 scope: lexer, grammar,
  integer edges, interpreter representation, resource accounting,
  diagnostics taxonomy, and scope semantics are normative and fixture-backed.
- **M1 (lexer/parser) may start.** Entry evidence: core §§2–4, test
  vectors LEX/GR/INT, roadmap M1 scope including CI fuzz targets.
- **M2 may start after M1**, with the type-system §8 accounting model and
  INT/RES fixtures as acceptance tests.
- Gates G1–G5 remain open by design and block M3, M5, and M6 respectively —
  they are deferrals with owners, not unresolved ambiguities.

## Remaining ambiguities (non-blocking for M1)

Intentionally undecided and assigned: numeric limit defaults (M2 profile
confirmation), ICIR operation set and effect-summary placement (M4),
diagnostic per-code catalogue details (M1 draft → frozen per version),
CLI shape and exit codes (M7), native allocation strategy (M5/G4),
Agent IR schema/host protocol (M3/G1–G3), version governance (post-G3),
text operations/collections/modules (post-v0.1 proposals).
