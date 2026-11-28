# CPU local EqCache

This candidate ports only the proven local equivalence-class storage change
into an independent clean LLVM source tree. The compiler uses no GPU hook,
GroupScope, statistics registry, query oracle, timing or JSON observer.
`source.lock.json` identifies the source archive and exact two-file patch.

The original GroupByComplexity comparator, recursive comparisons, comparison
and union order, stable sort and identity grouping are unchanged. Two caches
local to each GroupByComplexity invocation use an indexed partition instead
of allocating native tree nodes. Only the operations consumed at that site
are exposed; this is not a general replacement for EquivalenceClasses.

The compiler selects CPU storage by default. `THEOSMAKE_SCEV_EQCACHE=cpu`
explicitly selects it; `off`, an empty value or any other explicit value
selects native storage. Selection is read once per process. Other former
research variables, including the statistics path, are not read by this code.
No user environment is changed.

Before the uint32 index domain would overflow, the complete current partition
is rebuilt into native storage, then the current original union is applied.
The cache uses native storage for its remaining lifetime. No SCEV graph is
walked or retained beyond the original invocation. Allocation failure follows
LLVM's existing OOM policy; it is not advertised as a recoverable condition.

## Validation completed

The production build and finite semantic suite ran successfully on 2026-11-28.
The suite passed 16 unit processes and eight selections of the 142-case real
SCEV probe, including patch apply/undo/failure controls. Workspace evidence is
`.work/llvm-cpu/tests/semantic-20261128-033448/results.json`; the production
compiler SHA256 is recorded in `docs/CPU-0.1.2.md`. This is not an arbitrary-input
or device-execution proof, and complete make timing has not shown stable gains.

`Test-CpuEqCache.ps1` must run while its caller holds `Invoke-CpuWindow.ps1`.
It writes a new evidence directory and refuses to overwrite one.

- Header units use actual addresses of separate object arrays, an independent
  label model and complete native partitions. Normal and small domains
  (0/1/8/20/40) exercise absent identities, path compression, reversed leaders,
  native reconstruction and operation after capacity fallback. Four concurrent
  independent caches test process selection and local lifetime.
- Separate child processes check default, cpu, off, empty, unknown, old count
  and old oracle values, with both serial and four-thread units. Two more
  child units request a legacy statistics file and require no file be written.
- The retained 142-case probe and verified real IR are copied verbatim from
  the historical semantic fixture. They invoke the complete original static
  routine through an identical test-only wrapper appended to two full TU
  copies. Original native plus seven production selections must agree on all
  real roots, aliases, complete input/output identities and final order.
  Getter functions exist only in the copied wrapper, never production source.
- Apply/undo, duplicate apply, wrong source and an injected failure after header
  installation check the guarded two-file transaction on owned copies.

The script also records source, compiler and linked-library identities and
checks them after execution. This is finite semantic validation. It does not
establish compilation speed, arbitrary input correctness or OOM recovery.
Historical 142×8 research evidence does not substitute for running these new
production-header tests. A real-object and full-Theos validation is separate.
