# test/ext/test_AD_interop_extended.jl
#
# Companion to test_AD_interop.jl, in two parts:
#
# (1) it decomposes the `run_world` baseline model of test_AD_interop.jl into the individual Ark
#     features it relies on -- packed-storage query read, query write-back, `world[e][C] = c`
#     setindex!, `add_components!`, `has_components` + per-entity `get_components`, `copy_entity!`,
#     stateless relations, observers, and the `Ref` accumulator closure -- so that a failure names a
#     feature instead of only the whole model (this is what exposes the Enzyme-reverse defect of
#     finding H). The aggregate model is deliberately NOT repeated here: test_AD_interop.jl already
#     runs it across all ten backends, and duplicating it would only add another Enzyme compile.
# (2) it adds isolated model runs for Ark features the baseline never exercises: extra storages,
#     boxed/mutable worlds, batch creation, resources, stateful relations, command buffers, reorder
#     ops, read-only & optional columns, custom events, relation queries, components and relation
#     payloads that are not `Number`s (String), and entities created and read back inside the same
#     loop iteration.
#
# `shuffle_entities!` is tested with `Random.Xoshiro`: the shuffle is differentiable on every
# backend. (`Random.MersenneTwister`, which `shuffle_entities!` uses by default through
# `Random.default_rng()`, is the one Enzyme cannot trace -- see AD_COVERAGE_ANALYSIS.md §C.)
#
# Each feature is an independent model function (the "isolated tests" setup). For every
# (feature, backend) pair the FiniteDiff-gradient agreement ratio must be in (0.99, 1.01).
#
# Known issues are split into three groups; the first two are encoded as @test_broken REGRESSION
# GUARDS (they pass while the issue is present and FAIL loudly once a fix lands):
#   * EXPECTED_WRONG  -> the gradient is COMPUTED (finite) but numerically INCORRECT. A separate
#                        @test asserts that a finite gradient really is produced, so the brokenness
#                        of this guard can only mean WRONGNESS, never a crash.
#   * EXPECTED_CRASH  -> computing the gradient throws a catchable Julia error.
#   * EXPECTED_ABORT  -> the gradient computation hard-KILLS the Julia process (segfault). Since no
#                        in-process @test can contain that, the pair is executed in a *child* Julia
#                        process, so it is guarded like the others instead of being skipped.
# See AD_COVERAGE_ANALYSIS.md for root causes. Enzyme always uses `set_runtime_activity`.
# Measured on the flat-pool relation graph of main (PR #722, merged into this branch in bf4a4f2): the
# `run_world` x Enzyme-forward compile failure was specific to the pre-#722 `_VecMap` graph, and main
# differentiates that model correctly in both Enzyme directions (test_AD_interop.jl covers it).
# Calibrated on: DifferentiationInterface 0.7.22, Enzyme 0.13.222, LLVM 10.11.0, Mooncake 0.5.74,
# ReverseDiff 1.18.11, ForwardDiff 1.5.1, GTPSA 1.5.6, PolyesterForwardDiff 0.1.5, FiniteDiff 2.33.0,
# Julia 1.13.5.

using DifferentiationInterface
using Enzyme
using FiniteDiff
using ForwardDiff
using GTPSA
using Mooncake
using PolyesterForwardDiff
using Random
using ReverseDiff

# ---- component / resource types ----
struct BPos{T <: Number}     # baseline position
    x::T
    y::T
end
struct BVel{T <: Number}
    dx::T
    dy::T
end
struct BChildOf end          # baseline (empty) relation

struct EPos{T <: Number}
    x::T
    y::T
end
struct EVel{T <: Number}
    dx::T
    dy::T
end
struct Joint{T <: Number}    # relation carrying a number
    s::T
end
struct ENumRes{T <: Number}  # resource carrying a number
    a::T
end
mutable struct EMut{T <: Number}
    x::T
    y::T
end
struct BTag                 # relation payload that is NOT a Number
    name::String
end
struct BName                # plain component carrying a String
    n::String
end

@testset "Compute gradients through Ark features (extended)" begin
    point = [0.1, 0.5]
    delta = 10e-5

    # Finite-difference agreement ratio; ~1.0 iff the AD gradient matches the local slope.
    function ratios(f, backend)
        base = f(point)
        d_alpha, d_beta = DifferentiationInterface.gradient(f, backend, point)
        ra = (f([point[1] + delta, point[2]]) - base) / (d_alpha * delta)
        rb = (f([point[1], point[2] + delta]) - base) / (d_beta * delta)
        return ra, rb
    end
    ratios_ok(f, backend) = begin
        ra, rb = ratios(f, backend)
        0.99 < ra < 1.01 && 0.99 < rb < 1.01
    end

    # ---------------------------------------------------------------------------
    # Feature model runs (each isolates one Ark feature)
    # ---------------------------------------------------------------------------

    # ---- Baseline decomposed into the individual features run_world uses ----

    # (a) default packed storage + read-only Query accumulation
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

    # (b) in-place writes back through the Query's component arrays (packed storage).
    #     run_world uses 100 entities x 10 iterations; that exact shape was measured separately and
    #     is OK on all eight backends -- the counts here are only smaller so that both partials stay
    #     well-conditioned for the finite-difference comparison (alpha^10 would swamp the step size).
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

    # (c) entity handle setindex! writes: world[e][C] = c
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

    # (d) add_components! onto entities that already exist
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

    # (e) has_components guard + per-entity get_components (mixed archetypes)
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

    # (f) copy_entity! with `remove`, then set_components! on the copy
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

    # (g) stateless relations: creation with `R() => target`, get_relations, set_relations!,
    #     and the cascade that remove_entity! has on the relation target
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

    # (h) observe! on OnAddRelations / OnRemoveRelations / OnRemoveEntity, with the callback
    #     counters feeding the output (the counters are boxed captured locals, as in run_world)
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

    # (i) Ref{<:Number} accumulator updated from a nested closure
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

    # ---- further minimal reductions + non-Number payloads ----

    # (j) Minimal trigger of the Enzyme-reverse wrongness: create an entity and read it back inside
    #     the SAME loop iteration. No Ref, no closure, no has_components guard -- nothing exotic.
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

    # (k) Same, but the read-back goes through a Query instead of get_components.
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

    # (l) A relation whose payload is not a Number (here a String), in a world that also has a
    #     plain (empty) relation, iterated by a Query. Enzyme FORWARD fails to compile this.
    #     The shape matters: with only the String-payload relation, or without the query, Enzyme
    #     forward compiles it (and, per finding I, may then be silently wrong instead) -- see
    #     AD_COVERAGE_ANALYSIS.md §J.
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

    # (m) Control for (l): the String lives in a plain component column, no relation involved.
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

    # (n) No Query at all: a relation is re-targeted and/or an entity is removed, then the surviving
    #     entity's component is read again. Enzyme FORWARD returns a silently wrong gradient here
    #     ([3.6,3.6] instead of [1,1]) while Enzyme reverse and every other backend are correct.
    #     Either structural change alone is enough (deleting `set_relations!` still gives a wrong
    #     answer, and soA does deleting `remove_entity!`), and a numeric relation payload behaves
    #     exactly like a `String` one -- Enzyme forward mis-books the row move itself.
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
        # NOTE: both Ark and Enzyme export `Const`, so it must be qualified as `Ark.Const` here.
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
        # the Ark features that run_world (the model of test_AD_interop.jl) relies on, isolated
        ("BasePackedRead", run_base_packed_read),
        ("BasePackedWrite", run_base_packed_write),
        ("BaseSetIndex", run_base_setindex),
        ("BaseAddComp", run_base_add_components),
        ("BaseHasComp", run_base_has_components),
        ("BaseCopyEntity", run_base_copy_entity),
        ("BaseRelations", run_base_relations),
        ("BaseObservers", run_base_observers),
        ("BaseRefAccum", run_base_ref_accum),
        # minimal reductions of that defect, plus non-Number relation/component payloads
        ("CreateReadInterleave", run_create_read_interleave),
        ("QueryReadInterleave", run_query_read_interleave),
        ("StrRelation", run_string_relation),
        ("StrComponent", run_string_component),
        ("RelationReadback", run_relation_readback),
        ("StructArray", run_structarray),
        ("Boxed", run_boxed),
        ("BatchCtor", run_batch_ctor),
        ("Resources", run_resources),
        ("StatefulRelation", run_stateful_relation),
        ("Sort", run_sort),
        ("Shuffle", run_shuffle),
        ("Partition", run_partition),
        ("ConstColumn", run_const_column),
        ("MaskedQuery", run_masked_query),
        ("Exchange", run_exchange),
        ("CommandBuffer", run_command_buffer),
        ("CustomEvent", run_custom_event),
        ("GpuOnCpu", run_gpu_cpu),
        ("MutableComponent", run_mutable_component),
        ("QueryGetComp", run_query_getcomp),
        ("OptionalColumns", run_optional_columns),
        ("HandleRelation", run_handle_relation),
        ("RelationQuery", run_relation_query),
        ("Reset", run_reset),
    )

    # Enzyme ALWAYS with runtime activity, both directions.
    BACKENDS = (
        ("FiniteDiff", AutoFiniteDiff()),
        ("ForwardDiff", AutoForwardDiff()),
        ("ReverseDiff", AutoReverseDiff()),
        ("Mooncake", AutoMooncake()),
        ("GTPSA", AutoGTPSA()),
        ("Polyester", AutoPolyesterForwardDiff()),
        ("EnzymeRev", AutoEnzyme(mode = Enzyme.set_runtime_activity(Enzyme.Reverse))),
        ("EnzymeFwd", AutoEnzyme(mode = Enzyme.set_runtime_activity(Enzyme.Forward))),
    )

    # ---- Known issues, split into three tiers: WRONG, CRASH (catchable), ABORT (segfault) ----

    # (1) WRONG: the gradient IS computed (finite) but is numerically INCORRECT.
    #     * CommandBuffer: Enzyme reverse mis-tracks the deferred, in-place storage writes done by
    #       `apply!` (value correct, gradient [6,6] instead of [20,20]).
    #     * CreateReadInterleave / QueryReadInterleave / BaseRefAccum: Enzyme reverse silently
    #       under-counts an entity that is created and read back inside the SAME loop iteration
    #       (gradient [74,74] instead of [210,210] at N=20). Doing the reads in a second loop over
    #       the entities is correct (see BaseHasComp / BaseSetIndex), Enzyme FORWARD is correct, and
    #       so is the aggregate "Baseline" model -- the defect only shows up once the idiom is
    #       isolated, i.e. the existing single model run hides it.
    #     * RelationReadback: Enzyme forward mis-tracks the component values of an entity whose
    #       relation is re-targeted / whose neighbour is removed and which is then read again
    #       (gradient [3.6,3.6] instead of [1,1]). The same model WITHOUT the re-read after the
    #       structural change is correct, so the defect is in the bookkeeping of the row move.
    #     * StrRelation: a non-Number relation payload (String) makes Enzyme FORWARD return a finite
    #       but WRONG gradient (ra = rb = 0.895 instead of 1). The same String in a plain component
    #       column (StrComponent) is correct on Enzyme, so it is the relation payload and not the
    #       string per se. On the pre-#722 `_VecMap` graph this shape failed to COMPILE instead of
    #       returning a number; the flat-pool graph removed the crash and exposed the wrongness.
    EXPECTED_WRONG = (
        ("CommandBuffer", "EnzymeRev"),
        ("BaseRefAccum", "EnzymeRev"),
        ("CreateReadInterleave", "EnzymeRev"),
        ("QueryReadInterleave", "EnzymeRev"),
        ("RelationReadback", "EnzymeFwd"),
        ("StrRelation", "EnzymeFwd"),
    )

    # (2) CRASH: the gradient computation throws a catchable Julia error.
    #     * ConstColumn: `isbitstype(T)` in readonly.jl rejects `Const` when the AD scalar is mutable
    #       (ReverseDiff's TrackedReal, GTPSA's dual).
    #     * Shuffle: `shuffle_entities!` is differentiable -- with `Random.Xoshiro` every backend is
    #       correct. The no-RNG overload uses `Random.default_rng()`, a `MersenneTwister`, whose
    #       `mt_setfull!` cache refill Enzyme cannot trace; that is a Random/Enzyme limitation, not an
    #       Ark one, so it is documented in AD_COVERAGE_ANALYSIS.md rather than guarded here.
    #     * StrComponent: a pointer-carrying component column read through a Query makes Mooncake
    #       abort codegen with its internal "sub_ptr intrinsic hit" error.
    EXPECTED_CRASH = (
        ("ConstColumn", "ReverseDiff"),
        ("ConstColumn", "GTPSA"),
        ("StrComponent", "Mooncake"),
    )

    # (3) ABORT: the computation HARD-KILLS the Julia process (segfault), which no in-process @test
    #     can contain. Such pairs are therefore executed in a CHILD Julia process (see abort_child
    #     below): the guard is a real @test_broken again, and the child's fate -- aborted / threw /
    #     wrong / correct -- is reported, so a change of failure mode is visible instead of skipped.
    EXPECTED_ABORT = (
        ("CustomEvent", "EnzymeFwd"),
    )

    is_pair(set, feat, name) = ((feat, name) in set)

    # ---- Optional subset filter + child mode -----------------------------------------------
    #
    # ARK_AD_PAIRS restricts what this process runs (a full pass costs ~20 min and several GB).
    # Comma-separated entries, each one of:
    #   "Model|Backend"  one pair          e.g. StrRelation|EnzymeFwd
    #   "Model"          that model on every backend
    #   "Backend"        that backend for every model  -> this is what the CI matrix uses to shard
    #                    the suite into one *process* per column (see the note below).
    # Sharding is done with processes rather than `Threads.@threads` on either loop on purpose: the
    # cost here is a chain of single-threaded LLVM compilations going through one Enzyme JIT and one
    # Mooncake rule cache per process, so threading the model loop measured ~1% on the heavy columns
    # (EnzymeRev 136s -> 133s, Mooncake 197s -> 194s, 8 models / 4 threads, identical gradients)
    # while separate processes scale near-linearly and cannot corrupt each other's caches.
    # ARK_AD_CHILD=1 turns this process into a worker for the ABORT tier: it executes exactly the
    # filtered pair, prints `ARK_AD_CHILD_RESULT <pair> <verdict>` and exits, so a segfault kills
    # only the child.
    is_child = get(ENV, "ARK_AD_CHILD", "0") == "1"
    only_pairs = String[s for s in split(get(ENV, "ARK_AD_PAIRS", ""), ',') if !isempty(strip(s))]
    function wanted(feat, name)
        isempty(only_pairs) && return true
        return any(only_pairs) do p
            occursin('|', p) ? (p == "$feat|$name") : (p == feat || p == name)
        end
    end

    child_timeout = parse(Int, get(ENV, "ARK_AD_ABORT_TIMEOUT", "1800"))
    script_path = @__FILE__
    function abort_child(feat::AbstractString, name::AbstractString)
        # Run one pair in a fresh `julia` process, capturing its exit status through `sh` (a signal
        # death shows up as 128+signal, and Julia's own exception path is reported by the child).
        log = tempname()
        exe = joinpath(Sys.BINDIR, Base.julia_exename())
        code = "using Ark\nusing Test\ninclude(\"$script_path\")"
        shell = string("ARK_AD_CHILD=1 ARK_AD_PAIRS='", feat, "|", name, "'",
                       " timeout ", child_timeout, " '", exe, "' --project='", Base.active_project(),
                       "' -e '", replace(code, "'" => "'\\'"), "' > '", log, "' 2>&1;",
                       " echo EXIT=\$? >> '", log, "'")
        run(`sh -c $shell`)
        txt = isfile(log) ? read(log, String) : ""
        m = match(r"EXIT=(\d+)", txt)
        status = isnothing(m) ? -1 : parse(Int, m[1])
        r = match(r"ARK_AD_CHILD_RESULT \S+ (\w+)(.*)", txt)
        if !isnothing(r)
            verdict = String(r[1])
            return (verdict == "ok" ? :correct : Symbol(verdict)), String(strip(r[2]))
        end
        status == 124 && return (:timeout, "child killed by timeout after $(child_timeout)s")
        status >= 128 && return (:aborted, "child killed by signal $(status - 128) (exit $status)")
        status == 0 && return (:unknown, "child exited 0 without reporting a verdict")
        mt = match(r"[^\n]*$", txt)
        tail = isnothing(mt) ? "" : mt.match
        return (:exited, "child exit $status; last line: $tail")
    end

    for (name, backend) in BACKENDS
        @testset "$name" begin
            for (feat, f) in FEATURE_MODELS
                wanted(feat, name) || continue
                if is_child
                    # child mode: execute this one pair and report, never touching the tier logic
                    verdict = try
                        ra, rb = ratios(f, backend)
                        (0.99 < ra < 1.01 && 0.99 < rb < 1.01) ? "ok" : "wrong ra=$ra rb=$rb"
                    catch err
                        "threw $(typeof(err))"
                    end
                    println("ARK_AD_CHILD_RESULT $feat|$name $verdict")
                    Base.exit(0)
                elseif is_pair(EXPECTED_ABORT, feat, name)
                    outcome, detail = abort_child(feat, name)
                    @info "abort-tier child run" model = feat backend = name outcome = outcome detail = detail
                    # Regression guard: broken while the child cannot finish with a correct gradient,
                    # "Unexpected Pass" (a suite failure) once the segfault is fixed.
                    @test_broken outcome === :correct
                    # Tier hygiene: a pair that starts returning a NUMBER belongs in EXPECTED_WRONG,
                    # one that only throws belongs in EXPECTED_CRASH -> say so loudly.
                    @test outcome !== :wrong
                    @test outcome !== :timeout
                elseif is_pair(EXPECTED_WRONG, feat, name)
                    # First PROVE a finite gradient is produced (i.e. this is wrongness, not a crash)...
                    g = Float64.(DifferentiationInterface.gradient(f, backend, point))
                    @test all(isfinite, g)
                    # ...then assert it is nonetheless incorrect; @test_broken passes while WRONG and
                    # fails loudly once a fix makes the ratios agree with FiniteDiff.
                    @test_broken begin
                        ra, rb = ratios(f, backend)
                        (0.99 < ra < 1.01) && (0.99 < rb < 1.01)
                    end
                elseif is_pair(EXPECTED_CRASH, feat, name)
                    # Computing the gradient throws -> broken (and would flip to a failure if fixed).
                    @test_broken ratios_ok(f, backend)
                else
                    ra, rb = ratios(f, backend)
                    @test 0.99 < ra < 1.01
                    @test 0.99 < rb < 1.01
                end
            end
        end
    end
end
