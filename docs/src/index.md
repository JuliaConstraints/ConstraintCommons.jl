# ConstraintCommons.jl

ConstraintCommons provides shared operations for domains, language constraints
and models. After installing the package with `import Pkg; Pkg.add("ConstraintCommons")`,
build a deterministic automaton from a transition dictionary, an initial state
and a collection of accepting states.

## Check a sequence and measure repairs

The following language accepts binary words ending in one. Each transition
maps a pair of state and symbol to the next state.

```@example language
using ConstraintCommons

edges = Dict((1, 0) => 1, (1, 1) => 2, (2, 0) => 1, (2, 1) => 2)
machine = Automaton(edges, 1, [2])
@assert accept(machine, [1, 0, 1])
@assert !accept(machine, [1, 0, 0])
@assert language_distance(machine, [1, 0, 0]) == 1
[language_distance(machine, word) for word in ([1], [1, 0], [1, 0, 1])]
```

For these automata the distance counts the minimum number of symbol changes
needed to accept a word of the same length. When no path of that length
can reach an accepting state, the distance is the word length plus one.
An arbitrary implementation of `AbstractLanguage` may use the Boolean fallback.

## Nondeterministic and layered languages

Multiple destinations may share one source and symbol. A transition-list
diagram also requires a single root, terminal and consistent layer depths.

```@example alternatives
using ConstraintCommons

paths = [(1, 0, 2), (1, 0, 3), (2, 0, 4), (3, 1, 4)]
machine = NondeterministicAutomaton(paths, 1, [4])
diagram = MDD(paths)
for model in (machine, diagram)
    @assert accept(model, [0, 1])
    @assert language_distance(model, [1, 1]) == 1
end
@assert !accept(diagram, [0])
```

A nonempty diagram penalizes an incorrect length by the absolute difference
from its depth plus one. An empty layered diagram uses the word length.

## Storage and concurrent calls

In this development version the first distance call creates reusable storage
inside the language. Later evaluations reuse its capacity and read current
transitions and final states. Changing the topology between evaluations can
grow the buffers. The language objects have a new internal layout, so rebuild
them from source data when upgrading from a previous binary serialization.

Automatic calls on the same language can overlap. A concurrent or recursive
call that encounters busy storage allocates private temporary buffers. Do not
mutate the language while any operation is reading it.

For a fixed topology, callers may build a separate transition index per task
and pass it explicitly. Rebuild that index after changing transitions or
final states. A single index cannot be used concurrently.

```@example language
index = language_distance_workspace(machine)
word = [0, 1, 0]
@assert language_distance(machine, word, index) == 1
edges[(1, 0)] = 2
index = language_distance_workspace(machine)
@assert language_distance(machine, [0], index) == language_distance(machine, [0]) == 0
```

The performance catalog in `perf/scenarios.toml` separates construction
with the first distance call, repeated automatic evaluation, explicit
index reuse and acceptance checks. Allocation counts depend on the
iterator and on the concrete state and label types.

## Identity and reuse

Equality and hashing ignore temporary storage. Wrappers of the same type
using identical transition containers, initial state and final-state data
compare equal even if only one has been used. Copying a transition dictionary
or vector creates a separate definition, even when the entries match.
An explicit index may serve another wrapper of the same definition.
Never use `===` to decide whether two wrappers describe the same language.
