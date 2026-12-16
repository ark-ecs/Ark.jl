
module ArkGTPSAInterop

using Ark, GTPSA

# `GTPSA.TPS` (and its aliases `TPS64`, `TPS128`, ...) is a mutable wrapper whose fields are
# pointers into the GTPSA C library's power-series memory: reading a TPS through a `Const`
# column exposes no writable state to the user. The signature is the *family* (`TPS{N,T}` is
# parameterized by an order `N` the user picks at run time, so instantiations cannot be listed
# in advance), and defining it is all the registration needs: it is part of this module, hence
# of the cached image, and it is a method, which is the store Ark's admission test reads.
Ark._is_attested(::Type{<:GTPSA.TPS}) = true

end
