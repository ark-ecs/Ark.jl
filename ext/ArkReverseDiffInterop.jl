
module ArkReverseDiffInterop

using Ark, ReverseDiff

# `ReverseDiff.TrackedReal` mutates itself only as private bookkeeping of the AD
# tape: a `Const` column of TrackedReal-valued components exposes nothing
# writable. The attested entry is the *family* (`TrackedReal` is a nested
# UnionAll): Ark matches it with `<:`, so every user instantiation is covered.
# Done in `__init__` so the registration re-runs when the cached extension image
# is loaded into a user process (effects of the module body happen only in the
# compiling process), and under Ark's lock, which readers of the set hold too.
function __init__()
    lock(Ark._READONLY_ATTESTED_LOCK) do
        push!(Ark._READONLY_ATTESTED, ReverseDiff.TrackedReal)
    end
end

end
