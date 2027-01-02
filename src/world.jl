
@generated function _normalize_relations(values::CT, ::Val{Mode}) where {CT<:Tuple,Mode}
    types = _to_types(fieldtypes(CT))
    comps, rels = Expr[], Expr[]
    for i in eachindex(types)
        if types[i] <: Pair{<:Any,Entity}
            if Mode === :type
                push!(rels, :(values[$i]))
            else
                push!(rels, :($(_pair_first_type(types[i])) => values[$i].second))
            end
            push!(comps, :(values[$i].first))
        else
            push!(comps, :(values[$i]))
        end
    end
    return :(($(comps...),), ($(rels...),))
end

@generated function _components_are_types(values::Tuple)
    types = _to_types(fieldtypes(values))
    c = 0
    for t in types
        if t == DataType || t == Pair{DataType,Entity}
            c += 1
        end
    end
    if c == length(types)
        return true
    elseif c == 0
        return false
    else
        throw(ArgumentError("components must be either all values or all types."))
    end
end

"""
    const zero_entity::Entity

The reserved zero [`Entity`](@ref) value.
Can be used to represent "no entity"/"nil".
"""
const zero_entity::Entity = _new_entity(1, 0)

const _no_entity::Entity = _new_entity(0, 0)

const _empty_relations::Vector{Pair{Int32,Entity}} = Vector{Pair{Int32,Entity}}()

struct _WorldPool{M}
    relations::Vector{Pair{Int32,Entity}}
    cleanup_relations::Vector{Pair{Int32,Entity}}
    entities::Vector{Entity}
    tables::Vector{UInt32}
    batches::Vector{_BatchTable{M}}
    mask::_MutableMask{M}
    bit_indices::Vector{Int}
end

function _WorldPool{M}() where {M}
    return _WorldPool(
        Vector{Pair{Int32,Entity}}(),
        Vector{Pair{Int32,Entity}}(),
        Vector{Entity}(),
        Vector{UInt32}(),
        Vector{_BatchTable{M}}(),
        _MutableMask{M}(),
        Int[],
    )
end

mutable struct _WorldStorage{CS<:Tuple,RT,S,L}
    const _storages::S
    const _empty_storages::L
end

mutable struct _WorldState{M,K}
    const _dispatch::_ErasedDispatch
    const _entities::Vector{_EntityIndex}
    const _targets::BitVector
    const _relations::Vector{_ComponentRelations}
    const _archetypes::Vector{_Archetype{M}}
    const _archetypes_hot::Vector{_ArchetypeHot{M}}
    const _relation_archetypes::Vector{UInt32}
    const _tables::Vector{_Table}
    const _table_masks::Vector{_Mask{M}}
    const _last_table::_LastTable{M}
    const _index::_ComponentIndex{M}
    const _registry::_ComponentRegistry
    const _entity_pool::_EntityPool
    const _lock::_Lock
    const _graph::_Graph{M}
    const _resources::Dict{DataType,Any}
    const _event_manager::_EventManager{M}
    const _cache::_Cache{M,K}
    const _pool::_WorldPool{M}
    const _initial_capacity::Int
end

"""
    World{Storage<:_WorldStorage, State<:_WorldState}

The World is the central storage for [entities](@ref Entities),
[components](@ref Components) and [resources](@ref Resources).

See the constructor [World](@ref World) for details.
"""
struct World{Storage<:_WorldStorage,State<:_WorldState} <: _AbstractWorld
    _stores::Storage
    _state::State
end

_schema_storage_types(::Type{<:_WorldStorage{CS}}) where {CS} = CS
_schema_component_types(::Type{<:_WorldStorage{CS}}) where {CS} =
    Tuple{map(S -> Type{_component_type(S)}, fieldtypes(CS))...}
_schema_relation_indices(::Type{<:_WorldStorage{CS,RT}}) where {CS,RT} =
    _active_bit_indices(_Mask{length(RT)}(RT))
_schema_relation_types(::Type{<:_WorldStorage{CS,RT}}) where {CS,RT} =
    Tuple{map(i -> _component_type(fieldtypes(CS)[i]), _schema_relation_indices(_WorldStorage{CS,RT}))...}

_is_boxed(::Type{<:_WorldStorage{CS,RT,S}}) where {CS,RT,S} = S === Memory{Any}

function _storage_ref(sym::Symbol, @nospecialize(Storage::Type{<:_WorldStorage}), i::Int)
    if _is_boxed(Storage)
        A = fieldtype(_schema_storage_types(Storage), i)
        T = _storage_container_type(A)
        return :((@inbounds $sym._storages[$i])::$T)
    end
    return :($sym._storages.$i)
end

function _empty_ref(sym::Symbol, @nospecialize(Storage::Type{<:_WorldStorage}), i::Int)
    if _is_boxed(Storage)
        A = fieldtype(_schema_storage_types(Storage), i)
        return :((@inbounds $sym._empty_storages[$i])::$A)
    end
    return :($sym._empty_storages.$i)
end

_world_storage(::Type{<:World{world_storage}}) where {world_storage<:_WorldStorage} = world_storage

_world_storage_types(::Type{W}) where {W<:World} = _schema_storage_types(_world_storage(W))

_world_component_types(::Type{W}) where {W<:World} = _schema_component_types(_world_storage(W))

_world_relation_types(::Type{W}) where {W<:World} = _schema_relation_types(_world_storage(W))

function _component_index(world_storage::Type{<:_WorldStorage}, TargetType::Type)
    CS = _schema_storage_types(world_storage)
    return _component_index(CS, TargetType)
end

_storage(world::World) = getfield(world, :_stores)

_state(world::World) = getfield(world, :_state)

Base.@assume_effects :foldable function _world_type_params(comp_types::Tuple)
    raw_types = map(arg -> arg.first, comp_types)
    types = map(_unwrap_relation_type, raw_types)
    storages = map(arg -> arg.second, comp_types)
    relation_types = map(_unwrap_relation_type, filter(_declares_relation, raw_types))
    return (Tuple{types...}, Tuple{storages...}, Tuple{relation_types...})
end

function _storage_from_traits(traits::NamedTuple, default_storage=Storage{Vector})
    unknown = setdiff(keys(traits), (:storage, :sparse))
    isempty(unknown) || throw(ArgumentError("unknown component trait(s): $(join(unknown, ", "))"))

    has_sparse = haskey(traits, :sparse)
    sparse = get(traits, :sparse, false)
    sparse isa Bool || throw(ArgumentError("the sparse component trait must be a Bool"))
    has_storage = haskey(traits, :storage)

    # `sparse=true` selects the sparse value container. With no explicit `storage`
    # it defaults to Vector, independent of the world's default (dense) storage,
    # which only applies to non-sparse components.
    if sparse && !has_storage
        return Storage{_SparseStorage{Vector}}
    end

    storage = has_storage ? traits.storage : default_storage
    if has_storage && storage isa Type && storage <: Storage
        throw(ArgumentError("component storage must be specified as a raw storage type, for example storage = Vector"))
    end
    if storage isa Type && storage <: AbstractVector && !(storage <: Storage)
        storage = Storage{storage}
    end
    storage isa Type && storage <: Storage ||
        throw(ArgumentError("component storage must be an AbstractVector storage type"))

    if storage === Storage{Sparse}
        has_sparse && !sparse && throw(ArgumentError("storage = Sparse requires sparse=true"))
        return Storage{_SparseStorage{Vector}}
    elseif sparse
        if storage === Storage{Vector}
            return Storage{_SparseStorage{Vector}}
        elseif storage === Storage{StructArray}
            return Storage{_SparseStorage{StructArray}}
        else
            throw(ArgumentError("sparse=true supports only Vector or StructArray value containers, got $storage"))
        end
    end
    return storage
end

_normalize_world_spec(arg::Pair{<:Type,<:NamedTuple}, default_storage::Type{<:Storage}=Storage{Vector}) =
    arg.first => _storage_from_traits(arg.second, default_storage)
_normalize_world_spec(arg::Type, default_storage::Type{<:Storage}=Storage{Vector}) = arg => default_storage

const _WorldComponentSpec = Union{Type,Pair{<:Type,<:NamedTuple}}

"""
    World(
        comp_types::Union{Type,Pair{<:Type,<:NamedTuple}}...;
        initial_capacity::Int=16,
        allow_mutable::Bool=false,
        boxed::Bool=false,
    )

Creates a new, empty [`World`](@ref) for the given component types.

All component types that will be used with the world must be specified.
This allows Ark to use Julia's compile-time method generation to achieve the best performance.

Components can be declared by type to use the default [storage mode](@ref component-storages),
or as `Component => traits` with a named tuple for custom traits such as
`Position => (sparse=true,)` and `Velocity => (storage=StructArray,)`.
Relation components can likewise be declared as [`Relation{T}`](@ref Relation)
or `Relation{T} => traits`. The `storage` trait takes the storage type directly,
for example `storage = Vector`. The `Component => Storage{T}` and
`storage = Storage{T}` forms are not supported. With `sparse=true`, `storage`
can select the `Vector` or `StructArray` value container.

Additional arguments can be used to allow mutable component types (forbidden by default and discouraged),
to choose an initial capacity for entities in [archetypes](@ref Architecture) and to choose a world mode
to trade runtime performance for compilation time.

# Arguments

  - `comp_types`: The component types used by the world.
  - `initial_capacity`: Initial capacity for entities in each archetype and in the entity index.
  - `allow_mutable`: Allows mutable components. Use with care, as all mutable objects are heap-allocated in Julia.
  - `boxed`: Useful to trade runtime performance for a lower compilation cost: `false` (default) allows for better runtime performance,
    but the generated code and the time to compile it grows with the number of component types. If `true`, compilation mostly stops
    depending on how many component types a world declares, at the price of worse runtime performance.

# Examples

A World where all components use the default storage mode:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
world = World(
    Position,
    Velocity,
)

# output

World(entities=0, comp_types=(Position, Velocity))
```

A World with individually configured storage modes:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
world = World(
    Position => (storage = StructArray,),
    Velocity => (storage = StructArray,),
    Health => (storage = Vector,),
)

# output

World(entities=0, comp_types=(Position, Velocity, Health))
```

A World with a sparse component and a trait-configured dense component:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
world = World(
    Position => (sparse=true,),
    Velocity => (storage=StructArray,),
    Health,
)

# output

World(entities=0, comp_types=(Position, Velocity, Health))
```
"""
function World(
    comp_types::_WorldComponentSpec...;
    initial_capacity::Int=16,
    allow_mutable=false,
    boxed::Bool=false,
)
    normalized = map(_normalize_world_spec, comp_types)
    types, storages, relation_types = _world_type_params(normalized)
    _World_from_types(
        Val{types}(),
        Val{storages}(),
        Val{relation_types}(),
        Val(allow_mutable),
        Val(boxed),
        initial_capacity,
    )
end

"""
    new_entity!(world::World, values::Tuple)::Entity

Creates a new [`Entity`](@ref) with the given component values. Types are inferred from the values.

# Arguments

    - `world::World`: The `World` instance to use.
    - `values::Tuple`: Component values for the entity, including inline relation pairs like `(Position(0, 0), ChildOf() => parent)`.

  - `defaults::Tuple`: A tuple of default values for initialization, like `(Position(0, 0), Velocity(1, 1))`.

# Examples

Create an entity with components:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
entity = new_entity!(world, (Position(0, 0), Velocity(1, 1)))

# output

Entity(5, 0)
```

Create an entity with components and relationships:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
entity = new_entity!(world, (Position(0, 0), ChildOf() => parent))

# output

Entity(5, 0)
```
"""
Base.@constprop :aggressive @inline function new_entity!(
    world::World,
    values::Tuple;
    _unchecked=false,
)
    values, relations = _normalize_relations(values, Val(:value))
    rel_types, targets = _relation_types_and_targets(relations)

    world_state = _state(world)
    world_storage = _storage(world)
    entity, table_id =
        _new_entity!(world_state, world_storage, Val{typeof(values)}(), values, rel_types, targets, Val(_unchecked))

    _fire_new_entity_events!(world_state, entity, table_id, relations)
    return entity
end

@inline function _fire_new_entity_events!(
    world_state::_WorldState,
    entity::Entity,
    table_id::UInt32,
    relations::Tuple,
)
    has_entity_obs = _has_observers(world_state._event_manager, OnCreateEntity)
    has_rel_obs = !isempty(relations) && _has_observers(world_state._event_manager, OnAddRelations)
    if has_entity_obs || has_rel_obs
        table = world_state._tables[table_id]
        mask = world_state._archetypes_hot[table.archetype].mask
        if has_entity_obs
            _fire_create_entity(world_state._event_manager, entity, mask)
        end
        if has_rel_obs
            _fire_create_entity_relations(world_state._event_manager, entity, mask)
        end
    end
    return nothing
end

"""
    copy_entity!(
        world::World,
        entity::Entity;
        add::Tuple=(),
        remove::Tuple=(),
        mode=:copy,
    )

Copies an [`Entity`](@ref), optionally adding and/or removing components.

Mutable and non-isbits components are shallow copied by default. This can be changed with the `mode` argument.

# Arguments

  - `world`: The `World` instance to query.
  - `entity::Entity`: The entity to copy.
  - `add::Tuple`: Components to add, like `add=(Health(0),ChildOf() => parent)`.
  - `remove::Tuple`: Component types to remove, like `remove=(Position,Velocity)`.
  - `mode::Tuple`: Copy mode for mutable and non-isbits components. Modes are :ref, :copy, :deepcopy.

# Examples

Simple copy of an entity:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
entity1 = copy_entity!(world, entity)

# output

Entity(5, 0)
```

Copy an entity, adding and removing some components in the same operation:

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
entity2 = copy_entity!(world, entity;
    add=(Health(100),),
    remove=(Position, Velocity),
)

# output

Entity(5, 0)
```
"""
@inline Base.@constprop :aggressive function copy_entity!(
    world::World, entity::Entity;
    add::Tuple=(), remove::Tuple=(),
    mode::Symbol=:copy,
    _unchecked::Bool=false,
)
    add, relations = _normalize_relations(add, Val(:value))
    world_state = _state(world)
    world_storage = _storage(world)
    if isempty(add) && isempty(remove) && isempty(relations)
        return @inline _copy_entity!(world_state, world_storage, entity, Val(mode), Val(_unchecked))
    end
    rel_types, targets = _relation_types_and_targets(relations)
    return @inline _copy_entity!(
        world_state,
        world_storage,
        entity,
        Val{typeof(add)}(),
        add,
        _valtuple(remove),
        rel_types, targets,
        Val(mode),
        Val(_unchecked),
    )
end

"""
    remove_entity!(world::World, entity::Entity)

Removes an [`Entity`](@ref) from the [`World`](@ref).

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
remove_entity!(world, entity)

# output

```
"""
Base.@constprop :aggressive function remove_entity!(world::World, entity::Entity; _unchecked::Bool=false)
    return _remove_entity!(_state(world), _storage(world), entity, Val(_unchecked))
end

@generated function _remove_all_component_data!(
    world_state::_WorldState,
    stores::Storage,
    table::_Table,
    index::_EntityIndex,
    entity::Entity,
)::Nothing where {Storage<:_WorldStorage}
    CS = _schema_storage_types(Storage)
    inline_jtable = fieldcount(CS) <= 10

    remove_exprs = Expr[]
    for i in 1:fieldcount(CS)
        storage = _storage_ref(:stores, Storage, i)
        call =
            inline_jtable ?
            :(@inline _remove_component_data!($storage, index.table, index.row, entity)) :
            :(_remove_component_data!($storage, index.table, index.row, entity))
        push!(remove_exprs, :(
            if _get_bit(arch_mask, $i)
                $call
            end
        ))
    end

    quote
        arch_mask = @inbounds world_state._archetypes_hot[table.archetype].mask
        $(Expr(:block, remove_exprs...))
        return nothing
    end
end

@generated function _remove_entity!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,Unchecked}
    CS = _schema_storage_types(Storage)
    world_has_rel = _has_relations(_schema_relation_types(Storage))

    unrolled_call = :(@inline _remove_all_component_data!(world_state, stores, table, index, entity))
    loop_call = quote
        for comp in archetype.components
            _swap_remove_in_column_for_comp!(world_state, stores, comp, index.table, index.row, entity)
        end
    end
    if _is_boxed(Storage)
        remove_block = loop_call
    elseif fieldcount(CS) <= 32
        remove_block = unrolled_call
    else
        remove_block = quote
            if length(archetype.components) << 3 >= $(fieldcount(CS))
                $unrolled_call
            else
                $loop_call
            end
        end
    end

    check_expr = Unchecked ? :() : :(
        if !is_alive(world_state, entity)
            throw(ArgumentError("can't remove a dead entity"))
        end
    )

    quote
        $check_expr
        _check_locked(world_state)

        @inbounds index = world_state._entities[entity._id]
        @inbounds table = world_state._tables[index.table]
        @inbounds archetype = world_state._archetypes[table.archetype]

        has_entity_obs = _has_observers(world_state._event_manager, OnRemoveEntity)
        has_rel_obs = _has_relations(archetype) && _has_observers(world_state._event_manager, OnRemoveRelations)
        if has_entity_obs || has_rel_obs
            _lock(world_state._lock)
            if has_entity_obs
                _fire_remove_entity(world_state._event_manager, entity, archetype.mask)
            end
            if has_rel_obs
                _fire_remove_entity_relations(world_state._event_manager, entity, archetype.mask)
            end
            _unlock(world_state._lock)
        end

        swapped = _swap_remove!(table.entities._data, index.row)

        # Only operate on storages for components present in this archetype
        $remove_block

        if swapped
            @inbounds swap_entity = table.entities[index.row]
            @inbounds world_state._entities[swap_entity._id] = index
        end

        _recycle(world_state._entity_pool, entity)

        $(world_has_rel ?
          :(
            if world_state._targets[entity._id]
                _cleanup_archetypes(world_state, stores, entity)
                world_state._targets[entity._id] = false
            end
        ) :
          (:(nothing))
        )

        return nothing
    end
end

"""
    get_components(world::World, entity::Entity, comp_types::Tuple)

Get the given components for an [`Entity`](@ref).
Components are returned as a tuple.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
pos, vel = get_components(world, entity, (Position, Velocity))

# output

(Position(0.0, 0.0), Velocity(0.0, 0.0))
```
"""
@inline Base.@constprop :aggressive function get_components(
    world::World,
    entity::Entity,
    comp_types::Tuple;
    _unchecked::Bool=false,
)
    return @inline _get_components(_state(world), _storage(world), entity, _valtuple(comp_types), Val(_unchecked))
end

"""
    has_components(world::World, entity::Entity, comp_types::Tuple)::Bool

Returns whether an [`Entity`](@ref) has all given components.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
has = has_components(world, entity, (Position, Velocity))

# output

true
```
"""
@inline Base.@constprop :aggressive function has_components(
    world::World,
    entity::Entity,
    comp_types::Tuple;
    _unchecked::Bool=false,
)
    return @inline _has_components(_state(world), _storage(world), entity, _valtuple(comp_types), Val(_unchecked))
end

"""
    set_components!(world::World, entity::Entity, values::Tuple)

Sets the given component values for an [`Entity`](@ref). Types are inferred from the values.
The entity must already have all these components.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
set_components!(world, entity, (Position(0, 0), Velocity(1, 1)))

# output

(Position(0.0, 0.0), Velocity(1.0, 1.0))
```
"""
@inline Base.@constprop :aggressive function set_components!(
    world::World,
    entity::Entity,
    values::Tuple;
    _unchecked::Bool=false,
)
    return @inline _set_components!(
        _state(world),
        _storage(world),
        entity,
        Val{typeof(values)}(),
        values,
        Val(_unchecked),
    )
end

"""
    get_relations(world::World, entity::Entity, relations::Tuple)

Get the relation targets for components of an [`Entity`](@ref).
Targets are returned as a tuple.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
parent, = get_relations(world, entity, (ChildOf,))

# output

(Entity(2, 0),)
```
"""
@inline Base.@constprop :aggressive function get_relations(
    world::World,
    entity::Entity,
    comp_types::Tuple;
    _unchecked::Bool=false,
)
    return @inline _get_relations(_state(world), _storage(world), entity, _valtuple(comp_types), Val(_unchecked))
end

"""
    set_relations!(world::World, entity::Entity, relations::Tuple)

Sets relation targets for the given components of an [`Entity`](@ref).
The entity must already have all these relationship components.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
set_relations!(world, entity, (ChildOf => parent,))

# output

(Entity(2, 0),)
```
"""
@inline Base.@constprop :aggressive function set_relations!(
    world::World,
    entity::Entity,
    relations::Tuple;
    _unchecked::Bool=false,
)
    rel_types, targets = _relation_types_and_targets(relations)
    return @inline _set_relations!(_state(world), _storage(world), entity, rel_types, targets, Val(_unchecked))
end

"""
    add_components!(world::World, entity::Entity, values::Tuple)

Adds the given component values to an [`Entity`](@ref). Types are inferred from the values.

Relation pairs like `(ChildOf() => parent,)` can be included in the values.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
add_components!(world, entity, (Health(100),))

# output

```
"""
@inline Base.@constprop :aggressive function add_components!(
    world::World,
    entity::Entity,
    values::Tuple;
    _unchecked::Bool=false,
)
    values, relations = _normalize_relations(values, Val(:value))
    rel_types, targets = _relation_types_and_targets(relations)
    return @inline _exchange_components!(_state(world), _storage(world), entity, Val{typeof(values)}(), values, (),
        rel_types, targets,
        Val(_unchecked), Val(:add))
end

"""
    remove_components!(world::World, entity::Entity, comp_types::Tuple)

Removes the given components from an [`Entity`](@ref).

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
remove_components!(world, entity, (Position, Velocity))

# output

```
"""
@inline Base.@constprop :aggressive function remove_components!(
    world::World,
    entity::Entity,
    comp_types::Tuple;
    _unchecked::Bool=false,
)
    return @inline _exchange_components!(
        _state(world),
        _storage(world),
        entity,
        Val{Tuple{}}(),
        (),
        _valtuple(comp_types),
        (), (), Val(_unchecked), Val(:remove),
    )
end

"""
    exchange_components!(
        world::World,
        entity::Entity;
        add::Tuple=(),
        remove::Tuple=(),
    )

Adds and removes components on an [`Entity`](@ref). Types are inferred from the add values.

Inline relation pairs like `ChildOf() => parent` can be included in `add`.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
exchange_components!(world, entity;
    add=(Health(100),),
    remove=(Position, Velocity),
)

# output

```
"""
@inline Base.@constprop :aggressive function exchange_components!(
    world::World,
    entity::Entity;
    add::Tuple=(),
    remove::Tuple=(),
    _unchecked::Bool=false,
)
    add, relations = _normalize_relations(add, Val(:value))
    rel_types, targets = _relation_types_and_targets(relations)
    return @inline _exchange_components!(
        _state(world),
        _storage(world),
        entity,
        Val{typeof(add)}(),
        add,
        _valtuple(remove),
        rel_types, targets,
        Val(_unchecked), Val(:exchange),
    )
end

"""
    get_resource(world::World, res_type::Type{T})::T

Get the resource of type `T` from the world.
"""
function get_resource(world::World, res_type::Type{T})::T where T
    get_resource(_state(world), res_type)
end

function get_resource(state::_WorldState, res_type::Type{T})::T where T
    getindex(state._resources, res_type)::T
end

"""
    has_resource(world::World, res_type::Type{T})::Bool

Check if a resource of type `T` is in the world.
"""
function has_resource(world::World, res_type::Type)::Bool
    has_resource(_state(world), res_type)
end

function has_resource(state::_WorldState, res_type::Type)
    res_type in keys(state._resources)
end

"""
    add_resource!(world::World, res::T)::T

Add the given resource to the world.
Returns the newly added resource.
"""
function add_resource!(world::World, res::T)::T where T
    add_resource!(_state(world), res)
end

function add_resource!(state::_WorldState, res::T)::T where T
    has_resource(state, T) && throw(ArgumentError(lazy"World already contains a resource of type $T"))
    setindex!(state._resources, res, T)
    return res
end

"""
    set_resource!(world::World, res::T)::T

Overwrites an existing resource in the world.
Returns the newly overwritten resource.
"""
function set_resource!(world::World, res::T)::T where T
    set_resource!(_state(world), res)
end

function set_resource!(state::_WorldState, res::T)::T where T
    !has_resource(state, T) && throw(ArgumentError(lazy"World does not contain a resource of type $T"))
    setindex!(state._resources, res, T)
    return res
end

"""
    remove_resource!(world::World, res_type::Type{T})::T

Remove the resource of type `T` from the world.
Returns the removed resource.
"""
function remove_resource!(world::World, res_type::Type{T}) where T
    remove_resource!(_state(world), res_type)
end

function remove_resource!(state::_WorldState, res_type::Type{T}) where T
    res = pop!(state._resources, res_type)
    return res::T
end

"""
    is_alive(world::World, entity::Entity)::Bool

Returns whether an [`Entity`](@ref) is alive.
"""
function is_alive(world::World, entity::Entity)::Bool
    return is_alive(_state(world), entity)
end

function is_alive(state::_WorldState, entity::Entity)
    return _is_alive(state._entity_pool, entity)
end

"""
    is_locked(world::World)::Bool

Returns whether the world is currently [locked](@ref world-lock) for modifications.
"""
function is_locked(world::World)::Bool
    return is_locked(_state(world))
end

function is_locked(state::_WorldState)
    return _is_locked(state._lock)
end

"""
    emit_event!(world::World, event::Event, entity::Entity, components::Tuple=())

Emits a custom event for the given [`Event`](@ref), [`Entity`](@ref) and optional components.
The entity must have the given components. The entity can be the reserved [`zero_entity`](@ref).

  - `world::World`: The [`World`](@ref) to emit the event.
  - `event::Event`: The [`Event`](@ref) to emit.
  - `entity::Entity`: The [`Entity`](@ref) to emit the event for.
  - `components::Tuple=()`: The component types to emit the event for. Optional.

# Example

```jldoctest; setup = :(using Ark; include(string(dirname(pathof(Ark)), "/docs.jl"))), output = false
emit_event!(world, OnCollisionDetected, entity, (Position, Velocity))

# output

```
"""
@inline Base.@constprop :aggressive function emit_event!(
    world::W,
    event::Event,
    entity::Entity,
    components::Tuple=(),
) where {W<:World}
    if event._id <= _EVENT_MANAGER_INITIAL_CAPACITY
        throw(ArgumentError("only custom events can be emitted manually"))
    end
    world_state = _state(world)
    if !_has_observers(world_state._event_manager, event)
        return
    end
    _emit_event!(world_state, _storage(world), event, entity, _valtuple(components))
    return nothing
end

"""
    reset!(world::World)

Removes all entities and resources from the world, and un-registers all observers.
Does NOT free reserved memory or remove archetypes.

Can be used to run systematic simulations without the need to re-allocate memory for each run.
Accelerates re-populating the world by a factor of 2-3.
"""
function reset!(world::W) where {W<:World}
    world_state = _state(world)
    world_storage = _storage(world)
    _check_locked(world_state)

    resize!(world_state._entities, 1)
    resize!(world_state._targets, 1)
    _reset!(world_state._entity_pool)
    _reset!(world_state._lock)
    _reset!(world_state._event_manager)
    _reset!(world_state._cache)

    for table in world_state._tables
        archetype = world_state._archetypes[table.archetype]
        for comp in archetype.components
            _remove_component_entities!(world_state, world_storage, comp, table.entities)
        end
        empty!(table)
        _clear!(table.filters[])
        for comp in archetype.components
            _clear_component_data!(world_state, world_storage, comp, table.id)
        end
    end

    for archetype in world_state._archetypes
        _reset!(archetype)
    end

    empty!(world_state._resources)
    return nothing
end

function Base.show(io::IO, world::World{world_storage}) where {world_storage<:_WorldStorage}
    CT = _schema_component_types(world_storage)
    comp_types = fieldtypes(CT)
    type_names = join(map(_format_type, comp_types), ", ")
    world_state = _state(world)
    entities = sum(length(table.entities) for table in world_state._tables)
    print(io, "World(entities=$entities, comp_types=($type_names))")
end

@generated function _World_from_types(
    ::Val{CS},
    ::Val{StorageModes},
    ::Val{RelationTypes},
    ::Val{MUT},
    ::Val{BOXED},
    initial_capacity::Int,
) where {CS<:Tuple,StorageModes<:Tuple,RelationTypes<:Tuple,MUT,BOXED}
    types = fieldtypes(CS)
    storage_val_types = fieldtypes(StorageModes)
    allow_mutable = MUT::Bool
    relation_flags = Bool[_is_relation_type(T, RelationTypes) for T in types]
    relation_indices = tuple(Int[i for (i, is_relation) in enumerate(relation_flags) if is_relation]...)

    for (T, mode) in zip(types, storage_val_types)
        if !isconcretetype(T)
            throw(
                ArgumentError("can't use $(nameof(T)) as component as it is not a concrete type"),
            )
        end
        if !(mode <: Storage)
            throw(
                ArgumentError(
                    "$(nameof(mode)) is not a valid storage mode, must be Storage{T<:AbstractVector}",
                ),
            )
        end
        uses_struct_array = mode <: Storage{StructArray} ||
                            mode <: Storage{_SparseStorage{StructArray}} ||
                            mode <: Storage{<:GPUStructArray}
        if uses_struct_array && fieldcount(T) == 0
            throw(
                ArgumentError("can't use $(mode) for $(nameof(T)) because it has no fields"),
            )
        end
    end

    # Immutability checks
    for (T, mode) in zip(types, storage_val_types)
        if ismutabletype(T)
            if mode <: Storage{StructArray} ||
               mode <: Storage{_SparseStorage{StructArray}} ||
               mode <: Storage{<:GPUStructArray}
                throw(
                    ArgumentError("Component type $(nameof(T)) must be immutable because it uses StructArray storage"),
                )
            elseif !allow_mutable
                throw(ArgumentError("Component type $(nameof(T)) must be immutable unless 'allow_mutable' is used"))
            end
        end
    end

    _storage_types = Vector{Any}(undef, length(types))
    for i in 1:length(types)
        _storage_types[i] = _storage_type(storage_val_types[i], types[i])
    end

    storage_tuple_type = Tuple{_storage_types...}
    if BOXED
        preamble = quote
            comp_types = $(_type_vector(CS))
            storage_modes = $(_type_vector(StorageModes))
            relation_flags = $relation_flags
        end
        storage_container_type = Memory{Any}
        empty_container_type = Memory{Any}
        storage_values = :(_new_columns_vector(storage_modes, comp_types))
        empty_values = :(_new_empties_vector(storage_modes, comp_types))
    else
        preamble = quote
            comp_types = $(_type_vector(CS))
            relation_flags = $relation_flags
        end
        storage_container_type = Tuple{map(_storage_container_type, _storage_types)...}
        empty_container_type = Tuple{_storage_types...}
        storage_values = Expr(
            :tuple,
            Expr[:(_new_component_columns($(storage_val_types[i]), $(types[i]))) for i in eachindex(types)]...,
        )
        empty_values = Expr(
            :tuple,
            Expr[:(_new_component_empty($(storage_val_types[i]), $(types[i]))) for i in eachindex(types)]...,
        )
    end
    register_call = :(_register_components!(registry, comp_types, relation_flags))
    relations_vec = :(_new_component_relations_vector(relation_flags))

    M = max(1, cld(length(types), 64))
    relation_bits = _Mask{M}(relation_indices...).bits
    K = length(relation_indices)
    start_mask = _Mask{M}()
    dispatch_expr = :(_ErasedDispatch($(BOXED ? length(types) : 0)))
    world_storage_type = _WorldStorage{
        storage_tuple_type,relation_bits,storage_container_type,empty_container_type,
    }
    world_state_type = _WorldState{M,K}
    return quote
        $preamble
        registry = _ComponentRegistry()
        $register_call
        graph = _Graph{$(M)}()
        index = _EntityIndex[_EntityIndex(typemax(UInt32), 0)]
        sizehint!(index, initial_capacity)
        targets = BitVector((false,))
        sizehint!(targets, initial_capacity)

        node = graph.nodes[$start_mask]

        stores = $world_storage_type($storage_values, $empty_values)

        world_state = $world_state_type(
            $dispatch_expr,
            index,
            targets,
            $relations_vec,
            [_Archetype(UInt32(1), node, $start_mask, UInt32(1))],
            [_ArchetypeHot($start_mask, UInt32(1))],
            Vector{UInt32}(),
            [_new_table(UInt32(1), UInt32(1), 0, _empty_relations)],
            _Mask{$M}[$start_mask],
            _LastTable{$M}(_Mask{$M}(), UInt32(1)),
            _ComponentIndex{$(M)}($(length(types))),
            registry,
            _EntityPool(max(UInt32(initial_capacity), UInt32(1024))),
            _Lock(),
            graph,
            Dict{DataType,Any}(),
            _EventManager{$(M)}(),
            _Cache{$M,$K}(),
            _WorldPool{$M}(),
            initial_capacity,
        )

        $(World{world_storage_type,world_state_type})(
            stores,
            world_state,
        )
    end
end

@generated function _get_component_columns(stores::_WorldStorage{CS}, ::Type{C}) where {CS<:Tuple,C}
    index = _component_index(CS, C)
    return _storage_ref(:stores, stores, index)
end

@generated function _get_component_empty(stores::_WorldStorage{CS}, ::Type{C}) where {CS<:Tuple,C}
    index = _component_index(CS, C)
    return _empty_ref(:stores, stores, index)
end

@generated function _initialize_sparse_component!(
    ::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    entity::Entity,
) where {CS}
    call_exprs = Expr[]
    for i in 1:fieldcount(CS)
        if fieldtypes(CS)[i] <: Sparse
            push!(call_exprs, :(_sparse_ensure_entity!($(_storage_ref(:stores, stores, i)), entity)))
        else
            push!(call_exprs, Expr(:block))
        end
    end
    return _generate_component_switch(:comp, call_exprs)
end

@generated function _remove_component_entities!(
    ::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    entities::AbstractVector{Entity},
) where {CS}
    call_exprs = Expr[]
    for i in 1:fieldcount(CS)
        if fieldtypes(CS)[i] <: Sparse
            push!(call_exprs, :(_sparse_remove_entities!($(_storage_ref(:stores, stores, i)), entities)))
        else
            push!(call_exprs, Expr(:block))
        end
    end
    return _generate_component_switch(:comp, call_exprs)
end

function _initialize_sparse_components_for_entity!(
    state::_WorldState,
    stores::_WorldStorage,
    table_index::Integer,
    entity::Entity,
)
    table = state._tables[table_index]
    archetype = state._archetypes[table.archetype]
    for comp in archetype.components
        _initialize_sparse_component!(state, stores, comp, entity)
    end
    return nothing
end

# see the performance bug at https://github.com/JuliaLang/julia/issues/63480 for why
# this function is needed. When that issue is fixed, this function can be removed and
# the code can be inlined.
@generated function _move_component_data_at!(
    stores::S,
    ::Val{I},
    old_table::UInt32,
    new_table::UInt32,
    row::UInt32,
) where {S<:_WorldStorage,I}
    return quote
        @inline _move_component_data!($(_storage_ref(:stores, S, I)), old_table, new_table, row)
        return nothing
    end
end

@generated function _get_relations_storage(
    state::_WorldState,
    ::Type{C},
    stores::Storage,
) where {C,Storage<:_WorldStorage}
    CS = _schema_storage_types(Storage)
    index = _component_index(CS, C)
    return :(state._relations[$index])
end

@inline function _archetype_start_node(state::_WorldState, old_table::_Table)
    arch = @inbounds state._archetypes[old_table.archetype]
    return arch.node, arch.mask
end

@inline function _table_had_relations(state::_WorldState, old_table::_Table, start::UInt32)
    return @inbounds _has_relations(state._archetypes[old_table.archetype])
end

@inline function _table_had_relations(state::_WorldState, old_table::_Table, start::_NoGraphNode)
    return false
end

@inline function _find_or_create_archetype!(
    state::_WorldState{M,K},
    stores::Storage,
    start::Union{UInt32,_NoGraphNode{M}},
    start_mask::Union{_Mask{M},_NoMask{M}},
    add::Tuple{Vararg{Int}},
    remove::Tuple{Vararg{Int}},
    relations::Tuple{Vararg{Int}},
    add_mask::Union{_Mask{M},_NoMask{M}},
    rem_mask::Union{_Mask{M},_NoMask{M}},
    use_map::Union{_NoUseMap,_UseMap},
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    node = _find_node(state._graph, start, start_mask, add, remove, add_mask, rem_mask, use_map)

    @inbounds arch = state._graph.archetypes[Int(node)]
    if arch == typemax(UInt32)
        table = ifelse(isempty(relations), UInt32(length(state._tables) + 1), UInt32(0))
        return (_create_archetype!(state, stores, node, table), true)
    else
        return (arch, false)
    end
end

@inline function _find_or_create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    start::Union{UInt32,_NoGraphNode{M}},
    start_mask::Union{_Mask{M},_NoMask{M}},
    old_table::_Table,
    add::Tuple{Vararg{Int}},
    remove::Tuple{Vararg{Int}},
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
    add_mask::Union{_Mask{M},_NoMask{M}},
    rem_mask::Union{_Mask{M},_NoMask{M}},
    use_map::Union{_NoUseMap,_UseMap},
    world_has_rel::Val{true},
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    new_arch_index, is_new = _find_or_create_archetype!(
        state, stores, start, start_mask, add, remove, relations, add_mask, rem_mask, use_map,
    )
    @inbounds new_arch_hot = state._archetypes_hot[new_arch_index]

    if !new_arch_hot.has_relations && isempty(relations)
        if is_new
            @inbounds new_arch = state._archetypes[new_arch_index]
            return _create_table!(state, stores, new_arch, _empty_relations),
            _table_had_relations(state, old_table, start)
        end
        return new_arch_hot.table, _table_had_relations(state, old_table, start)
    end

    @inbounds new_arch = state._archetypes[new_arch_index]
    return _find_or_create_table!(
        state,
        stores,
        old_table,
        new_arch_hot,
        new_arch,
        relations,
        targets,
        !isa(rem_mask, _NoMask{M}),
    )
end

@inline function _find_or_create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    start::Union{UInt32,_NoGraphNode{M}},
    start_mask::Union{_Mask{M},_NoMask{M}},
    old_table::_Table,
    add::Tuple{Vararg{Int}},
    remove::Tuple{Vararg{Int}},
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
    add_mask::Union{_Mask{M},_NoMask{M}},
    rem_mask::Union{_Mask{M},_NoMask{M}},
    use_map::Union{_NoUseMap,_UseMap},
    world_has_rel::Val{false},
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    _check_find_node(start_mask, add_mask, rem_mask)
    last_table = state._last_table
    new_mask = _new_mask(start_mask, add_mask, rem_mask)
    if new_mask.bits == last_table.mask.bits
        return last_table.id, false
    end
    new_arch_index, is_new = _find_or_create_archetype!(
        state, stores, start, start_mask, add, remove, relations, add_mask, rem_mask, use_map,
    )
    if is_new
        @inbounds new_arch = state._archetypes[new_arch_index]
        table_id = _create_table!(state, stores, new_arch, _empty_relations)
    else
        @inbounds new_arch_hot = state._archetypes_hot[new_arch_index]
        table_id = new_arch_hot.table
    end
    last_table.mask = new_mask
    last_table.id = table_id
    return table_id, false
end

@inline function _find_or_create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    old_table::_Table,
    add::Tuple{Vararg{Int}},
    remove::Tuple{Vararg{Int}},
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
    add_mask::Union{_Mask{M},_NoMask{M}},
    rem_mask::Union{_Mask{M},_NoMask{M}},
    use_map::Union{_NoUseMap,_UseMap},
    world_has_rel::Val{true},
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    return _find_or_create_table!(
        state,
        stores,
        _archetype_start_node(state, old_table)...,
        old_table,
        add,
        remove,
        relations,
        targets,
        add_mask,
        rem_mask,
        use_map,
        world_has_rel,
    )
end

@inline function _find_or_create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    old_table::_Table,
    add::Tuple{Vararg{Int}},
    remove::Tuple{Vararg{Int}},
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
    add_mask::Union{_Mask{M},_NoMask{M}},
    rem_mask::Union{_Mask{M},_NoMask{M}},
    use_map::Union{_NoUseMap,_UseMap},
    world_has_rel::Val{false},
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    return _find_or_create_table!(
        state,
        stores,
        _archetype_start_node(state, old_table)...,
        old_table,
        add,
        remove,
        relations,
        targets,
        add_mask,
        rem_mask,
        use_map,
        world_has_rel,
    )
end

# internal for handling relations
function _find_or_create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    old_table::_Table,
    new_arch_hot::_ArchetypeHot,
    new_arch::_Archetype,
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
    has_remove::Bool,
)::Tuple{UInt32,Bool} where {M,K,Storage<:_WorldStorage}
    # Find existing relations that were not removed, and add new relations.
    all_relations = state._pool.relations
    requires_free = true
    relation_removed = false
    if _has_relations(old_table) || !isempty(relations)
        if has_remove > 0
            for rel in old_table.relations
                if _get_bit(new_arch_hot.mask, rel[1] % Int)
                    push!(all_relations, rel)
                else
                    relation_removed = true
                end
            end
            @inbounds for i in eachindex(relations)
                push!(all_relations, Pair(relations[i], targets[i]))
            end
        else
            if length(relations) > 0
                append!(all_relations, old_table.relations)
                @inbounds for i in eachindex(relations)
                    push!(all_relations, Pair(relations[i], targets[i]))
                end
            else
                all_relations = old_table.relations
                requires_free = false
            end
        end
    end

    new_table, found = _get_table(state, new_arch, all_relations)

    if found
        if requires_free
            empty!(all_relations)
        end
        return new_table.id, relation_removed
    end

    if length(all_relations) > 0
        sort!(all_relations; by=first)
    end

    new_table_id, found = _get_free_table!(new_arch)
    if found
        _recycle_table!(state, new_arch, new_table_id, all_relations)
    else
        new_table_id = _create_table!(state, stores, new_arch, copy(all_relations))
    end
    if requires_free
        empty!(all_relations)
    end

    return new_table_id, relation_removed
end

function _recycle_table!(
    state::_WorldState{M,K},
    arch::_Archetype,
    table_id::UInt32,
    relations::Vector{Pair{Int32,Entity}},
) where {M,K}
    if length(relations) < arch.num_relations
        throw(ArgumentError("relation targets must be fully specified"))
    end

    _check_relation_targets(state, relations)
    table = state._tables[table_id]

    for (i, comp) in enumerate(relations)
        entity = comp.second
        _activate_table_relation_for_comp!(state, comp.first % Int, table_id % Int, entity)
        table.relations[i] = comp
        state._targets[entity._id] = true
    end

    _add_table!(state._relations, arch, table)
    _add_table_for_state!(state._cache, state, state._archetypes_hot[arch.id], table)
end

function _create_table!(
    state::_WorldState{M,K},
    stores::Storage,
    arch::_Archetype,
    relations::Vector{Pair{Int32,Entity}},
)::UInt32 where {M,K,Storage<:_WorldStorage}
    if length(relations) < arch.num_relations
        throw(ArgumentError("relation targets must be fully specified"))
    end
    # TODO: check that the archetype contains all components

    _check_relation_targets(state, relations)

    new_table_id = length(state._tables) + 1
    table = _new_table(UInt32(new_table_id), arch.id, state._initial_capacity, relations)
    push!(state._tables, table)
    push!(state._table_masks, arch.mask)

    for comp in arch.components
        _activate_new_column_for_comp!(state, stores, comp, new_table_id, state._initial_capacity)
    end

    _push_zero_to_all_table_relations!(state, stores)

    for (i, comp) in enumerate(relations)
        entity = comp.second
        _activate_table_relation_for_comp!(state, comp.first % Int, new_table_id, entity)
        state._targets[entity._id] = true
    end

    _add_table!(state._relations, arch, table)
    _add_table_for_state!(state._cache, state, state._archetypes_hot[arch.id], table)

    return UInt32(new_table_id)
end

function _add_table_for_state!(cache::_Cache, state::_WorldState, archetype::_ArchetypeHot, table::_Table)
    for filter in cache.filters
        if !_is_cached(filter)
            continue
        end
        if !_matches(filter, archetype)
            continue
        end
        if !archetype.has_relations
            _add_table!(filter, table)
            continue
        end
        if _matches(state._relations, table, filter.relations)
            _add_table!(filter, table)
        end
    end
end

@generated function _push_zero_to_all_archetype_relations!(
    state::_WorldState{M,K},
    stores::Storage,
) where {M,K,Storage<:_WorldStorage}
    relation_indices = _schema_relation_indices(Storage)
    exprs = Expr[]
    for i in relation_indices
        push!(exprs, :(_add_archetype_column!(state._relations[$i])))
    end
    return Expr(:block, exprs...)
end

@generated function _push_zero_to_all_table_relations!(
    state::_WorldState{M,K},
    stores::Storage,
) where {M,K,Storage<:_WorldStorage}
    relation_indices = _schema_relation_indices(Storage)
    exprs = Expr[]
    for i in relation_indices
        push!(exprs, :(_add_table_column!(state._relations[$i])))
    end
    return Expr(:block, exprs...)
end

function _create_archetype!(
    state::_WorldState{M,K},
    stores::Storage,
    node::UInt32,
    table::UInt32,
)::UInt32 where {M,K,Storage<:_WorldStorage}
    mask = @inbounds state._graph.masks[Int(node)]
    components = _active_bit_indices!(state._pool.bit_indices, mask)
    relations = Int[]
    for id in components
        if _is_relation(state._registry, id)
            push!(relations, id)
        end
    end

    arch = _Archetype(UInt32(length(state._archetypes) + 1), node, mask, relations, components)
    push!(state._archetypes, arch)
    arch_hot = _ArchetypeHot(mask, table, relations)
    push!(state._archetypes_hot, arch_hot)

    if _has_relations(arch)
        push!(state._relation_archetypes, arch.id)
    end

    index = length(state._archetypes)
    @inbounds state._graph.archetypes[Int(node)] = UInt32(index)

    _push_zero_to_all_archetype_relations!(state, stores)

    for comp in arch.components
        push!(state._index.archetypes[comp], arch)
        push!(state._index.archetypes_hot[comp], arch_hot)
    end

    for (i, comp) in enumerate(relations)
        _activate_archetype_relation_for_comp!(state, comp, index, i)
    end

    return UInt32(index)
end

@inline function _get_exchange_targets(
    state::_WorldState,
    old_table::_Table,
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
)
    new_relations = state._pool.relations
    append!(new_relations, old_table.relations)

    changed = false
    mask = _clear_mask!(state._pool.mask)
    for (rel, trg) in zip(relations, targets)
        @inbounds target = state._relations[rel].targets[old_table.id]
        if target._id == 0
            throw(ArgumentError("entity does not have the requested relationship component"))
        end

        if target._id == trg._id
            continue
        end
        _set_bit!(mask, rel)
        @inbounds index = state._relations[rel].archetypes[old_table.archetype]
        @inbounds new_relations[index] = Pair(rel, trg)
        changed = true
    end

    return new_relations, changed, mask
end

# only for internal use in _cleanup_archetypes
function _get_exchange_targets_unchecked(
    state::_WorldState,
    old_table::_Table,
    relations::Vector{Pair{Int32,Entity}},
)
    new_relations = state._pool.relations
    append!(new_relations, old_table.relations)

    mask = _clear_mask!(state._pool.mask)
    for (rel, trg) in relations
        @inbounds comp_relations = state._relations[rel%Int]
        @inbounds target = comp_relations.targets[old_table.id]
        @inbounds index = comp_relations.archetypes[old_table.archetype]
        @inbounds new_relations[index] = Pair(rel, trg)

        if target._id != trg._id
            _set_bit!(mask, rel % Int)
        end
    end

    return new_relations, mask
end

@inline function _get_table(
    state::_WorldState,
    arch::_Archetype,
    relations::Vector{Pair{Int32,Entity}},
)::Tuple{_Table,Bool}
    if length(arch.tables) == 0
        return @inbounds state._tables[1], false
    end

    @check _has_relations(arch)

    if length(relations) < arch.num_relations
        throw(ArgumentError("relation targets must be fully specified"))
    end

    @inbounds first_rel = relations[1]
    rel_comp = first_rel.first
    target_id = first_rel.second._id

    @inbounds rel_idx = state._relations[rel_comp%Int].archetypes[arch.id]
    index = arch.index[rel_idx]

    tables = get(index, target_id, _empty_id_collection)

    if isempty(tables)
        return @inbounds state._tables[1], false
    end

    if arch.num_relations == 1
        return @inbounds state._tables[tables.ids[1]], true
    end

    for table_id in tables.ids
        table = state._tables[table_id]
        if _matches_exact(state._relations, table, relations)
            return table, true
        end
    end

    return @inbounds state._tables[1], false
end

function _get_tables(
    state::_WorldState,
    arch::_Archetype,
    relations::_FilterRelations,
)::Vector{UInt32}
    if !_has_relations(arch) || isempty(relations)
        return arch.tables.ids
    end

    @inbounds first_rel = relations[1]
    rel_comp = first_rel.first
    target_id = first_rel.second._id

    @inbounds rel_idx = state._relations[rel_comp%Int].archetypes[arch.id]
    @inbounds index = arch.index[rel_idx]

    tables = get(index, target_id, _empty_id_collection)
    return tables.ids
end

function _get_archetypes(state::_WorldState, ids::Tuple{Vararg{Int}})
    comps = state._index.archetypes
    hot = state._index.archetypes_hot
    rare_comp = @inbounds comps[ids[1]]
    rare_hot = @inbounds hot[ids[1]]
    min_len = length(rare_comp)
    @inbounds for i in 2:length(ids)
        comp = comps[ids[i]]
        comp_len = length(comp)
        if comp_len < min_len
            rare_comp, min_len = comp, comp_len
            rare_hot = hot[ids[i]]
        end
    end
    return rare_comp, rare_hot
end

function _cleanup_archetypes(
    state::_WorldState,
    stores::Storage,
    entity::Entity,
) where {Storage<:_WorldStorage}
    relations = state._pool.cleanup_relations
    empty!(relations)
    for arch in state._relation_archetypes
        archetype = state._archetypes[arch]
        if !haskey(archetype.target_tables, entity._id)
            continue
        end
        tables = archetype.target_tables[entity._id]

        for t in length(tables.ids):-1:1
            table_id = tables.ids[t]
            table = state._tables[table_id]
            has_target = false
            for rel in table.relations
                if rel.second._id == entity._id
                    push!(relations, Pair(rel.first, zero_entity))
                    has_target = true
                elseif !is_alive(state, rel.second)
                    # There may be further targets that were removed
                    push!(relations, Pair(rel.first, zero_entity))
                end
            end
            @check has_target == true

            if !isempty(table.entities)
                new_relations, mask = _get_exchange_targets_unchecked(state, table, relations)

                if _has_observers(state._event_manager, OnRemoveRelations)
                    _fire_set_relations(state._event_manager, OnRemoveRelations,
                        _BatchTable(table, archetype, 1, length(table)),
                        mask)
                end

                new_table, found = _get_table(state, archetype, new_relations)
                if !found
                    new_table_id = _create_table!(state, stores, archetype, copy(new_relations))
                    new_table = state._tables[new_table_id]
                end
                empty!(new_relations)

                start_index = length(new_table) + 1
                _move_entities_cleanup!(state, stores, table.id, new_table.id)

                if _has_observers(state._event_manager, OnAddRelations)
                    _fire_set_relations(state._event_manager, OnAddRelations,
                        _BatchTable(new_table, archetype, start_index, length(new_table)),
                        mask,
                    )
                end
            end
            _free_table!(archetype, table)
            _remove_table!(state._cache, table)
            empty!(relations)
        end
        _remove_target!(archetype, entity)
    end
end

function _new_entity_expr(
    @nospecialize(Storage::Type{<:_WorldStorage}),
    @nospecialize(TS::Type{<:Tuple}),
    @nospecialize(TR::Type{<:Tuple}),
    Unchecked::Bool,
    Preallocated::Bool,
)
    types = _to_types(fieldtypes(TS))
    rel_types = _to_types(TR)
    relation_types = _schema_relation_types(Storage)

    _check_no_duplicates(types)
    _check_no_duplicates(rel_types)
    _check_relations(rel_types, relation_types)
    _check_is_subset(rel_types, types)

    CS = _schema_storage_types(Storage)
    ids = tuple(Int[_component_index(CS, T) for T in types]...)
    rel_ids = tuple(Int[_component_index(CS, T) for T in rel_types]...)
    num_ids = length(ids)
    use_map = num_ids >= 4 ? _UseMap() : _NoUseMap()

    M = max(1, cld(fieldcount(CS), 64))
    add_mask = isempty(ids) ? _NoMask{M}() : _Mask{M}(ids...)
    rem_mask = _NoMask{M}()

    world_has_rel = Val{_has_relations(relation_types)}()

    exprs = Expr[]
    if !Unchecked
        push!(exprs, :(_check_relation_targets(world_state, targets)))
    end
    push!(exprs, :(_check_locked(world_state)))
    push!(
        exprs,
        :(
            table = _find_or_create_table!(
                world_state,
                stores,
                _NoGraphNode{$M}(),
                _Mask{$M}(),
                world_state._tables[1],
                $ids,
                (),
                $rel_ids,
                targets,
                $add_mask,
                $rem_mask,
                $use_map,
                $world_has_rel,
            )[1]
        ),
    )
    if Preallocated
        push!(exprs, :(_activate_entity!(world_state._entity_pool, entity)))
        push!(exprs, :(_place_entity!(world_state, entity, table)))
        push!(exprs, :(_initialize_sparse_components_for_entity!(world_state, stores, table, entity)))
    else
        push!(exprs, :(tmp = _create_entity!(world_state, stores, table)))
        push!(exprs, :(entity = tmp[1]))
    end

    # Set each component
    for i in 1:length(types)
        T = types[i]
        cols_sym = Symbol("cols", i)
        col_sym = Symbol("col", i)
        val_expr = :(values.$i)

        push!(exprs, :($cols_sym = _get_component_columns(stores, $T)))
        push!(exprs, :($col_sym = _column_at($cols_sym, table)))
        push!(exprs, :(_insert_component!($col_sym, entity, $val_expr)))
    end

    push!(exprs, Expr(:return, Expr(:tuple, :entity, :table)))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@generated function _new_entity!(
    world_state::_WorldState,
    stores::Storage,
    ::Val{TS},
    values::Tuple,
    ::TR,
    targets::Tuple{Vararg{Entity}},
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,TR<:Tuple,Unchecked}
    return _new_entity_expr(Storage, TS, TR, Unchecked, false)
end

@generated function _new_entity!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::Val{TS},
    values::Tuple,
    ::TR,
    targets::Tuple{Vararg{Entity}},
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,TR<:Tuple,Unchecked}
    return _new_entity_expr(Storage, TS, TR, Unchecked, true)
end

@inline function _reserve_entity!(state::_WorldState)::Entity
    return _get_entity(state._entity_pool)
end

@inline function _reserve_pending_entity!(state::_WorldState)::Entity
    return _get_pending_entity(state._entity_pool)
end

@inline @generated function _reserve_entity_index!(state::_WorldState{M,K}, entity::Entity)::Nothing where {M,K}
    world_has_rel = K > 0
    quote
        id = Int(entity._id)
        if id > length(state._entities)
            push!(state._entities, _EntityIndex(UInt32(0), UInt32(0)))
            $(world_has_rel ? :(push!(state._targets, false)) : (:(nothing)))
        else
            $(world_has_rel ? :(@inbounds state._targets[id] = false) : (:(nothing)))
        end
        return nothing
    end
end

@inline function _create_entity!(state::_WorldState, stores::_WorldStorage, table_index::UInt32)::Tuple{Entity,Int}
    entity = _reserve_entity!(state)
    index = _place_entity!(state, entity, table_index)
    _initialize_sparse_components_for_entity!(state, stores, table_index, entity)
    return entity, index
end

@inline @generated function _place_entity!(
    state::_WorldState{M,K},
    entity::Entity,
    table_index::UInt32,
)::Int where {M,K}
    world_has_rel = K > 0
    quote
        @inbounds table = state._tables[table_index]
        index = _add_entity!(table, entity)
        id = Int(entity._id)
        if id > length(state._entities)
            push!(state._entities, _EntityIndex(table_index, UInt32(index)))
            $(world_has_rel ? :(push!(state._targets, false)) : (:(nothing)))
        else
            @inbounds state._entities[id] = _EntityIndex(table_index, UInt32(index))
            $(world_has_rel ? :(@inbounds state._targets[id] = false) : (:(nothing)))
        end
        return index
    end
end

@generated function _create_entities!(
    state::_WorldState{M,K},
    stores::_WorldStorage,
    table_index::UInt32,
    n::Int,
)::Tuple{Int,Int} where {M,K}
    world_has_rel = K > 0
    # Sparse component initialization is only needed (and only generated) when the
    # world's schema actually contains sparse storage. For dense worlds this avoids
    # a per-entity table/archetype lookup and component dispatch on every batch create.
    # In a @generated body `stores` is the concrete `_WorldStorage{CS,...}` type.
    has_sparse = any(S -> S <: Sparse, fieldtypes(_schema_storage_types(stores)))
    quote
        table = state._tables[Int(table_index)]
        archetype = state._archetypes[table.archetype]
        old_length = length(table.entities)
        new_length = old_length + n

        resize!(table, new_length)

        pool = state._entity_pool
        entities = table.entities._data

        i = old_length + 1
        # Pop from free list
        nfree = length(pool.free)
        take = min(nfree, new_length - i + 1)
        if take > 0
            @inbounds for k in 0:(take-1)
                id = Int(pool.free[nfree-k])
                entities[i] = _Entity(UInt32(id), pool.gens[id])
                state._entities[id] = _EntityIndex(table_index, UInt32(i))
                $(world_has_rel ? :(state._targets[id] = false) : (:(nothing)))
                i += 1
            end
            resize!(pool.free, nfree - take)
        end

        # Bulk-allocate the rest
        if i <= new_length
            rem = new_length - i + 1
            old_pool_len = length(pool.gens)
            @check old_pool_len == length(state._entities)
            _get_new_entities!(pool, rem)

            new_pool_len = length(pool.gens)
            resize!(state._entities, new_pool_len)
            $(world_has_rel ? :(resize!(state._targets, new_pool_len)) : nothing)
            $(world_has_rel ? :(view(state._targets, (old_pool_len+1):new_pool_len) .= false) : nothing)

            @inbounds @simd for j in 1:rem
                id = old_pool_len + j
                entity = _new_entity(id, 0)
                entities[i] = entity
                state._entities[id] = _EntityIndex(table_index, UInt32(i))
                i += 1
            end
        end

        for comp in archetype.components
            _ensure_column_size_for_comp!(state, stores, comp, table_index, new_length)
        end
        $(has_sparse ? quote
            for i in old_length + 1:new_length
                _initialize_sparse_components_for_entity!(state, stores, table_index, entities[i])
            end
        end : :(nothing))

        return old_length + 1, new_length
    end
end

@generated function _move_all_component_data!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    old_table::_Table,
    table_index::UInt32,
    index::_EntityIndex,
    ::Val{SkipIds},
)::Nothing where {CS<:Tuple,SkipIds}
    inline_jtable = fieldcount(CS) <= 10

    move_exprs = Expr[]
    for i in 1:fieldcount(CS)
        if i in SkipIds
            continue
        end
        storage = _storage_ref(:stores, stores, i)
        move_call =
            inline_jtable ?
            :(@inline _move_component_data!($storage, index.table, table_index, index.row)) :
            :(_move_component_data_at!(stores, $(Val(i)), index.table, table_index, index.row))
        push!(move_exprs, :(
            if _get_bit(old_mask, $i)
                $move_call
            end
        ))
    end

    quote
        @inbounds old_mask = state._archetypes_hot[old_table.archetype].mask
        $(Expr(:block, move_exprs...))
        return nothing
    end
end

@inline @generated function _move_entity!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    entity::Entity,
    index::_EntityIndex,
    old_table::_Table,
    new_table::_Table,
    table_index::UInt32,
    ::Val{AddIds},
    ::Val{RemIds},
)::Nothing where {CS<:Tuple,AddIds,RemIds}
    remove_exprs = Expr[
        :(@inline _remove_component_data!(
            $(_storage_ref(:stores, stores, i)), index.table, index.row, entity,
        )) for i in RemIds
    ]

    skip_ids = Val((AddIds..., RemIds...))
    unrolled_call = :(@inline _move_all_component_data!(state, stores, old_table, table_index, index, $skip_ids))
    if !_is_boxed(stores) && fieldcount(CS) <= 32
        move_block = unrolled_call
    else
        if isempty(RemIds)
            loop_body = :(_move_component_data!(state, stores, comp, index.table, table_index, index.row))
        else
            M = max(1, cld(fieldcount(CS), 64))
            rem_mask = _Mask{M}(RemIds...)
            loop_body = quote
                if !_get_bit($rem_mask, comp)
                    _move_component_data!(state, stores, comp, index.table, table_index, index.row)
                end
            end
        end
        loop_block = quote
            @inbounds old_archetype = state._archetypes[old_table.archetype]
            for comp in old_archetype.components
                $loop_body
            end
        end
        if _is_boxed(stores)
            move_block = loop_block
        else
            move_block = quote
                @inbounds old_mask = state._archetypes_hot[old_table.archetype].mask
                if _count_bits(old_mask) << 3 >= $(fieldcount(CS))
                    $unrolled_call
                else
                    $loop_block
                end
            end
        end
    end

    quote
        new_row = _add_entity!(new_table, entity)
        swapped = _swap_remove!(old_table.entities._data, index.row)

        if swapped
            @inbounds swap_entity = old_table.entities[index.row]
            @inbounds state._entities[swap_entity._id] = index
        end

        @inbounds state._entities[entity._id] = _EntityIndex(table_index, UInt32(new_row))

        $(Expr(:block, remove_exprs...))

        # Move component data only for components present in old_archetype that are also present in new_archetype
        $move_block

        return nothing
    end
end

function _move_entities_cleanup!(
    state::_WorldState,
    stores::_WorldStorage,
    old_table_index::UInt32,
    table_index::UInt32,
)
    old_table = state._tables[old_table_index]
    _move_entities!(state, stores, old_table_index, table_index, length(old_table.entities))
end

function _move_entities!(
    state::_WorldState,
    stores::_WorldStorage,
    old_table_index::UInt32,
    table_index::UInt32,
    num_entities::Int,
)
    old_table = state._tables[old_table_index]
    new_table = state._tables[table_index]
    old_archetype = state._archetypes[old_table.archetype]
    new_archetype = state._archetypes[new_table.archetype]

    old_entities = length(new_table.entities)
    total_entities = old_entities + num_entities

    resize!(new_table, total_entities)
    for comp in new_archetype.components
        _ensure_column_size_for_comp!(state, stores, comp, table_index, total_entities)
    end

    @inbounds @simd for from in 1:num_entities
        to = old_entities + from
        entity = old_table.entities[from]
        new_table.entities._data[to] = entity
        state._entities[entity._id] = _EntityIndex(new_table.id, to)
    end
    for comp in old_archetype.components
        if _get_bit(new_archetype.mask, comp)
            _copy_component_data_to_end!(state, stores, comp, old_table_index, table_index)
        end
        _clear_component_data!(state, stores, comp, old_table_index)
    end

    empty!(old_table)
    return nothing
end

@generated function _copy_all_component_data!(
    stores::Storage,
    copy_mask::_Mask,
    from_table::UInt32,
    to_table::UInt32,
    row::UInt32,
    mode::Val,
    source_entity::Entity,
    dest_entity::Entity,
)::Nothing where {Storage<:_WorldStorage}
    CS = _schema_storage_types(Storage)
    inline_jtable = fieldcount(CS) <= 10

    copy_exprs = Expr[]
    for i in 1:fieldcount(CS)
        storage = _storage_ref(:stores, Storage, i)
        call =
            inline_jtable ?
            :(@inline _copy_component_data!($storage, from_table, to_table, row, mode, source_entity, dest_entity)) :
            :(_copy_component_data!($storage, from_table, to_table, row, mode, source_entity, dest_entity))
        push!(copy_exprs, :(
            if _get_bit(copy_mask, $i)
                $call
            end
        ))
    end

    quote
        $(Expr(:block, copy_exprs...))
        return nothing
    end
end

function _copy_entity_block_expr(
    N::Int,
    erased::Bool,
    mask_expr::Expr,
    new_table_expr::Union{Symbol,Expr},
    components_expr::Expr,
    filter_mask_expr::Union{Nothing,Expr},
)
    unrolled_call = :(_copy_all_component_data!(
        stores, copy_mask, index.table, $new_table_expr, index.row, mode, entity, new_entity,
    ))
    if erased
        return quote
            for comp in $components_expr
                $(filter_mask_expr === nothing ? :() : :(
                    if !_get_bit($filter_mask_expr, comp)
                        continue
                    end
                ))
                _copy_component_data!(world_state, stores, comp, index.table, $new_table_expr, index.row, mode, entity, new_entity)
            end
        end
    end
    if N <= 192
        return quote
            copy_mask = $mask_expr
            @inline $unrolled_call
        end
    end

    return quote
        copy_mask = $mask_expr
        if _count_bits(copy_mask) << 6 >= $N
            $unrolled_call
        else
            for comp in $components_expr
                $(filter_mask_expr === nothing ? :() : :(
                    if !_get_bit($filter_mask_expr, comp)
                        continue
                    end
                ))
                _copy_component_data!(world_state, stores, comp, index.table, $new_table_expr, index.row, mode, entity, new_entity)
            end
        end
    end
end

@inline @generated function _copy_entity!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    mode::Val,
    ::Val{Unchecked},
)::Entity where {Storage<:_WorldStorage,Unchecked}
    _check_copy_mode(mode)
    CS = _schema_storage_types(Storage)

    copy_block = _copy_entity_block_expr(
        fieldcount(CS),
        _is_boxed(Storage),
        :(@inbounds world_state._archetypes_hot[table.archetype].mask),
        :(index.table),
        :(archetype.components),
        nothing,
    )

    quote
        $(!Unchecked ? :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't copy a dead entity"))
            end
        ) : nothing)
        _check_locked(world_state)

        index = world_state._entities[entity._id]
        new_entity, new_row = _create_entity!(world_state, stores, index.table)
        table = world_state._tables[index.table]
        archetype = world_state._archetypes[table.archetype]

        # Only operate on storages for components present in this archetype
        $copy_block

        world_state._entities[new_entity._id] = _EntityIndex(index.table, UInt32(new_row))

        if _has_observers(world_state._event_manager, OnCreateEntity)
            _fire_create_entity(world_state._event_manager, new_entity, archetype.mask)
        end
        if _has_relations(archetype) && _has_observers(world_state._event_manager, OnAddRelations)
            _fire_create_entity_relations(world_state._event_manager, new_entity, archetype.mask)
        end
        return new_entity
    end
end

@generated function _copy_entity!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::Val{ATS},
    add::Tuple,
    ::RTS,
    ::TR,
    targets::Tuple{Vararg{Entity}},
    mode::CP,
    ::Val{Unchecked},
)::Entity where {Storage<:_WorldStorage,ATS<:Tuple,RTS<:Tuple,TR<:Tuple,CP<:Val,Unchecked}
    add_types = _to_types(fieldtypes(ATS))
    rem_types = _to_types(RTS)
    rel_types = _to_types(TR)
    relation_types = _schema_relation_types(Storage)
    exprs = Expr[]

    _check_copy_mode(CP)
    _check_no_duplicates(add_types)
    _check_no_duplicates(rem_types)
    _check_if_intersect(add_types, rem_types)
    _check_no_duplicates(rel_types)
    _check_relations(rel_types, relation_types)
    _check_is_subset(rel_types, add_types)

    CS = _schema_storage_types(Storage)
    add_ids = tuple(sort!(Int[_component_index(CS, T) for T in add_types])...)
    rem_ids = tuple(sort!(Int[_component_index(CS, T) for T in rem_types])...)
    rel_ids = tuple(Int[_component_index(CS, T) for T in rel_types]...)

    num_ids = length(add_ids) + length(rem_ids)
    use_map = num_ids >= 4 ? _UseMap() : _NoUseMap()

    M = max(1, cld(fieldcount(CS), 64))
    add_mask = isempty(add_ids) ? _NoMask{M}() : _Mask{M}(add_ids...)
    rem_mask = isempty(rem_ids) ? _NoMask{M}() : _Mask{M}(rem_ids...)

    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't copy a dead entity"))
            end
        ))
        push!(exprs, :(_check_relation_targets(world_state, targets)))
    end
    push!(exprs, :(_check_locked(world_state)))

    world_has_rel = Val{_has_relations(relation_types)}()
    push!(exprs, :(index = world_state._entities[entity._id]))
    push!(exprs, :(old_table = world_state._tables[index.table]))
    push!(exprs, :(old_archetype = world_state._archetypes[old_table.archetype]))
    push!(
        exprs,
        :(
            new_table_index =
                _find_or_create_table!(
                    world_state, stores, old_table, $add_ids, $rem_ids, $rel_ids, targets, $add_mask, $rem_mask,
                    $use_map,
                    $world_has_rel,
                )[1]
        ),
    )
    push!(exprs, :(new_table = world_state._tables[new_table_index]))
    push!(exprs, :(new_archetype = world_state._archetypes_hot[new_table.archetype]))

    push!(exprs, :(entity_and_row = _create_entity!(world_state, stores, new_table_index)))
    push!(exprs, :(new_entity = entity_and_row[1]))

    # Copy component data only for components present in both the old and the new archetype
    push!(
        exprs,
        _copy_entity_block_expr(
            fieldcount(CS),
            _is_boxed(Storage),
            :(_and(world_state._archetypes_hot[old_table.archetype].mask, new_archetype.mask)),
            :new_table_index,
            :(old_archetype.components),
            :(new_archetype.mask),
        ),
    )

    for i in 1:length(add_types)
        T = add_types[i]
        cols_sym = Symbol("cols", i)
        col_sym = Symbol("col", i)
        val_expr = :(add.$i)

        push!(exprs, :($cols_sym = _get_component_columns(stores, $T)))
        push!(exprs, :($col_sym = _column_at($cols_sym, new_table_index)))
        push!(exprs, :(_insert_component!($col_sym, new_entity, $val_expr)))
    end

    push!(exprs, :(
        begin
            if _has_observers(world_state._event_manager, OnCreateEntity)
                _fire_create_entity(world_state._event_manager, new_entity, new_archetype.mask)
            end
            if new_archetype.has_relations && _has_observers(world_state._event_manager, OnAddRelations)
                _fire_create_entity_relations(world_state._event_manager, new_entity, new_archetype.mask)
            end
        end
    ))

    push!(exprs, Expr(:return, :new_entity))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

function _query_mask(@nospecialize(Storage::Type{<:_WorldStorage}), types::Vector{DataType})
    CS = _schema_storage_types(Storage)
    ids = Int[_component_index(CS, T) for T in types]
    M = max(1, cld(fieldcount(CS), 64))
    return _Mask{M}(ids...), ids
end

function _mask_presence_check_expr(@nospecialize(Storage::Type{<:_WorldStorage}), types::Vector{DataType})
    query_mask, ids = _query_mask(Storage, types)
    return quote
        @inbounds entity_mask = world_state._table_masks[idx.table]
        if !_contains_all(entity_mask, $query_mask)
            _throw_missing_component(entity_mask, $ids, $types)
        end
    end
end

@noinline function _throw_missing_component(
    entity_mask::_Mask,
    ids::Vector{Int},
    types::Vector{DataType},
)
    i = findfirst(id -> !_get_bit(entity_mask, id), ids)::Int
    throw(ArgumentError(lazy"entity has no $(types[i]) component"))
end

@generated function _get_components(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::TS,
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,Unchecked}
    types = _to_types(TS)
    _check_no_duplicates(types)

    if length(types) == 0
        return :(())
    end

    exprs = Expr[]

    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't get components of a dead entity"))
            end
        ))
    end

    push!(exprs, :(@inbounds idx = world_state._entities[entity._id]))

    if !Unchecked
        push!(exprs, _mask_presence_check_expr(Storage, types))
    end

    for i in 1:length(types)
        T = types[i]
        cols_sym = Symbol("cols", i)
        val_sym = Symbol("v", i)

        push!(exprs, :($(cols_sym) = _get_component_columns(stores, $T)))
        push!(exprs, :($(val_sym) = _get_component($(cols_sym), idx.table, idx.row, entity)))
    end

    vals = Symbol[Symbol("v", i) for i in 1:length(types)]
    push!(exprs, Expr(:return, Expr(:tuple, vals...)))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@generated function _has_components(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::TS,
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,Unchecked}
    types = _to_types(TS)
    _check_no_duplicates(types)

    exprs = Expr[]

    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't check components of a dead entity"))
            end
        ))
    end

    query_mask, _ = _query_mask(Storage, types)
    push!(exprs, :(
        @inbounds begin
        index = world_state._entities[entity._id]
        return _contains_all(world_state._table_masks[index.table], $query_mask)
    end
    ))

    return quote
        $(exprs...)
    end
end

@generated function _set_components!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::Val{TS},
    values::Tuple,
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,Unchecked}
    types = _to_types(fieldtypes(TS))
    _check_no_duplicates(types)

    exprs = Expr[]
    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't set components of a dead entity"))
            end
        ))
    end
    push!(exprs, :(@inbounds idx = world_state._entities[entity._id]))

    if !Unchecked
        push!(exprs, _mask_presence_check_expr(Storage, types))
    end

    for i in 1:length(types)
        T = types[i]
        cols_sym = Symbol("cols", i)
        val_expr = :(values.$i)

        push!(exprs, :($cols_sym = _get_component_columns(stores, $T)))
        push!(exprs, :(_set_component!($cols_sym, idx.table, idx.row, entity, $val_expr)))
    end

    push!(exprs, Expr(:return, :values))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@generated function _get_relations(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::TS,
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TS<:Tuple,Unchecked}
    types = _to_types(TS)
    if length(types) == 0
        return :(())
    end

    _check_relations(types, _schema_relation_types(Storage))
    _check_no_duplicates(types)

    exprs = Expr[]
    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't get relations of a dead entity"))
            end
        ))
    end
    push!(exprs, :(@inbounds idx = world_state._entities[entity._id]))

    for i in 1:length(types)
        T = types[i]
        target_sym = Symbol("t", i)

        push!(
            exprs,
            :($(target_sym) = @inbounds _get_relations_storage(world_state, $T, stores).targets[idx.table]),
        )
        if !Unchecked
            push!(exprs, :(
                if $(target_sym)._id == 0
                    tp = $T
                    throw(ArgumentError(lazy"entity does not have relationship component $tp"))
                end
            ))
        end
    end

    vals = Symbol[Symbol("t", i) for i in 1:length(types)]
    push!(exprs, Expr(:return, Expr(:tuple, vals...)))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@generated function _set_relations!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::TR,
    targets::Tuple{Vararg{Entity}},
    ::Val{Unchecked},
) where {Storage<:_WorldStorage,TR<:Tuple,Unchecked}
    rel_types = _to_types(TR)
    relation_types = _schema_relation_types(Storage)

    _check_no_duplicates(rel_types)
    _check_relations(rel_types, relation_types)

    rel_ids = tuple(Int[_component_index(_schema_storage_types(Storage), T) for T in rel_types]...)

    exprs = Expr[]

    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't set relation targets of a dead entity"))
            end
        ))
        push!(exprs, :(_check_relation_targets(world_state, targets)))
    end

    push!(exprs, :(_set_relations!(world_state, stores, entity, $rel_ids, targets)))
    push!(exprs, Expr(:return, :targets))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@inline function _set_relations!(
    state::_WorldState,
    stores::Storage,
    entity::Entity,
    relations::Tuple{Vararg{Int}},
    targets::Tuple{Vararg{Entity}},
) where {Storage<:_WorldStorage}
    _check_locked(state)
    index = state._entities[entity._id]
    old_table = state._tables[index.table]
    archetype = state._archetypes[old_table.archetype]
    new_relations, changed, mask = _get_exchange_targets(state, old_table, relations, targets)
    if !changed
        empty!(new_relations)
        return nothing
    end

    new_table, found = _get_table(state, archetype, new_relations)
    if !found
        new_table_id = _create_table!(state, stores, archetype, copy(new_relations))
        new_table = state._tables[new_table_id]
    end

    if _has_observers(state._event_manager, OnRemoveRelations)
        _lock(state._lock)
        _fire_set_relations(
            state._event_manager,
            OnRemoveRelations,
            entity,
            mask,
            state._archetypes_hot[new_table.archetype].mask,
            true,
        )
        _unlock(state._lock)
    end

    empty!(new_relations)
    _move_entity!(state, stores, entity, index, old_table, new_table, new_table.id, Val(()), Val(()))

    if _has_observers(state._event_manager, OnAddRelations)
        _fire_set_relations(
            state._event_manager,
            OnAddRelations,
            entity,
            mask,
            state._archetypes_hot[new_table.archetype].mask,
            true,
        )
    end

    return targets
end

@generated function _exchange_components!(
    world_state::_WorldState,
    stores::Storage,
    entity::Entity,
    ::Val{ATS},
    add::Tuple,
    ::RTS,
    ::TR,
    targets::Tuple{Vararg{Entity}},
    ::Val{Unchecked},
    ::Val{FuncName},
) where {Storage<:_WorldStorage,ATS<:Tuple,RTS<:Tuple,TR<:Tuple,Unchecked,FuncName}
    add_types = _to_types(fieldtypes(ATS))
    rem_types = _to_types(RTS)
    rel_types = _to_types(TR)
    relation_types = _schema_relation_types(Storage)

    if isempty(add_types) && isempty(rem_types)
        throw(ArgumentError("either components to add or to remove must be given for exchange_components!"))
    end

    _check_no_duplicates(add_types)
    _check_no_duplicates(rem_types)
    _check_if_intersect(add_types, rem_types)
    _check_no_duplicates(rel_types)
    _check_relations(rel_types, relation_types)
    _check_is_subset(rel_types, add_types)

    exprs = Expr[]
    if !Unchecked
        push!(exprs, :(
            if !is_alive(world_state, entity)
                throw(ArgumentError("can't $FuncName components on a dead entity"))
            end
        ))
        push!(exprs, :(_check_relation_targets(world_state, targets)))
    end
    push!(exprs, :(_check_locked(world_state)))

    CS = _schema_storage_types(Storage)
    add_ids = tuple(sort!(Int[_component_index(CS, T) for T in add_types])...)
    rem_ids = tuple(sort!(Int[_component_index(CS, T) for T in rem_types])...)
    rel_ids = tuple(Int[_component_index(CS, T) for T in rel_types]...)

    num_ids = length(add_ids) + length(rem_ids)
    use_map = num_ids >= 4 ? _UseMap() : _NoUseMap()

    M = max(1, cld(fieldcount(CS), 64))
    add_mask = isempty(add_ids) ? _NoMask{M}() : _Mask{M}(add_ids...)
    rem_mask = isempty(rem_ids) ? _NoMask{M}() : _Mask{M}(rem_ids...)

    world_has_rel = Val{_has_relations(relation_types)}()

    push!(exprs, :(@inbounds index = world_state._entities[entity._id]))
    push!(exprs, :(@inbounds old_table = world_state._tables[index.table]))
    push!(
        exprs,
        :(
            new_table_tuple =
                _find_or_create_table!(
                    world_state, stores, old_table, $add_ids, $rem_ids, $rel_ids, targets, $add_mask, $rem_mask,
                    $use_map,
                    $world_has_rel,
                )
        ),
    )
    push!(exprs, :(new_table_index = new_table_tuple[1]))
    push!(exprs, :(@inbounds new_table = world_state._tables[new_table_index]))

    if length(rem_types) > 0
        push!(exprs, :(relations_removed = new_table_tuple[2]))
        push!(
            exprs,
            :(
                begin
                    has_comp_obs = _has_observers(world_state._event_manager, OnRemoveComponents)
                    has_rel_obs = relations_removed && _has_observers(world_state._event_manager, OnRemoveRelations)
                    if has_comp_obs || has_rel_obs
                        _lock(world_state._lock)
                        old_mask = world_state._archetypes_hot[old_table.archetype].mask
                        new_mask = world_state._archetypes_hot[new_table.archetype].mask
                        if has_comp_obs
                            _fire_remove(
                                world_state._event_manager,
                                OnRemoveComponents, entity,
                                old_mask, new_mask, true,
                            )
                        end
                        if has_rel_obs
                            _fire_remove(
                                world_state._event_manager,
                                OnRemoveRelations, entity,
                                old_mask, new_mask, true,
                            )
                        end
                        _unlock(world_state._lock)
                    end
                end
            ),
        )
    end

    push!(
        exprs,
        :(
            row = _move_entity!(
                world_state, stores, entity, index, old_table, new_table, new_table_index,
                $(Val(add_ids)), $(Val(rem_ids)),
            )
        ),
    )
    for i in 1:length(add_types)
        T = add_types[i]
        cols_sym = Symbol("cols", i)
        col_sym = Symbol("col", i)
        val_expr = :(add.$i)

        push!(exprs, :($cols_sym = _get_component_columns(stores, $T)))
        push!(exprs, :($col_sym = _column_at($cols_sym, new_table_index)))
        push!(exprs, :(_insert_component!($col_sym, entity, $val_expr)))
    end

    if !isempty(add_types)
        push!(
            exprs,
            :(
                if _has_observers(world_state._event_manager, OnAddComponents)
                    _fire_add(
                        world_state._event_manager,
                        OnAddComponents, entity,
                        world_state._archetypes_hot[old_table.archetype].mask,
                        world_state._archetypes_hot[new_table.archetype].mask,
                        true,
                    )
                end
            ),
        )
        if !isempty(rel_types)
            push!(
                exprs,
                :(
                    if _has_observers(world_state._event_manager, OnAddRelations)
                        _fire_add(
                            world_state._event_manager,
                            OnAddRelations, entity,
                            world_state._archetypes_hot[old_table.archetype].mask,
                            world_state._archetypes_hot[new_table.archetype].mask,
                            true,
                        )
                    end
                ),
            )
        end
    end

    push!(exprs, Expr(:return, :nothing))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@generated function _emit_event!(
    world_state::_WorldState,
    ::Storage,
    event::Event,
    entity::Entity,
    ::CT,
) where {Storage<:_WorldStorage,CT<:Tuple}
    comp_types = _to_types(CT)

    CS = _schema_storage_types(Storage)
    has_comps = (length(comp_types) > 0) ? :(true) : (false)
    ids = Int[_component_index(CS, C) for C in comp_types]
    M = max(1, cld(fieldcount(CS), 64))
    mask = _Mask{M}(ids...)

    return quote
        _do_emit_event!(world_state, event, $mask, $has_comps, entity)
    end
end

function _do_emit_event!(world_state::_WorldState, event::Event, mask::_Mask, has_comps::Bool, entity::Entity)
    if is_zero(entity)
        if has_comps
            throw(ArgumentError("can't emit event with components for the zero entity"))
        end
        return _fire_custom_event(world_state._event_manager, event, entity, mask, world_state._archetypes_hot[1].mask)
    end

    if !is_alive(world_state, entity)
        throw(ArgumentError("can't emit event for a dead entity"))
    end
    index = world_state._entities[entity._id]
    table = world_state._tables[index.table]
    entity_mask = world_state._archetypes_hot[table.archetype].mask

    if !_contains_all(entity_mask, mask)
        throw(ArgumentError("entity does not have all components of the event emitted for it"))
    end
    return _fire_custom_event(world_state._event_manager, event, entity, mask, entity_mask)
end

@generated function _activate_new_column_for_comp!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    index::Int,
    initial_capacity::Int,
) where CS
    if _is_boxed(stores)
        return :(_erased_activate_column(state, stores, comp)(index, initial_capacity))
    end
    call_exprs =
        Expr[
            :(_activate_column!(
                $(_storage_ref(:stores, stores, i)), $(_empty_ref(:stores, stores, i)), index, initial_capacity,
            )) for i in 1:fieldcount(CS)
        ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _ensure_column_size_for_comp!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    arch::UInt32,
    needed::Int,
) where CS
    if _is_boxed(stores)
        return :(_erased_ensure_column_size(state, stores, comp)(arch, needed))
    end
    call_exprs = Expr[
        :(_ensure_column_size!(
            $(_storage_ref(:stores, stores, i)), $(_empty_ref(:stores, stores, i)), arch, needed,
        )) for i in 1:fieldcount(CS)
    ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _move_component_data!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    old_table::UInt32,
    new_table::UInt32,
    row::UInt32,
) where CS
    if _is_boxed(stores)
        return :(_erased_move_data(state, stores, comp)(old_table, new_table, row))
    end
    call_exprs =
        Expr[
            :(_move_component_data_at!(stores, $(Val(i)), old_table, new_table, row)) for
            i in 1:fieldcount(CS)
        ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _copy_component_data!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    old_table::UInt32,
    new_table::UInt32,
    old_row::UInt32,
    mode::CP,
    source_entity::Entity,
    dest_entity::Entity,
) where {CS<:Tuple,CP<:Val}
    _check_copy_mode(CP)
    if _is_boxed(stores)
        return :(_erased_copy_data(state, stores, comp, mode)(old_table, new_table, old_row, source_entity, dest_entity))
    end
    call_exprs = Expr[
        :(_copy_component_data!($(_storage_ref(:stores, stores, i)), old_table, new_table, old_row, mode, source_entity, dest_entity))
        for i in 1:fieldcount(CS)
    ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _copy_component_data_to_end!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    old_table::UInt32,
    new_table::UInt32,
) where {CS<:Tuple}
    if _is_boxed(stores)
        return :(_erased_copy_data_to_end(state, stores, comp)(old_table, new_table))
    end
    call_exprs =
        Expr[
            :(_copy_component_data_to_end!($(_storage_ref(:stores, stores, i)), old_table, new_table)) for
            i in 1:fieldcount(CS)
        ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _clear_component_data!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    table::UInt32,
) where {CS<:Tuple}
    if _is_boxed(stores)
        return :(_erased_clear_column(state, stores, comp)(table))
    end
    call_exprs = Expr[
        :(_clear_column!($(_storage_ref(:stores, stores, i)), $(_empty_ref(:stores, stores, i)), table))
        for i in 1:fieldcount(CS)
    ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _swap_remove_in_column_for_comp!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    table::UInt32,
    row::UInt32,
    entity::Entity,
) where {CS<:Tuple}
    if _is_boxed(stores)
        return :(_erased_remove_data(state, stores, comp)(table, row, entity))
    end
    call_exprs = Expr[
        :(_remove_component_data!($(_storage_ref(:stores, stores, i)), table, row, entity))
        for i in 1:fieldcount(CS)
    ]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _swap_components!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    table::UInt32,
    i::Int,
    j::Int,
) where {CS<:Tuple}
    if _is_boxed(stores)
        return :(_erased_swap_data(state, stores, comp)(table, i, j))
    end
    call_exprs =
        Expr[:(_swap_component_data!($(_storage_ref(:stores, stores, k)), table, i, j)) for k in 1:fieldcount(CS)]
    _generate_component_switch(:comp, call_exprs)
end

@generated function _permute_component_cycle!(
    state::_WorldState,
    stores::_WorldStorage{CS},
    comp::Int,
    table::UInt32,
    entities::Entities,
    entity_index::Vector{_EntityIndex},
    start::Int,
) where {CS<:Tuple}
    if _is_boxed(stores)
        return :(_erased_permute_cycle(state, stores, comp)(table, entities, entity_index, start))
    end
    call_exprs = Expr[
        :(_permute_component_cycle!(
            $(_storage_ref(:stores, stores, i)),
            table,
            entities,
            entity_index,
            start,
        ))
        for i in 1:fieldcount(CS)
    ]
    _generate_component_switch(:comp, call_exprs)
end

function _activate_archetype_relation_for_comp!(
    state::_WorldState,
    comp::Int,
    arch::Int,
    index::Int,
)
    _activate_archetype_column!(state._relations[comp], arch, index)
end

function _activate_table_relation_for_comp!(
    state::_WorldState,
    comp::Int,
    table::Int,
    target::Entity,
)
    _activate_table_column!(state._relations[comp], table, target)
end

function _check_locked(state::_WorldState)
    if _is_locked(state._lock)
        throw(
            InvalidStateException(
                "cannot modify a locked world: collect entities into a vector and apply changes after query iteration has completed",
                :locked_world,
            ),
        )
    end
end

function _check_relation_targets(state::_WorldState, relations::Tuple{Vararg{Entity}})
    for rel in relations
        _check_relation_target(state, rel)
    end
end

function _check_relation_targets(state::_WorldState, relations::Vector{Pair{Int32,Entity}})
    for rel in relations
        _check_relation_target(state, rel.second)
    end
end

function _check_relation_target(state::_WorldState, target::Entity)
    if !is_zero(target) && !is_alive(state, target)
        throw(ArgumentError("can't use a dead entity as relation target, except for the zero entity"))
    end
end

@inline function _swap_rows!(
    state::_WorldState,
    stores::_WorldStorage,
    archetype::_Archetype,
    table::_Table,
    i::Int,
    j::Int,
)
    @inbounds begin
        entity_i = table.entities._data[i]
        entity_j = table.entities._data[j]
        table.entities._data[i] = entity_j
        table.entities._data[j] = entity_i

        state._entities[entity_i._id] = _EntityIndex(table.id, j)
        state._entities[entity_j._id] = _EntityIndex(table.id, i)

        for comp in archetype.components
            _swap_components!(state, stores, comp, table.id, i, j)
        end
    end
    return
end
