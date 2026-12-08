# Hum Work Order 38 — One resolver report per capability task graph

Date: 2026-12-07
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #118.
Owner: BDFL (Ocean).

## Evidence and predecessor

WO37 Item A is complete. Its closeout landed in PR #116 at
`5adccd608ac8e600dac6fa923606f7a35bd1f05b`, tree
`81bea580584c93db73a22500af9e2b7c715abdef`. Post-merge run `47911637921/1`
passed Language validation and Work Order boundary checks on Windows
(`146950384975`) and Ubuntu (`146950385998`). Use this commit as the
proposed rotation base. Preserve WO37's completion record.

The reviewed scratch prototype uses the same base. Its candidate tree is
`56e94a1236411a12dbde168d8d7227458fc9fbed`. Its two-file diff SHA-256 is
`52fe28d5c79ba85b4b40e1835f3cff38f5b5595eeb334d6755c218a102c7ceda`.
The later issuance changes Work Order records, so verify the rebased
implementation against that exact implementation diff before Item A review.

The laptop packet is `scratch/wo37-follow-up/capability-graph-prototype`.
The pinned receipts below describe the scratch prototype. Reuse them for
the same implementation bytes and build inputs. A changed implementation or
build input requires fresh evidence for the affected claims.

| Receipt | SHA-256 |
| --- | --- |
| `timing.json` | `08deb6aec17edf39b5be5365bc94bca0c572f2a057fce86e5a3478324cc6b62f` |
| `counts.json` | `0fed8d992047cf180ea0e453a686819ff6c41906604ddaa90e9d27a37518efe3` |
| `replay.json` | `d33085e3091f08be16377b0839ba675a1e8fd192123d123572328453376448cb` |
| `unit-tests.log` | `d450cc08ad4d32757cf503cd8964d8a7f9602da438b1632173604377a00f9fa9` |
| `f4-audit.log` | `d8ba06b7815c4cbb3e1dab110e9a3b0e66d7336024f6af5e5ae3e49d97d69d36` |
| `cli-tests.log` | `6ab665d8b195df1926942e57679dc1313f6c2ccbf2351e3a1d205090ff55b572` |

Matched, uninstrumented Windows release builds ran the same migrated
ledger sources and arguments in the same directory. The median paired
saving was 1.050 s for empty input and 1.094 s for the 48-row growth
case. Each case improved in all eight pairs, with gains in both run orders
and both batches. The separate instrumented build counted one resolver
report per capability graph on both run entry paths. The migrated explicit
ledger used ten graphs and went from 656 to 496 total reports. Those
counts measure resolver work. The paired release receipt measures wall time.

## Item A — Reuse one resolver report within each capability graph

Build the capability task graph from one resolver report for the live
`Program`. Have the resolver supply the semantic definition identity for
each task and the exact resolved call occurrences from that report. Both
the target lookup and the ordered owner pass use that projection within
the graph construction. Keep the projection bound to the same live
`Program` and preserve the existing resolver, parser, and F4 authority.
Keep the existing task traversal and edge order for ordinary calls,
stdout, replay, and file operations.

Apply this through the existing default checks and both `hum run` entry
paths. Keep the `list_replace` prefilter, list-replacement admission,
diagnostic codes and precedence, and all existing check selection and
runtime refusal behavior unchanged. The projection expires with graph
construction. Persistent caching, cross-program reuse, new flags, language
changes, and validation-tool changes are outside scope.

### Implementation allowlist

- `src/resolve.rs` — project task definition identities and exact call
  occurrences from one validated resolver report.
- `src/capability_root.rs` — use the projection in both task graph passes.

Keep any in-repository focused tests within those files. Keep measurement
instrumentation, traces, fixtures, and receipts in scratch. Follow the
standing local and hosted validation gates for the eventual implementation.

### Acceptance

1. Count actual resolver report builds in scratch instrumentation. Each
   capability task graph must build exactly one report on the default-app
   and explicit-entry paths. Exercise the real entry points and retain
   counts by graph. Keep the neutral-string, literal-only `list_replace`,
   and genuine-swap controls. Preserve the literal-only control's one
   additional retaining resolver build relative to the neutral control.
2. Against the pinned baseline, compare semantic owner and target
   identities, the ordered exact call occurrences, and the graph's ordered
   edges. Include repeated calls on one source line and stdout, replay,
   and file capability edges. Compare the producer occurrence identity,
   canonical call, callee and argument node IDs, and source spans.
3. Run the existing F4 source audit unchanged and the focused authority
   checks. A same-shaped task from a foreign `Program` and swapped parser
   occurrences must fail closed. Preserve the H0012 swapped indexed-target
   refusal and H0013 behavior, H0642 precedence, and H0801. Compare exact
   stdout, stderr, exit, diagnostic and warning order, and stage lists on
   the focused default `hum check` and both `hum run` routes. Keep the
   mixed-capability diagnostic order and the default-app stdout sentinel
   for execution and refusal intact.
4. Match the frozen 23 pilot ledger cases on both source variants and the
   33 accepted WO37 ledger cases. Preserve ordered rows and receipts, the
   swap result and displaced value, bounds refusal, and two-swap
   restoration. The wrong-row and wrong-incoming controls must still
   disagree with the correct oracle.
5. Use the pinned matched native Windows release runs for the unchanged
   two-file prototype. Require identical outputs and exits and a
   repeatable paired wall-time gain on the migrated empty and 48-row cases
   in both run orders. For a fresh measurement, warm both release builds,
   keep the working directory, input paths and arguments fixed, balance
   both orders in each batch, and record host load and raw pairs. Stop when
   the laptop leaves the quiet limits. Keep telemetry from the
   instrumented build separate from release process wall time.

## Current authorization gate

Item A landed in PR #118 at head
`c5ce48393e573b8f8c5f75a91be7bec8688a532d`. Merge commit
`a3f92e38e4f021cdf1de3bbf901ad50653e02735` matches reviewed tree
`8ff432090a448a5afa76e6de08e6d8201823bd01`.

PR Compiler run `47957882816/1` passed on Windows (job `147112490827`)
and Ubuntu (job `147112490904`) for integration
`31d4608c94b99766b513df3791ac6702d1b25df4`. GitHub Actions App `15368`
published the passing `Hum required validation` check `147127743523`.
These results were verified before readiness and again before merge.

Scheduled Main Full run `47832437052/1` passed on both platforms and
met the separate freshness gate before readiness and again before merge.

Automatic post-merge Compiler run `47969489098/1` passed on Windows
(job `147151650369`) and Ubuntu (job `147151650650`) on the merge commit.
Ubuntu's exhaustive canonical-seal evidence passed.

Item A is complete. WO38 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
