# Hum Language Reference

Date: 2026-07-08
Version: 0.0.1 pre-alpha
Status: reference spine, not a stable standard

## Purpose

This is the traditional language reference spine for Hum.

It exists so the project does not become only a pile of research notes, doctrine
docs, examples, and implementation details. This document answers the ordinary
language questions first:

- What can a `.hum` file contain?
- What are the top-level forms?
- What do sections mean?
- What does Milestone 0 parse and check today?
- Which deeper document owns each unfinished area?

If this document conflicts with [ARCHITECTURE.md](ARCHITECTURE.md), the
architecture is the design bug detector and the conflict must be resolved.

## Normative Levels

Hum uses explicit stability language:

- `current`: implemented or recognized by the Rust bootstrap today
- `reference`: intended language rule, but not fully implemented yet
- `alpha`: intended for the `offline-tool@0.1` public alpha subset
- `future`: design direction, not a compatibility promise
- `rejected`: should not enter Hum without a new accepted design decision

Milestone 0 is local, offline-first, parser/checker/graph only. Milestone 1 has
begun a narrow local `hum run` interpreter for the explicitly documented core
subset; it does not execute generated code, build scripts, packages, plugins, or
foreign code.

The current native exception is one canonical program layout:
`hum run --native --allow stdout.write programs/integer_sign.hum --args <Int>`.
The path requires one matching module and final app, the first direct-child
entry task, exact signed three-way semantics, one `Int` argument, and explicit
output consent. `H0634` reports native-layout failures; no rejected case falls
back to the interpreter.

## Reading Map

- [ARCHITECTURE.md](ARCHITECTURE.md): ground-truth map
- [PAVED_ROAD_DOCTRINE.md](PAVED_ROAD_DOCTRINE.md): default-path doctrine
- [LANGUAGE_CONSTITUTION.md](LANGUAGE_CONSTITUTION.md): rules Hum must not violate
- [MILESTONE_0_GRAMMAR.md](MILESTONE_0_GRAMMAR.md): current Rust bootstrap parser grammar contract
- [FORMAL_CORE.md](FORMAL_CORE.md): precise executable core direction
- [HUM_CORE_CONTRACT_SCHEMA.md](HUM_CORE_CONTRACT_SCHEMA.md): machine-readable Core Hum contract
- [HUM_CORE_PREVIEW_SCHEMA.md](HUM_CORE_PREVIEW_SCHEMA.md): non-executing Core Hum candidate preview
- [HUM_RESOLVE_SCHEMA.md](HUM_RESOLVE_SCHEMA.md): checked scope, definition, reference, and mutable-place report
- [LANGUAGE_SUBSET_0_1.md](LANGUAGE_SUBSET_0_1.md): pinned alpha subset
- [SEMANTIC_GRAPH_SCHEMA.md](SEMANTIC_GRAPH_SCHEMA.md): graph JSON emitted today
- [DIAGNOSTICS.md](DIAGNOSTICS.md): stable diagnostic code contract
- [FORMATTER.md](FORMATTER.md): canonical formatting direction
- [COMPILE_TIME_STRATEGY.md](COMPILE_TIME_STRATEGY.md): check/build/comptime discipline
- [INTEROP_AND_PORTABILITY.md](INTEROP_AND_PORTABILITY.md): foreign, platform, and adoption boundaries
- [PORTABILITY_BOUNDARY_MODEL.md](PORTABILITY_BOUNDARY_MODEL.md): target facts, platform adapters, capability absence, and artifact portability evidence
- [PERFORMANCE_CONTRACTS.md](PERFORMANCE_CONTRACTS.md): benchmark and optimization claim discipline
- [MATH_OBLIGATIONS_SCHEMA.md](MATH_OBLIGATIONS_SCHEMA.md): external-validator obligation export surface
- [RESOURCE_REPORT_SCHEMA.md](RESOURCE_REPORT_SCHEMA.md): resource and optimization claim report surface
- [HUM_RESOURCE_CHECK_SCHEMA.md](HUM_RESOURCE_CHECK_SCHEMA.md): declared allocation/resource intent gate
- [HUM_PROFILE_CHECK_SCHEMA.md](HUM_PROFILE_CHECK_SCHEMA.md): runtime profile policy declaration gate
- [STATE_MODEL.md](STATE_MODEL.md): state, mutation, ownership, borrowing, and linear resource doctrine
- [HUM_STATE_MODEL_SCHEMA.md](HUM_STATE_MODEL_SCHEMA.md): machine-readable state model contract

## Checked Reference Fixture

[../examples/reference_surface.hum](../examples/reference_surface.hum) is the
canonical Milestone 0 reference fixture. It is intentionally small and should
stay parseable by the Rust bootstrap CLI.

Use it when changing this reference, the grammar contract, syntax highlighting,
or graph facts. If prose says a current construct exists, the fixture should
show the ordinary spelling unless a smaller focused example owns that case.

A healthy reference fixture passes `hum check` without diagnostics, produces no
unlinked test obligations from `hum test-skeletons`, and has no unlinked
security or trust evidence obligations in `hum graph`.

## Source Files

A Hum source file uses the `.hum` extension.

Current source files are UTF-8 text without BOM. Public docs and tools should
use repo-relative paths and portable examples unless documenting a platform
boundary.

A file may start with a module declaration:

```hum
module examples.task_list
```

Milestone 0 treats the module path as source metadata. Future module and
visibility rules are tracked in [CORE_LANGUAGE_SHAPE.md](CORE_LANGUAGE_SHAPE.md).

## Lexical Shape

Hum is line-oriented and block-structured.

Current rules:

- top-level items use braces
- normal source does not use semicolons
- section headers end in `:`
- section body lines are indented under the section header
- comments may start with `#` or `//` inside sections
- two-space indentation is the formatter direction

Current parser behavior is intentionally small. It captures many section body
lines as text for graph facts and future lowering. It is not the final grammar
engine. See [MILESTONE_0_GRAMMAR.md](MILESTONE_0_GRAMMAR.md) for the exact
Milestone 0 parser contract.

### Text Literals and Escapes

Text literals are double-quoted. The canonical AST decodes escape sequences
exactly once, at parse time (decision 0022). Exactly four escapes are
accepted:

| Escape | Decodes to |
|--------|------------|
| `\n` | U+000A (newline) |
| `\t` | U+0009 (tab) |
| `\\` | U+005C (backslash) |
| `\"` | U+0022 (quote) |

Any other escape sequence (e.g. `\q`, `\é`) is a checker error, H0638,
spanning exactly the backslash plus the escaped character. A backslash at the
end of the literal (before the closing quote) is an unterminated-escape error,
also H0638. An escaped quote never terminates the literal: all quote-aware
scanners agree that `\"` does not close the string. Contract text literals
(`needs:`/`ensures:`) decode through the same decoder: contract text means
the same thing as body text, and invalid escapes in contracts are H0638
errors.

## Top-Level Forms

Current Milestone 0 recognizes these item kinds:

- `app`
- `type`
- `store`
- `task`
- `test`

The `offline-tool@0.1` alpha subset may accept `task`, `type`, `store`, and
`test`. `app` remains parsed for examples but is not yet an alpha execution
boundary.

### `app`

```hum
app reference_surface {
  why:
    explain the application

  starts with:
    run_reference

  task run_reference -> Unit {
    does:
      return
  }
}
```

An `app` groups program-level intent and may contain nested items. The current
executable slice selects exactly one top-level app when `hum run` has no
`--entry`. Its single meaningful `starts with:` line is one bare snake_case
name of a directly nested task returning `Unit` or `Result Unit, E`. App-mode
lookup never falls back to a same-named task outside the app. A successful app
adds no automatic `Unit` output; typed failure retains the causal chain and is
written to stderr. Files without an app keep legacy single-task selection, and
`--entry` remains a direct task probe rather than app execution.

`starts with:` does not initialize state. App state initialization remains
undesigned. Session Y recognizes exactly `stdout.write`, `clock.replay`, and
`files.read` as external source capabilities. App `uses:` is the maximum;
reachable tasks declare direct and transitive capability budgets, callers cover
callee closure, and the app covers the start closure. Stable effect-policy IDs
and structured route sites make that source policy auditable. These declarations
are not operator grants. Session Z adds repeatable exact `--allow stdout.write`
and `--deny stdout.write`; the default is deny, duplicates are idempotent, and
deny wins. The only operation is
`stdout_write(text: Text) -> Result Unit, OutputError`. It writes exact UTF-8
bytes immediately with no newline through the app adapter after source closure,
operator consent, and the 1 MiB rolling limit succeed. Denial, limit rejection,
and adapter failure are typed `OutputError` values. `--entry` remains a pure
probe and rejects an authority-bearing task closure even when allowed.
The exact `stdout_write` name is reserved; a user task declaration with that
name is H0623 rather than a shadowing rule that could differ between stages.
Output-reachable recursive call cycles are H0624 in this bounded slice; use an
explicit bounded loop or non-recursive task chain so the audit route remains
finite and exact. Missing task/app authority remains H0621 and missing caller
closure remains H0618 instead; H0624 is checked only after that route is valid.
This is not a general recursion ban.

Session AA adds repeatable `--replay-tick <UInt>` input, bounded to 1024
values, and exact `--allow clock.replay`/`--deny clock.replay` consent. Values
are ordered input, never authority. The only operation is
`clock_replay_tick() -> Result UInt, ReplayClockError`; each successful call
consumes the next runner value. Default or explicit denial returns
`ReplayClockError.denied` before adapter access, and an empty or exhausted
sequence returns `ReplayClockError.exhausted`. Replay routes use the same
app/task/caller closure and finite forensic identity as output. H0625-H0628 own
missing direct authority, invalid arity, reserved-name collision, and
replay-reachable recursion. This controls one replay input only: it does not
read `os.clock` or claim whole-program determinism or deterministic scheduling.

Session AB adds one opaque runner-owned `Path` parameter for structural app
entry. `hum run` preserves that argument through the native OS string boundary;
it is never reconstructed from `String`. Hum source has no Path literal,
conversion, display, comparison, concatenation, component, join, parent,
storage, return, or general library operation. H0629 rejects Path declarations
outside the one start parameter, and H0630 rejects source construction or use
outside Session AD's exact hardened reader consumption.
Direct `--entry` cannot inject Path. On Windows the invocation accepts only an
ordinary drive-letter-rooted lexical candidate and rejects the namespace,
traversal, ADS, empty-component, trailing-dot/space, and DOS-device classes
pinned by the Work Order before host access. One exact native
`--allow files.read=<path>` payload is retained separately from the Path input;
duplicates are idempotent, distinct payloads reject, and exact
`--deny files.read` wins. Both facts begin `locality_unclassified`. Session AC
defined criteria for threat-scoped `fixed_local_v0` based on stable Windows
drive/mapping observations, an empty storage dependency result, a complete
bounded extent list, and non-removable ATA/SATA/NVMe descriptors for every
backing disk. The Windows classifier queries synthesized volume and disk
devices without opening the candidate.

The structural start task can pass its otherwise opaque Path directly as
the first argument of either exact file-read builtin.

```hum
files_read_text(path: Path) -> Result Text, FileReadError
files_read_text_bounded(path: Path, max_bytes: UInt) -> Result Text, FileReadError
```

Both require complete `files.read` source closure (H0631) and use the ordinary
arity and argument-type diagnostics (H0640 and H0641). H0633 reserves both names.
Default or exact operator denial returns `FileReadError.denied`, while a
different exact native grant returns `FileReadError.outside_grant`. After
exact grant matching, the runner revalidates the path and observes locality.
On Linux, the classifier can query candidate metadata before the attestation
and requested-limit decisions. The gate can accept `fixed_local_v0` proof.
Current classifiers produce no such proof, so the runner requires an
exact-path locality attestation matching the grant and the revalidated path.
It records that decision as `external-trust`. Without a matching
attestation, unproven locality produces `unavailable`.

A grant or locality refusal stops the operation before the adapter walks
components or opens content and before the runner binds the handle. After
the gates pass, the runner binds the opened read-only handle to the walked
file identity, then checks the opened file's backing-device identity against
the locality observations. Under `external-trust`, missing observations from
the locality classifier do not by themselves block a read. Contradictory
backing-device evidence causes refusal before any content bytes are read.
Reads are bounded to 1 MiB and decoded as strict UTF-8. Lexical or reparse
rejection is `unsafe_path`. Candidate failures include
`not_found`, `not_file`, `too_large`, `invalid_utf8`, and `io_failed`.

The bounded form accepts limits from 0 through 1,048,575 bytes. Zero accepts
only an empty file. An out-of-range limit produces `FileReadError.limit_out_of_range`
after the locality decision. It stops before the adapter's walk and content
open and before the runner's identity bind. The reader uses the opened
handle and observes up to one byte beyond the requested limit while staying
within the 1 MiB ceiling. A read error before EOF or confirmed overflow
produces `io_failed`. Observing an extra byte produces `too_large` before
decoding. EOF at or below the limit succeeds only for valid UTF-8. Bounded
failures include the evaluated byte limit in their context. In JSON run
evidence, `requested_byte_limit` is separate from `byte_count`, which counts
the UTF-8 bytes returned and is zero on a failed read.

There is no directory, write, glob, recursive, current-directory, portable-IO, or
filesystem-sandbox surface.

### `type`

```hum
type Task {
  title: Text
  done: Bool
}
```

A `type` describes data. Milestone 0 parses field names, field types, section
counts, section spans, and section line facts. Rich type checking is future
work.

### `store`

```hum
store tasks: list Task {
  why:
    remember the user's tasks
}
```

A `store` declares persistent or shared data intent. The type after `:` is
currently captured as text. Future stdlib/profile work decides the concrete
strategy, such as a paved-road `Map` with profile-backed internals.

### `task`

```hum
task add_item(title: Text) -> Result Task, TaskError {
  why:
    let the user remember something to do

  needs:
    title is not empty

  ensures:
    new item is saved

  does:
    return item
}
```

A `task` is Hum's function-like unit. It combines a callable header, checked
intent sections, and a `does:` body. Milestone 0 parses and checks task shape
but does not execute the body.

Session AL permits one passed pure task value: a receiver parameter may have
the exact type `task(UInt) -> UInt`, a caller may pass one unqualified same-file
task name, and the receiver may return exactly `transform(value)`. Resolution
precedes this analysis. The row-elided source type is accepted only for an
inferred closed-empty latent row and no failure root. Task values cannot be
stored, returned, displayed, compared, captured, qualified, or constructed.

### `test`

```hum
test add_item rejects empty title regression {
  covers:
    add_item fails when title is empty

  does:
    expect add_item("") fails with TaskError.empty_title
}
```

A `test` is first-class evidence. Milestone 0 parses tests, modifiers, `covers:`
lines, and links exact or canonical-token coverage phrases to generated task obligations.

Known current test modifiers:

- `unit`
- `property`
- `fuzz`
- `regression`
- `integration`
- `model`

## Names

Current Hum identifiers are deterministic tokens, not English phrases.

Value names use `snake_case` and match `[a-z_][a-z0-9_]*`. This covers module
path segments, app names, store names, task names, parameter names, and field
names. Type names use `PascalCase` and match `[A-Z][A-Za-z0-9]*`.

```hum
module examples.task_list

store work_items: list WorkItem {
  why:
    keep work visible
}

task remember_work_item(title: Text) -> Result WorkItem, WorkError {
  why:
    let the user capture work without losing the reason it matters

  does:
    return item
}
```

Spaces are not part of identifiers. A spaced name such as `remember work item`
is a parse error (`H0009`) whose help suggests `remember_work_item`. Human
phrasing belongs in `why:` and other prose-bearing sections. Test names may
remain multi-word phrases until the test grammar is pinned; `snake_case` is the
default candidate for that future rule.

Milestone 0 stores accepted names as parsed source text. `hum resolve --format
json` emits the first checked scope, definition, reference, and mutable-place
report as `hum.resolve.v0`.

See [decisions/0012-adopt-snake-case-identifiers.md](decisions/0012-adopt-snake-case-identifiers.md) and [decisions/0009-adopt-formal-readability-not-english-mimicry.md](decisions/0009-adopt-formal-readability-not-english-mimicry.md).
## Parameters And Results

Task and test parameters use this current shape:

```hum
task name(input: Type, change draft: Type, consume owned: Type) -> Output {
  does:
    return value
}
```

Current parser facts:

- parameter name
- parameter permission: `borrow`, `change`, or `consume`
- parameter type text
- source span
- optional result type text for tasks

Unmarked parameters default to `borrow`. The default keeps ordinary signatures
read-only and follows decision 0014's ownership direction: mutation and ownership
transfer should be visible at the boundary, while the paved road remains small.
Use `change` when the task may write through the parameter. Use `consume` when
the task receives ownership authority and may move or close it.

Parameter and result types are not yet fully type-checked in Milestone 0.

Task result text may carry the first ownership source relationship:

```hum
task echo_view(borrow text: Text) -> Slice Text from text {
  does:
    return text
}
```

In the current V0 checker, `from` sources for returned views must name a task parameter. The executable subset proves two parameter-derived forms: returning the bare parameter, and returning through the closed view-deriving operation `slice_until(source, separator)`. `slice_until` is the first member of the closed set; it returns the text before the separator and carries the provenance of its first argument only. Returning a view that depends on a local is rejected with `H0805`, non-closed derivation chains are rejected instead of guessed, and internal references such as `from parser.buffer` remain explicitly banned until the internal-reference repair from decision 0014 is implemented. `hum graph` exposes the declared dependency fact, while `hum ownership-check` verifies the narrow parameter-derived subset.

### Writable Field Aliases

Milestone 1 recognizes exactly this unannotated local form in a straight-line
task body:

```hum
let alias_to_x = change point.x
set alias_to_x = 9
```

`point` must already have visible mutation authority from a `change` or
`consume` parameter or a local `change` binding. A borrowed parameter cannot
supply the alias and reports H0802. The alias stores the place `point.x`, not a
copy: reads observe the current field and `set alias_to_x` writes through to
the owner.

The recognized lifetime runs from the binding through the alias's last
syntactic use in the same straight-line body. During that interval, another
direct read or write of `point.x`, an owner-wide `point` access, or a second
alias that may name `point.x` reports H0808. Direct access to the definitely
distinct field `point.y` remains accepted, and a new `point.x` alias may begin
after the earlier alias's last use.

H0809 rejects creation or use inside branches/loops, passing, returning,
storing, wrapping the alias in `borrow`/`change`/`consume`, alias-to-alias
binding, nested places, list elements, rebinding either alias or live owner,
and shadowing an already-visible parameter, local, or declared permission name.
Hum does not infer a wider lifetime or support general aliases, internal
references, or broad flow-sensitive borrowing. The checked examples and pinned
misuses are in `examples/probes/writable_field_aliases.hum` and
`fixtures/ownership_check/session_v_*`.

## Sections

Sections are named intent blocks inside items.

```hum
needs:
  title is not empty
```

Milestone 0 graph output includes:

- section name
- section span
- non-empty line count
- `line_items` with text, span, and meaningful/comment status

Comment-only section lines are preserved in graph output and marked
`meaningful: false`.

`hum syntax` emits a machine-readable section catalog with hover text and a
semantic-token legend so editor and LSP adapters can explain and color the
current surface without duplicating language copy.

## Task Sections

Common task sections:

| Section | Status | Meaning |
| --- | --- | --- |
| `why:` | current | human and agent purpose |
| `targets:` | current | target fact records and capability-family declarations |
| `uses:` | current | read dependencies and capabilities |
| `changes:` | current | mutation/write permissions |
| `needs:` | current | preconditions, Predicate v2 runtime entry checks, and generated test obligations |
| `ensures:` | current | postconditions, Predicate v2 runtime exit checks with `old(...)` pre-state capture, and generated test obligations |
| `protects:` | current | safety/security promises and evidence obligations |
| `trusts:` | current | trust assumptions and evidence obligations |
| `fails when:` | current | explicit failure modes |
| `watch for:` | current | edge cases and generated test obligations |
| `cost:` | current | time, space, allocation, and check claims |
| `allocates:` | current | visible allocation expectations and limits |
| `avoids:` | current | implementation shapes to avoid |
| `tradeoffs:` | current | accepted engineering compromises |
| `optimizes:` | current | performance or quality priorities when tradeoffs conflict |
| `tests:` | current | declared test obligations |
| `proves:` | reference | formal or semi-formal proof obligations |
| `does:` | current | captured body text, with a narrow Milestone 1 executable subset under `hum run` |

Additional sections such as `creates:`, `deletes:`, `assumes:`, `keeps:`,
`benchmarks:`, and `calls:` are part of the broader design direction and appear
in design docs. They require more checker and graph work before becoming stable
executable promises.

## Canonical Section Order

Milestone 0 warns when known task and test sections are out of canonical order.

Preferred task order follows [FORMATTER.md](FORMATTER.md). The current checker warning order is narrower and is listed in [DIAGNOSTICS.md](DIAGNOSTICS.md):

```text
why
targets
uses
changes
creates
deletes
needs
assumes
ensures
keeps
protects
trusts
fails when
watch for
cost
allocates
avoids
tradeoffs
optimizes
tests
benchmarks
proves
does
```

## Target Declarations

`targets:` is the current source-visible portability section. It lets source say
which target fact records or capability families matter without selecting a
backend target, probing the host, enforcing a runtime profile, or claiming an
artifact exists.

Milestone 0 recognizes only these formal line keys inside `targets:`:

```hum
targets:
  triple: wasm32-wasi-preview1
  requires: os.filesystem
  denies: os.network
```

Current graph meaning:

- `triple:` adds a source-declared `target_fact_records` value
- `requires:` adds a source-declared `required_capability_families` value
- `denies:` adds a source-declared `denied_capability_families` value
- every recognized line also appears in `source_target_declarations` with a
  source span and `declared_not_enforced_v0` status

Milestone 0 validates named target fact records and capability families against
`hum target-facts`. Unknown record IDs or target triples emit `H1201`; unknown
capability families emit `H1202`; meaningful lines that do not use a current
formal key emit `H1203`. When a known `requires:` family is absent or omitted in
a declared target fact record, Hum emits `H1204` and lists the family under
`unavailable_capability_families` in `hum graph`. If the same `targets:` block
both requires and denies one capability family, Hum emits `H1205`. Milestone 0
still does not select a backend target, enforce runtime profiles, or prove
artifact portability.

## Effects And Capabilities

Hum does not intend to hide IO, mutation, allocation, randomness, time, network,
or unsafe behavior behind innocent-looking calls.

The current state model contract is [STATE_MODEL.md](STATE_MODEL.md), emitted by `hum state-model --format json` as `hum.state_model.v0`.

Current Milestone 0 checks and reports are small:

- save-like mutation in `does:` should refer to declared `changes:` targets
- parameter writes are checked against `borrow`/`change`/`consume` authority by `hum ownership-check`
- known sections should appear in canonical order
- tasks should have important context such as `why:` and `does:`
- contract-like lines should not be obviously hollow, tautological, or placeholder-shaped
- simple cost claims should not contradict visible loop shape
- `hum resolve` should link scopes, definitions, references, and mutable-place targets without claiming type or borrow checking

Future effect reports are tracked in [EFFECT_REPORT_SCHEMA_0_1.md](EFFECT_REPORT_SCHEMA_0_1.md).

## Resources, Layout, And Optimization

Hum treats resources as language facts, not folklore.

Current source-visible resource blocks include:

- `cost:`
- `allocates:`
- `avoids:`
- `tradeoffs:`
- `optimizes:`

Milestone 0 preserves these lines in graph facts, exposes them through
`hum.resource_report.v0`, and performs small honesty checks. It also exports
conservative external-validator math obligations for explicit allocation-free
claims such as `allocates: nothing`. See
[RESOURCE_REPORT_SCHEMA.md](RESOURCE_REPORT_SCHEMA.md),
[HUM_RESOURCE_CHECK_SCHEMA.md](HUM_RESOURCE_CHECK_SCHEMA.md), and
[MATH_OBLIGATIONS_SCHEMA.md](MATH_OBLIGATIONS_SCHEMA.md).

Reference rule: the compiler may optimize from declared intent only when it can
emit evidence for the choice or clearly mark the claim as unverified. Hum should
not claim that every program becomes faster, that a compiler can always find the
optimal algorithm, or that benchmarks are proofs.

Future layout rules should make memory representation inspectable:

- records, arrays, maps, packets, tensors, and FFI structs should expose layout
  assumptions when layout matters
- ABI, alignment, endian, pointer-width, shape, dtype, and device assumptions
  should become semantic graph facts
- changing layout-sensitive code should change the evidence that depends on it

Future space/time strategy rules should distinguish program shapes:

- streaming and sequential code can receive the strongest space guarantees
- tree, DAG, and circuit-like code may support recompute-heavy lowering
- oblivious access patterns may support bounded simulation strategies
- arbitrary pointer mutation, I/O, concurrency, and hardware effects require
  explicit effects and weaker claims

The practical Hum promise is not magic speed. The promise is source-visible
resource intent, compiler classification, generated obligations, measured
benchmarks, and reviewable optimization evidence.

## Contracts And Blame

Contract sections assign responsibility:

- `needs:`: caller or context must satisfy the precondition
- `ensures:`: task must satisfy the postcondition on success
- `fails when:`: task exposes a typed failure condition
- `changes:`: task may mutate only declared targets
- `cost:`: implementation claims must be checkable or explicitly deferred
- `protects:` and `trusts:`: security boundaries must be named

Current executable blame semantics are deliberately small and explicit:
recognized `needs:` predicates run at task entry and blame the caller when
false; recognized `ensures:` predicates run after successful return and blame
the task when false. Comparisons are non-chainable in every expression
position: `1 < 2 < 3` is rejected by parser-owned `H0010` at the later
comparison operator, with the first operator retained as a related site. Write
`1 < 2 and 2 < 3` when two independent comparisons are intended. Grouping,
nesting the expression under another operator, or placing it inside a call,
list, record, permission, or `try` wrapper does not make a chain valid;
comparison-looking Text remains ordinary Text. Predicate v2 remains one
comparison and preserves v1
arithmetic, direct eligible places, `old(place)` entry capture in `ensures:`,
and `list_len(place)`. It adds exact Text `==`/`!=`, exact ordered `List Text`
`==`/`!=`, and contract-only `list_count(list_text, text) -> UInt`. It does not
add ordering for Text/lists, arbitrary calls, membership, normalization,
connectives, or general list equality. H0701 marks meaningful prose with no
executable intent; H0704 rejects malformed or semantically invalid executable
candidates before evaluation. H0630 retains precedence for opaque Path use.

The broader reference rule is simple: important claims belong in checked sections, not comments. A checked section line should be specific enough that a future verifier, test, or reviewer could notice when an implementation breaks it.

## Test Obligations And Coverage

Milestone 0 generates task `test_obligations` from meaningful lines in:

- `needs:`
- `ensures:`
- `watch for:`
- `tests:`

`hum graph` links obligations to tests — including tests nested inside an
`app` — when a meaningful `covers:`
line exactly matches the generated coverage phrase after whitespace
normalization or shares its canonical token key. The canonical key lowercases and
splits on punctuation while preserving identifier tokens such as `add_item`.
It does not absorb filler words, aliases, synonyms, or broad paraphrases.

A collected `covers:` declaration is not a matched obligation: matching
requires the phrase or key to actually meet. A matched obligation is not
executed evidence: linkage records that the test names the same coverage
target, nothing about whether the test ran or passed.

`hum test-skeletons` prints Hum `test` blocks for unlinked obligations. It does
not execute code or write files.

### A Small Reusable Program

[The word-count probe](../examples/probes/word_count.hum) separates a reusable
`count_word(words: List Text, wanted: Text) -> UInt` task from the fixed-input
`count_hum_literal` entry. Its signature is the interface; this pure example
needs no custom data type or capability layer. The helper iterates over the
borrowed input and checks `result == list_count(words, wanted)` on return.
Matching is exact and case-sensitive; `list_count` remains contract-only and
does not replace the counting body.

For a small pure probe, module, reusable tasks, composition entry, and linked
test declarations form a useful reading order, not a new enforced layout rule
for all Hum programs. Preserve explicit app/capability structure when a program
actually needs it. The helper's `cost:` section declares intent; it does not
prove complexity or measure performance.

`hum run examples/probes/word_count.hum --entry count_hum_literal` exercises the
literal composition and returns `2`. The compiler's Rust tests execute this
same example with empty, absent, repeated, alternate-target, and case-sensitive
inputs. An in-memory increment-by-two corruption must fail at the helper's
postcondition with H0703. The source `test`/`covers:` declarations describe
coverage; graph links and `hum test-skeletons` do not execute those declarations.

### `text_split`

`text_split(text: Text, sep: Text) -> List Text` splits `text` on exact,
left-to-right, non-overlapping substring matches of `sep`. It is the string
splitter in the executable subset; the integer renderers `uint_to_text` and
`int_to_text` below are the other two string builtins, and no syntax changed
to admit any of them.

Normative edges (decision 0021):

- `text_split("aaa", "aa")` is `["", "a"]` — matches never overlap.
- A leading separator preserves the empty first piece: `text_split(",a,b", ",")`
  is `["", "a", "b"]`.
- A trailing separator preserves the empty last piece: `text_split("a,b,", ",")`
  is `["a", "b", ""]`.
- A repeated separator preserves the empty middle piece: `text_split("a,,b", ",")`
  is `["a", "", "b"]`.
- An absent separator returns the whole input: `text_split("abc", ",")` is `["abc"]`.
- Empty input returns one empty piece: `text_split("", ",")` is `[""]`.

Every piece is an owned copy, never a view into the source text. The honest
allocation is one string per piece plus the list. Owned copies are deliberate
performance debt (recorded as PD-001 in the research ledger), not a settled
optimum; do not quote this as the final cost model.

Fallibility is conditional on the separator's written form:

- A directly-written non-empty literal separator is infallible and needs no
  `try`: `text_split("a,b,c", ",")` type-checks as `List Text` without H0901.
- Every other separator form requires `try`, including a variable bound to a
  literal (`let sep = ","` then `text_split(text, sep)` still raises H0901
  without `try`). No constant-variable flow analysis recovers the literal.
- A directly-written empty separator is a checker error, H0636.
- A runtime-computed empty separator raises the typed failure
  `TextSplitError.SepEmpty` through normal `try`/`fail`; it is not an H-code.
- The checker rejects wrong arity with H0640 and non-`Text` arguments with
  H0641, and a user task named `text_split` is rejected with H0637.

### `uint_to_text`

`uint_to_text(n: UInt) -> Text` renders a `UInt` as decimal text with no sign
(decision 0028). It is infallible: no `try` is needed and no H0901 fires on a
valid call.

Normative edges:

- `uint_to_text(0)` is `"0"`.
- `uint_to_text(42)` is `"42"`.
- `uint_to_text(9223372036854775807)` is `"9223372036854775807"`.
- The render is honest composition fuel for `word: count` lines via sequential
  writes (`stdout_write(word)`, `stdout_write(": ")`,
  `stdout_write(uint_to_text(n))`, `stdout_write("\n")`); concatenation stays
  deferred per decision 0028.

Call behavior matches a user task with the same signature exactly: the
checker emits no diagnostics for wrong arity, a wrong-typed argument, or a
`-`-prefixed literal — misuse traps at runtime, like a user-task call. A
negative value reaching the builtin (through the pre-existing runtime
representation gap where negatives flow into `UInt` positions, see the
wordfreq friction ledger #22) is an invariant violation and traps with a
clear message rather than rendering a signed lie:

- `uint_to_text(0 - 5)` traps with
  `uint_to_text invariant violation: received negative value -5, but UInt cannot be negative`.

### `int_to_text`

`int_to_text(n: Int) -> Text` renders an `Int` as decimal text with its sign
(decision 0028). It is infallible: no `try` is needed and no H0901 fires on a
valid call.

Normative edges:

- `int_to_text(0)` is `"0"`.
- `int_to_text(-7)` is `"-7"`.
- `int_to_text(9223372036854775807)` is `"9223372036854775807"`.

Call behavior matches a user task with the same signature exactly: the
checker emits no diagnostics for wrong arity or a wrong-typed argument —
misuse traps at runtime, like a user-task call.

## Evidence Obligations

Milestone 0 generates task `evidence_obligations` from meaningful lines in:

- `protects:`
- `trusts:`

`protects:` lines become `security_property` obligations with
`security_boundary` blame. `trusts:` lines become `trust_boundary` obligations
with `trust_boundary` blame. Current obligations include source spans,
generated `covers` phrases, canonical `coverage_key` values,
`suggested_evidence`, `verification_status`, and `linked_evidence`.

`hum graph` links evidence obligations to tests — including tests nested
inside an `app` — when a meaningful
`covers:` line exactly matches the generated coverage phrase after whitespace
normalization or shares its conservative coverage key. `verification_status` is
`linked` when at least one evidence artifact matches and `unverified` when none
do.

This is intentionally not a proof claim. A linked test means the test names the
same coverage target; it does not prove the protection or trust boundary is
fully verified. Future evidence kinds include proof exports, threat-model
notes, review packets, sanitizer runs, and profile evidence.

## Executable Body Status

The `does:` block is executable only for the explicitly interpreted Milestone 1 subset, and remains future surface beyond that subset.

Milestone 1 begins with `hum run <file> [--entry <task>] [--args ...]` over checked source. With no `--entry`, one top-level app selects its directly nested structural start task; with no app, legacy single-task selection remains. Explicit `--entry` remains the direct task probe. The current tree-walking interpreter covers the forms required by the executable core fixtures: Int/Bool literals, arithmetic, comparisons, `let`, `change`, `set`, direct record field reads, direct field-place assignment with `set record.field = value`, direct numeric list element reads such as `items[0]`, local direct field-view bindings of the form `let view = borrow record.field`, local direct element-view bindings of the form `let view = borrow items[0]`, exact local writable field aliases of the form `let alias = change record.field`, `if`, `for each`, `return`, `fail`, task calls, typed failure values, Predicate v2 `needs:`/`ensures:` checks including `old(...)`, `list_len(...)`, exact Text/ordered `List Text` equality, and contract-only `list_count(...)`, the simple list/record values needed by `count_completed`, the minimal list-growth operation `list_append(change list, item)`, the body-reachable list-length read `list_len(list)`, and the closed text view operation `slice_until(text, separator)`, and the exact-substring text splitter `text_split(text, sep) -> List Text` with conditional fallibility (a directly-written non-empty literal separator needs no `try`; any other separator form does; a directly-written empty separator is H0636 and a computed empty separator raises `TextSplitError.SepEmpty`); `old(...)` and `list_count(...)` remain contract-only vocabulary; a `list_count(...)` call in a task body is a checker error (H0639), and the runner still traps fail-closed with a clear message if one is reached through unchecked code. It also enforces the current narrow ownership subset at runtime: writing through a default `borrow` parameter or one of its direct fields traps with `H0802`, using a local after it was moved by `consume` or by return traps with `H0801`, leaving recognized Transaction-shaped resources unconsumed traps with `H0803`, consuming them twice traps with `H0804`, violating the V0 returned-view `from parameter` rule traps with `H0805`, structurally appending to a list during active iteration traps with `H0806`, using a local field view after that exact field was written traps with `H0807`, and using a local element view after `list_append` grew that list also traps with `H0807`. Writable aliases read and write through the exact owner field; H0808 rejects live overlapping access and H0809 rejects escape or unsupported alias shapes before body mutation. Integer overflow and division by zero trap instead of wrapping; executable contract violations exit as runtime failures with caller/task blame diagnostics.

Use `list_replace(change rows, index, change incoming)` in the task that
owns the list. Both operands are direct bindings. `rows` must be a local
`change` list or an owned `consume` parameter. `incoming` must be a distinct
initialized local `change` binding of the list's exact ordinary element type.
Use a zero-based `UInt` literal or a direct `UInt` binding for the index.

The builtin returns `true` when it swaps the selected element with `incoming`.
The caller can read the displaced element from `incoming` after the exchange.
It returns `false` for an absent index and leaves both bindings unchanged.
An in-bounds exchange preserves the list's length, order, and every other slot.
The interpreter checks the representation of participating values when it
initializes or writes their bindings. The exchange itself accesses the selected
slot directly without cloning or scanning the list. Finding an index,
iterating, and capturing contract snapshots can each take separate work.

Checking and both interpreted entry modes reject invalid operands, live
views of either binding, and changes during active iteration over the same
binding. Iteration over a distinct list is allowed. The builtin belongs to
the task body. Predicate v2 and the H0013 rejection for indexed `set` retain
their existing rules.

Use `change index: TextRowIndex = text_row_index_new()` in an interpreted
task body. The exact inferred type also works. The fresh index belongs to
that local. It cannot be copied, reassigned, passed to a task, stored,
returned, or used in a predicate.

`text_row_index_insert(change index, key, row)` takes an exact `Text` key
and a `UInt` position. It returns `true` when it adds the key. A duplicate
returns `false` and preserves the original position. Empty keys are valid.
Case, whitespace, and distinct Unicode representations remain distinct.

`text_row_index_lookup(borrow index, key, change row)` writes the position
to an initialized local `change UInt` and returns `true` on a hit. A miss
returns `false` and preserves the output and the index. Check the Boolean
before using the output. Position zero is valid. The caller establishes
what the position means and checks its bounds against any row list.

Default checking and both interpreted run entry paths require checked,
direct operand bindings or the supported read literals. Invalid ownership
or missing admission evidence refuses before execution. Native index
lookups and insertions access the table directly. Insertion can allocate or
rehash entries, and ordinary contract snapshots have their own cost.

The interpreted CLI with no `--entry` checks the selected standalone task
for H0646 after existing preflight and argument validation. It refuses before
execution with exit 1 and a JSON outcome of `not_executed`. An explicit
`--entry`, a selected app, native execution, and the default library path
retain their existing admission rules.

Session W adds only two explicit direct named-call failure forms: `let value =
try fallible_call()` for equal nominal error roots, and `let value = try
fallible_call() or fail CallerError.context` for caller-root wrapping that
preserves the inner cause. Known fallible calls cannot propagate implicitly in
any currently executable expression position, including nested calls and loop
collections. The runtime prints a stable outer-to-root causal chain with root
origin and all recognized call sites. Permission-bearing call arguments, first-class
`Result`, variant membership, recovery, exceptions, ambient backtraces, and
general call typing remain unsupported.

The interpreter also executes the exact Session AL passed-callable slice using
a private resolved-definition handle. The handle is nonescaping and has no
source conversion or display surface; this does not add general closures or
higher-order runtime values.

The report gates remain non-executing. `hum core-preview` maps recognized lines into Core Hum candidate operations and explicit blockers without executing, type-checking, effect-checking, or emitting IR. `hum resolve` performs the first checked pass over scopes, definitions, references, and mutable-place targets. `hum type-env` records declared type names and annotations with resolver identity. `hum type-check` validates declaration annotation names without expression inference or body checking. `hum full-type-check`, `hum effect-check`, `hum ownership-check`, and `hum resource-check` report recognized facts and blockers without execution or IR emission. `hum ir-readiness` consumes those gates plus strict live backend-input verification. `hum backend-input <file>` emits canonical bytes for the exact minimal-add program; `hum ir-verify` authenticates one saved artifact but grants no external authority. New executable syntax must still become checkable, lower into [FORMAL_CORE.md](FORMAL_CORE.md), and preserve the non-claims of the report surfaces before it becomes stable.

Starter executable forms are tracked in [CORE_LANGUAGE_SHAPE.md](CORE_LANGUAGE_SHAPE.md).

## Compile-Time Execution

Compile-time execution is `future`, not part of Milestone 0.

Hum should eventually support compile-time constants, assertions,
specialization, generated tests, and bounded code generation. These features
must remain explainable to humans, tools, and agents.

Reference rules:

- compile-time work must be explicit in source
- compile-time work must have effect and resource limits
- imports must not execute arbitrary code
- package metadata must stay declarative and cacheable
- compile-time I/O, network access, process execution, and foreign calls require
  separate profile gates
- compile-time output must preserve source spans, provenance, and graph facts
- expensive compile-time features need timing budgets and diagnostics

Hum should prefer declarative checked sections and compiler-known generation
before user-defined macro systems. A macro or compile-time feature that defeats
diagnostics, formatting, semantic graphs, or agent tooling is not ready.

## Diagnostics

Milestone 0 diagnostics have stable `H####` codes, severity, message, optional
span, and optional help. Diagnostics appear in terminal output and `hum graph`
JSON.

Plain and JSON `hum check` report H0646 once for each task-body integer
`+` expression with a statically known `Text` operand. The diagnostic points
to the start of the binary expression and identifies the offending operand
or operands.

Plain and JSON `hum check` also report H0801 for a checked use-after-move
in a single source file when a top-level task binds the result of a direct
task call that consumes its parameter, then returns that same parameter or
reads one checked direct field of it as the return value. This check covers
the straight-line call and return form. A successful `hum check` leaves
ownership unestablished for code outside this scope or when prerequisite
analysis is unavailable. `hum ownership-check` reports its analysis status
separately.

See [DIAGNOSTICS.md](DIAGNOSTICS.md).

## Semantic Graph

The semantic graph is the machine-readable form of what the compiler currently
understands. It is the source for agents, editor tools, future formatters,
coverage checks, and evidence bundles.

Current command:

```powershell
hum graph <file-or-dir>...
```

During bootstrap:

```powershell
cargo run -- graph examples
```

See [SEMANTIC_GRAPH_SCHEMA.md](SEMANTIC_GRAPH_SCHEMA.md).

## Evidence Report

`hum evidence` summarizes the current security and trust evidence obligations
from `protects:` and `trusts:` lines without requiring a human or agent to read
the full semantic graph JSON.

Current command:

```powershell
hum evidence <file-or-dir>...
hum evidence --format json <file-or-dir>...
```

During bootstrap:

```powershell
cargo run -- evidence examples/reference_surface.hum
cargo run -- evidence --format json examples/reference_surface.hum
```

See [EVIDENCE_REPORT_SCHEMA.md](EVIDENCE_REPORT_SCHEMA.md).

## Interop And Adoption Boundaries

Interop is a future adoption requirement, not a Milestone 0 execution feature.

Milestone 0 has no FFI, no generated code execution, no package downloads, no
foreign build scripts, and no network registry access.

Reference rule: foreign code must be source-visible and graph-visible. C, C++,
Rust, Python, Wasm, process boundaries, platform APIs, and accelerator runtimes
must enter Hum through explicit trust, ownership, layout, effect, failure, and
profile contracts. Target-sensitive code must also expose target facts,
capability absence, adapter identity, and artifact evidence. See
[INTEROP_AND_PORTABILITY.md](INTEROP_AND_PORTABILITY.md) and
[PORTABILITY_BOUNDARY_MODEL.md](PORTABILITY_BOUNDARY_MODEL.md).

Hum should adopt existing ecosystems by wrapping them safely, not by pretending
foreign code has Hum's safety model.

## Agent And Tooling Contract

Hum is designed for humans and agents, but agents are not trusted.

Agents should receive compact, current, schema-backed facts:

- stable diagnostics
- syntax surface metadata
- semantic graphs
- capability reports
- evidence reports
- math obligation exports
- source spans and document symbols
- setup health facts
- Core Hum, Hum IR, and backend contract facts

Agents should not scrape terminal prose when a JSON schema exists. Agent-facing
docs should be small, versioned, and tied to the current CLI surface so generated
code follows the language that exists rather than an older memory of Hum.

## Formatting

Hum will have one canonical format. The formatter should be strict, boring, and
low-configuration.

Current direction:

- two-space indentation
- canonical section order
- braces for item bodies
- no semicolons in ordinary source
- preserve comments and intent blocks

See [FORMATTER.md](FORMATTER.md).

## Paved Road Rule

Language syntax and standard-library APIs should follow the
[Paved Road Doctrine](PAVED_ROAD_DOCTRINE.md): one obvious safe default, with
explicit side roads only when evidence and source-visible intent justify them.

This means the language reference should prefer one clear spelling for common
programs. Alternatives need a reason that appears in diagnostics, graph facts,
profiles, or evidence.

## Rejected Or Delayed In Core

Rejected for core Hum unless a future accepted design reverses it:

- C/C++ headers
- C-style `for (init; condition; step)` loops
- implicit null
- hidden exceptions for normal failure
- fallthrough switch statements
- C-style preprocessor macros
- hidden unsafe behavior

Delayed until the formal core, graph, diagnostics, and tooling can explain them:

- user macros
- closures
- async/await surface syntax
- operator overloading
- inheritance
- dynamic dispatch by default
- compile-time reflection

## Current Commands

```powershell
hum check <file-or-dir>...
hum check --format json <file-or-dir>...
hum run [--format human|json|json-failure-evidence] <file> [--entry <task>] [--args ...]
hum graph <file-or-dir>...
hum evidence <file-or-dir>...
hum evidence --format json <file-or-dir>...
hum math-obligations <file-or-dir>...
hum math-obligations --format json <file-or-dir>...
hum math-obligations --out-dir <dir> <file-or-dir>...
hum resource-report <file-or-dir>...
hum resource-report --format json <file-or-dir>...
hum ir-readiness <file-or-dir>...
hum ir-readiness --format json <file-or-dir>...
hum backend-input <file>
hum ir-verify [--format human|json] <backend-input-file>
hum backend-probe [--format human|json] examples/core/minimal_add.hum
hum core-preview <file-or-dir>...
hum core-preview --format json <file-or-dir>...
hum core-lower <file-or-dir>...
hum core-lower --format json <file-or-dir>...
hum core-verify <file-or-dir>...
hum core-verify --format json <file-or-dir>...
hum resolve <file-or-dir>...
hum resolve --format json <file-or-dir>...
hum type-env <file-or-dir>...
hum type-env --format json <file-or-dir>...
hum type-check <file-or-dir>...
hum type-check --format json <file-or-dir>...
hum full-type-check <file-or-dir>...
hum full-type-check --format json <file-or-dir>...
hum effect-check <file-or-dir>...
hum effect-check --format json <file-or-dir>...
hum ownership-check <file-or-dir>...
hum ownership-check --format json <file-or-dir>...
hum resource-check <file-or-dir>...
hum resource-check --format json <file-or-dir>...
hum profile-check <file-or-dir>...
hum profile-check --format json <file-or-dir>...
hum core-contract
hum core-contract --format json
hum ir-contract
hum ir-contract --format json
hum backend-contract
hum backend-contract --format json
hum profiles
hum profiles --format json
hum state-model
hum state-model --format json
hum test-skeletons <file-or-dir>...
hum syntax
hum syntax --format textmate
hum capabilities
hum capabilities --format json
hum diagnostics
hum diagnostics --format json
hum doctor
hum doctor --format json
hum explain <H####>
hum explain <H####> --format json
hum lsp --capabilities
hum lsp --capabilities --format json
hum version
hum version --format json
```

### Run JSON failure evidence

`hum run --format json-failure-evidence <file>` opts in to structured
application failure evidence. Plain `--format json` keeps its existing output.

The opt-in envelope can include `failure.chain` with the outer typed identity
first and the root cause last. Each chain element has an `identity` and an
`origin` containing `source_index`, `line`, and `column`. Resolve `source_index`
against the zero-based list of source inputs in that invocation. Today `hum run`
takes one source file, so index `0` refers to that file. Values after `--args`
are program arguments.

When a chain element has a numeric `event_sequence`, resolve it by matching the
same value within that envelope's `authority_events`. The event carries the
file operation's limit and result. A chain element without `event_sequence` has
no associated file-refusal event.

An absent `failure` means no interpreted-app failure chain was projected. This
can occur on success, on preflight rejection, or when a failure's source
origins cannot be resolved. Read `outcome` and `exit_code` for every envelope.

### Bootstrap examples

```powershell
cargo run -- check examples
cargo run -- check --format json examples
cargo run -- run examples/core/add.hum --entry add --args 2 3
cargo run -- graph examples/reference_surface.hum
cargo run -- graph examples
cargo run -- evidence examples/reference_surface.hum
cargo run -- evidence --format json examples/reference_surface.hum
cargo run -- math-obligations examples/control_flow.hum
cargo run -- math-obligations --format json examples/control_flow.hum
cargo run -- math-obligations --out-dir target/hum-math-obligations examples/control_flow.hum
cargo run -- resource-report examples/control_flow.hum
cargo run -- resource-report --format json examples/control_flow.hum
cargo run -- ir-readiness examples/reference_surface.hum
cargo run -- ir-readiness --format json examples/reference_surface.hum
cargo run -- backend-input examples/core/minimal_add.hum
cargo run -- ir-verify fixtures/backend_input/minimal_add.backend_input.v0.json
cargo run -- backend-probe --format json examples/core/minimal_add.hum
cargo run -- core-preview examples/reference_surface.hum
cargo run -- core-preview --format json examples/reference_surface.hum
cargo run -- core-lower examples/reference_surface.hum
cargo run -- core-lower --format json examples/reference_surface.hum
cargo run -- core-verify examples/reference_surface.hum
cargo run -- core-verify --format json examples/reference_surface.hum
cargo run -- resolve examples/reference_surface.hum
cargo run -- resolve --format json examples/reference_surface.hum
cargo run -- type-env examples/reference_surface.hum
cargo run -- type-env --format json examples/reference_surface.hum
cargo run -- type-check examples/reference_surface.hum
cargo run -- type-check --format json examples/reference_surface.hum
cargo run -- full-type-check fixtures/full_type_check/simple_pass.hum
cargo run -- full-type-check --format json fixtures/full_type_check/simple_pass.hum
cargo run -- effect-check fixtures/effect_check/simple_pass.hum
cargo run -- effect-check --format json fixtures/effect_check/simple_pass.hum
cargo run -- ownership-check fixtures/ownership_check/simple_pass.hum
cargo run -- ownership-check --format json fixtures/ownership_check/simple_pass.hum
cargo run -- resource-check fixtures/resource_check/simple_pass.hum
cargo run -- resource-check --format json fixtures/resource_check/simple_pass.hum
cargo run -- profile-check fixtures/profile_check/simple_pass.hum
cargo run -- profile-check --format json fixtures/profile_check/simple_pass.hum
cargo run -- core-contract
cargo run -- core-contract --format json
cargo run -- ir-contract
cargo run -- ir-contract --format json
cargo run -- backend-contract
cargo run -- backend-contract --format json
cargo run -- profiles
cargo run -- profiles --format json
cargo run -- state-model
cargo run -- state-model --format json
cargo run -- test-skeletons examples
cargo run -- syntax
cargo run -- syntax --format textmate
cargo run -- capabilities
cargo run -- capabilities --format json
cargo run -- diagnostics
cargo run -- diagnostics --format json
cargo run -- doctor
cargo run -- doctor --format json
cargo run -- explain H0201
cargo run -- explain H0201 --format json
cargo run -- lsp --capabilities
cargo run -- lsp --capabilities --format json
cargo run -- version
cargo run -- version --format json
```

## Open Reference Gaps

This reference is intentionally incomplete. The next gaps to close are:

- exact expression grammar for the first executable subset
- type grammar for records, results, options, lists, and maps
- import and visibility rules
- profile matching and adapter-backed capability grants
- formal lowering from surface constructs into Core Hum
- stable examples for every accepted syntax form beyond `examples/reference_surface.hum`
- generated editor grammar and syntax-highlight keyword list beyond the current TextMate snapshot

Until those are pinned, broad syntax expansion should stay in design docs, not
in stable Hum.
Session AM keeps the same source spelling and infers one local latent row for
the accepted application. A task with checked local `set` operations propagates
their exact `change` occurrences through the callable call. There is no row
syntax, public generalization, handler, callable storage, or callable return.

## Canonical Constant-Text Native Program

The second native program feature is one zero-argument start task returning
`Result Unit, OutputError` whose body binds exactly one direct
`try stdout_write(TextLiteral)` and returns that binding. App and task source
authority must both cover `stdout.write`; operator consent remains deny-first.
The interpreter and native route produce the exact UTF-8 literal bytes with no
newline. H0634 owns generic program layout; H0635 owns a layout-valid shape that
does not select exactly one sealed native feature.

| Intent | Parsed/retained | Machine-readable fact | Statically checked | Runtime enforced | Formally verified | Current limitation | Evidence owner |
| --- | --- | --- | --- | --- | --- | --- | --- |
| normalized source/module/app and structural entry identity | exact file/module/app/start spans | H0634 layout record | yes | native admission requires it | not yet | one canonical file and final app | `app_entry` |
| exact source Text literal and its span | literal and source span | constant-Text type/Core operation | yes | selected only through verified capability | live-fact equality, not a theorem | one literal call | `type_check`, `core_verify` |
| app/task `stdout.write` closure | both `uses:` declarations | capability-root facts | yes | missing authority remains H0621 | not yet | one built-in output operation | `capability_root` |
| explicit operator consent and deny-first behavior | CLI grant/deny | runner authority disposition | yes | deny precedes JIT and output | not yet | one MiB bounded adapter | `run` |
| canonical backend-input artifact identity and live source revision | v2 bytes and source SHA-256 | `hum.backend_input.v2` artifact ID | yes | no external runtime authority | exact regeneration equality | v2 constant feature only | `backend_input` |
| opaque callback-scoped verified capability | no source construction | sealed verified v2 getters | yes | callback lifetime only | strict framing and live equality | no durable capability | `ir_verify` |
| feature discriminator and Cranelift tag/store/invocation facts | typed feature facts | sealed variant, tag/store/count facts | yes | one finalized invocation | verifier and backend structural checks | two native features only | `native_program`, `backend_cranelift` |
| exact output bytes, no fallback, readiness, and supported target evidence | output bytes and target label | parity, refusal, `ir_ready=1`, `backend_ready=1` | yes | output once or terminal refusal | not yet | Windows MSVC and Linux GNU only | `run`, `ir_readiness`, CI |

This matrix is a public truth surface, not proof by table. Later work that
changes one of these intents must update its row or prove the row unchanged.
