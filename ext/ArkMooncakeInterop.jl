module ArkMooncakeInterop

using Ark, Mooncake

# `Const(T)` runs the admission walk, which allocates and reflects on the type graph. Mooncake
# differentiates the whole query build -- the `Const` column is created inside the function being
# differentiated -- so tracing that walk fails. Nothing of the gradient flows through it: it reads
# types, not data, and returns a bits value. `@zero_adjoint` registers it as a primitive call, so
# Mooncake runs it and stops. Requires Mooncake >= 0.5; on 0.4 this extension loads and does
# nothing, and `Const` under Mooncake fails as it used to.
if isdefined(Mooncake, Symbol("@zero_adjoint"))
    Mooncake.@zero_adjoint Mooncake.DefaultCtx Tuple{typeof(Ark.Const), Type}
end

end
