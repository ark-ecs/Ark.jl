# IsA inheritance resolution.
#
# `IsA` is an ordinary relation as far as storage is concerned: its target is
# stored once per table in `_relations[isa_id].targets[table.id]` (see
# storage.jl), so all entities in a table share the same prototype. Only the
# *resolution* of inherited components is special: an entity that does not
# own a component may inherit it from its IsA target, transitively.
#
# Everything here is deliberately on the slow path. Generated functions bake
# in a compile-time `isa_id` (0 for worlds without `Relation{IsA}`) and only
# call these helpers when the entity's own table does not contain the
# requested component. Query iteration only consults them for archetypes
# with relations, which never inherit through the no-relation fast path.

"""
    _isa_id(state::_WorldState)::Int

Component id of the `IsA` relation in `state`, or 0 if the world does not
declare `Relation{IsA}`. Cached in the world state at construction so this
is a plain field load (no allocation) on the query hot path; generated code
bakes the id in at compile time where the storage type is known.
"""
@inline _isa_id(state::_WorldState)::Int = Int(state._isa_id)

@inline function _isa_target(state::_WorldState, table::UInt32, isa_id::Int)::Entity
    targets = state._relations[isa_id].targets
    if table <= length(targets)
        return @inbounds targets[Int(table)]
    end
    return _no_entity
end

# Whether `target` is a usable IsA ancestor: a live, non-zero entity with a
# row in some table. `_cleanup_archetypes` resets targets of removed bases
# to `zero_entity`, which fails the liveness check, so chains stop there.
@inline function _isa_alive(state::_WorldState, target::Entity)::Bool
    return target._id != 0 && is_alive(state, target)
end

"""
    _resolve_inherited(state, start_table, isa_id, comp_id)

Find the first ancestor of `start_table` (following `IsA` targets) whose
table owns component `comp_id`. Returns its `_EntityIndex`, or `nothing` if
the chain ends (no `IsA`, dead/zero target). The walk is bounded by
`length(state._entities)`: a chain of distinct entities cannot be longer,
so exhausting the bound only happens for a cycle written via an unchecked
path, and yields `nothing` instead of looping forever.
"""
function _resolve_inherited(
    state::_WorldState,
    start_table::UInt32,
    isa_id::Int,
    comp_id::Int,
)::Union{_EntityIndex,Nothing}
    isa_id == 0 && return nothing
    # A chain of distinct live entities can't exceed the entity index;
    # past that we must have revisited one, i.e. a cycle.
    remaining = length(state._entities)
    table = start_table
    while remaining > 0
        target = _isa_target(state, table, isa_id)
        _isa_alive(state, target) || return nothing
        idx = @inbounds state._entities[target._id]
        idx.table == UInt32(0) && return nothing
        _get_bit(state._table_masks[idx.table], comp_id) && return idx
        table = idx.table
        remaining -= 1
    end
    return nothing
end

"""
    _has_inherited_mask(state, start_table, isa_id, mask)

Whether the `IsA` chain of `start_table` collectively contains every bit of
`mask` (the entity's own table is not consulted).
"""
function _has_inherited_mask(
    state::_WorldState,
    start_table::UInt32,
    isa_id::Int,
    mask::_Mask,
)::Bool
    isa_id == 0 && return false
    # Bits already present on the entity itself do not need an ancestor.
    remaining = _clear_bits(mask, @inbounds state._table_masks[start_table])
    _is_zero(remaining) && return true
    table = start_table
    # Bounded like `_resolve_inherited`: exhausting `length(state._entities)`
    # steps means the chain revisited an entity (a cycle), so stop.
    steps_left = length(state._entities)
    while steps_left > 0
        target = _isa_target(state, table, isa_id)
        _isa_alive(state, target) || return false
        idx = @inbounds state._entities[target._id]
        idx.table == UInt32(0) && return false
        remaining = _clear_bits(remaining, state._table_masks[idx.table])
        _is_zero(remaining) && return true
        table = idx.table
        steps_left -= 1
    end
    return false
end

"""
    _matches_inherited(state, filter, table, isa_id)

Whether `table` matches `filter` through inheritance. Stage 1 rule:
required (base tuple) components must be owned by the table itself; only
`with` components (`filter.inheritable_mask`) may be satisfied by an `IsA`
ancestor. No bit of `filter.exclude_mask` may be present on the table or
any ancestor. Relation-target constraints (`filter.relations`) are checked
separately by the caller.
"""
function _matches_inherited(
    state::_WorldState,
    filter::_MaskFilter,
    table::_Table,
    isa_id::Int,
)::Bool
    isa_id == 0 && return false
    own_mask = @inbounds state._table_masks[table.id]
    # Required bits (mask minus the inheritable `with` bits) must be owned.
    if !_contains_all(own_mask, _clear_bits(filter.mask, filter.inheritable_mask))
        return false
    end
    if filter.has_excluded && _contains_any(own_mask, filter.exclude_mask)
        return false
    end
    remaining = _clear_bits(filter.inheritable_mask, own_mask)

    # Walk the whole chain: even when `remaining` is already zero, an
    # ancestor may carry an excluded component.
    current = table.id
    # Bounded like `_resolve_inherited`: an acyclic chain visits at most
    # `length(state._entities) - 1` ancestors (the starting entity cannot
    # appear in it), so running out of steps means a cycle was revisited.
    steps_left = length(state._entities)
    while true
        steps_left <= 0 && return false
        target = _isa_target(state, current, isa_id)
        _isa_alive(state, target) || break
        idx = @inbounds state._entities[target._id]
        idx.table == UInt32(0) && break
        ancestor_mask = @inbounds state._table_masks[idx.table]
        if filter.has_excluded && _contains_any(ancestor_mask, filter.exclude_mask)
            return false
        end
        remaining = _clear_bits(remaining, ancestor_mask)
        current = idx.table
        steps_left -= 1
    end
    return _is_zero(remaining)
end

"""
    _table_matches_filter(state, filter, table, isa_id)

Full per-table match for a relation archetype: own-mask match, or inherited
match, plus the relation-target constraints. Used on the `has_relations`
path of query iteration and counting when the world declares `IsA`.
"""
function _table_matches_filter(
    state::_WorldState,
    filter::_MaskFilter,
    table::_Table,
    isa_id::Int,
)::Bool
    _matches(state._relations, table, filter.relations) || return false
    if isa_id == 0
        return _matches(filter, @inbounds state._archetypes_hot[table.archetype])
    end
    return _matches_inherited(state, filter, table, isa_id)
end

"""
    _check_isa_cycle!(state, entity, isa_id, new_target)

Throw if setting `entity`'s `IsA` target to `new_target` would create a
cycle: i.e. `new_target` is `entity` itself, or transitively inherits from
`entity`. Called on write paths (checked mode only), never in hot loops.
"""
function _check_isa_cycle!(
    state::_WorldState,
    entity::Entity,
    isa_id::Int,
    new_target::Entity,
)
    isa_id == 0 && return nothing
    _isa_alive(state, new_target) || return nothing
    # Bounded like `_resolve_inherited`: an acyclic chain not reaching
    # `entity` visits at most `length(state._entities) - 1` targets, so
    # running out of steps means the chain contains a cycle.
    steps_left = length(state._entities)
    target = new_target
    while true
        steps_left <= 0 && throw(ArgumentError("IsA chain contains a cycle"))
        if target._id == entity._id
            throw(ArgumentError("IsA relation would create a cycle"))
        end
        idx = @inbounds state._entities[target._id]
        idx.table == UInt32(0) && return nothing
        nxt = _isa_target(state, idx.table, isa_id)
        _isa_alive(state, nxt) || return nothing
        target = nxt
        steps_left -= 1
    end
end

"""
    _throw_missing_inherited_component(::Type{T})

`@noinline` error used when a component is neither owned nor inherited.
"""
@noinline function _throw_missing_inherited_component(::Type{T}) where {T}
    throw(ArgumentError(lazy"entity has no $T component"))
end
