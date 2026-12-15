
using Preferences

set_preferences!("Ark", "THREAD_SAFE_LOCK" => "false")

using Ark
using DifferentiationInterface
using Enzyme
using FiniteDiff
using ForwardDiff
using GTPSA
using Mooncake
using PolyesterForwardDiff
using Random
using ReverseDiff

struct BPos{T <: Number}
    x::T
    y::T
end

struct BVel{T <: Number}
    dx::T
    dy::T
end

struct BChildOf end

struct EPos{T <: Number}
    x::T
    y::T
end
struct EVel{T <: Number}
    dx::T
    dy::T
end
struct Joint{T <: Number}
    s::T
end
struct ENumRes{T <: Number}
    a::T
end
mutable struct EMut{T <: Number}
    x::T
    y::T
end
struct BTag
    name::String
end
struct BName
    n::String
end

point = [0.1, 0.5]
delta = 10e-5

# Finite-difference agreement ratio: ~1.0 iff the AD gradient matches the local slope
function ratios(f, backend)
    base = f(point)
    d_alpha, d_beta = DifferentiationInterface.gradient(f, backend, point)
    ra = (f([point[1] + delta, point[2]]) - base) / (d_alpha * delta)
    rb = (f([point[1], point[2] + delta]) - base) / (d_beta * delta)
    return ra, rb
end

function run_base_packed_read(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T}, Relation{BChildOf})
    entities = Entity[]
    sizehint!(entities, 20)
    for i in 1:20
        push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BVel{T}(one(T), one(T)))))
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (BPos{T},))
        @inbounds for pos in positions
            total += pos.x + pos.y
        end
    end
    return total
end

function run_base_packed_write(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T})
    for i in 1:20
        new_entity!(world, (BPos{T}(T(i), T(i)), BVel{T}(one(T) + alpha, one(T) + beta)))
    end
    for _ in 1:2
        for (entities, positions, velocities) in Query(world, (BPos{T}, BVel{T}))
            @inbounds for i in eachindex(entities)
                pos = positions[i]
                vel = velocities[i]
                positions[i] = BPos{T}(alpha * (pos.x + vel.dx), beta * (pos.y + vel.dy))
            end
        end
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (BPos{T},))
        @inbounds for pos in positions
            total += pos.x + pos.y
        end
    end
    return total
end

function run_base_setindex(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T})
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BVel{T}(one(T), one(T)))))
    end
    for e in entities
        pos, vel = get_components(world, e, (BPos{T}, BVel{T}))
        world[e][BPos{T}] = BPos{T}(pos.x + alpha, pos.y + beta)
        world[e][BVel{T}] = BVel{T}(vel.dx + alpha, vel.dy + beta)
    end
    total = zero(alpha)
    for (entities, positions, velocities) in Query(world, (BPos{T}, BVel{T}))
        @inbounds for i in eachindex(entities)
            total += positions[i].x + positions[i].y + velocities[i].dx + velocities[i].dy
        end
    end
    return total
end

function run_base_add_components(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T})
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),)))
    end
    for e in entities
        add_components!(world, e, (BVel{T}(one(T) + alpha, one(T) + beta),))
    end
    total = zero(alpha)
    for (entities, positions, velocities) in Query(world, (BPos{T}, BVel{T}))
        @inbounds for i in eachindex(entities)
            total += positions[i].x + velocities[i].dx + velocities[i].dy
        end
    end
    return total
end

function run_base_has_components(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T})
    entities = Entity[]
    for i in 1:20
        if iseven(i)
            push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BVel{T}(one(T), one(T)))))
        else
            push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),)))
        end
    end
    total = Ref(zero(alpha))
    for e in entities
        if has_components(world, e, (BVel{T},))
            pos, vel = get_components(world, e, (BPos{T}, BVel{T}))
            total[] += pos.x + vel.dx * beta
        else
            pos, = get_components(world, e, (BPos{T},))
            total[] += pos.y * alpha
        end
    end
    return total[]
end

function run_base_copy_entity(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BVel{T})
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BVel{T}(one(T), one(T)))))
    end
    for e in entities
        ce = copy_entity!(world, e; remove = (BVel{T},))
        add_components!(world, ce, (BVel{T}(one(T) + beta, one(T) + alpha),))
        cpos, cvel = get_components(world, ce, (BPos{T}, BVel{T}))
        set_components!(world, ce, (BPos{T}(cpos.x + cvel.dx, cpos.y + cvel.dy),))
    end
    total = zero(alpha)
    for (entities, positions, velocities) in Query(world, (BPos{T}, BVel{T}))
        @inbounds for i in eachindex(entities)
            total += positions[i].x + positions[i].y + velocities[i].dx * beta
        end
    end
    return total
end

function run_base_relations(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, Relation{BChildOf})
    relation_total = Ref(zero(alpha + beta))
    function accumulate_position!(accum, entity)
        if has_components(world, entity, (BPos{T},))
            pos, = get_components(world, entity, (BPos{T},))
            accum[] += pos.x + pos.y
        end
        return nothing
    end
    function accumulate_relation_state!(entity, target)
        accumulate_position!(relation_total, entity)
        if target == zero_entity
            pos, = get_components(world, entity, (BPos{T},))
            relation_total[] += pos.x - pos.y
        else
            accumulate_position!(relation_total, target)
        end
        return nothing
    end
    parent1 = new_entity!(world, (BPos{T}(alpha + one(T), beta + one(T)),))
    parent2 = new_entity!(world, (BPos{T}(alpha + beta, alpha - beta),))
    child = new_entity!(world, (BPos{T}(alpha, beta), BChildOf() => parent1))
    relation, = get_relations(world, child, (BChildOf,))
    accumulate_relation_state!(child, relation)
    set_relations!(world, child, (BChildOf => parent2,))
    relation, = get_relations(world, child, (BChildOf,))
    accumulate_relation_state!(child, relation)
    remove_entity!(world, parent2)
    relation, = get_relations(world, child, (BChildOf,))
    accumulate_relation_state!(child, relation)
    return relation_total[]
end

function run_base_observers(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, Relation{BChildOf})
    added_relations = 0
    removed_relations = 0
    removed_entities = 0
    observe!(world, OnAddRelations, (BChildOf,)) do entity
        get_relations(world, entity, (BChildOf,))
        added_relations += 1
        return nothing
    end
    observe!(world, OnRemoveRelations, (BChildOf,)) do entity
        get_relations(world, entity, (BChildOf,))
        removed_relations += 1
        return nothing
    end
    observe!(world, OnRemoveEntity) do entity
        removed_entities += 1
        return nothing
    end
    parent = new_entity!(world, (BPos{T}(alpha, beta),))
    children = Entity[]
    for i in 1:10
        push!(children, new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BChildOf() => parent)))
    end
    other = new_entity!(world, (BPos{T}(one(T) + alpha, one(T) + beta),))
    for c in children
        set_relations!(world, c, (BChildOf => other,))
    end
    remove_entity!(world, parent)
    total = one(alpha) * (1 + removed_entities)
    total += (alpha + beta) * added_relations
    total += alpha * removed_relations
    total += beta * removed_entities
    return total
end

function run_base_ref_accum(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T})
    accum_total = Ref(zero(alpha + beta))
    function accumulate(accum, entity)
        if has_components(world, entity, (BPos{T},))
            pos, = get_components(world, entity, (BPos{T},))
            accum[] += pos.x + pos.y
        end
        return nothing
    end
    for i in 1:20
        e = new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),))
        accumulate(accum_total, e)
    end
    return accum_total[]
end

function run_create_read_interleave(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T})
    total = zero(alpha + beta)
    for i in 1:20
        e = new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),))
        pos, = get_components(world, e, (BPos{T},))
        total += pos.x + pos.y
    end
    return total
end

function run_query_read_interleave(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T})
    total = zero(alpha + beta)
    for i in 1:20
        new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),))
        for (entities, positions) in Query(world, (BPos{T},))
            @inbounds for pos in positions
                total += pos.x + pos.y
            end
        end
    end
    return total
end

function run_string_relation(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, Relation{BChildOf}, Relation{BTag})
    p1 = new_entity!(world, (BPos{T}(alpha, beta),))
    p2 = new_entity!(world, (BPos{T}(beta, alpha),))
    c = new_entity!(world, (BPos{T}(one(T), one(T)), BChildOf() => p1, BTag("child") => p2))
    for i in 1:5
        new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta),))
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (BPos{T},))
        @inbounds for pos in positions
            total += pos.x + pos.y
        end
    end
    set_relations!(world, c, (BChildOf => p2,))
    return total
end

function run_string_component(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, BName)
    for i in 1:20
        new_entity!(world, (BPos{T}(T(i) * alpha, T(i) * beta), BName("n$i")))
    end
    total = zero(alpha)
    for (entities, positions, names) in Query(world, (BPos{T}, BName))
        @inbounds for i in eachindex(entities)
            total += positions[i].x + positions[i].y + one(alpha) * length(names[i].n)
        end
    end
    return total
end

function run_relation_readback(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(BPos{T}, Relation{BChildOf}, Relation{Joint{T}})
    p1 = new_entity!(world, (BPos{T}(alpha, beta),))
    p2 = new_entity!(world, (BPos{T}(beta, alpha),))
    c = new_entity!(world, (BPos{T}(one(T), one(T)), BChildOf() => p1, Joint{T}(alpha) => p2))
    total = zero(alpha)
    pos, = get_components(world, c, (BPos{T},))
    total += pos.x + pos.y
    set_relations!(world, c, (BChildOf => p2,))
    pos2, = get_components(world, c, (BPos{T},))
    total += pos2.x * beta
    remove_entity!(world, p1)
    pos3, = get_components(world, c, (BPos{T},))
    return total + pos3.y * alpha
end

function run_structarray(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T} => Storage{StructArray}, EVel{T})
    for i in 1:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T))))
    end
    total = zero(alpha)
    for (entities, positions, velocities) in Query(world, (EPos{T}, EVel{T}))
        @inbounds for i in eachindex(entities)
            positions[i] = EPos{T}(positions[i].x + velocities[i].dx * alpha, positions[i].y + velocities[i].dy * beta)
            total += positions[i].x + positions[i].y
        end
    end
    return total
end

function run_boxed(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T}; boxed = true)
    PT = EPos{T}
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (PT(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T)))))
    end
    total = zero(alpha)
    for e in entities
        p = world[e][PT]
        world[e][PT] = PT(p.x + alpha, p.y + beta)
        total += world[e][PT].x + world[e][PT].y
    end
    return total
end

function run_batch_ctor(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T})
    new_entities!(world, 50, (EPos{T}, EVel{T})) do (entities, positions, velocities)
        @inbounds for i in eachindex(entities)
            positions[i] = EPos{T}(alpha + T(i), beta * T(i))
            velocities[i] = EVel{T}(one(T), one(T))
        end
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end

function run_resources(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T})
    add_resource!(world, ENumRes{T}(alpha))
    total = get_resource(world, ENumRes{T}).a
    set_resource!(world, ENumRes{T}(total * beta))
    total += get_resource(world, ENumRes{T}).a
    for i in 1:5
        new_entity!(world, (EPos{T}(alpha, beta),))
    end
    return total
end

function run_stateful_relation(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, Relation{Joint{T}})
    p1 = new_entity!(world, (EPos{T}(one(T), one(T)),))
    p2 = new_entity!(world, (EPos{T}(alpha, beta),))
    c = new_entity!(world, (EPos{T}(alpha, beta), Joint{T}(alpha * beta) => p1))
    js, = get_components(world, c, (Joint{T},))
    total = js.s
    set_relations!(world, c, (Joint{T} => p2,))
    total += get_components(world, c, (Joint{T},))[1].s
    set_components!(world, c, (Joint{T}(alpha + beta),))
    total += get_components(world, c, (Joint{T},))[1].s
    return total
end

function run_sort(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T})
    for i in 1:30
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T))))
    end
    sort_entities!(world, Filter(world, (EPos{T},)); rev = true)
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x * p.y
        end
    end
    return total
end

function run_shuffle(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    rng = Random.Xoshiro(1234)
    world = World(EPos{T}, EVel{T})
    for i in 1:30
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T))))
    end
    shuffle_entities!(rng, world, Filter(world, (EPos{T},)))
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end

function run_partition(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T})
    for i in 1:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta),))
    end
    partition_entities!(world, Filter(world, (EPos{T},)); pred = e -> iseven(e._id))
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end

function run_const_column(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T})
    for i in 1:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta),))
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (Ark.Const(EPos{T}),))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end

function run_masked_query(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T}, Joint{T})
    for i in 1:20
        if iseven(i)
            new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T))))
        else
            new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), Joint{T}(beta * T(i))))
        end
    end
    total = zero(alpha)
    filter = Filter(world, (EPos{T}, Joint{T}); without = (EVel{T},))
    for (entities, positions, joints) in Query(world, filter)
        @inbounds for i in eachindex(entities)
            total += positions[i].x + joints[i].s
        end
    end
    return total
end

function run_exchange(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T}, Joint{T})
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T)))))
    end
    for e in entities
        exchange_components!(world, e; add = (Joint{T}(alpha * beta),), remove = (EVel{T},))
    end
    total = zero(alpha)
    for (ents, positions, joints) in Query(world, (EPos{T}, Joint{T}))
        @inbounds for i in eachindex(ents)
            total += positions[i].x + joints[i].s
        end
    end
    return total
end

function run_command_buffer(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T})
    buf = CommandBuffer(world, (NewEntityCommand((EPos{T}, EVel{T})), SetComponentsCommand((EPos{T},))))
    created = Entity[]
    for i in 1:20
        push!(created, new_entity!(buf, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T)))))
    end
    for e in created
        set_components!(buf, e, (EPos{T}(alpha, beta),))
    end
    apply!(buf)
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end

function run_custom_event(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    registry = EventRegistry()
    OnUpdate = new_event_type!(registry, :OnUpdateExt)
    world = World(EPos{T})
    acc = Ref(zero(alpha))
    observe!(world, OnUpdate, (EPos{T},)) do entity
        p, = get_components(world, entity, (EPos{T},))
        acc[] += p.x * alpha + p.y * beta
        return nothing
    end
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta),)))
    end
    for e in entities
        emit_event!(world, OnUpdate, e, (EPos{T},))
    end
    return acc[]
end

function run_gpu_cpu(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T} => Storage{GPUStructArray{:CPU}}, EVel{T} => Storage{GPUVector{:CPU}})
    for i in 1:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), EVel{T}(one(T), one(T))))
    end
    total = zero(alpha)
    for (entities, positions, velocities) in Query(world, (EPos{T}, EVel{T}))
        @inbounds for i in eachindex(entities)
            positions[i] = EPos{T}(positions[i].x + velocities[i].dx * alpha, positions[i].y + velocities[i].dy * beta)
            total += positions[i].x + positions[i].y
        end
    end
    return total
end

function run_mutable_component(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EMut{T}; allow_mutable = true)
    entities = Entity[]
    for i in 1:20
        push!(entities, new_entity!(world, (EMut{T}(T(i) * alpha, T(i) * beta),)))
    end
    for e in entities
        h = world[e][EMut{T}]
        h.x += alpha
        h.y = h.y * beta
        world[e][EMut{T}] = h
    end
    total = zero(alpha)
    for (entities, comps) in Query(world, (EMut{T},))
        @inbounds for c in comps
            total += c.x + c.y
        end
    end
    return total
end

function run_query_getcomp(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, EVel{T})
    e1 = new_entity!(world, (EPos{T}(alpha, beta), EVel{T}(one(T), one(T))))
    e2 = new_entity!(world, (EPos{T}(alpha * beta, alpha + beta), EVel{T}(one(T), one(T))))
    q = Query(world, (EPos{T}, EVel{T}))
    p1, v1 = get_components(q, e1, (EPos{T}, EVel{T}))
    p2 = q[e2][EPos{T}]
    close!(q)
    return p1.x + v1.dx + p2.y
end

function run_optional_columns(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, Joint{T})
    for i in 1:10
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta),))
    end
    for i in 11:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), Joint{T}(alpha * T(i))))
    end
    total = zero(alpha)
    for (entities, positions, joints) in Query(world, (EPos{T},); optional = (Joint{T},))
        @inbounds for i in eachindex(entities)
            total += positions[i].x + positions[i].y
            if joints !== nothing && !isnothing(joints[i])
                total += joints[i].s * beta
            end
        end
    end
    return total
end

function run_handle_relation(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, Relation{Joint{T}})
    p1 = new_entity!(world, (EPos{T}(alpha, beta),))
    p2 = new_entity!(world, (EPos{T}(beta, alpha),))
    c = new_entity!(world, (EPos{T}(one(T), one(T)), Joint{T}(one(T)) => p1))
    world[c].rel[Joint{T}] = p2
    tgt = world[c].rel[Joint{T}]
    tp, = get_components(world, tgt, (EPos{T},))
    return tp.x + tp.y
end

function run_relation_query(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T}, Relation{BChildOf})
    p = new_entity!(world, (EPos{T}(alpha, beta),))
    for i in 1:20
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta), BChildOf() => p))
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T}, BChildOf => p))
        @inbounds for pp in positions
            total += pp.x + pp.y
        end
    end
    return total
end

function run_reset(args::AbstractVector{T}) where {T <: Number}
    alpha, beta = args
    world = World(EPos{T})
    for i in 1:30
        new_entity!(world, (EPos{T}(T(i), T(i)),))
    end
    reset!(world)
    for i in 1:10
        new_entity!(world, (EPos{T}(T(i) * alpha, T(i) * beta),))
    end
    total = zero(alpha)
    for (entities, positions) in Query(world, (EPos{T},))
        @inbounds for p in positions
            total += p.x + p.y
        end
    end
    return total
end
FEATURE_MODELS = (
    BasePackedRead = run_base_packed_read,
    BasePackedWrite = run_base_packed_write,
    BaseSetIndex = run_base_setindex,
    BaseAddComp = run_base_add_components,
    BaseHasComp = run_base_has_components,
    BaseCopyEntity = run_base_copy_entity,
    BaseRelations = run_base_relations,
    BaseObservers = run_base_observers,
    BaseRefAccum = run_base_ref_accum,
    CreateReadInterleave = run_create_read_interleave,
    QueryReadInterleave = run_query_read_interleave,
    StrRelation = run_string_relation,
    StrComponent = run_string_component,
    RelationReadback = run_relation_readback,
    StructArray = run_structarray,
    Boxed = run_boxed,
    BatchCtor = run_batch_ctor,
    Resources = run_resources,
    StatefulRelation = run_stateful_relation,
    Sort = run_sort,
    Shuffle = run_shuffle,
    Partition = run_partition,
    ConstColumn = run_const_column,
    MaskedQuery = run_masked_query,
    Exchange = run_exchange,
    CommandBuffer = run_command_buffer,
    CustomEvent = run_custom_event,
    GpuOnCpu = run_gpu_cpu,
    MutableComponent = run_mutable_component,
    QueryGetComp = run_query_getcomp,
    OptionalColumns = run_optional_columns,
    HandleRelation = run_handle_relation,
    RelationQuery = run_relation_query,
    Reset = run_reset,
)

BACKENDS = (
    FiniteDiff = AutoFiniteDiff(),
    ForwardDiff = AutoForwardDiff(),
    ReverseDiff = AutoReverseDiff(),
    Mooncake = AutoMooncake(),
    GTPSA = AutoGTPSA(),
    Polyester = AutoPolyesterForwardDiff(),
    EnzymeRev = AutoEnzyme(mode = Enzyme.set_runtime_activity(Enzyme.Reverse)),
    EnzymeFwd = AutoEnzyme(mode = Enzyme.set_runtime_activity(Enzyme.Forward)),
)

function ark_ad_report_pair(feat::Symbol, name::Symbol)
    verdict = try
        ra, rb = ratios(FEATURE_MODELS[feat], BACKENDS[name])
        (0.99 < ra < 1.01 && 0.99 < rb < 1.01) ? "ok" : "wrong ra=$ra rb=$rb"
    catch err
        "threw $(typeof(err))"
    end
    println("ARK_AD_RESULT $feat|$name $verdict")
    flush(stdout)
    return nothing
end
