# Hum Work Order 40 — Native exact-Text row index

Date: 2026-12-10
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #126.
Owner: BDFL (Ocean).

## Evidence and predecessor

WO39 Item A is complete. Its closeout landed in Hum PR #123 at
`86a56c404f33c1cc723142419caec07ac94815e4`, tree
`fb9a77b1c7ea3807068674256a194d913becde38`.
Closeout post-merge CI `48252542496/1` passed on Windows (`148126240118`) and Ubuntu (`148126240430`).

Accepted unissued draft SHA-256 `2e940e6bfb87c3673739827bb6d12d2144899bf8be15f7901a7efcbec579d754`.
Approved diagnostic allocation and file-scope packet SHA-256 `15beb5121dd1f7fb0df853394f308e67b49de454f81835a962b57f3b256990ec`.

Keep the original scan-based rollout planner as the default. The four-bucket scratch router’s paired median saved 2.80 s at 1,000 targets and added 3.60 s at four. This motivates a separate native-index trial with its own acceptance and timing evidence.

| Saved evidence in the rollout scratch packet | SHA-256 |
| --- | --- |
| Frozen rollout manifest `frozen/freeze.json` | `f43ef9495413947ded886cad5c1bd5f75069eae9e9acccb04edff9a7b4c40c9a` |
| Original planner `config_rollout.hum` | `0f7e6bb81315b617a52691ea6708faa796e6ff6589c1d1bc82b24d668a464a40` |
| Original 19-case `replay-PoHWfN/receipt.json` | `7b428e4b809a1f3bd03b27f5a8e0ebb3cb424409c44d59e257450122d313a8bc` |
| Scratch replay and stale-plan control `replay-p6OjLs/receipt.json` | `b8931012c7aa1df4125cc2b7a358eeafae6cf725729a90710f4ea32b1d1714a8` |
| Laptop paired timing `paired-sfhHBI/receipt.json` | `82a0a2f08eed2d71e7de23fca313d1c47d06a94946190ef246dbc938fce00a5c` |

## Item A — Owned row-position index

Proposed signatures use existing call and permission forms. `TextRowIndex` is an opaque, monomorphic local value.

```hum
change by_id: TextRowIndex = text_row_index_new()
let inserted: Bool = text_row_index_insert(change by_id, id, row_position)
change position: UInt = 0
let found: Bool = text_row_index_lookup(borrow by_id, requested_id, change position)
```

- The constructor creates an empty index owned by the declaring task. Admit it as the complete initializer of a direct local `change` binding in a task body, with an explicit `TextRowIndex` annotation or the same exact inferred type. Only the insert and lookup calls may access that binding. The lookup borrows it for the call. Check authenticated occurrences of the type, value, and builtin names, including outside valid calls. Reject use in task signatures, user-task arguments, stores and aggregates, predicates, returns, copy, rebind, aliases, first-class function values, or non-task execution contexts. These refusals also apply to a task with no valid insert or lookup.
- Insert accepts an exact `Text` key and a zero-based `UInt` position. `true` means inserted. `false` means the key already exists and its original position and all other entries remain intact, including on a duplicate submitted with a different position. The caller retains its key and scalar. The index owns the stored key only on insertion.
- Lookup returns `true` and writes the stored position to the initialized direct local `change UInt` output binding on a hit. `false` means missing and leaves that binding and the index unchanged. Position zero is an ordinary successful value. Consumers must branch on the return value and use the output only on a hit. These results use ordinary `Bool`; they add no typed failure or diagnostic to successful operations, duplicate insertion, or a miss.
- Compare the complete UTF-8 Text value with existing exact equality. Preserve case, whitespace, and distinct Unicode representations. The index accepts empty `Text` as a key. The rollout decoder keeps its existing nonempty-ID rule. The index stores the checked `UInt` without narrowing. A position describes a row only to the caller, which establishes ordering and bounds.
- Resolve the builtins and operands by checked occurrence and binding identity. Accept direct checked `Text` and `UInt` bindings or literals for the read operands. Check arity, types, permissions, and binding availability before any write. Reject invalid, moved, aliased, or unavailable operands through their owning diagnostics. Retain runtime guards on the checked representation.
- Use native storage such as a standard-library hash table that resolves collisions with full Text equality. Access it through the admitted binding rather than a general value read that clones the table. Neither insert nor lookup may sweep or clone the whole index or row list. A successful insertion may copy its key and allocate entries. Growth can rehash. Keep the opaque index out of the existing contract snapshot copies and preserve snapshot behavior for ordinary values. Record allocation, traversal, and snapshot work separately. No complexity or elapsed-time claim earns acceptance without evidence.

This slice covers construction, insertion, and lookup in ordinary interpreter task bodies. Generic maps, iteration over the index, deletion, overwrite, predicate changes, new syntax, backends, and new dependencies are outside the proposed scope. Keep H0013 and existing dynamic indexed reads unchanged.

### Shared admission and diagnostic boundaries

- Use one occurrence-keyed admission result for index-specific typing and ownership. Join the resolved callee, owning task and validated call occurrence, checked operand types, and resolved local definitions. Source line and operand spelling alone cannot admit a call. Keep separate authority for separate calls on the same source line if the grammar accepts them. Within these checks, resolve the call first, check arity and types, then enforce owning-local and mutable-output rules. A missing checked fact for a recognized index use must refuse. Preserve the existing earlier diagnostics and their source spans, including genuine sealed-occurrence failures.
- Default `hum check` uses these facts after its existing stage gates. Default-app `hum run` carries the index type facts from its existing full-type preflight into runtime admission without a second full-type pass for the same body inputs. Explicit-entry `hum run` uses the same body checks for the selected task and its reachable bodies, including reachable helpers. It keeps the existing behavior for unrelated unreachable bodies. Declaration collisions remain source-check errors for the file. Collect feature facts separately from projecting feature refusals so that both run paths retain their existing higher-priority path, capability, type, typed-failure, callable, predicate, and ownership diagnostics. Emit the applicable index refusal before execution. Runtime dispatch consumes the admitted occurrence and bindings and guards the runtime representations before mutation.
- Reuse H0640 (cause 188) for wrong arity and empty slots, H0641 (191) for exact argument type mismatch, H0642 (192) for a known negative `UInt` literal, and H0801 (110) when the existing move/use producer establishes the finding. Preserve the other existing owners and their precedence. The new codes apply only to authenticated index-specific source or admission cases.

### Approved diagnostic allocations

| Code and Rust symbol | Title | Family and semantic owner / owning stage | Internal key / public ordinal |
| --- | --- | --- | --- |
| `H0647` `RESERVED_TEXT_ROW_INDEX_NAME` | `reserved TextRowIndex name redeclared` | `FRONT_END_SEMANTICS`, `front_end_semantics` / `check` | `104` / `104` |
| `H0810` `TEXT_ROW_INDEX_ADMISSION_REFUSED` | `TextRowIndex use is not admitted` | `OWNERSHIP_BORROWING`, `ownership_borrowing` / `ownership_check` | `105` / `105` |

Both codes are Active with default severity Error. Existing code keys, ordinals, causes and public stage lists retain their meaning and order.

| Cause key | Code and registered reason | Origin / route | Coverage |
| --- | --- | --- | --- |
| `196` | `H0647` `reserved_text_row_index_name_redeclared_v0` | `intent_source_node` / `intent_check_route` | A user type named `TextRowIndex` or user task with one of the three reserved builtin names. Blame the parsed declaration and name the rename repair. |
| `197` | `H0810` `text_row_index_opaque_use_not_supported_v0` | `ownership_relationship` / `ownership_place_route` | Authenticated use of the opaque type, value or builtin outside the accepted source context, including a disallowed declaration or a body with no valid index operation. |
| `198` | `H0810` `text_row_index_operand_form_not_admitted_v0` | `ownership_relationship` / `ownership_place_route` | An operand with correct type but a forbidden permission, non-direct or nonlocal shape, or a binding outside the initialized and mutable ownership rules. |
| `199` | `H0810` `text_row_index_operand_alias_conflict_v0` | `ownership_relationship` / `ownership_place_route` | A resolved alias or live overlapping path defeats the required ownership or output exclusivity. Include the conflict site when available. |
| `200` | `H0810` `text_row_index_admission_facts_unavailable_v0` | `ownership_relationship` / `ownership_place_route` | Required checked evidence cannot establish the identified index use after earlier stages clear. Refuse at the authenticated index use before execution or mutation. A genuine corrupt seal retains H0012. |

Cause metadata uses the allocation’s owner and stage. Keep source declaration collisions global. Scope the added runtime body admission to the applicable checked bodies of each run path. Missing facts fail closed at recognized index uses. Unrelated programs retain their diagnostics, stage lists, output and exits, and an unrelated unreachable body retains its existing explicit-entry treatment. Use the existing runtime trap before mutation for a forged post-admission carrier. Neither a duplicate insert nor a lookup miss is an error.

## Scratch consumer and refusal order

Create a separate rollout planner against the same input wire and caller. Keep ordered target and edit lists. Use separate indexes for target IDs and edit IDs, and track the next append position with `UInt` counters. Advance each counter only after its row is accepted and appended. This avoids a per-row list-length read through the current interpreter's value-copy path. Start planning only after the entire request has passed decoding and validation.

1. Validate every row in wire order before attempting insertion. A malformed row wins over a duplicate key in that row. A duplicate target stays `RolloutError.duplicate_target`, and a duplicate edit stays `RolloutError.duplicate_edit`, including an identical repeated edit. Keep target-after-edit and all earlier read and shape failures in their original order.
2. Traverse the edit list in input order. Use the target index only to obtain a position in the original target list. Use the existing checked `list_replace` to take the selected row into an owned local. On a successful take, read its fields and restore the row before checking its ID or making the planning decision. Require both swaps to succeed and the selected ID to match the requested ID. Scratch-only invariant controls inject an invalid position, mismatched ID, or failed restore and require zero proposal bytes and zero caller applies. This flow needs no new indexed read or assignment feature.
3. On a lookup miss, use `RolloutError.unknown_target`. On a hit, keep the no-op rule before the stale-expected rule. Otherwise report `RolloutError.stale_expected` at the same point in edit order, or append an effective change with the exact original retry Text. Continue to buffer the entire plan before output. Keep the same proposal framing, output and read authority, typed cause chains, exits, and caller checks.

## Acceptance for a later implementation

1. Exercise the same pure task through default `hum check`, default-app `hum run`, and `hum run --entry` targeting that task. The checker reports zero errors for the positive fixture. Both runs observe the Boolean results and the output binding through the task result or executable assertions in this sequence.
   - Insert `Edge` at row `0` and require `true`. Insert `Edge` again at row `7` and require `false`. Look up `Edge` with the output initialized to `41`, require `true`, and observe `0` in the output.
   - Look up an absent key with the output initialized to nonzero `41`. Require `false` and observe `41` unchanged. Look up `Edge` again and observe `0`.
   - Insert `edge` at row `3` and require `true`. Look up `Edge` and `edge` separately and require `true` with outputs `0` and `3`, respectively.
   - Check index isolation across two constructors and separate task invocations, unrelated entries, exact whitespace, composed and decomposed Unicode, empty keys, and the pinned interpreter's largest supported `UInt`, `9223372036854775807`. Exercise a normal task contract and verify that its ordinary values remain visible and that the opaque index is never copied into the contract snapshot. At the runtime guard, test a negative carrier under a checked `UInt` binding and a mismatched operand representation. Both must refuse with no table or output write.
   - Across all three commands, check wrong arity, non-Text keys, signed `Int` or a negative literal in the row position, wrong or immutable output binding, borrowed or moved operands, prohibited opaque-type uses and reserved-name collisions, and same-spelled bindings in different task scopes. Include empty argument slots in `text_row_index_new(,)` and a call with three valid operands plus an empty slot. Use the authenticated call span for the empty-slot check. Exercise invalid uses with no insert or lookup present. For equivalent invalid index calls, compare the first applicable index diagnostic and source site across the three paths. Put a body-level index argument or ownership error in a helper, then test it both reachable and unrelated under explicit entry. Repeat the unrelated case with a valid `list_replace` in the selected task. Combine index misuse with earlier type and ownership blockers and verify each command preserves its prior first error. Keep existing stage, diagnostic, and authentic and swapped-occurrence seal controls passing.
   - Force the authenticated index admission evidence to be unavailable after earlier stages clear. Require one source-located H0810 with cause 200 in default `hum check` and pre-execution refusal on both runtime entry paths. Use a companion without an index use to compare the original diagnostics, stage lists, output and exits. Keep genuine corrupt-seal refusals and the unrelated unreachable explicit-entry control.
   - Exercise human diagnostics and structured `json-failure-evidence` runtime capture. In a separate default-app fixture, grant stdout and place a stdout sentinel before the invalid call. Confirm it emits on the valid companion. Under explicit entry, call a pure helper with a data-dependent `needs:` before the invalid call. Supply input that makes the `needs:` fail and confirm H0702 on the valid companion. Require the intended index diagnostic before body execution, no sentinel output or H0702, zero captured program bytes, and no program effects on the respective invalid paths. Explicit entry retains its existing pure-probe authority boundary.
2. Replay all 19 frozen cases against the clean native release build and indexed scratch planner. Require exact proposal bytes, order, exits, typed refusal identities and cause chains, and whole resulting fleet. The frozen 1,000-target request must still emit exactly 750 effective changes in the same edit order, with the same bytes and unchanged unrelated rows, retry fields, IDs, and regions. Verify Text `03` on the small case and the zero-change large retry. Keep the wrong-row, early-output, and truncated-frame controls. Check distinct keys that differ in case or Unicode representation. Pair a malformed duplicate row with its valid duplicate companion, a late validation failure with an otherwise earlier planning failure, and an unknown-target edit with a stale-expected edit in both edit orders. The frozen contract and baseline replay are identified in the evidence pins above.
3. Keep the caller stale-plan control. Obtain a complete successful proposal for `edge-b` and `edge-c`. Before apply, change only `edge-c`'s retry from `03` to `31`. Require zero caller apply writes, unchanged levels on both rows, and byte-for-byte preservation of the intervening fleet and its write timestamp. Verify that no replacement is staged. The saved scratch replay receipt is identified in the evidence pins above.
4. Run the standing local validation on the exact reviewed candidate, including the compiler-front source audit. Reuse the validated ownership body and resolution facts where needed. A second analysis over the same body inputs, validation tooling changes, and any broadened diagnostic allocation require separate review. Include the normal repository gates for the eventual candidate and its exact integration, including fresh Main Full and hosted validations as applicable at that base.

### Performance gate proposed for review

Build the accepted base and exact candidate with identical native Windows release settings. On the same quiet laptop and power profile, use the same working directory, frozen input paths, grants, and output/exit checks. Compare the baseline build and original planner with the candidate build and indexed scratch planner at both sizes. Compare the original planner on both builds at four targets to detect a regression in the default path. Warm each configuration. For each comparison and input size collect two batches of six retained end-to-end pairs, alternating which configuration runs first within each batch. Each batch needs three pairs per order. Declare the host load rule before timing, suspend sampling while the host is busy, and retain noisy discarded pairs with their load and reason. Replace a discarded pair in the same order. A failed correctness check stops the benchmark. Keep startup/admission estimates and instrumented counts separate from uninstrumented end-to-end measurements.

Compute each paired delta as `(candidate time − baseline time) / baseline time`. Proposed acceptance is a median of **at most +5%** at four targets for both the indexed and default-planner comparisons, and **at most −5%** at 1,000 targets for the indexed comparison. Require each threshold in both run orders in each batch. An incomplete or missed gate leaves the original planner as the default and earns no rollout performance acceptance. The scratch router's earlier timings are motivation only.

## Model reference

Truth Harness's Lean `Rollout.snapshot_frame`, `row_at_index`, and `untouched_at_index` cover a successful pure plan applied to its original typed snapshot. They preserve fleet length, row order, ID, retry text, region, and unrelated rows. `checker_frame` connects that result to acceptance of a complete proposal. In the saved wrong-row control, the Lean complete-plan checker rejects the extra change, and the replay's whole-fleet oracle catches it after the caller applies it to the disposable state. Both before and retry values in that extra change match. Use the model to state the intended frame invariant. The pinned proof and archived replay cover the model and original fixture only. Runtime index soundness, checked binding identity, stale-plan refusal, file authority, and timing require their own candidate evidence. Model SHA-256 `bb4a6a941679755600fa32ffe0b453ddf7937c3539c54547b2602b38d4b9d753`. The Model reference identifies existing evidence. Truth Harness work stays parked until an implementation is pinned.

## Exact future Item A file allowlist

| Repository path | Existing anchor and proposed work |
| --- | --- |
| `src/type_env.rs` | Add `TextRowIndex` to `RESERVED_TYPE_ROOTS` for type-reference classification. The list currently classifies references and does not reject redeclarations. |
| `src/check.rs` | `check_item` and `check_task` already inspect declarations, and `check_task` rejects reserved builtin task names. Add explicit index name and type declaration checks using the separately reviewed diagnostic mapping. |
| `src/resolve.rs` | The builtin `callee_ref` registry and the `list_replace_resolved_definition` path show where to attach builtin and local-definition identity. Retain the canonical index call and operand identities. |
| `src/full_type_check.rs` | The builtin signatures and `check_stage_outcome` establish types and carry builtin-specific facts. Add exact index operand and result types and return occurrence-keyed facts from the existing report. |
| `src/ownership_check.rs` | `list_replace_admission` demonstrates checked binding and body reuse. Add the opaque-use and owned-local, transient-borrow, writable-output checks over existing validated bodies and resolution facts. |
| `src/main.rs` | `check` consumes full-type output and separately gates ownership. `execute_run_command` already performs default-app full-type preflight. Project the shared index result for `check` and carry preflight facts into default-app dispatch. |
| `src/run.rs` | `run_program_with_admission` and `Interpreter::run` are the common runtime entry and selected-task preflight boundaries, respectively. Admit explicit-entry sites, reuse default-app facts, and implement index storage, guards and execution with runtime unit coverage. |
| `tests/cli_text_row_index.rs` | Add Cargo-discovered CLI coverage with `CARGO_BIN_EXE_hum`, following the existing `tests/cli_decision0030.rs` entry-path tests. |
| `docs/LANGUAGE_REFERENCE.md` | Document the restricted API alongside the existing `text_split` and `list_replace` interpreter contracts. |
| `src/diagnostic_catalog.rs` | Add only the approved two codes and five causes, their catalog details, ordinal mappings and tests. Pin 103 active and 3 retired codes, 106 total codes, 200 causes and 41 H08 causes. Keep 74 default emitter causes and 9 precedence relations. |
| `docs/DIAGNOSTICS.md` | Add the two checked human catalog rows. |
| `src/diagnostics.rs` | Update only the three catalog export test pins from 104 to 106. The production exporters already use the registry. |
| `tools/check_all.ps1` | Update only the total, code, and uniqueness assertions and their failure text from 104 to 106 in `Invoke-HumCompilerFrontChecks`. Preserve the source audit and validation routing. |
| `tools/test_ci_policy.ps1` | Update only the `Invoke-HumCompilerFrontChecks` digest in `$CompilerBodies` from `054ce4823b47995185d0e76fec869088c3b1e40cb231e25b164f24e022e25647` to `ecbf1bc3a9143b7ecc3cf71a6d1f9a297fe5bd55cc2a214790fac861f10259b9`. This covers the count-only body delta above. |

The indexed planner, extended replay, timing harness, and receipts belong in a new scratch directory. The frozen planner and replay, compiler audit, workflow policy, parser, Predicate v2, typed-failure machinery, manifests, and Work Order records stay outside Item A. Recheck the exact fourteen paths and allocations on the implementation base. If a required path, diagnostic, or unsupported syntax exceeds this scope, stop with the exact missing scope for review.

## Item A draft publication and Full validation

Laptop Full is **BLOCKED**. The isolated Full run on independently reviewed
Item A tree `ad670069769fa01b20e7a27fd1803d2ac21152ec` at base
`11a55b2ff624f4827be1bb0341d28e96fb83b1eb` exited 1 with no
`All Hum preflight checks passed.` footer. The
`cli::public_focused_evidence_resolves_authenticated_pwsh7` test reached the
system Windows PowerShell 5.1 child. The existing `Restricted` policy blocked
`tools/test_fast_evidence_capture.ps1` with `PSSecurityException`
(`UnauthorizedAccess`). Keep this run recorded as blocked.

| Original laptop evidence in `wo40-perf/` | SHA-256 |
| --- | --- |
| `local-full-repaired.json` | `7bd73092d985998c2106fa596197b62d5f1bacca98de882de2b1b17dc672c8d8` |
| `local-full-repaired.log` | `302e9ffd85638e16ff687cda30a348066c9341f84f0a78e7b0c77ee8d831c8ab` |

1. After this amendment lands and its post-merge validation passes, verify
   the landed commit and tree. Reapply the reviewed fourteen-file Item A
   patch on that commit in scratch. Require the same paths and byte-identical
   base-relative diff with SHA-256
   `bb79d84e89ecc4ca4826662bffac6533a6f045788890250d65266c7f65d352bf`.
   Re-pin the base, candidate tree, and diff SHA-256 and independently review
   those exact pins before requesting publication approval. Stop on drift.
2. With separate owner approval for that exact re-pinned candidate, Item A
   may be pushed and opened as a draft PR before a local Full pass. This covers
   only WO40 Item A and this documented laptop blocker. Every other standing
   pre-push check and Item A acceptance gate remains required, including both
   performance thresholds and the original planner as the default. Keep
   execution policy and test selection intact. This amendment grants no
   standing exception or authorization to apply `hum-full-validation`.
3. Use the automatic `pull_request` route in `.github/workflows/validation.yml`.
   The accepted-base policy selects Full because this Item A patch changes
   `tools/check_all.ps1`. The workflow calls `ci.yml` with the Windows and
   Ubuntu Full splits and requires their companion jobs. Before push, readiness,
   and merge, verify that the newest eligible Main Full passed on both platforms
   and meets the standing 30-hour freshness rule.
4. Before readiness and again before merge, require passing hosted Full on
   Windows and Ubuntu and `Hum required validation` from GitHub App `15368`.
   Verify the reviewed base and head, exact tested integration SHA and tree,
   workflow identity, and run and attempt. Require success for the actual
   platform jobs, including Windows main, corpus and mutations and Ubuntu main
   and corpus.
5. Retain these actual output lines from the `Run Hum preflight` step log
   of the same Windows Full main job on that integration:

   - `phase_progress: wo25-unit-c-equivalence-powershell completed`
   - `test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok`
   - `Windows Full part completed: main`

   Use the phase observer output and the executed test and footer output
   relayed by that step. Exclude echoed validator script text. The split main
   footer is the completion marker for this job. Keep the PR draft while a
   gate is pending. Stop on drift, failure, or missing or ambiguous evidence.
   Merge only with owner
   approval through normal branch protection using the exact reviewed head.

## Current authorization gate

Item A shipped in Hum PR #126 at reviewed head
`4d93546e738fb31a1b199e3ed09a51bdebd4dacc` on base `50f56b5fefc0a97dd7ba1819fb54568a01f9fd33`.
Merge commit `a6fd5aefc28a36bb965dbc356d5d710f19ab1f6c` matches the reviewed tree
`610b4bbb663dff844600e95fcf99588114529718`. The reviewed fourteen-file diff has SHA-256
`3c3f2bd0400c753d0ae648fe3ad07527525757db73f83f3ec9df7f22ed6fbab7`.

PR Full `48732409637/1` passed on the exact tested integration
`b32fae198a9ff02eeb1b9cbf1da24186efb973ae` and that tree. Windows main
(job `149804767654`) and Ubuntu main (job `149804767399`) passed.
The unchanged Session AQ audit passed in the Windows compiler corpus
(job `149804767149`) and Ubuntu compiler corpus (job `149804767104`).
The Windows mutation job `149804767121` passed. GitHub App `15368`
published the passing `Hum required validation` check `149819735768`.

The same Windows Full main job emitted all three lines during `Run Hum preflight`.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The saved timestamped lines have SHA-256
`6eee5ed7ec1f65162029bb7551060603a88faa005cd5171e589b7cf8b890dfaa`.

Post-merge Full `48741473626/1` passed on the merge commit on
Windows (job `149834516945`) and Ubuntu (job `149834517486`).
Laptop Full remained **BLOCKED** under PR #125.

The exact repaired native Windows release executable has SHA-256
`31e85e6975839c2375be3ed6cdc7cef04f54a2b65cb6effa8af41ec0c8e9e1de`. The verified paired laptop
timing receipt `benchmark-verified.json` has SHA-256
`f4ea6dd98e208aa695550c4b3104792dea2db23ffdbfa64396d757f8e02b7c33`.
All twelve gates passed across both batches and run orders. All 78 invocations
passed the output and exit checks, with 36 measured pairs and zero discards.
The table gives median paired changes in elapsed time.

| Comparison | Batch 1 baseline first | Batch 1 repair first | Batch 2 baseline first | Batch 2 repair first |
| --- | ---: | ---: | ---: | ---: |
| Indexed planner, four targets | -25.35% | -18.13% | -22.00% | -20.84% |
| Indexed planner, 1,000 targets | -60.94% | -60.47% | -63.89% | -64.43% |
| Original scan planner on both builds, four targets | -38.21% | -35.14% | -37.49% | -36.22% |

The original scan planner remains the default.

Item A is complete. WO40 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
