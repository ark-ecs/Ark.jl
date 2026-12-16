
module ArkReverseDiffInterop

using Ark, ReverseDiff

# `ReverseDiff.TrackedReal` mutates itself only as private bookkeeping of the AD tape: a
# `Const` column of TrackedReal-valued components exposes nothing writable. The signature is
# the *family* (`TrackedReal` is a nested UnionAll), so every user instantiation matches it,
# and defining it is all the registration needs: it is part of this module, hence of the
# cached image, and it is a method, which is the store Ark's admission test reads.
Ark._is_attested(::Type{<:ReverseDiff.TrackedReal}) = true

end
