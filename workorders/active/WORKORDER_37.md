# Hum Work Order 37 — Bounds-checked owned list replacement

Date: 2026-12-07
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #115.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
Revised scratch draft SHA-256: 6900b3b16386b2a902e002b1bbee696a4bcd65da8c8b2060fa2fb4abbe66ff04.

## Evidence and predecessor

WO36 Item A landed in PR #112 at
`3a25ed867a7adc394cbaf321451ea0fb4f213645`, tree
`b3b3a287a7916cd9c71a9cc2ab60d6474623b586`. Hosted post-merge Full passed on
Windows and Ubuntu. Laptop Full remained blocked under the WO36 amendment.
The WO36 closeout landed in PR #113 at
`19a71a6c62ad5349b57c6af20e5b4b1801c3b3d4`, tree
`670a97739613fb5760ed88230e8fe37a76119e2a`. Post-merge run `47741199991/1`
passed on Windows and Ubuntu, including Work Order boundaries. Keep H0013
and the existing indexed `set` rejection path, including H0642 precedence
and the swapped-occurrence H0012 control.

The reservation ledger currently rebuilds the reservations list with
`list_append` even when a successful confirmation or cancellation changes
one existing row. The saved laptop baseline passed 33 runtime cases, 30
operation checks and 36 total invocations including checks and the mutant.
Its hand-authored expected results and fixture bytes are pinned in the scratch
evidence packet's `evidence-pins.json`, SHA-256
`217c2d5fa02cd2a7703911b12198ca21fde9de0863a067cc099ce648f32a5856`.
The saved replay receipt has SHA-256
`21453a1a1b0c26c91a642cc7075afe1e2d23ddf98acef1bc54c28982de5b9562`.
The baseline still uses the rebuilding implementation. The saved Lean model
and negative control are pinned in the same packet.

## Item A — Checked replacement in the owning task

Proposed body API, using existing call and permission syntax:

```hum
let replaced: Bool = list_replace(change rows, row_index, change incoming)
```

- Resolve `list_replace` as a checked builtin in task bodies. The first
  operand names a direct mutable `List T` binding owned by the executing
  task. Accept a local `change` binding or an owned `consume` parameter.
  The third operand names a distinct, initialized, owned local `change`
  binding of exactly `T`. The increment covers ordinary owned values,
  including the ledger record. Nested places, borrowed or caller-owned
  `change` parameters, escaping aliases, resource elements, and view
  values stay outside the accepted operand forms.
- Use zero-based `UInt`. Accept a contextual nonnegative literal or a
  direct read of a checked `UInt` binding. Require other computations to
  bind their result before the call. Reject a signed `Int` binding and
  negative literals through ordinary checking. Bounds and conversion use
  the checked numeric value, including the largest representable `UInt`
  supported by the interpreter. Compare the index with the length and
  guard any conversion to a host offset against wrapping or truncation.
- Resolve and check the two mutable places from left to right before
  reading either value or taking writable access. Reject moved,
  uninitialized, aliased, or unsupported places, and check the view and
  iteration rules before the bounds result can mask a violation. Read the
  index once. Check the length and selected offset before writing either
  place. Once all guards pass, exchange the selected element with
  `incoming` as one operation.
- In bounds, return `true`. The list now owns the former contents of
  `incoming`, and the task owns the displaced element in `incoming`.
  Preserve length, order, and every unselected slot. The exchange copies
  neither value and discards neither value. A successful exchange with
  equal values still returns `true`.
- At or beyond the length, return ordinary `false`, including every index
  on an empty list. Preserve the entire list and the incoming binding,
  including usability and ownership. The caller can inspect both after
  the call. A type, ownership, or invalid representation error is a
  diagnostic or fail-closed runtime refusal. Reserve `false` for a valid
  but absent index.
- Reject replacement while any view rooted in either operand remains
  live, including a view of a different slot in the same list. Resolve
  the root by binding identity. Within the supported lifetime subset,
  allow replacement after the last use of the view. Reject replacement
  during active iteration over either operand; permit iteration over a
  different owned list. Reject cases where the current analysis cannot
  establish exclusive ownership. Use the existing owning diagnostics
  where their meaning and blame sites apply. Review any new diagnostic
  allocation before implementation.
- Enforce these rules in default `hum check` and before execution on both
  `hum run` entry paths. The runtime must also defend the checked
  invariant before either write. Keep Predicate v2 syntax, checking,
  lowering, and successful `ensures:` execution behavior intact. No
  opt-in validation flag, general mutable borrowing, indexed `set`,
  dynamic indexed reads, or new failure-recovery feature belongs here.

The in/out binding makes ownership visible on both outcomes using the
existing `change` spelling and a `Bool`. The cost is one additional
mutable local, and the caller must branch on the result when absence
matters. A typed failure would require a recovery design and caller-side
preservation evidence because successful postconditions do not run on
that path. Use the exchange form for the first increment.

## Storage, lookup, and snapshots

The runner currently stores a list in `Value::List(Vec<Value>)`. After
binding lookup and permission checks, use one guarded direct slot access
and an in-place exchange. The primitive performs constant work in list
length, with no list clone, list-sized temporary, traversal, resizing,
or per-element copying on either outcome. Scope this claim to the
chosen interpreter path. Count environment and ownership checks
separately.

For the ledger, find the row by ID in the task which owns the list, saving
the zero-based index and preparing the replacement row. End the
reservation traversal before replacing the slot. Keep the list owned
through the request batch. Share the same update path with a seeded
single-request wrapper for baseline compatibility. Keep refusal and repeat
outcomes as they were. Use the existing append path when booking an
absent ID. Avoid rebuilding or handing the complete list out and back on
each successful update.

ID lookup remains linear in the number of reservations unless separately
indexed. Existing `for each` evaluation may take a value snapshot and
scan it. Measure or count that separately from the primitive. Account
separately for any ordinary argument or return copying, summaries,
receipt generation, and existing contract-entry `old(...)` or
contract-evaluation snapshots. The increment claims no end-to-end
constant-time ledger update. It does not add a predicate operation or
change contract snapshot semantics.

## Acceptance before implementation can close

1. Use the pinned 33-case reservation-ledger baseline as the acceptance
   oracle. Replay all commands on a pinned implementation build with
   the scratch application adapted to the owning-task path. Match
   ordered rows, outcomes, receipts, exits, stdout and stderr. Keep all
   30 operation checks, including repeat and refusal preservation.
2. Keep the frozen wrong-unrelated-row control. The seeded confirmation of
   reservation 7 must succeed while the mutant also cancels reservation
   42. The harness must reject the unrelated row change after a clean
   check and exit 0. Carry the same counterexample into a primitive-path
   control that actually touches both slots with valid writes. The oracle
   must reject the extra write.
3. Exercise an empty list at 0, first slot at 0, last slot at
   `length - 1`, equal-to-length and larger indices, and the largest
   supported `UInt`. Cover a single-element list and a larger
   dynamically chosen index. From the caller, observe the Bool and both
   bindings after each call. On `true`, require the exact incoming row in the
   selected slot, the exact displaced row in `incoming`, and unchanged length
   and unrelated rows. On `false`, require the original list and `incoming`
   unchanged and both bindings usable. Use distinct selected and incoming
   rows. Swap twice at the same slot with those same bindings, with no reset
   between calls. Require `true` and the expected intermediate values after
   the first call, then `true` and both original values after the second.
   Include a wrong-incoming control with the correct list and `true` but the
   wrong value in `incoming`. Require the oracle to reject it for that value.
4. Cover a signed variable, a negative literal, a wrong element type,
   a borrowed or immutable target, a moved binding, same-binding
   operands, unsupported nested places, and direct indexed `set`.
   Require source-located rejection or the established invariant
   refusal as appropriate. Preserve the existing H0013/H0642 and
   swapped-occurrence H0012 fixtures. Show a live view of any slot of
   the same list and active iteration both reject before mutation.
   Show permission after last use and after loop exit. Include a
   different-list iteration control. While the caller is iterating `rows`,
   call a helper that owns its own local `rows` and successfully replaces a
   slot in it. Check the helper's Bool and both resulting values and the
   caller's unchanged list. Rename only the helper's local and its uses and
   require identical behavior. Replacing the actual iterated binding still
   rejects. Probe both `hum run` entry modes and default `hum check`.
5. Check the exact checked builtin-to-runner route. Use a scoped
   operation-count or clone-guard test that would detect a temporary
   whole-list clone, along with storage/capacity and unchanged-element
   assertions on a large list. Exercise success and out-of-bounds
   refusal. Log lookup/traversal and contract costs independently.

## Lean and later Truth Harness evidence

`LedgerReplace.replaceAt_contract` proves on mathematical list values
that length is invariant, an in-bounds index receives the new value,
other lookups are identical, and the out-of-bounds result equals the
input list. `replaceAt_empty` proves the empty case. The saved replay
also refutes the two-write mutant, and Lean 4.36.0 rejects the
deliberately false unrelated-slot claim. These are facts about `List.set` with
`Nat` indices. They do not prove Hum’s index conversion, Bool result,
displaced-value ownership, lifetime checks, runtime binding, or costs.

Once the implementation, interpreter binary, route, and fixtures are
pinned, Truth Harness could record or replay the local Lean check and
its load-bearing mutant. A separate pinned Hum replay can compare
input and output traces against the model and the 33 frozen cases.
A stronger proof would need an explicit correspondence between accepted
Hum values/bindings and the Lean model, including checked `UInt` to
`Nat` conversion, the exact write/refusal path, and an extended model
for Bool and exchanged value. Record ownership, alias guards, and the
no-clone claim with their own implementation evidence. Available
Truth Harness tooling grants neither runtime correspondence nor
proof status from a matching finite replay alone.

## Planned implementation files

The separate Item A approval must name the exact landed issuance base.
The proposed repository allowlist is limited to these paths.

| Path | Planned change |
| --- | --- |
| `src/resolve.rs` | Resolve the body builtin and its direct binding operands. |
| `src/full_type_check.rs` | Check the operand types and contextual UInt index. |
| `src/ownership_check.rs` | Check ownership, views, and iteration by binding identity. |
| `src/main.rs` | Enforce the checked admission in ordinary check and both run paths. |
| `src/run.rs` | Guard and perform the slot exchange, with focused runtime tests. |
| `tests/cli_decision0030.rs` | Cover default check and run admission and the existing indexed-set controls. |
| `docs/LANGUAGE_REFERENCE.md` | Document the verified body API and supported ownership forms. |

Keep ledger adaptation and replay in scratch. Review any required new
diagnostic allocation or change outside this allowlist before proceeding.
Reuse the 33-case evidence as the baseline and run the scoped acceptance
on the implementation candidate. Follow the standing compiler and runtime
validation gates for Item A. The saved Lean evidence is sufficient for
this record-only rotation.

## Current authorization gate

Item A shipped in PR #115 at head
`00245c312e21860191d4d85fbd78b1d3d164d5d9`.
Merge commit `07e0d504c16b67f9a8fdbd6ed99bb899be700c8d` matches reviewed tree
`d82b5269f4d02ae068e5d6ca8cddb4e89cfe797c`.

PR Full `47877361218/1` passed on Windows (main job `146832697285`)
and Ubuntu (main job `146832697193`) for integration
`56d9181994eb5168f2bea666400eaae9d0a6f29b`. Both compiler corpus jobs and the
Windows mutation job passed. GitHub Actions App `15368` published the
passing `Hum required validation` check `146856060167`.

Post-merge CI `47894354734/1` passed Full on the merge commit on Windows
(job `146892793105`) and Ubuntu (job `146892793748`). Ubuntu's exhaustive
canonical-seal evidence passed.

Item A is complete. WO37 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
