
module ArkGTPSAInterop

using Ark, GTPSA

function Ark._is_exception_readonly(::Type{<:GTPSA.TPS})
    return true
end

end
