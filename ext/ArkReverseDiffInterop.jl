
module ArkReverseDiffInterop

using Ark, ReverseDiff

function Ark._is_exception_readonly(::Type{<:ReverseDiff.TrackedReal})
    return true
end

end
