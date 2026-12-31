"""
    Sparse

Entity-keyed sparse component storage. Values are kept in a dense vector and
an entity-to-dense-index map provides lookup by entity. Use
`Component => (sparse=true,)` in the [`World`](@ref) constructor.
"""
mutable struct Sparse{C} <: AbstractVector{C}
    entities::Vector{Entity}
    values::Vector{C}
    indices::Vector{Int}
    assigned::Vector{Bool}
end

Sparse{C}() where {C} = Sparse{C}(Entity[], C[], Int[], Bool[])
Sparse(::Type{C}) where {C} = Sparse{C}()

_is_sparse_storage(::Type{A}) where {A} = A <: Sparse
_storage_container_type(::Type{A}) where {A} = A <: Sparse ? A : Vector{A}

@inline _sparse_slot(entity::Entity) = Int(entity._id) + 1
@inline function _same_entity(a::Entity, b::Entity)
    return a._id == b._id && a._gen == b._gen
end

@inline function _sparse_find(storage::Sparse, entity::Entity)
    slot = _sparse_slot(entity)
    slot <= length(storage.indices) || return 0
    i = @inbounds storage.indices[slot]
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

@inline function _sparse_set_at!(storage::Sparse, i::Int, value)
    @inbounds storage.values[i] = value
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

function _sparse_ensure_entity!(storage::Sparse{C}, entity::Entity) where {C}
    existing = _sparse_find(storage, entity)
    existing != 0 && return existing, false

    slot = _sparse_slot(entity)
    if slot <= length(storage.indices)
        stale = @inbounds storage.indices[slot]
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
    i = _sparse_find(storage, entity)
    if i == 0
        i, _ = _sparse_ensure_entity!(storage, entity)
    end
    return _sparse_set_at!(storage, i, value)
end

function _sparse_move_value!(storage::Sparse, i::Int, last::Int)
    if @inbounds storage.assigned[last]
        @inbounds storage.values[i] = storage.values[last]
    end
    @inbounds storage.assigned[i] = storage.assigned[last]
    return nothing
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
        _sparse_move_value!(storage, i, last)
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
    sizehint!(storage.entities, n)
    sizehint!(storage.values, n)
    sizehint!(storage.assigned, n)
    sizehint!(storage.indices, n)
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

"""A table/entity-indexed view into an entity-keyed `Sparse` set."""
struct SparseView{C,E<:AbstractVector{Entity}} <: AbstractVector{C}
    storage::Sparse{C}
    entities::E
end

_sparse_view_type(::Type{C}) where {C} = SparseView{C,Entities}

@inline function _sparse_view(storage::Sparse{C}, entities::E) where {C,E<:AbstractVector{Entity}}
    return SparseView{C,E}(storage, entities)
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
    storage::Sparse{C},
    entities::AbstractVector{Entity},
    ::Val{FIELDS},
    ::Val{READONLY},
    ::Val{OPTIONAL},
) where {C,FIELDS,READONLY,OPTIONAL}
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

@inline _component_type(::Type{A}) where {A<:AbstractArray} = eltype(A)
@inline _storage_array_type(::Type{A}) where {A<:AbstractArray} = A

function _new_storage(::Type{S}, ::Type{C}) where {S<:Storage,C}
    _storage_type(S, C)()
end

function _new_storage(::Type{Storage{StructArray}}, ::Type{C}) where {C}
    StructArray(C)
end

function _new_storage(::Type{Storage{GPUStructArray{B}}}, ::Type{C}) where {B,C}
    GPUStructArray{B}(C)
end

function _storage_type(::Type{<:Storage{T}}, ::Type{C}) where {T,C}
    T{C}
end

function _storage_type(::Type{Storage{StructArray}}, ::Type{C}) where {C}
    _StructArray_type(C)
end

function _storage_type(::Type{Storage{GPUStructArray{B}}}, ::Type{C}) where {B,C}
    _GPUStructArray_type(C, Val{B}())
end

function _storage_type(::Type{Storage{GPUVector{B}}}, ::Type{C}) where {B,C}
    GPUVector{B,C,_gpuvector_type(C, Val{B}())}
end

function _new_component_columns(::Type{Storage{Sparse}}, ::Type{C}) where {C}
    return Sparse{C}()
end

function _new_component_columns(::Type{S}, ::Type{C}) where {S<:Storage,C}
    return _storage_type(S, C)[]
end

function _new_component_empty(::Type{S}, ::Type{C}) where {S<:Storage,C}
    return _new_storage(S, C)
end

@inline function _column_or_empty(cols::Vector{A}, empty::A, table::Integer) where {A<:AbstractArray}
    return table <= length(cols) ? (@inbounds cols[table]) : empty
end

@inline _column_or_empty(storage::Sparse, ::Sparse, ::Integer) = storage
@inline _column_at(cols::Vector, table::Integer) = @inbounds cols[table]
@inline _column_at(storage::Sparse, ::Integer) = storage

@noinline function _type_vector(@nospecialize(T::Type{<:Tuple}))::Vector{Any}
    n = fieldcount(T)
    types = Vector{Any}(undef, n)
    for i in 1:n
        @inbounds types[i] = fieldtype(T, i)
    end
    return types
end

@noinline function _new_component_relations_vector(relation_flags::Vector{Bool})
    relations = Vector{_ComponentRelations}(undef, length(relation_flags))
    for i in eachindex(relation_flags)
        @inbounds relations[i] = _new_component_relations(relation_flags[i])
    end
    return relations
end

@noinline function _new_columns_vector(modes::Vector{Any}, types::Vector{Any})
    length(modes) == length(types) ||
        throw(ArgumentError("storage modes and component types must have the same length"))
    columns = Memory{Any}(undef, length(types))
    for i in eachindex(types)
        @inbounds columns[i] = _new_component_columns(modes[i], types[i])
    end
    return columns
end

@noinline function _new_empties_vector(modes::Vector{Any}, types::Vector{Any})
    length(modes) == length(types) ||
        throw(ArgumentError("storage modes and component types must have the same length"))
    empties = Memory{Any}(undef, length(types))
    for i in eachindex(types)
        @inbounds empties[i] = _new_component_empty(modes[i], types[i])
    end
    return empties
end

@inline function _get_component(cols::Vector{A}, arch::UInt32, row::UInt32, ::Entity) where {A<:AbstractArray}
    return @inbounds cols[arch][row]
end

@inline function _get_component(storage::Sparse, ::UInt32, ::UInt32, entity::Entity)
    return _sparse_get(storage, entity)
end

@inline function _set_component!(
    cols::Vector{A},
    arch::UInt32,
    row::UInt32,
    ::Entity,
    value,
) where {A<:AbstractArray}
    return @inbounds cols[arch][row] = value
end

@inline function _set_component!(storage::Sparse, ::UInt32, ::UInt32, entity::Entity, value)
    return _sparse_set!(storage, entity, value)
end

@inline _insert_component!(col::AbstractVector, ::Entity, value) = push!(col, value)
@inline _insert_component!(storage::Sparse, entity::Entity, value) = _sparse_set!(storage, entity, value)

function _fill_component_values!(
    col::AbstractVector,
    ::AbstractVector{Entity},
    start_idx::Int,
    end_idx::Int,
    value,
)
    fill!(view(col, start_idx:end_idx), value)
    return nothing
end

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

@generated function _new_storage_column(::Type{C}, ::Type{A}) where {C,A<:AbstractArray}
    if A <: GPUStructArray
        QB = QuoteNode(_gpu_backend(A))
        return :(GPUStructArray{$QB}(C))
    elseif A <: StructArray
        return :(StructArray(C))
    else
        return :(A())
    end
end

@noinline function _instantiate_column!(
    cols::Vector{A},
    empty::A,
    table::Int,
) where {C,A<:AbstractArray{C,1}}
    old_len = length(cols)
    if table > old_len
        resize!(cols, table)
        @inbounds for i in (old_len+1):table
            cols[i] = empty
        end
    end
    col = _new_storage_column(C, A)
    @inbounds cols[table] = col
    return col
end

@inline _instantiate_column!(storage::Sparse, ::Sparse, ::Int) = storage

@inline function _column_for_write!(
    cols::Vector{A},
    empty::A,
    table::Integer,
) where {C,A<:AbstractArray{C,1}}
    if table > length(cols)
        return _instantiate_column!(cols, empty, Int(table))
    end
    @inbounds col = cols[table]
    return col
end

@inline _column_for_write!(storage::Sparse, ::Sparse, ::Integer) = storage

function _activate_column!(cols::Vector{A}, empty::A, arch::Int, cap::Int) where {C,A<:AbstractArray{C,1}}
    sizehint!(_column_for_write!(cols, empty, arch), cap)
    return
end

function _activate_column!(storage::Sparse, ::Sparse, ::Int, cap::Int)
    sizehint!(storage, cap)
    return nothing
end

@noinline function _clear_column!(cols::Vector{A}, empty::A, arch::UInt32) where {C,A<:AbstractArray{C,1}}
    if arch <= length(cols)
        @inbounds col = cols[arch]
        if col !== empty
            empty!(col)
        end
    end
    return
end

@inline _clear_column!(::Sparse, ::Sparse, ::UInt32) = nothing

function _ensure_column_size!(
    cols::Vector{A},
    empty::A,
    arch::UInt32,
    needed::Int,
) where {C,A<:AbstractArray{C,1}}
    col = _column_for_write!(cols, empty, arch)
    if length(col) < needed
        resize!(col, needed)
    end
    return
end

function _ensure_column_size!(storage::Sparse, ::Sparse, ::UInt32, needed::Int)
    sizehint!(storage, needed)
    return nothing
end

function _move_component_data!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
    row::UInt32,
) where {A<:AbstractArray}
    @inbounds old_vec = cols[old_table]
    @inbounds new_vec = cols[new_table]
    @inbounds push!(new_vec, old_vec[row])
    _swap_remove!(old_vec, row)
end

@inline _move_component_data!(
    ::Sparse,
    ::UInt32,
    ::UInt32,
    ::UInt32,
) = nothing

@generated function _move_component_data!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
    row::UInt32,
) where {A<:_AbstractStructArray}
    names = fieldnames(eltype(A))
    exprs_push_remove = Expr[]
    for name in names
        push!(exprs_push_remove, :(@inbounds push!(new_vec_comp.$name, old_vec_comp.$name[row])))
        push!(exprs_push_remove, :(_swap_remove!(old_vec_comp.$name, row)))
    end
    quote
        @inbounds old_vec = cols[old_table]
        @inbounds new_vec = cols[new_table]
        old_vec_comp = getfield(old_vec, :_components)
        new_vec_comp = getfield(new_vec, :_components)
        $(exprs_push_remove...)
    end
end

@generated function _copy_component_data!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
    old_row::UInt32,
    ::CP,
) where {C,A<:AbstractArray{C,1},CP<:Val}
    # TODO: this can probably be optimized for StructArray storage
    # by moving per component instead of unpacking/packing.
    exprs = Expr[]
    push!(exprs, :(@inbounds old_vec = cols[old_table]))
    push!(exprs, :(@inbounds new_vec = cols[new_table]))

    if CP === Val{:ref} || isbitstype(C)
        # no copy required for isbits types
        if A <: _AbstractStructArray
            return quote
                _copy_component_data_per_field!(cols, old_table, new_table, old_row)
            end
        else
            push!(exprs, :(push!(new_vec, old_vec[old_row])))
        end
    elseif CP === Val{:copy} || all(isbitstype, fieldtypes(C))
        # no deep copy required for types with all isbits fields
        push!(exprs, :(push!(new_vec, _shallow_copy(old_vec[old_row]))))
    else # CP === Val{:deepcopy}
        # validity if checked before the call.
        push!(exprs, :(push!(new_vec, deepcopy(old_vec[old_row]))))
    end

    push!(exprs, Expr(:return, :nothing))

    return quote
        @inbounds begin
            $(Expr(:block, exprs...))
        end
    end
end

@inline function _copy_component_data!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
    old_row::UInt32,
    mode::Val,
    ::Entity,
    ::Entity,
) where {C,A<:AbstractArray{C,1}}
    return _copy_component_data!(cols, old_table, new_table, old_row, mode)
end

@generated function _copy_component_data!(
    storage::Sparse{C},
    ::UInt32,
    ::UInt32,
    ::UInt32,
    ::CP,
    source_entity::Entity,
    dest_entity::Entity,
) where {C,CP<:Val}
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

@generated function _copy_component_data_per_field!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
    old_row::UInt32,
) where {A<:_AbstractStructArray}
    names = fieldnames(eltype(A))
    exprs = Expr[]
    for name in names
        push!(exprs, :(@inbounds push!(new_vec_comp.$name, old_vec_comp.$name[old_row])))
    end
    return quote
        @inbounds old_vec = cols[old_table]
        @inbounds new_vec = cols[new_table]
        old_vec_comp = getfield(old_vec, :_components)
        new_vec_comp = getfield(new_vec, :_components)
        $(exprs...)
        return nothing
    end
end

function _copy_component_data_to_end!(
    cols::Vector{A},
    old_table::UInt32,
    new_table::UInt32,
) where {A<:AbstractArray}
    @inbounds old_vec = cols[old_table]
    @inbounds new_vec = cols[new_table]
    _copy_old_data!(new_vec, old_vec)
    return nothing
end

@inline _copy_component_data_to_end!(
    ::Sparse,
    ::UInt32,
    ::UInt32,
) = nothing

function _copy_old_data!(new_vec::AbstractVector, old_vec::AbstractVector)
    copyto!(new_vec, length(new_vec) - length(old_vec) + 1, old_vec, 1, length(old_vec))
end

function _copy_old_data!(new_vec::Vector, old_vec::Vector)
    unsafe_copyto!(new_vec, length(new_vec) - length(old_vec) + 1, old_vec, 1, length(old_vec))
end

function _copy_old_data!(new_vec::GPUVector, old_vec::GPUVector)
    unsafe_copyto!(new_vec, length(new_vec) - length(old_vec) + 1, old_vec, 1, length(old_vec))
end

function _copy_old_data!(new_vec::_AbstractStructArray, old_vec::_AbstractStructArray)
    unsafe_copyto!(new_vec, length(new_vec) - length(old_vec) + 1, old_vec, 1, length(old_vec))
end

function _remove_component_data!(cols::Vector{A}, arch::UInt32, row::UInt32) where {A<:AbstractArray}
    @inbounds col = cols[arch]
    _swap_remove!(col, row)
end

@inline function _remove_component_data!(
    cols::Vector{A},
    arch::UInt32,
    row::UInt32,
    ::Entity,
) where {A<:AbstractArray}
    return _remove_component_data!(cols, arch, row)
end

@inline function _remove_component_data!(storage::Sparse, ::UInt32, ::UInt32, entity::Entity)
    _sparse_remove_entity!(storage, entity)
    return nothing
end

@generated function _remove_component_data!(
    cols::Vector{A},
    arch::UInt32,
    row::UInt32,
) where {A<:_AbstractStructArray}
    names = fieldnames(eltype(A))
    exprs_remove = Expr[]
    for name in names
        push!(exprs_remove, :(_swap_remove!(getfield(col, :_components).$name, row)))
    end
    quote
        @inbounds col = cols[arch]
        $(exprs_remove...)
    end
end

struct _ComponentRelations
    archetypes::Vector{Int} # Relation index per archetype
    targets::Vector{Entity} # Target entity ID per table
end

function _new_component_relations(is_relation::Bool)
    if is_relation
        return _ComponentRelations(Int[0], Entity[_no_entity])
    else
        return _ComponentRelations(Int[], Entity[])
    end
end

function _add_archetype_column!(rel::_ComponentRelations)
    push!(rel.archetypes, 0)
end

function _add_table_column!(rel::_ComponentRelations)
    push!(rel.targets, _no_entity)
end

function _activate_archetype_column!(rel::_ComponentRelations, arch::Int, index::Int)
    @inbounds rel.archetypes[arch] = index
end

function _activate_table_column!(rel::_ComponentRelations, table::Int, entity::Entity)
    @inbounds rel.targets[table] = entity
end

@inline function _swap_component_data!(
    cols::Vector{A},
    arch::UInt32,
    i::Int,
    j::Int,
) where {A<:AbstractArray}
    @inbounds col = cols[arch]
    _swap_indices!(col, i, j)
end

@inline _swap_component_data!(::Sparse, ::UInt32, ::Int, ::Int) = nothing

@inline _permute_component_cycle!(
    ::Sparse,
    ::UInt32,
    ::Entities,
    ::Vector{_EntityIndex},
    ::Int,
) = nothing

@generated function _swap_component_data!(
    cols::Vector{A},
    arch::UInt32,
    i::Int,
    j::Int,
) where {A<:_AbstractStructArray}
    names = fieldnames(eltype(A))
    exprs_swap = Expr[]
    for name in names
        push!(exprs_swap, :(_swap_indices!(getfield(col, :_components).$name, i, j)))
    end
    quote
        @inbounds col = cols[arch]
        $(exprs_swap...)
    end
end

@inline @generated function _permute_component_cycle!(
    cols::Vector{A},
    table::UInt32,
    entities::Entities,
    entity_index::Vector{_EntityIndex},
    start::Int,
) where {A<:AbstractArray}
    names = fieldnames(eltype(A))

    if A <: _AbstractStructArray
        tmp_syms = Symbol[gensym(:tmp) for _ in names]

        tmp_exprs = Expr[
            :(@inbounds $(tmp_syms[i]) = getfield(comps, $(QuoteNode(names[i])))[start]) for i in eachindex(names)
        ]

        shift_exprs = Expr[
            :(getfield(comps, $(QuoteNode(name)))[row] = getfield(comps, $(QuoteNode(name)))[next_row]) for
            name in names
        ]

        final_exprs = Expr[
            :(getfield(comps, $(QuoteNode(names[i])))[row] = $(tmp_syms[i])) for i in eachindex(names)
        ]
    else
        tmp_exprs = Expr[:(@inbounds tmp = col[start])]

        shift_exprs = Expr[:(col[row] = col[next_row])]

        final_exprs = Expr[:(col[row] = tmp)]
    end

    return quote
        @inbounds col = cols[table]
        $(A <: _AbstractStructArray ? :(comps = getfield(col, :_components)) : (:(nothing)))

        $(tmp_exprs...)

        row = start

        @inbounds while true
            entity = entities[row]
            index = entity_index[entity._id]
            next_row = Int(index.row)

            entity_index[entity._id] = _EntityIndex(UInt32(0), index.row)

            if next_row == start
                $(final_exprs...)
                break
            end

            $(shift_exprs...)

            row = next_row
        end

        return nothing
    end
end
