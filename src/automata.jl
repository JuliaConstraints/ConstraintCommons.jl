"""Abstract interface shared by finite languages used by JuliaConstraints."""
abstract type AbstractLanguage end

"""
    AbstractAutomaton

An abstract interface for automata used in Julia Constraints packages. Requirements:
- `accept(a<:AbstractAutomaton, word)`: return `true` if `a` accepts `word`.
"""
abstract type AbstractAutomaton <: AbstractLanguage end

"""
    LanguageDistanceWorkspace

Reusable dynamic-programming buffers for [`language_distance`](@ref). A workspace
is mutable and must belong to a single task or trajectory while it is being used.
"""
mutable struct LanguageDistanceWorkspace{L, E}
    language::L
    current::Vector{Int}
    following::Vector{Int}
    transitions::E
    start::Int
    finish::BitVector
end
# Preserve capacity, not a snapshot of the language. Read the live topology
# on every call so edits between evaluations cannot leave a stale index.
mutable struct _Scratch{B}
    @atomic busy::Bool
    buffers::Union{Nothing, B}
    _Scratch{B}() where {B} = new{B}(false, nothing)
end

const _Frontiers{S} = Tuple{Dict{S, Int}, Dict{S, Int}}
_allocate(::Type{_Frontiers{S}}) where {S} = (Dict{S, Int}(), Dict{S, Int}())

function _with_scratch(f, pool::_Scratch{B}) where {B}
    # Concurrent and nested callers each need their own temporary storage.
    if !(@atomicreplace pool.busy false=>true).success
        return f(_allocate(B))
    end
    try
        buffers = pool.buffers
        if isnothing(buffers)
            buffers = _allocate(B)
            pool.buffers = buffers
        end
        return f(buffers)
    finally
        @atomic pool.busy = false
    end
end

const _IndexedCosts{S, T} = Tuple{
    Dict{S, Int}, LanguageDistanceWorkspace{Nothing, Vector{Tuple{Int, T, Int}}}}
function _allocate(::Type{_IndexedCosts{S, T}}) where {S, T}
    scratch = LanguageDistanceWorkspace(
        nothing, Int[], Int[], Tuple{Int, T, Int}[], 1, BitVector())
    return Dict{S, Int}(), scratch
end

"""
    Automaton{S, T, F <: Union{S, Vector{S}, Set{S}}} <: AbstractAutomaton

A minimal implementation of a deterministic automaton structure.
"""
struct Automaton{S, T, F <: Union{S, Vector{S}, Set{S}}} <: AbstractAutomaton
    states::Dict{Tuple{S, T}, S}
    start::S
    finish::F
    costs::_Scratch{_IndexedCosts{S, T}}
end
function Automaton{S, T, F}(states, start, finish) where {S, T, F}
    Automaton{S, T, F}(states, start, finish, _Scratch{_IndexedCosts{S, T}}())
end
function Automaton(states::Dict{Tuple{S, T}, S}, start::S, finish::F) where {S, T, F}
    Automaton{S, T, F}(states, start, finish)
end

"""
    at_end(a::Automaton, s)

Internal method used by `accept` with `Automaton`.
"""
at_end(a::Automaton{S, T, S}, s) where {S, T} = s == a.finish

at_end(a, s) = s ∈ a.finish

"""
    accept(a::Union{Automaton, MDD}, w)

Return `true` if `a` accepts the word `w` and `false` otherwise.
"""
function accept(a::Automaton, w)
    s = a.start
    for c in w
        s = get(a.states, (s, c), nothing)
        isnothing(s) && return false
    end
    return at_end(a, s)
end

"""Finite automaton preserving every transition, including equal-label alternatives.

No epsilon transitions are implicit. `finish` is an explicit collection of states.
The ICN Language layer uses exactly the same operations as for a DFA.
"""
struct NondeterministicAutomaton{S, T} <: AbstractAutomaton
    transitions::Vector{Tuple{S, T, S}}
    start::S
    finish::Set{S}
    costs::_Scratch{_IndexedCosts{S, T}}
end
function NondeterministicAutomaton{S, T}(transitions, start, finish) where {S, T}
    NondeterministicAutomaton{S, T}(
        transitions, start, finish, _Scratch{_IndexedCosts{S, T}}())
end
function NondeterministicAutomaton(
        transitions::Vector{Tuple{S, T, S}}, start::S, finish::Set{S}) where {S, T}
    NondeterministicAutomaton{S, T}(transitions, start, finish)
end
function NondeterministicAutomaton(
        transitions::AbstractVector{Tuple{S, T, S}}, start::S, finish) where {S, T}
    return NondeterministicAutomaton{S, T}(collect(transitions), start, Set{S}(finish))
end
function accept(a::NondeterministicAutomaton, word)
    return _with_scratch(a.costs) do buffers
        indices, scratch = buffers
        _index!(indices, scratch, a)
        return _automaton_cost(word, scratch, true) == 0
    end
end

"""
    language_distance(language, word)

Return a non-negative distance whose zero set is the language accepted by `language`.
The generic language interface falls back to the exact Boolean distance.
"""
language_distance(language::AbstractLanguage, word) = Int(!accept(language, word))

"""
    language_distance_workspace(language)

Allocate reusable buffers sized for `language`. Construct one workspace per
parallel solver trajectory, then pass it to `language_distance`. The workspace
also indexes the language topology; rebuild it after mutating the transition
containers.
"""
function language_distance_workspace(a::Union{
        Automaton{S, T}, NondeterministicAutomaton{S, T}}) where {S, T}
    scratch = LanguageDistanceWorkspace(
        a, Int[], Int[], Tuple{Int, T, Int}[], 1, BitVector())
    return _index!(Dict{S, Int}(), scratch, a)
end

_edge(edge::Pair) = (first(edge)[1], first(edge)[2], last(edge))
_edge(edge::Tuple) = edge
_edges(a::Automaton) = a.states
_edges(a::NondeterministicAutomaton) = a.transitions
_final(a::Automaton, state) = at_end(a, state)
_final(a::NondeterministicAutomaton, state) = state in a.finish

function _index!(indices, scratch, a)
    empty!(indices)
    indices[a.start] = 1
    edges = resize!(scratch.transitions, length(_edges(a)))
    for (i, edge) in enumerate(_edges(a))
        s, label, t = _edge(edge)
        src = get!(indices, s, length(indices) + 1)
        dst = get!(indices, t, length(indices) + 1)
        edges[i] = (src, label, dst)
    end
    n = length(indices)
    resize!(scratch.current, n)
    resize!(scratch.following, n)
    resize!(scratch.finish, n)
    for (state, index) in indices
        scratch.finish[index] = _final(a, state)
    end
    return scratch
end

function language_distance(a::Union{Automaton, NondeterministicAutomaton}, word)
    return _with_scratch(a.costs) do buffers
        indices, scratch = buffers
        _index!(indices, scratch, a)
        return _automaton_cost(word, scratch, false)
    end
end

function language_distance(
        automaton::Union{Automaton, NondeterministicAutomaton},
        word,
        workspace::LanguageDistanceWorkspace
)
    isequal(workspace.language, automaton) || throw(ArgumentError(
        "the language-distance workspace belongs to another automaton",
    ))
    return _automaton_cost(word, workspace, false)
end

function _automaton_cost(word, workspace, exact)
    current = workspace.current
    following = workspace.following
    fill!(current, typemax(Int))
    @inbounds current[workspace.start] = 0
    for symbol in word
        fill!(following, typemax(Int))
        reachable = false
        @inbounds for (source, label, destination) in workspace.transitions
            source_cost = current[source]
            source_cost == typemax(Int) && continue
            mismatch = exact ? !(label == symbol) : label != symbol
            exact && mismatch && continue
            cost = source_cost + Int(mismatch)
            if cost < following[destination]
                following[destination] = cost
                reachable = true
            end
        end
        reachable || return exact ? 1 : length(word) + 1
        current, following = following, current
    end
    distance = typemax(Int)
    @inbounds for index in eachindex(current, workspace.finish)
        workspace.finish[index] && (distance = min(distance, current[index]))
    end
    return distance == typemax(Int) ? (exact ? 1 : length(word) + 1) : distance
end

# SECTION - Test Items for Automata
@testitem "Automata" tags=[:automata] begin
    states = Dict(
        (:a, 0) => :a,
        (:a, 1) => :b,
        (:b, 1) => :c,
        (:c, 0) => :d,
        (:d, 0) => :d,
        (:d, 1) => :e,
        (:e, 0) => :e
    )
    start = :a
    finish_a = :e
    finish_b = [:d, :e]
    a = Automaton(states, start, finish_a)
    b = Automaton(states, start, finish_b)

    @test accept(a, [0, 0, 1, 1, 0, 0, 1, 0, 0])
    @test !accept(a, [1, 1, 1, 0, 1])
    @test accept(b, [0, 0, 1, 1, 0, 0, 1, 0, 0])
    @test !accept(b, [1, 1, 1, 0, 1])
    @test language_distance(a, [0, 0, 1, 1, 0, 0, 1, 0, 0]) == 0
    @test language_distance(a, [0, 0, 1, 1, 0, 1, 1, 0, 0]) > 0
    workspace = language_distance_workspace(a)
    @test language_distance(a, [0, 0, 1, 1, 0, 0, 1, 0, 0], workspace) == 0
    @test language_distance(a, [0, 0, 1, 1, 0, 1, 1, 0, 0], workspace) > 0
    for size in 1:5, word in Iterators.product(ntuple(_ -> (0, 1), size)...)
        values = collect(word)
        @test iszero(language_distance(a, values, workspace)) == accept(a, values)
    end
    other = Automaton(copy(states), start, finish_a)
    @test_throws ArgumentError language_distance(other, [0], workspace)
end

@testitem "Live language scratch storage" begin
    dfa = Automaton(Dict((1, 0) => 1, (1, 1) => 2), 1, [2])
    nfa = NondeterministicAutomaton([(1, 0, 1), (1, 0, 2), (1, 1, 2)], 1, [2])
    mdd = MDD([Dict((i, 0) => i + 1) for i in 1:3])
    listed = MDD([(1, 0, 2), (2, 0, 3), (3, 0, 4)])
    function check(language, word)
        indexed = language_distance_workspace(language)
        cost = language_distance(language, word)
        @test cost == language_distance(language, word, indexed)
        @test accept(language, word) == iszero(cost)
        @test (@allocated language_distance(language, word)) == 0
        @test (@allocated accept(language, word)) == 0
    end
    for language in (dfa, nfa, mdd, listed)
        for word in (Int[], [0], [1, 1], [0, 0, 0], [0, 1, 0])
            check(language, word)
        end
    end

    # Edits between calls must be visible even when the edge count is unchanged.
    dfa.states[(1, 0)] = 2
    @test language_distance(dfa, [0]) == 0
    empty!(dfa.finish)
    @test language_distance(dfa, [0]) == 2
    nfa.transitions[2] = (1, 0, 3)
    @test !accept(nfa, [0])
    push!(nfa.finish, 3)
    @test accept(nfa, [0])
    mdd.states[2][(2, 1)] = 3
    @test language_distance(mdd, [0, 1, 0]) == 0

    # A nested call cannot reuse the outer traversal's live costs.
    nested = (language_distance(nfa, [0]) for _ in 1:3)
    @test language_distance(nfa, nested) == 0
    @test_throws ErrorException language_distance(nfa, (error("stop") for _ in 1:2))
    check(nfa, [0, 1])
    tasks = [Threads.@spawn language_distance(nfa, fill(0, k)) for k in 1:8]
    @test all(iszero, fetch.(tasks))
end
