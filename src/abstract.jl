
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
    IsA

Special relation component marking inheritance (a Flecs-style `IsA`).

Declare it as a relation in the [`World`](@ref) constructor, e.g.
`World(Position, Health, Damage, Relation{IsA})`, and attach it with the usual
relation syntax, e.g. `new_entity!(world, (Position(0, 0), IsA() => prototype))`.

Entities inherit components from their `IsA` target (transitively, nearest
ancestor first). Inherited component values are stored only on the target, so
children share them without duplicating data. A component present on the
entity itself shadows the inherited value; adding a component with
[`add_components!`](@ref) creates such a shadow, removing it falls back to
the inherited value.

Inheritance is resolved by [`get_components`](@ref) and
[`has_components`](@ref), and by query/filter matching for components given
via `with=` (and negated via `without=`/`exclusive`). Inherited values are
read-only through the entity API: [`set_components!`](@ref) rejects them, so
mutate the prototype or shadow the component instead. Query iteration does
not yet yield inherited components as columns; access them with
`get_components` inside the loop.

Registered filters are not supported in worlds declaring `Relation{IsA}`.
IsA chains must be acyclic; setting a target that would create a cycle
throws an `ArgumentError`.
"""
struct IsA end

"""
    Storage{T}

Marks component types for using `T` as a [storage](@ref component-storages) in the
world constructor. Built-in storages include `Vector`, `StructArray`, `GPUVector`
and `GPUStructArray`.

If, during world construction, the storage mode is not specified, it defaults to `Storage{Vector}`.

In `StructArray` storages, mutable components are not allowed.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
world = World(
    Position,
    Velocity => Storage{StructArray},
)

# output

World(entities=0, comp_types=(Position, Velocity))
```
"""
struct Storage{T<:AbstractVector} end
