# Hum Work Order 32 — opt-in JSON failure evidence for `hum run`

Date: 2026-11-29
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #97.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
Independent pre-issuance review: ACCEPT by a fresh architect-reviewer for
scratch r2, draft SHA-256 `e88840619d11d36c96ecc02829177a4ba473f247305947e2d6c5962811c5165f`.

## Ground truth and locks

- Planning base `276e816ba5e32e1eaa87fe21399f4daf3ef6db01`.
- Predecessor WO31 has active blob `3e234828f7de4f3e7b79b3c6aa522ce5a215e78f`. Its sole issued Item A shipped in PR #83. Item B and every other proposed WO31 item remain unissued and outside WO32 authority.
- The approved contract and reviewed implementation are bound to tree `6955a5aec2449256b6f3afb4871242bab53ca5dd` and cumulative patch SHA-256 `88ded8cc00ea6a930893d0cc9baf8059559501b33bf2b1a3e92695f9804d59da`. Pin the eventual publication tree separately.
- Preserve the causal typed-failure rules in Decision 0016, the app authority boundary in Decision 0017, and the file-read locality rules in Decision 0029.

## Objective

Make the approved `hum run --format json-failure-evidence` contract available to callers that need the typed failure chain and the exact recorded file-refusal event from a single invocation.

## Item A — sole implementation increment

Status: completed. Item A is a WO32-local implementation increment. No global session letter is assigned. Session AR remains reserved.

Adopt only the reviewed changes in `README.md`, `docs/LANGUAGE_REFERENCE.md`, `src/ast.rs`, `src/main.rs`, `src/run.rs`, and `tests/cli_wo29_trust_locality.rs`. The run-only opt-in, help, invalid run-format guidance, and public documentation must agree. The existing Session AA usage assertion must still pass.

Keep grant and locality rules, opened-file identity checks, read and byte-limit semantics, the existing authority event schema, exit mapping, diagnostics outside run-format guidance, and other commands out of scope. Defer recovery syntax, broader failure projection, default JSON expansion, CI policy changes, and unrelated Work Order items.

Item A completed in PR #97, merged as
`4a0e70b9a740892812d8469da58bbe0c6ff86d19` with reviewed and tested tree
`7e7d2c81ca3e3cc33d93616c6b56c64d36d983f7`. PR Full 46368322404/1
passed on Windows and Ubuntu for integration `bee9edde1e42365c6716101e69e7a5da1c6e393c`.
Hum required validation
passed from GitHub Actions App 15368. Automatic main CI 46543543734/1
passed on Windows and Ubuntu on the merged commit.

### Acceptance

1. Plain `--format json` and human execution match pinned main byte for byte on stdout and stderr, with the same native exits, on the retained repeated-read, exact-limit, over-limit, 51-row, wrong-grant, and pure-app cases. Opt-in preserves the legacy envelope fields and events. The run help line and invalid run-format guidance are the approved discoverability changes.
2. When present, `failure` contains an ordered chain of typed identities from outer error to root cause. Each path-free origin contains only `source_index`, `line`, and `column`. Resolve the index against the invocation's source inputs. A single-source run uses index `0`. Relative and absolute spellings produce the same reference. The source-index controls distinguish identical coordinates in separate files and reject missing or ambiguous bindings. Keep file paths, free-form wrap details, path lookup tables, and duplicate limit metadata out of `failure`.
3. One invocation reads the pinned 4,096-byte UTF-8 fixture twice at the same site, with one matching exact-file grant and attestation. Exercise sequence `2` succeeds at limit 4096 and returns 4,096 bytes. Both exercises share the bound file identity and call span. The recorder supplies refusal sequence `4` to the typed `FileReadError.too_large` cause and wrapping preserves it. Resolve that number in this envelope's `authority_events`. The linked exercise reports limit 4095, an adapter call, and zero returned bytes. The invocation exits `1` with `program_output_bytes: []`.
4. The opt-in success and H0907 preflight controls omit `failure`. An absent `failure` means no interpreted-app failure chain was projected. An omitted `event_sequence` means that chain element has no associated file-refusal event. Pure-app and 51-row failures carry no stale link. The wrong-grant cause links to its pre-adapter refusal. Readers determine success from `outcome` and `exit_code`. The retained test covers one success and one refusal. Recovery remains outside the current typed-failure forms.
5. Retain production CLI tests for run-only discoverability, the exact plain-JSON failure envelope, opt-in success and preflight omission, and the exact same-site refusal link. Apply the pinned local gates to the eventual candidate as required, including formatting, all-target checking, Clippy with warnings denied, the Hum binary and WO29 CLI suites, default CI policy, text hygiene, public readiness, and the affected Session AA help assertion. Reuse saved evidence only after checking its inputs and provenance.

Stop with the exact implementation candidate uncommitted for independent review.

## Decision and evidence gates

Ocean approved this public CLI contract on the exact reviewed tree above. The independent reconstruction and gate review accepted that tree. The six-case raw parity comparison ran on earlier tree `8bc0cc1a83121fd453b315fdc3426b058f6ad590`. The final repeated-read replay, 689 Hum tests, 16 WO29 CLI tests, and CI-policy exit 0 with the full 880-assertion footer are pinned to the approved tree above. The scratch evidence map assigns each acceptance criterion its source and saved proof and preserves the recorded tree pins. Obtain fresh evidence for exact-tree gates and for the eventual hosted integration.

## Current authorization gate

Ocean authorized preparation of this issuance-only rotation on 2026-11-29
after independent pre-issuance acceptance. Item A required a separate go
signal after the issuance landed. Stop if the base, predecessor, approved
patch, or evidence drifts. Commit, publication, hosted dispatch, merge,
and implementation each remain outside issuance-preparation authority.

Item A is complete. WO32 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
