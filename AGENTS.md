see logs across harnesses on code style, preferences, or whenever you're missing context.

All TUI work:
1. Verify the real TUI with a Tachikoma recording or, if a still is enough, a screenshot. Inspect the result for visual quality before sharing it or calling the work complete: https://kahliburke.github.io/Tachikoma.jl/dev/recording
2. Maintain the machine's max refresh rate. For the M1 Max MBP, that's 60 fps: https://kahliburke.github.io/Tachikoma.jl/dev/performance
3. Export `.tach` recordings to H.264 MP4 for review and share screenshots as PNG. Never make the raw `.tach` the only artifact.

Embed PNG proofs inline (use an image-returning tool such as `read` in the Pi terminal). Follow each preview with a descriptive Markdown link to the full-size PNG for opening and zooming.

Use absolute, URL-encoded `file://` targets for local artifact links. Show the URI only if the client cannot open labeled links or the user asks for it. In Ghostty, use ⌘-click (⇧⌘-click if the TUI captures the mouse).

Julia 1.12+ ships with juliac, a tool for ahead-of-time (AOT) compilation of Julia programs into standalone native binaries. Tachikoma apps can be compiled this way, producing executables that launch instantly with no JIT warmup.
https://kahliburke.github.io/Tachikoma.jl/dev/juliac

Do not write or expand repository documentation unless the user explicitly asks for it. Put all scratch notes, temporary scripts, and verification artifacts in a system temp directory (`mktemp -d`) outside the checkout, never under `.git/`.

Work directly in the existing `main` checkout. Do not create branches or worktrees. Once an existing feature branch is merged, remove its worktree and delete the merged branch locally and on the remote. Do not discard unmerged work.

Commit after every feature or change, especially after proving that it works.

Write pure, composable Julia code.
Manually verify with screenshots and/or videos using https://kahliburke.github.io/Tachikoma.jl/dev/recording when doing terminal work, do the eqv for UI for web work.
Don't write tests, verify through live terminal usage using chatgpt subscription on the latest luna model on max thinking.
Any values that you find yourself creating constant for should be configurable in a setting and visible to the user, in Julia the common practice is a TOML file.


When writing julia code, read:
https://docs.julialang.org/en/v1/manual/style-guide/
https://docs.julialang.org/en/v1/manual/performance-tips/
https://docs.julialang.org/en/v1/manual/memory-management/
https://docs.julialang.org/en/v1/manual/profile/
https://docs.julialang.org/en/v1/manual/stacktraces/

Replace repeated filename prefixes with a folder. Each folder has a lowercase namesake file and a matching representative type:

 ```text
   Terminal/
     terminal.jl  # defines Terminal, composes any usage that requires mixing other files here.
     workspace.jl
     voice.jl
 ```

Use a short verb or an established Julia name. Let argument types distinguish behavior. Reuse `read`, `parse`, `show`, `step`, and other existing verbs when their contracts fit. Use `!` for argument mutation and `is…` or `has…` for predicates. Use descriptive domain names, lowercase function names, and helpers without leading underscores. Leave generic arguments unannotated unless the method needs the constraint.

Instead of `_trade_price`, `_quote_price` use dispatching and use data (via structs/types) as the differentiator:

```julia
price(trade::Trade) = trade.price
price(book::Quote) = midprice(book.bid, book.ask)
```

Prefer pure, generic, composable functions with one responsibility. Derive behavior from inputs rather than assumptions. Do not invent limits or defaults; expose necessary policy choices as configuration. Keep I/O at the boundary and represent expected outcomes as data, without defensive guards, early returns, throws, or try/catch.
Good function names are verb based, easily composable, and feel natural additions to Julia's Base methods. They should work with many types, and are named such that the function name + types.. tell you what's going on, i.e. add(float, float) tells you you're adding 2 floats together. If function is composed of mulitple words, then decompose it, so instead of trade_price(price), this can be decomposed to trade(p::Price).
Constructors should be be cased the same as the struct that they're constructing.

Default to dataflow programming and have the structs and constructors do most of the heavy lifting.
Every if/else branching needs to be provably impossible to construct without dispatch, they should only be reserved for "business logic" operations.
Do not wrap code just to fit an 80-character line limit or any other fixed width. Break lines only when it improves readability or clarifies structure.

Be terse. Assume expert users. Keep benchmark write-ups to the results table alone.
In UI, omit filler, placeholders, repeated branding, and redundant view labels; prefer recognizable icons with accessible names.
Prefer commands/diffs over long explanations.
Keep diffs tight. Do not reformat or clean up unrelated code.
Reduce lines by simplifying design, not by compressing code.
Use low-level constructors like new{typeof(...)} only in the minimal inner-constructor boundary that actually needs them.
Use `!` for functions that mutate an argument, regardless of what they return. Compute decisions as values and apply mutations at the boundary. Return useful results; use `nothing` for side-effect-only operations and omit it when already implicit.
Prioritize elegance and simplicity: concise idiomatic Julia, simple data expressions over stateful loops, no abstract fields, no speculative abstractions.
Prioritize non-verbosity and information density.
Preserve caller types with zero, one, oftype, promote, and promote_type.
Keep storage concrete with type parameters; avoid fields typed as Number or AbstractVector. Each type parameter should serve dispatch, storage, or an invariant.
Put data first. Put a callable first only to support do-block syntax.
Follow Julia keyword conventions: dims= for dimensions, init= for reductions, and lt=, by=, and rev= for sorting. Use a tuple for multiple dimensions where natural.
Zero allocations during loops, prealloc
No type instabilities (@code_warntype)
Target static compatibility
Minimize function arguments; pass structs, unpack only at lowest level; no NamedTuple wrappers
Code must be clear from hydrological, mathematical, and CS perspectives
Never hardcode Float64: no literal 0.0 or 1.0 in kernels or constructors. Use zero(grid), one(grid), convert(FT, 1//2), or rational literals
Minimize allocation; favor inline computation
Dispatch over conditionals: use Julia's type system and multiple dispatch instead of if/else branching. Backend-specific code goes in ext/ extensions, not if branches in src/

## Julia source token budget

Keep `src/**/*.jl` strictly below **100,000 tokens**. Count each file separately with `o200k_base`, including comments and strings. Check before committing source changes; the count includes tracked and non-ignored new Julia files:

```sh
uv run --no-project --with tiktoken==0.12.0 python scripts/source_tokens.py
```

If a feature cannot be made small enough without sacrificing readability, simplify existing code elsewhere in the same change until the total is back under budget. Large, human-readable refactors are welcome if they preserve the plug-in architecture, information hiding, axiomatic design, and all other project requirements. Do not minify code or move it out of `src/` to meet the budget.
