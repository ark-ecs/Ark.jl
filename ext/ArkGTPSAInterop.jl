
module ArkGTPSAInterop

using Ark, GTPSA

# `GTPSA.TPS` (and its aliases `TPS64`, `TPS128`, ...) is a mutable wrapper whose
# fields are pointers into the GTPSA C library's power-series memory: reading a
# TPS through a `Const` column exposes no writable state to the user. The attested
# entry is the *family* (`TPS{N,T}` is parameterized by an order `N` the user
# picks at run time, so instantiations cannot be listed in advance) and Ark
# matches it with `<:`. Done in `__init__` so the registration re-runs when the
# cached extension image is loaded into a user process, and under Ark's lock,
# which readers of the set hold too.
function __init__()
    lock(Ark._READONLY_ATTESTED_LOCK) do
        push!(Ark._READONLY_ATTESTED, GTPSA.TPS)
    end
end

end
