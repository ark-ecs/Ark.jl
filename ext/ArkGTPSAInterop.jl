
module ArkGTPSAInterop

using Ark, GTPSA

Ark._is_exception_readonly(::Type{<:GTPSA.TPS}) = true

end
