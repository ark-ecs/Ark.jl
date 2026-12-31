
abstract type _AbstractWorld end

abstract type _AbstractStructArray{C,CS<:NamedTuple,N} <: AbstractVector{C} end

"""
    Relation{T}

Marks `T` as a relation component during [`World`](@ref) construction.

# Example

```jldoctest; setup = :(using Ark), output = false
struct Joint
    stiffness::Float64
end

world = World(Relation{Joint})

# output

World(entities=0, comp_types=(Joint))
```
"""
struct Relation{T} end

"""
    Storage{T}

Storage mode wrapper used internally by Ark. In the world constructor, specify
the [storage](@ref component-storages) type directly, for example
`Component => (storage = Vector,)`. Built-in storages include `Vector`,
`StructArray`, `GPUVector` and `GPUStructArray`. Sparse storage can be selected
with `Component => (sparse=true,)` or `Component => (storage = Sparse,)`. When
`sparse=true` is combined with `storage=Vector` or `storage=StructArray`, that
type is used for the sparse value container.

If, during world construction, the storage mode is not specified, it defaults to `Vector`.

In `StructArray` storages, mutable components are not allowed.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
world = World(
    Position,
    Velocity => (storage = StructArray,),
)

# output

World(entities=0, comp_types=(Position, Velocity))
```
"""
struct Storage{T<:AbstractVector} end
