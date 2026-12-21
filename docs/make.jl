using ConstraintCommons
using Documenter

makedocs(;
    root = @__DIR__,
    modules = [ConstraintCommons],
    sitename = "ConstraintCommons.jl",
    remotes = nothing,
    checkdocs = :exports,
    format = Documenter.HTML(prettyurls = false, edit_link = nothing, repolink = nothing),
    pages = [
        "Getting started" => "index.md",
        "API reference" => "reference.md",
    ],
)
