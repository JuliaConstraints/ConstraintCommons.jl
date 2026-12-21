module LanguageCases

using ConstraintCommons

# Exactly one change (the final symbol) accepts the test word.
function language(::Val{:dfa}, n)
    Automaton(
        Dict((1, 0) => 1, (1, 1) => 2, (2, 0) => 1, (2, 1) => 2), 1, [2])
end
function language(::Val{:nfa}, n)
    NondeterministicAutomaton(
        [(1, 0, 1), (1, 1, 1), (1, 1, 2)], 1, [2])
end
language(::Val{:mdd}, n) = MDD([Dict((i, Int(i == n)) => i + 1) for i in 1:n])
language(::Val{:transition}, n) = MDD([(i, Int(i == n), i + 1) for i in 1:n])

automatic(ctx) = language_distance(ctx.model, ctx.word)
indexed(ctx) = language_distance(ctx.model, ctx.word, ctx.workspace)
accepts(ctx) = accept(ctx.model, ctx.word)
first_distance(ctx) = language_distance(language(ctx.kind, length(ctx.word)), ctx.word)

function make_case(params)
    operation = getproperty(@__MODULE__, Symbol(params["operation"]))
    kind = Val(Symbol(params["kind"]))
    n = Int(params["size"])
    function prepare()
        model = language(kind, n)
        word = zeros(Int, n)
        workspace = language_distance_workspace(model)
        language_distance(model, word)
        accept(model, word)
        return (; kind, model, word, workspace)
    end
    function verify(ctx, result)
        expected = operation === accepts ? false : 1
        result === expected && all(iszero, ctx.word) || return false
        witness = copy(ctx.word)
        witness[end] = 1
        return accept(ctx.model, witness) && iszero(language_distance(ctx.model, witness))
    end
    return (; prepare, operation, verify)
end

end
