module ArkMooncakeInterop

using Ark, Mooncake

Mooncake.@zero_adjoint Mooncake.DefaultCtx Tuple{typeof(Ark.Const),Type}

end
