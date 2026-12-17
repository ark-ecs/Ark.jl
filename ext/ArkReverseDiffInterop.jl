
module ArkReverseDiffInterop

using Ark, ReverseDiff

Ark._is_exception_readonly(::Type{<:ReverseDiff.TrackedReal}) = true

end
