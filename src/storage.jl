"""
    Sparse

Marks a component for sparse storage. Each value lives in its own heap-allocated
`Ref` cell; archetype transitions move only the cell references, never the values.
Removed `isbits` cells are retained for reuse.
Use `Component => (sparse=true,)` in the [`World`](@ref) constructor.
"""
struct Sparse{C} <: AbstractVector{C}
    refs::Vector{Base.RefValue{C}}
    free_refs::Vector{Base.RefValue{C}}
end

Sparse{C}() where {C} = Sparse{C}(Vector{Base.RefValue{C}}(), Vector{Base.RefValue{C}}())
Sparse{C}(refs::Vector{Base.RefValue{C}}) where {C} = Sparse{C}(refs, Vector{Base.RefValue{C}}())
Sparse(::Type{C}) where {C} = Sparse{C}()

@inline function _sparse_ref(storage::Sparse, i::Integer)
    @boundscheck checkbounds(storage.refs, i)
    return @inbounds storage.refs[i]
end
@inline _sparse_get(storage::Sparse, i::Integer) = _sparse_ref(storage, i)[]

@generated function _sparse_zero_value(::Type{C}) where {C}
    if isbitstype(C)
        return QuoteNode(Base.RefValue{C}()[])
    end
    return nothing
end

@inline function _take_sparse_ref!(storage::Sparse{C}) where {C}
    if isempty(storage.free_refs)
        return Base.RefValue{C}()
    end
    return pop!(storage.free_refs)
end

@inline function _recycle_sparse_ref!(storage::Sparse{C}, ref::Base.RefValue{C}) where {C}
    if isbitstype(C)
        ref[] = _sparse_zero_value(C)
        push!(storage.free_refs, ref)
    end
    return nothing
end

@inline function _sparse_set!(storage::Sparse{C}, i::Integer, value) where {C}
    @boundscheck checkbounds(storage.refs, i)
    if isassigned(storage.refs, i)
        _sparse_ref(storage, i)[] = value
    else
        storage.refs[i] = Base.RefValue{C}(value)
    end
    return value
end

function _push_sparse_ref!(storage::Sparse, ref::Base.RefValue{C}) where {C}
    push!(storage.refs, ref)
    return storage
end

Base.length(storage::Sparse) = length(storage.refs)
Base.isempty(storage::Sparse) = isempty(storage.refs)
Base.size(storage::Sparse) = (length(storage),)
function Base.empty!(storage::Sparse{C}) where {C}
    if isbitstype(C)
        for ref in storage.refs
            ref[] = _sparse_zero_value(C)
        end
        append!(storage.free_refs, storage.refs)
    end
    empty!(storage.refs)
    return storage
end
function Base.resize!(storage::Sparse{C}, n::Integer) where {C}
    n >= 0 || throw(ArgumentError("cannot resize a sparse storage to a negative length"))
    old_length = length(storage.refs)
    if n < old_length
        for i in (n + 1):old_length
            @inbounds _recycle_sparse_ref!(storage, storage.refs[i])
        end
    end
    resize!(storage.refs, n)
    if n > old_length
        for i in (old_length + 1):n
            @inbounds storage.refs[i] = _take_sparse_ref!(storage)
        end
    end
    return storage
end
function Base.sizehint!(storage::Sparse{C}, n::Integer) where {C}
    sizehint!(storage.refs, n)
    if isbitstype(C)
        sizehint!(storage.free_refs, n)
    end
    return storage
end
Base.IndexStyle(::Type{<:Sparse}) = IndexLinear()
Base.eachindex(storage::Sparse) = Base.OneTo(length(storage))
Base.firstindex(storage::Sparse) = firstindex(storage.refs)
Base.lastindex(storage::Sparse) = length(storage)

@inline function Base.getindex(storage::Sparse, i::Integer)
    return _sparse_get(storage, i)
end

"""
    pointer(column::Sparse, row::Integer)

Return the address of a sparse component value. The address is stable across
archetype moves and row permutations, but is valid only while the component is
attached. As with other Julia pointers, non-isbits values must not be dereferenced
as raw memory.
"""
@inline function Base.pointer(storage::Sparse{C}, i::Integer) where {C}
    return Base.unsafe_convert(Ptr{C}, _sparse_ref(storage, i))
end

@inline function Base.setindex!(storage::Sparse{C}, value, i::Integer) where {C}
    return _sparse_set!(storage, i, value)
end

function Base.push!(storage::Sparse{C}, value) where {C}
    if isempty(storage.free_refs)
        ref = Base.RefValue{C}(value)
    else
        ref = pop!(storage.free_refs)
        ref[] = value
    end
    push!(storage.refs, ref)
    return storage
end

function Base.pop!(storage::Sparse)
    ref = pop!(storage.refs)
    value = ref[]
    _recycle_sparse_ref!(storage, ref)
    return value
end

function Base.fill!(storage::Sparse{C}, value) where {C}
    for i in eachindex(storage)
        _sparse_set!(storage, i, value)
    end
    return storage
end

function Base.iterate(storage::Sparse)
    isempty(storage) && return nothing
    return _sparse_get(storage, 1), 2
end

function Base.iterate(storage::Sparse, state::Int)
    state > length(storage) && return nothing
    return _sparse_get(storage, state), state + 1
end

# Moving or removing a sparse row transfers Ref cells, so the addresses of the
# values themselves never change.
function _swap_remove!(storage::Sparse, i::UInt32)::Bool
    last_index = length(storage.refs)
    swapped = i != last_index
    if swapped
        storage.refs[i], storage.refs[last_index] = storage.refs[last_index], storage.refs[i]
    end
    pop!(storage.refs)
    return swapped
end

# Unlike _swap_remove!, actual removal recycles the cell for future sparse values.
function _remove_sparse_ref!(storage::Sparse, i::UInt32)::Bool
    last_index = length(storage.refs)
    swapped = i != last_index
    if swapped
        storage.refs[i], storage.refs[last_index] = storage.refs[last_index], storage.refs[i]
    end
    ref = pop!(storage.refs)
    _recycle_sparse_ref!(storage, ref)
    return swapped
end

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

function _new_component_columns(::Type{S}, ::Type{C}) where {S<:Storage,C}
    return _storage_type(S, C)[]
end

function _new_component_empty(::Type{S}, ::Type{C}) where {S<:Storage,C}
    return _new_storage(S, C)
end

@inline function _column_or_empty(cols::Vector{A}, empty::A, table::Integer) where {A<:AbstractArray}
    return table <= length(cols) ? (@inbounds cols[table]) : empty
end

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

@inline function _get_component(cols::Vector{A}, arch::UInt32, row::UInt32) where {A<:AbstractArray}
    return @inbounds cols[arch][row]
end

@inline function _set_component!(
    cols::Vector{A},
    arch::UInt32,
    row::UInt32,
    value,
) where {A<:AbstractArray}
    return @inbounds cols[arch][row] = value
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

function _activate_column!(cols::Vector{A}, empty::A, arch::Int, cap::Int) where {C,A<:AbstractArray{C,1}}
    sizehint!(_column_for_write!(cols, empty, arch), cap)
    return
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

function _move_component_data!(
    cols::Vector{Sparse{C}},
    old_table::UInt32,
    new_table::UInt32,
    row::UInt32,
) where {C}
    @inbounds old_vec = cols[old_table]
    @inbounds new_vec = cols[new_table]
    _push_sparse_ref!(new_vec, _sparse_ref(old_vec, row))
    _swap_remove!(old_vec, row)
    return nothing
end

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

function _copy_component_data_to_end!(
    cols::Vector{Sparse{C}},
    old_table::UInt32,
    new_table::UInt32,
) where {C}
    @inbounds old_vec = cols[old_table]
    @inbounds new_vec = cols[new_table]
    old_len = length(old_vec.refs)
    old_len == 0 && return nothing
    start = length(new_vec.refs) - old_len + 1
    # The destination was resized with placeholder cells. Recycle those cells,
    # then transfer ownership of the source cells instead of copying them.
    for i in start:length(new_vec.refs)
        @inbounds _recycle_sparse_ref!(new_vec, new_vec.refs[i])
    end
    copyto!(new_vec.refs, start, old_vec.refs, 1, old_len)
    empty!(old_vec.refs)
    return nothing
end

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

@inline function _remove_component_data!(cols::Vector{Sparse{C}}, arch::UInt32, row::UInt32) where {C}
    @inbounds col = cols[arch]
    _remove_sparse_ref!(col, row)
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

function _swap_component_data!(
    cols::Vector{Sparse{C}},
    arch::UInt32,
    i::Int,
    j::Int,
) where {C}
    @inbounds col = cols[arch]
    col.refs[i], col.refs[j] = col.refs[j], col.refs[i]
    return nothing
end

@inline function _permute_component_cycle!(
    cols::Vector{Sparse{C}},
    table::UInt32,
    entities::Entities,
    entity_index::Vector{_EntityIndex},
    start::Int,
) where {C}
    @inbounds begin
        col = cols[table]
        tmp = col.refs[start]
        row = start
        while true
            entity = entities[row]
            index = entity_index[entity._id]
            next_row = Int(index.row)
            entity_index[entity._id] = _EntityIndex(UInt32(0), index.row)
            if next_row == start
                col.refs[row] = tmp
                break
            end
            col.refs[row] = col.refs[next_row]
            row = next_row
        end
    end
    return nothing
end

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
