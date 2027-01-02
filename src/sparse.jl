# Entity-keyed sparse component storage (internal; selected via the `sparse=true`
# component trait, not part of the public API).
#
# Values are kept in a dense value container (`Vector` by default, or
# `StructArray`) and an entity-to-dense-index map provides lookup by entity.
# Use `Component => (sparse=true,)` in the World constructor, optionally with
# `storage=Vector` or `storage=StructArray` to select the value container.
mutable struct Sparse{C,V<:AbstractVector{C}} <: AbstractVector{C}
    entities::Vector{Entity}
    values::V
    indices::Vector{UInt32}
    assigned::Vector{Bool}
end

_sparse_empty_values(::Type{C}, ::Type{V}) where {C,V<:AbstractVector{C}} = V()
_sparse_empty_values(::Type{C}, ::Type{V}) where {C,V<:StructArray{C}} = StructArray(C)

function Sparse{C,V}() where {C,V<:AbstractVector{C}}
    return Sparse{C,V}(Entity[], _sparse_empty_values(C, V), UInt32[], Bool[])
end

Sparse{C}() where {C} = Sparse{C,Vector{C}}()

_is_sparse_storage(::Type{A}) where {A} = A <: Sparse

# Internal storage-mode marker. The actual storage type is Sparse{C,V}.
struct _SparseStorage{A} <: AbstractVector{Any} end

_storage_type(::Type{Storage{_SparseStorage{Vector}}}, ::Type{C}) where {C} = Sparse{C,Vector{C}}
_storage_type(::Type{Storage{_SparseStorage{StructArray}}}, ::Type{C}) where {C} =
    Sparse{C,_StructArray_type(C)}

@inline _sparse_slot(entity::Entity) = Int(entity._id) + 1
@inline function _same_entity(a::Entity, b::Entity)
    return a._id == b._id && a._gen == b._gen
end

@inline function _sparse_find(storage::Sparse, entity::Entity)
    slot = _sparse_slot(entity)
    slot <= length(storage.indices) || return 0
    i = Int(@inbounds storage.indices[slot])
    i == 0 && return 0
    @inbounds return _same_entity(storage.entities[i], entity) ? i : 0
end

@inline _sparse_has(storage::Sparse, entity::Entity) = _sparse_find(storage, entity) != 0

@inline function _sparse_value_at(storage::Sparse, i::Int)
    @boundscheck if !@inbounds(storage.assigned[i])
        throw(UndefRefError())
    end
    return @inbounds storage.values[i]
end

@inline function _sparse_get(storage::Sparse, entity::Entity)
    i = _sparse_find(storage, entity)
    i == 0 && throw(BoundsError(storage, entity))
    return _sparse_value_at(storage, i)
end

@inline function _sparse_set_at!(storage::Sparse{C}, i::Int, value) where {C}
    @inbounds storage.values[i] = convert(C, value)
    @inbounds storage.assigned[i] = true
    return value
end

@generated function _sparse_zero_value(::Type{C}) where {C}
    if isbitstype(C)
        return QuoteNode(Base.RefValue{C}()[])
    end
    return nothing
end

function _ensure_sparse_index_capacity!(storage::Sparse, slot::Int)
    old_length = length(storage.indices)
    if old_length < slot
        resize!(storage.indices, slot)
        fill!(@view(storage.indices[old_length + 1:slot]), 0)
    end
    return nothing
end

function _sparse_ensure_entity!(storage::Sparse{C,V}, entity::Entity) where {C,V}
    existing = _sparse_find(storage, entity)
    existing != 0 && return existing, false

    slot = _sparse_slot(entity)
    if slot <= length(storage.indices)
        stale = Int(@inbounds storage.indices[slot])
        stale != 0 && _sparse_remove_at!(storage, stale)
    end

    _ensure_sparse_index_capacity!(storage, slot)
    n = length(storage.entities) + 1
    push!(storage.entities, entity)
    resize!(storage.values, n)
    push!(storage.assigned, false)
    if isbitstype(C)
        storage.values[n] = _sparse_zero_value(C)
        storage.assigned[n] = true
    end
    storage.indices[slot] = n
    return n, true
end

@inline function _sparse_set!(storage::Sparse, entity::Entity, value)
    i, _ = _sparse_ensure_entity!(storage, entity)
    return _sparse_set_at!(storage, i, value)
end

function _sparse_remove_at!(storage::Sparse, i::Int)
    last = length(storage.entities)
    @boundscheck if i < 1 || i > last
        throw(BoundsError(storage, i))
    end

    removed = @inbounds storage.entities[i]
    if i != last
        moved = @inbounds storage.entities[last]
        @inbounds storage.entities[i] = moved
        if @inbounds storage.assigned[last]
            @inbounds storage.values[i] = storage.values[last]
        end
        @inbounds storage.assigned[i] = storage.assigned[last]
        @inbounds storage.indices[_sparse_slot(moved)] = i
    end
    @inbounds storage.indices[_sparse_slot(removed)] = 0
    pop!(storage.entities)
    resize!(storage.values, last - 1)
    pop!(storage.assigned)
    return nothing
end

function _sparse_remove_entity!(storage::Sparse, entity::Entity)
    i = _sparse_find(storage, entity)
    i == 0 && return false
    _sparse_remove_at!(storage, i)
    return true
end

function _sparse_remove_entities!(storage::Sparse, entities::AbstractVector{Entity})
    for entity in entities
        _sparse_remove_entity!(storage, entity)
    end
    return nothing
end

Base.length(storage::Sparse) = length(storage.values)
Base.isempty(storage::Sparse) = isempty(storage.values)
Base.size(storage::Sparse) = (length(storage),)
Base.IndexStyle(::Type{<:Sparse}) = IndexLinear()
Base.eachindex(storage::Sparse) = Base.OneTo(length(storage))
Base.firstindex(::Sparse) = 1
Base.lastindex(storage::Sparse) = length(storage)

@inline function Base.getindex(storage::Sparse, i::Integer)
    @boundscheck checkbounds(storage.values, i)
    return _sparse_value_at(storage, Int(i))
end

@inline Base.getindex(storage::Sparse, entity::Entity) = _sparse_get(storage, entity)

@inline function Base.setindex!(storage::Sparse, value, i::Integer)
    @boundscheck checkbounds(storage.values, i)
    return _sparse_set_at!(storage, Int(i), value)
end

@inline Base.setindex!(storage::Sparse, value, entity::Entity) = _sparse_set!(storage, entity, value)

function Base.pop!(storage::Sparse)
    isempty(storage) && throw(BoundsError(storage))
    i = length(storage)
    value = _sparse_value_at(storage, i)
    _sparse_remove_at!(storage, i)
    return value
end

function Base.empty!(storage::Sparse)
    empty!(storage.entities)
    empty!(storage.values)
    empty!(storage.indices)
    empty!(storage.assigned)
    return storage
end

function Base.sizehint!(storage::Sparse, n::Integer)
    # Only reserve when more room is actually needed. `length >= n` already implies
    # `capacity >= n`, and calling `sizehint!` below the current length would still
    # reallocate (notably the entity-id-indexed `indices`, which outlives removals).
    n > length(storage.entities) && sizehint!(storage.entities, n)
    n > length(storage.values) && sizehint!(storage.values, n)
    n > length(storage.assigned) && sizehint!(storage.assigned, n)
    n > length(storage.indices) && sizehint!(storage.indices, n)
    return storage
end

function Base.fill!(storage::Sparse, value)
    for i in eachindex(storage)
        _sparse_set_at!(storage, i, value)
    end
    return storage
end

function Base.iterate(storage::Sparse)
    isempty(storage) && return nothing
    return _sparse_value_at(storage, 1), 2
end

function Base.iterate(storage::Sparse, state::Int)
    state > length(storage) && return nothing
    return _sparse_value_at(storage, state), state + 1
end

# A table/entity-indexed view into an entity-keyed `Sparse` set (internal).
struct SparseView{C,V<:AbstractVector{C},E<:AbstractVector{Entity}} <: AbstractVector{C}
    storage::Sparse{C,V}
    entities::E
end

_sparse_view_type(::Type{Sparse{C,V}}) where {C,V} = SparseView{C,V,Entities}

@inline function _sparse_view(storage::Sparse{C,V}, entities::E) where {C,V,E<:AbstractVector{Entity}}
    return SparseView{C,V,E}(storage, entities)
end

function _sparse_optional_view(storage::Sparse, entities::AbstractVector{Entity})
    for entity in entities
        _sparse_has(storage, entity) && return _sparse_view(storage, entities)
    end
    return nothing
end

Base.length(view::SparseView) = length(view.entities)
Base.isempty(view::SparseView) = isempty(view.entities)
Base.size(view::SparseView) = (length(view),)
Base.axes(view::SparseView) = (Base.OneTo(length(view)),)
Base.IndexStyle(::Type{<:SparseView}) = IndexLinear()
Base.eachindex(view::SparseView) = Base.OneTo(length(view))
Base.firstindex(::SparseView) = 1
Base.lastindex(view::SparseView) = length(view)

@inline function Base.getindex(view::SparseView, i::Integer)
    @boundscheck checkbounds(view.entities, i)
    return _sparse_get(view.storage, @inbounds(view.entities[i]))
end

@inline function Base.setindex!(view::SparseView, value, i::Integer)
    @boundscheck checkbounds(view.entities, i)
    return _sparse_set!(view.storage, @inbounds(view.entities[i]), value)
end

Base.view(view::SparseView, ::Colon) = view
Base.view(view::SparseView, inds::AbstractUnitRange) =
    _sparse_view(view.storage, Base.view(view.entities, inds))

function Base.fill!(view::SparseView, value)
    for i in eachindex(view)
        view[i] = value
    end
    return view
end

function Base.iterate(view::SparseView)
    isempty(view) && return nothing
    return view[1], 2
end

function Base.iterate(view::SparseView, state::Int)
    state > length(view) && return nothing
    return view[state], state + 1
end

@generated function _sparse_query_view(
    storage::Sparse{C,V},
    entities::AbstractVector{Entity},
    ::Val{FIELDS},
    ::Val{READONLY},
    ::Val{OPTIONAL},
) where {C,V,FIELDS,READONLY,OPTIONAL}
    if OPTIONAL
        setup = quote
            view = _sparse_optional_view(storage, entities)
            if view === nothing
                return nothing
            end
        end
    else
        setup = :(view = _sparse_view(storage, entities))
    end

    body = Expr[]
    FIELDS && push!(body, :(view = FieldViewable(view)))
    READONLY && push!(body, :(view = ReadOnly(view)))
    return quote
        $setup
        $(Expr(:block, body...))
        return view
    end
end

unpack(a::SparseView) = a

_new_component_columns(::Type{Storage{_SparseStorage{A}}}, ::Type{C}) where {A,C} =
    _storage_type(Storage{_SparseStorage{A}}, C)()

@inline _column_or_empty(storage::Sparse, ::Sparse, ::Integer) = storage
@inline _column_at(storage::Sparse, ::Integer) = storage

@inline function _get_component(storage::Sparse, ::UInt32, ::UInt32, entity::Entity)
    return _sparse_get(storage, entity)
end

@inline function _set_component!(storage::Sparse, ::UInt32, ::UInt32, entity::Entity, value)
    return _sparse_set!(storage, entity, value)
end

@inline _insert_component!(storage::Sparse, entity::Entity, value) = _sparse_set!(storage, entity, value)

function _fill_component_values!(
    storage::Sparse,
    entities::AbstractVector{Entity},
    start_idx::Int,
    end_idx::Int,
    value,
)
    for i in start_idx:end_idx
        _sparse_set!(storage, entities[i], value)
    end
    return nothing
end

@inline _instantiate_column!(storage::Sparse, ::Sparse, ::Int) = storage

@inline _column_for_write!(storage::Sparse, ::Sparse, ::Integer) = storage

@inline function _activate_column!(storage::Sparse, ::Sparse, ::Int, cap::Int)
    sizehint!(storage, cap)
    return nothing
end

@inline _clear_column!(::Sparse, ::Sparse, ::UInt32) = nothing

@inline function _ensure_column_size!(storage::Sparse, ::Sparse, ::UInt32, needed::Int)
    # Pre-reserve an empty store; otherwise capacity is grown amortized by the
    # per-entity insertions. A tight `sizehint!` to the growing batch target on
    # every batch would reallocate each time.
    isempty(storage) && sizehint!(storage, needed)
    return nothing
end

@inline _move_component_data!(
    ::Sparse,
    ::UInt32,
    ::UInt32,
    ::UInt32,
) = nothing

@generated function _copy_component_data!(
    storage::Sparse{C,V},
    ::UInt32,
    ::UInt32,
    ::UInt32,
    ::CP,
    source_entity::Entity,
    dest_entity::Entity,
) where {C,V,CP<:Val}
    if CP === Val{:ref} || isbitstype(C)
        value_expr = :(_sparse_get(storage, source_entity))
    elseif CP === Val{:copy} || all(isbitstype, fieldtypes(C))
        value_expr = :(_shallow_copy(_sparse_get(storage, source_entity)))
    else
        value_expr = :(deepcopy(_sparse_get(storage, source_entity)))
    end
    return quote
        _sparse_set!(storage, dest_entity, $value_expr)
        return nothing
    end
end

@inline _copy_component_data_to_end!(
    ::Sparse,
    ::UInt32,
    ::UInt32,
) = nothing

@inline function _remove_component_data!(storage::Sparse, ::UInt32, ::UInt32, entity::Entity)
    _sparse_remove_entity!(storage, entity)
    return nothing
end

@inline _swap_component_data!(::Sparse, ::UInt32, ::Int, ::Int) = nothing

# Row permutation is a no-op for entity-keyed storage: no data position depends
# on the table's row order, so there is nothing to move. Unlike the dense
# methods this does not mark rows in `entity_index`; that is safe because the
# marking is only consulted to skip already-permuted *row-ordered* data, and
# `sort_entities!` rebuilds the entity index afterwards. This relies on sparse
# storage never holding row-ordered data.
@inline _permute_component_cycle!(
    ::Sparse,
    ::UInt32,
    ::Entities,
    ::Vector{_EntityIndex},
    ::Int,
) = nothing
