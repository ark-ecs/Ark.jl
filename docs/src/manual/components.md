# Components

Components contain the data associated to an [Entity](@ref Entities),
i.e. their properties or state variables.

## Component types

Components are distinguished by their type, and each entity can only have
one component of a certain type.

In Ark, any type can be used as a component.
However, it is highly recommended to use immutable types,
because mutable objects are usually allocated on the heap in Julia,
which defeats Ark's claim of high performance.
Mutable types are disallowed by default, but can be enabled when constructing a [`World`](@ref)
by the optional argument `allow_mutable` of the [world constructor](@ref World).

## Accessing components

Although the majority of the logic in an application that uses Ark will be performed in [Queries](@ref),
it may be necessary to access components for a particular entity.
One or more components of an entity can be accessed via [get_components](@ref get_components(::World, ::Entity, ::Tuple)):

```@meta
DocTestSetup = quote
    using Ark

    struct Position
        x::Float64
        y::Float64
    end
    struct Velocity
        dx::Float64
        dy::Float64
    end
    struct Health
        value::Float64
    end

    world = World(Position, Velocity, Health)
    entity = new_entity!(world, (Position(0, 0), Velocity(0, 0)))
end
```

```jldoctest; output = false
(pos, vel) = get_components(world, entity, (Position, Velocity))

# output

(Position(0.0, 0.0), Velocity(0.0, 0.0))
```

Alternatively, you can get and check for components via indexing on an entity handle:

```jldoctest; output = false
we = world[entity]
pos = we[Position]
pos, vel = we[(Position, Velocity)]

has_pos = Position in we
has_pos_vel = (Position, Velocity) in we

# output

true
```

Similarly, the components of an entity can be overwritten by new values via [set_components!](@ref set_components!(::World, ::Entity, ::Tuple)) or by indexing:

```jldoctest; output = false
set_components!(world, entity, (Position(0, 0), Velocity(1,1)))
# or via handle
we = world[entity]
we[Position] = Position(0, 0)
we[(Position, Velocity)] = (Position(0, 0), Velocity(1, 1))

# output

(Position(0.0, 0.0), Velocity(1.0, 1.0))
```

## Adding and removing components

A feature that makes ECS particularly flexible and powerful is the ability to
add components to and remove them from entities at runtime.
This works similar to component access and can be done via [`add_components!`](@ref) and [`remove_components!`](@ref):

```jldoctest; output = false
entity = new_entity!(world, ())

add_components!(world, entity, (Position(0, 0), Velocity(1,1)))
remove_components!(world, entity, (Velocity,))

# output

```

Note that adding an already existing component or removing a missing one results in an error.

Also note that it is more efficient to add/remove multiple components at once instead of one by one.
To allow for efficient exchange of components (i.e. add some and remove others in the same operation),
[`exchange_components!`](@ref) can be used:


```jldoctest; output = false
entity = new_entity!(world, (Position(0, 0), Velocity(1,1)))

exchange_components!(world, entity; 
    add    = (Health(100),),
    remove = (Position, Velocity),
)

# output

```

For manipulating entities in batches, [`add_components!`](@ref), [`remove_components!`](@ref) and [`exchange_components!`](@ref)
come with versions that take a filter instead of a single entity as argument.
See chapter [Batch operations](@ref) for details.

## [Default component storages](@id component-storages)

Components are stored in [archetypes](@ref Architecture),
with the values for each component type stored in a separate array-like column.
For these columns, Ark offers storage types for both CPU anf GPU computing by default.

### CPU Storages

#### In-Memory Storages

- **Vector storage** stores components in a simple vector per column. This is the default.

- **[`StructArray`](@ref) storage** stores components in an SoA data structure similar to  
  [StructArrays](https://github.com/JuliaArrays/StructArrays.jl).  
  This allows access to field vectors in [queries](@ref Queries), enabling SIMD-accelerated,  
  vectorized operations and increased cache-friendliness if not all of the component's fields are used.
  [`StructArray`](@ref) storage has some limitations:  
  - Not allowed for mutable components.
  - Not allowed for components without fields, like labels and primitives.
  - ≈10-20% runtime overhead for component operations and entity creation.
  - Slower component access with [get_components](@ref get_components(::World, ::Entity, ::Tuple)) and [set_components!](@ref set_components!(::World, ::Entity, ::Tuple)).

#### Sparse storage

Sparse storage keeps component values in entity-keyed sparse sets. Lookup and
mutation use entity identity rather than the entity's row in a table. Queries
use entity-based views, so iteration remains consistent when tables or rows
change. Ark's existing archetype and filter behavior is preserved, while sparse
query access can be slower than dense storage.

Select sparse storage with the `sparse` component trait:

```jldoctest; output = false
world = World(
    Position => (sparse=true,),
    Velocity => (storage=StructArray,),
    Health,
)

# output

World(entities=0, comp_types=(Position, Velocity, Health))
```

The named-tuple form accepts `sparse` and `storage`; omitted traits use their
defaults. `sparse=true` uses `Vector` values by default. It can be combined with
`storage=Vector` or `storage=StructArray` to select the sparse value container.
`storage = Sparse` is the direct equivalent of the default sparse Vector storage.
Other storage modes cannot be combined with `sparse=true`. Components and
`Relation{T}` declarations can use bare types for default storage or the
`Component => traits` form for custom traits. Use raw storage types such as
`storage = Vector` or `storage = StructArray`; the `Component => Storage{T}` and
`storage = Storage{T}` forms are not supported.
As with dense StructArray storage, fieldless and mutable components are not
supported when `storage=StructArray` is used as the sparse value container.

### GPU Storages

#### Unified Memory Storages

- **[`GPUVector`](@ref) storage** stores components using unified memory for mixed CPU/GPU operations. [`GPUVector`](@ref) is compatible with CUDA.jl, Metal.jl, oneAPI.jl or OpenCL.jl, and with a device-less CPU backend. Mutable components are not allowed.

- **[`GPUStructArray`](@ref) storage** stores components in an SoA data structure similar to  
  [StructArrays](https://github.com/JuliaArrays/StructArrays.jl) using unified memory for mixed CPU/GPU operations. [`GPUVector`](@ref) is compatible with CUDA.jl, Metal.jl, oneAPI.jl or OpenCL.jl, and with a device-less CPU backend. The same limitations of [`StructArray`](@ref) storage apply.

## Storage Selection

The storage mode can be selected per component type by specifying the storage type in the `storage` trait during world construction.

```jldoctest; output = false
world = World(
    Position => (storage = Vector,),
    Velocity => (storage = StructArray,),
    Health,
)

# output

World(entities=0, comp_types=(Position, Velocity, Health))
```

The default is `Vector` if no storage mode is specified:

```jldoctest; output = false
world = World(
    Position,
    Velocity => (storage = StructArray,),
)

# output

World(entities=0, comp_types=(Position, Velocity))
```

To use the [`GPUVector`](@ref) or the [`GPUStructArray`](@ref) storage, also the GPU backend must be specified (which can be either `:CUDA`, `:Metal`, `:oneAPI` or `:OpenCL`) depending on the GPU, as shown below:

```julia
using CUDA

world = World(
    Position => (storage = GPUVector{:CUDA},),
    Velocity => (storage = GPUStructArray{:CUDA},),
)
```

The additional `:CPU` backend stores the components in plain `Vector`s and requires no GPU package.
It is useful to run and test GPU-shaped code on machines without a device:

```jldoctest; output = false
world = World(
    Position => (storage = GPUVector{:CPU},),
    Velocity => (storage = GPUStructArray{:CPU},),
)

# output

World(entities=0, comp_types=(Position, Velocity))
```

## [User-defined component storages](@id new-component-storages)

New storage modes can be created by the user. The new storage must be a one-indexed subtype of `AbstractVector` and must implement its required interface along with some optional methods. A complete example of a custom type is this one:

```jldoctest; output = false
struct WrappedVector{C} <: AbstractVector{C}
    v::Vector{C}
end
WrappedVector{C}() where C = WrappedVector{C}(Vector{C}())

Base.size(w::WrappedVector) = size(w.v)
Base.getindex(w::WrappedVector, i::Integer) = getindex(w.v, i)
Base.setindex!(w::WrappedVector, v, i::Integer) = setindex!(w.v, v, i)
Base.empty!(w::WrappedVector) = empty!(w.v)
Base.resize!(w::WrappedVector, i::Integer) = resize!(w.v, i)
Base.sizehint!(w::WrappedVector, i::Integer) = sizehint!(w.v, i)
Base.pop!(w::WrappedVector) = pop!(w.v)

world = World(
    Position => (storage = WrappedVector,),
    Velocity => (storage = StructArray,),
)

# output

World(entities=0, comp_types=(Position, Velocity))
```

All the methods in the example need to be defined, along with the empty constructor.
