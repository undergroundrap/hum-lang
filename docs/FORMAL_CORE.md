# Hum Formal Core

Date: 2026-07-06

## Purpose

Hum needs a precise executable core before it needs more surface syntax.

The formal core is the small language that Hum source lowers into after parsing,
intent checking, and type checking. It is the thing we can specify, test, fuzz,
interpret, compile, and eventually verify.

This document is not a proof. It is the boundary that keeps Hum honest. The
machine-readable version of the first Core Hum boundary is
[HUM_CORE_CONTRACT_SCHEMA.md](HUM_CORE_CONTRACT_SCHEMA.md), emitted by
`hum core-contract --format json`.

## Brutal Thesis

Readable syntax is not enough.

If `does:` can mean whatever an agent or compiler pass feels like, Hum fails.

Every executable phrase must eventually lower to a small set of precise
operations:

```text
surface Hum -> parsed AST -> checked intent -> checked resolution -> type environment -> declaration type check -> typed core -> backend IR
```

The surface language may be friendly. The core must be boring.

## Core Principles

1. The core is smaller than the surface language.
2. Every core operation has explicit inputs, outputs, effects, and failure
   behavior.
3. Mutation is only possible through a declared mutable place.
4. Failure is a typed value path, not hidden control flow.
5. Allocation, blocking, IO, time, randomness, unsafe, and foreign calls are
   visible effects.
6. Profiles can forbid core operations.
7. Agents are not part of the meaning of the program.
8. Backends preserve core meaning or they are wrong.

## What The Core Is

The core is the first executable subset of Hum.

It should include:

- literals
- local bindings
- explicit mutable locals
- assignment to mutable places
- arithmetic and comparisons
- boolean logic
- records
- enums or tagged variants
- `maybe`
- `Result`
- calls
- `if`
- exhaustive `match`
- simple loops
- typed `return`
- typed `fail`
- checked effects
- debug-mode contract checks

The core should not include every nice thing the surface language may eventually
offer.

## What Stays Out At First

Milestone 1 should exclude:

- macros
- async/await
- closures
- inheritance
- operator overloading
- reflection
- compile-time metaprogramming
- user-defined effects
- full generics
- unsafe
- foreign calls
- atomics
- lock-free data structures
- borrow checking beyond simple local ownership experiments

Some of these will matter. They do not belong in the first core.

## Core Values

Starter values:

```text
unit
true
false
integer
unsigned integer
text
bytes
record value
variant value
maybe value
result value
```

Open question: floating point should exist in normal Hum, but safety and replay
profiles need a stricter floating-point policy before it becomes part of the
trusted core.

## Core Types

Starter types:

```text
Unit
Bool
Int
UInt
Text
Bytes
record { field: Type, ... }
variant { Case(Type), ... }
maybe Type
Result Type, Error
task(UInt) -> UInt    # Session AL only
```

Rules:

- No implicit null.
- No implicit numeric narrowing.
- No assignment expression.
- No hidden conversions across signedness.
- No truthy or falsy values.
- Records are values with named fields.
- Variants require exhaustive `match`.

## Core Places

A place is something that can be read or written.

Core places:

```text
local
record.field
index into checked collection
store entry, later milestone
```

Only places declared mutable can be written:

```text
change count: UInt = 0
set count = count + 1
```

Surface `changes:` blocks declare external mutable places. Local `change`
declares local mutable places.

Session V adds one place relationship without adding a new Core operation
family. The surface binding `let alias = change owner.field` lowers through the
existing `let_binding`; its initializer records the exact direct source place.
The alias value is not copied. A bare alias read resolves to the current source
field, and the existing `set_place` operation resolves `set alias = value` to
`set owner.field = value` before permission checking, mutation, and view
invalidation.

This relationship is recognized only for an unannotated local binding in one
straight-line task body. Its interval is the binding through the last syntactic
use. Exact place overlap rejects with H0808; distinct direct fields are known
independent. Escape and unsupported shapes reject with H0809. Core Hum does not
gain general references, nested projection, element aliases, stored aliases,
or broad flow-sensitive lifetime inference from this rule.

The broader state doctrine is [STATE_MODEL.md](STATE_MODEL.md), emitted as
`hum.state_model.v0` by `hum state-model --format json`. Checked source place
links begin in [HUM_RESOLVE_SCHEMA.md](HUM_RESOLVE_SCHEMA.md), emitted as
`hum.resolve.v0` by `hum resolve --format json`. Core Hum must preserve state
facts for immutable values, mutable locals, places, stores, ownership, borrows,
linear resources, shared state, and external authority before those features
become executable guarantees.

## Core Expressions

Starter expressions:

```text
literal
name
field read
checked index read
record construction
variant construction
task call
built-in operation call
unary operation
binary operation
if expression
match expression
try expression
```

Session AL adds three bounded Core facts: `callable_type`, `callable_value`, and
`callable_application`. They preserve resolver definition/reference IDs, the
exact input/result types, `failure_root = none`, and one closed-empty latent-row
ID. The application binds a private task-definition handle and dispatches once;
it creates no source-visible closure, capture environment, open effect row, or
general callable operation.

Session W recognizes only `let value = try named_call(arguments)` and
`let value = try named_call(arguments) or fail CallerError.context`, with
ordinary value arguments. The first form requires identical nominal caller and
callee error roots. The second requires the wrapper root to equal the caller
root and retains the inner cause. These forms lower conceptually to a
success/failure match; they do not create first-class `Result` values or a
general expression-level `try` operator.

Any unsupported `try` shape remains an explicit blocked operation through Core
preview, lower, and verify. Core verification may verify that blocker as honest;
it does not verify or lower the rejected expression as executable semantics.

The first executable built-in operation call is `list_append(change list,
item)`. It mutates the named list place and returns `Unit`; it is not a
general list standard library surface.

The first local field-view repair recognizes `let view = borrow record.field` as a view of one direct field place. A later `set record.field = value` invalidates that view; unrelated direct field writes do not. Session S adds the matching direct element-view slice: `let view = borrow list[0]` is a view of a direct numeric list element, and later `list_append(change list, item)` invalidates outstanding element views for that list. Session V reuses exact direct-place identity for writable aliases and straight-line last-use overlap checks. These are bounded place and invalidation facts, not general indexing, alias inference, or lifetime proof.

## Core Statements

Starter statements:

```text
let name: Type = expression
change name: Type = expression
set place = expression
expression statement
if condition { block } else { block }
match expression { cases }
while condition { block }
loop { block }
for each item in collection { block }
for index i from start until end { block }
return expression
fail expression
break
continue
```

`for each` and `for index` may lower to checked iterator or index loops. The
lowering must preserve bounds behavior and cost facts.

## Core Tasks

A task is the core callable unit.

Surface:

```text
task create_session(user: User) -> Result Session, SessionError {
  uses:
    sessions

  changes:
    sessions

  needs:
    user is verified

  ensures:
    session belongs to user

  fails when:
    session store is full

  does:
    ...
}
```

Core meaning:

```text
task(
  name,
  params,
  result type,
  declared effects,
  preconditions,
  postconditions,
  failure cases,
  body
)
```

The body cannot read, write, allocate, block, call, fail, or access time/random
outside the declared interface.

## Contracts In The Core

Contracts should lower into obligations.

```text
needs:    caller obligation and debug entry check
ensures:  callee obligation and debug exit check
keeps:    invariant obligation
changes:  mutation permission
uses:     read/effect permission
fails:    allowed failure variants
cost:     static or benchmark obligation
protects: safety/security obligation
trusts:   explicit unchecked assumption
```

Milestone 1 checks one comparison per `needs:` or `ensures:` line. Predicate v2
preserves numeric/Bool arithmetic, direct eligible places, `old(place)`, and
`list_len(place)`, and adds exact Text equality/inequality, exact ordered
`List Text` equality/inequality, and contract-only
`list_count(List Text, Text) -> UInt`. One shared typed fact lowers accepted
predicates as a preserved typed comparison AST with lexical place identities,
and blocks malformed or ill-typed executable candidates with H0704;
meaningful lines with no executable intent remain graph-visible H0701 prose.
No recognized predicate is treated as proof or elided.

The graph should still preserve the obligations so future tools do not have to rediscover them.

## Effects

Core effects start as a closed set:

```text
read
change
allocate
free
output
time
random
file
network
block
spawn
unsafe
foreign
panic
```

Rules:

- Effects are inferred from the body.
- Effects are checked against `uses:`, `changes:`, `allocates:`, `fails when:`,
  and profiles.
- Effects are emitted into `hum graph`.
- A profile may forbid an effect.

Session Y pins the executable source-capability mappings: `stdout.write` maps
to `output`, `clock.replay` maps to `time` without host-clock authority, and
`files.read` maps to `file`. Session Z implements the bounded `output`
operation behind the checked app/task route and an exact one-run operator
grant. Session AA implements runner-provided `clock.replay` input as Core
`time`, with mapping status `implemented_runner_replay_input_v0_no_os.clock`.
Existing effect boundary rows preserve the typed source policy and call sites
over each complete app/start/caller/operation route; in-memory runtime
decision/exercise facts join that route-specific policy ID. This adds neither
a runtime JSON schema nor a complete effect system, host-clock access, or a
whole-program determinism claim.

Session AB adds no Core file operation or effect. The reserved `Path` type is
an inert runner-to-app-entry identity only. Its accepted Windows lexical status
begins as `locality_unclassified`, as does the separately parsed exact
`files.read=<path>` grant payload. Session AC defined the criteria for
threat-scoped `fixed_local_v0` using an isolated Windows drive/mapping,
dependency, extent, and physical-disk evidence chain. Source construction and
use outside the Path boundary are blocked before Core. The lexical argument
and grant checks perform no candidate I/O.

Session AD implements the exact Core `file` operation behind
`files_read_text(Path) -> Result Text, FileReadError` and
`files_read_text_bounded(Path, UInt) -> Result Text, FileReadError`. The
accepted row carries the complete finite source-policy route and mapping status
`implemented_hardened_exact_file_read_v0_reserved_os.filesystem`. Runtime
authority remains the task/caller/app declaration intersection with one exact
native grant subject to deny. After exact grant matching, lexical revalidation
and locality observation precede the attestation and requested-limit
decisions. Linux locality observation can query candidate metadata. The gate
allows `fixed_local_v0` proof if supplied. Current classifiers do not supply
that proof, so a matching exact-path attestation admits the read as
`external-trust`.

Refusals at the grant, locality, and requested-limit gates stop before the
adapter's component walk and content open and before the runner's identity
bind. After the gates pass, the runner binds the opened read-only handle to
the walked file identity, then checks the opened file's backing-device
identity against the locality observations. Under `external-trust`, missing
observations from the locality classifier do not by themselves block a read.
Contradictory backing-device evidence causes refusal before any content
bytes are read. Reads are bounded to 1 MiB and decoded as strict UTF-8. The
bounded form applies the lower limit to bytes from that handle before
decoding. This adds no general Path value, directory effect, file mutation,
portable filesystem semantics, target availability, or sandbox proof.

## Failure

Failure is explicit.

```text
fail LoginError.expired
```

Rules:

- A task may fail only with a declared failure type.
- Callers must handle or propagate failure.
- `try` propagates only compatible failure values.
- known fallible calls require one of the explicit recognized `try` forms;
  wrapping records the caller-root context without discarding the cause.
- the executable causal carrier records root origin plus each recognized
  propagation or wrapping site and renders outer-to-root.
- There are no exceptions in the core.
- Panics are not ordinary failure; they are contract bugs or profile-defined
  fail-stop behavior.

## Loops

Loops must be analyzable.

Core loop forms:

```text
while condition { block }
loop { block }
for each item in collection { block }
for index i from start until end { block }
```

Critical loops may carry:

```text
keeps:
changes:
watch for:
cost:
```

Rules:

- `check: compile` cost claims can reject visible mismatches.
- Safety and realtime profiles can require loop variants, watchdogs, or measured
  bounds.
- `for index` uses checked bounds.
- No C-style `for` enters the core.

## Profiles And The Core

Profiles are filters over the core.

Example:

```text
profile hard realtime
```

can forbid:

- `allocate`
- `block`
- `spawn` without a bounded scheduler
- unbounded loops
- hidden `panic`
- background reclamation

```text
profile safety critical
```

can require:

- no hidden allocation
- explicit failure policy
- checked numeric operations
- traceable contracts
- no unsafe without review packet

The key rule: profiles restrict core operations, not prose.

## Semantic Graph Requirements

`hum graph` should eventually expose:

- lowered core task identity
- typed params and result
- declared effects
- inferred effects
- contract obligations
- failure variants
- mutable places
- reads and writes
- loop nodes
- call nodes
- profile restrictions
- proof/test obligations
- backend-preservation hooks

Milestone 0 graph output can stay compact. The schema should reserve room for
these facts before tools depend on guesses.

## Backend Preservation

Backends may optimize. They may not change meaning.

A backend pass must preserve:

- observable return/failure behavior
- declared effects
- mutation permissions
- memory safety assumptions
- profile restrictions
- debug contract behavior where enabled
- source mapping for diagnostics, profilers, and debuggers

If a backend cannot explain how a transformation preserves the core meaning, it
is not stable-ready.

## Relationship To Agents

Agents may help write surface Hum.

Agents do not define core Hum.

Agent-generated code must pass through:

```text
parse -> check -> resolve -> type -> lower -> test/fuzz/prove/bench
```

The compiler should hand agents the formal core facts through `hum graph`,
diagnostics, and generated obligations.

## First Executable Slice

The first executable Hum should run only this:

```text
task add(a: Int, b: Int) -> Int {
  ensures:
    result == a + b

  does:
    return a + b
}
```

Then:

```text
task divide(a: Int, b: Int) -> Result Int, MathError {
  needs:
    b != 0

  fails when:
    b is zero

  does:
    if b == 0 {
      fail MathError.divide_by_zero
    }

    return a / b
}
```

Then:

```text
task count_completed(tasks: List Task) -> UInt {
  cost:
    time: O(tasks)
    space: O(1)
    check: compile

  does:
    change count: UInt = 0

    for each task in tasks {
      if task.done {
        set count = count + 1
      }
    }

    return count
}
```

If these cannot be parsed, checked, lowered, interpreted, tested, and explained,
Hum is not ready for bigger promises.

## Open Questions

1. Should `does:` start as a strict expression language with friendly keywords,
   or allow controlled phrases that lower only when unambiguous?
2. Does Milestone 1 include `Text` and `Bytes`, or only numeric and record values?
3. Are `maybe` and `Result` built-in forms at first, or library types with
   compiler knowledge?
4. How much local ownership checking belongs in the first executable core?
5. What is the smallest useful effect checker?
6. Should debug contract checks be interpreted first, or emitted as generated
   Hum tests?
7. Which backend proves the core fastest: interpreter, Cranelift, or Rust
   lowering?

## Acceptance Gate

A feature can enter stable Hum only when this document can answer:

```text
What core operation does it lower to?
What types does it require?
What effects can it create?
What profiles allow or forbid it?
What diagnostics explain misuse?
What graph nodes represent it?
What tests, fuzzers, proofs, or benchmarks protect it?
```

If those answers are missing, the feature remains experimental.

## Brutal Assessment

Hum should be warm at the surface and cold in the core.

The source can read like a careful engineer explaining intent. The core must read
like a small machine for promises, effects, state, failure, and control flow.

That is how Hum stays friendly without becoming fuzzy.
Session AM attaches one internal open row tail to this unchanged callable type
for the single local relationship. Application substitutes a closed multiset
of exact resolver-owned `change` occurrence IDs and preserves duplicates and
aliases. Normalized label spelling and the alpha-stable `row0` tail name are
comparison evidence, never semantic identity. The row is not runtime handling
or an ownership/authority fact.
