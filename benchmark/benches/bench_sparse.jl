using Random

function setup_sparse_world_get_1(n_entities::Int)
    world = World(Position => (sparse=true,), Velocity; boxed=BOXED)
    entities = Vector{Entity}()
    for i in 1:n_entities
        push!(entities, new_entity!(world, (Position(i, i * 2),)))
    end
    shuffle!(Xoshiro(42), entities)
    return entities, world
end

function benchmark_sparse_world_get_1(args, n)
    entities, world = args
    sum = 0.0
    for entity in entities
        sum += world[entity][Position].x
    end
    return sum
end

function setup_sparse_world_set_1(n_entities::Int)
    world = World(Position => (sparse=true,), Velocity; boxed=BOXED)
    entities = [new_entity!(world, (Position(i, i * 2),)) for i in 1:n_entities]
    return entities, world
end

function benchmark_sparse_world_set_1(args, n)
    entities, world = args
    for (i, entity) in enumerate(entities)
        set_components!(world, entity, (Position(i, i * 2),))
    end
end

function setup_sparse_world_add_remove_1(n_entities::Int)
    world = World(Position => (sparse=true,), Velocity => (sparse=true,); boxed=BOXED)
    entities = [new_entity!(world, (Position(i, i * 2),)) for i in 1:n_entities]
    # Warm the destination table before measuring, as in the dense benchmark.
    for entity in entities
        add_components!(world, entity, (Velocity(0, 0),))
    end
    for entity in entities
        remove_components!(world, entity, (Velocity,))
    end
    shuffle!(Xoshiro(42), entities)
    return entities, world
end

function benchmark_sparse_world_add_remove_1(args, n)
    entities, world = args
    for entity in entities
        add_components!(world, entity, (Velocity(0, 0),))
    end
    for entity in entities
        remove_components!(world, entity, (Velocity,))
    end
end

function setup_sparse_query_posvel_hot(n_entities::Int)
    world = World(Position => (sparse=true,), Velocity; boxed=BOXED)
    for i in 1:n_entities
        new_entity!(world, (Position(i, i * 2), Velocity(1, 1)))
    end
    for (_, positions, velocities) in Query(world, (Position, Velocity))
        for i in eachindex(positions)
            position = positions[i]
            velocity = velocities[i]
            positions[i] = Position(position.x + velocity.dx, position.y + velocity.dy)
        end
    end
    return world
end

function benchmark_sparse_query_posvel(args, n)
    world = args
    for (_, positions, velocities) in Query(world, (Position, Velocity))
        for i in eachindex(positions)
            position = positions[i]
            velocity = velocities[i]
            positions[i] = Position(position.x + velocity.dx, position.y + velocity.dy)
        end
    end
    return world
end

function setup_sparse_world_new_entities_1(n::Int)
    world = World(Position => (sparse=true,), Velocity; boxed=BOXED)
    entities = Entity[]
    new_entities!(world, n, (Position,)) do (new, positions)
        append!(entities, new)
        for i in eachindex(new)
            positions[i] = Position(0, 0)
        end
    end
    for entity in entities
        remove_entity!(world, entity)
    end
    return world
end

function benchmark_sparse_world_new_entities_1(args, n::Int)
    world = args
    new_entities!(world, n, (Position,)) do (entities, positions)
        for i in eachindex(entities)
            positions[i] = Position(0, 0)
        end
    end
end

for n in (100, 10_000)
    SUITE["benchmark_sparse_world_get_1 n=$n"] =
        @be setup_sparse_world_get_1($n) benchmark_sparse_world_get_1(_, $n) evals=100 seconds=SECONDS
    SUITE["benchmark_sparse_world_set_1 n=$n"] =
        @be setup_sparse_world_set_1($n) benchmark_sparse_world_set_1(_, $n) evals=100 seconds=SECONDS
    SUITE["benchmark_sparse_world_add_remove_1 n=$n"] =
        @be setup_sparse_world_add_remove_1($n) benchmark_sparse_world_add_remove_1(_, $n) seconds=SECONDS
    SUITE["benchmark_sparse_world_new_entities_1 n=$n"] =
        @be setup_sparse_world_new_entities_1($n) benchmark_sparse_world_new_entities_1(_, $n) evals=1 seconds=SECONDS
end
for n in (100, 1_000, 10_000)
    SUITE["benchmark_sparse_query_posvel_hot n=$n"] =
        @be setup_sparse_query_posvel_hot($n) benchmark_sparse_query_posvel(_, $n) evals=100 seconds=SECONDS
end
