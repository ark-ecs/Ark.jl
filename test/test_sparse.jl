using Random

function _sparse_cell(world, entity, ::Type{T}) where {T}
    index = _state(world)._entities[entity._id]
    columns = _get_component_columns(_storage(world), T)
    return columns[index.table].refs[index.row]
end

function _sparse_pointer(world, entity, ::Type{T}) where {T}
    index = _state(world)._entities[entity._id]
    columns = _get_component_columns(_storage(world), T)
    return pointer(columns[index.table], index.row)
end

@testset "Sparse world construction" begin
    world = TestWorld(
        Position => (sparse=true,),
        Velocity => (storage=StructArray,),
        Altitude,
        Health => (sparse=false,),
    )
    @test world isa World
    @test _storage_from_component(world, Position) === Sparse{Position}
    @test !(_storage_from_component(world, Velocity) <: Sparse)

    @test TestWorld(Position => (storage = Sparse,)) isa World
    @test TestWorld(Position => (storage=Sparse,)) isa World
    @test TestWorld(Position, Velocity => (storage = StructArray,), Health => (sparse=true,)) isa World
    explicit_vector = TestWorld(Position => (storage=Vector,))
    @test _storage_from_component(explicit_vector, Position) === Vector{Position}
    @test typeof(TestWorld(Position, Velocity)) ==
          typeof(TestWorld(Position, Velocity => (sparse=false,)))
    @test typeof(TestWorld(Position => (storage = Vector,))) ==
          typeof(TestWorld(Position => (storage=Vector,)))

    relation_world = TestWorld(Relation{ChildOf})
    @test relation_world isa World
    @test Ark._world_relation_types(typeof(relation_world)) === Tuple{ChildOf}

    @test TestWorld(Position) isa World
    @test_throws MethodError TestWorld(Position => Storage{Vector})
    @test TestWorld(Relation{ChildOf}) isa World
    @test_throws MethodError TestWorld(Relation{ChildOf} => Storage{Vector})
    @test_throws ArgumentError TestWorld(Position => (storage = Storage{Vector},))
    @test_throws ArgumentError TestWorld(Position => (storage = Storage{Sparse},))

    @test_throws ArgumentError TestWorld(Position => (unknown=true,))
    @test_throws ArgumentError TestWorld(Position => (sparse=1,))
    @test_throws ArgumentError TestWorld(Position => (sparse=true, storage=StructArray))
    @test_throws ArgumentError TestWorld(Position => (sparse=true, storage=Vector))
    @test_throws ArgumentError TestWorld(Position => (sparse=false, storage=Sparse))
end

@testset "Sparse storage interface" begin
    storage = Sparse{Position}()
    push!(storage, Position(1, 2))
    cell = storage.refs[1]
    address = pointer(storage, 1)
    storage[1] = Position(3, 4)
    @test storage[1] == Position(3, 4)
    @test storage.refs[1] === cell
    @test pointer(storage, 1) == address
    @test_throws BoundsError storage[0]
    @test_throws BoundsError storage[2]
    @test_throws BoundsError pointer(storage, 2)

    resize!(storage, 2)
    storage[2] = Position(5, 6)
    @test storage[2] == Position(5, 6)
    @test storage.refs[1] === cell

    non_isbits = Sparse{NoIsBits}()
    resize!(non_isbits, 1)
    @test_throws UndefRefError non_isbits[1]
    non_isbits[1] = NoIsBits([7])
    @test non_isbits[1].v == [7]

    sizehint!(non_isbits, 1)
    popped = pop!(non_isbits)
    @test popped.v == [7]
    @test isempty(non_isbits.free_refs)

    resize!(non_isbits, 1)
    non_isbits[1] = NoIsBits([8])
    empty!(non_isbits)
    @test isempty(non_isbits)
    @test isempty(non_isbits.free_refs)
    resize!(non_isbits, 1)
    @test_throws UndefRefError non_isbits[1]

    @test Ark._sparse_zero_value(NoIsBits) === nothing

    undefined_refs = Vector{Base.RefValue{Position}}(undef, 1)
    undefined_storage = Sparse{Position}(undefined_refs)
    undefined_storage[1] = Position(7, 8)
    @test undefined_storage[1] == Position(7, 8)
end

@testset "Sparse storage cell reuse" begin
    storage = Sparse{Position}()
    push!(storage, Position(1, 2))
    push!(storage, Position(3, 4))
    first = storage.refs[1]
    second = storage.refs[2]

    @test pop!(storage) == Position(3, 4)
    @test length(storage.free_refs) == 1
    @test storage.free_refs[1] === second

    resize!(storage, 2)
    @test storage.refs[2] === second
    @test storage[2] == Position(0, 0)
    storage[2] = Position(5, 6)
    @test storage[2] == Position(5, 6)

    empty!(storage)
    @test isempty(storage)
    @test length(storage.free_refs) == 2
    recycled = storage.free_refs[end]
    push!(storage, Position(7, 8))
    @test storage.refs[1] === recycled
    @test storage[1] == Position(7, 8)
    @test first !== second

    resize!(storage, 0)
    @test isempty(storage)
    @test length(storage.free_refs) == 2
    @test_throws ArgumentError resize!(storage, -1)
end

@testset "Sparse storage construction, indexing, and iteration" begin
    storage = Sparse(Position)
    @test storage isa Sparse{Position}
    @test isempty(storage)
    @test iterate(storage) === nothing
    @test eachindex(storage) == Base.OneTo(0)
    @test firstindex(storage) == 1
    @test lastindex(storage) == 0

    push!(storage, Position(1, 2))
    push!(storage, Position(3, 4))
    @test eachindex(storage) == Base.OneTo(2)
    @test firstindex(storage) == 1
    @test lastindex(storage) == 2

    cells = copy(storage.refs)
    @test fill!(storage, Position(5, 6)) === storage
    @test storage[1] == Position(5, 6)
    @test storage[2] == Position(5, 6)
    @test all(storage.refs[i] === cells[i] for i in eachindex(storage))

    value, state = iterate(storage)
    @test value == Position(5, 6)
    @test state == 2
    value, state = iterate(storage, state)
    @test value == Position(5, 6)
    @test state == 3
    @test iterate(storage, state) === nothing
end

@testset "Sparse component access and structural changes" begin
    world = TestWorld(Position => (sparse=true,), Velocity, Health => (sparse=true,))
    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    e2 = new_entity!(world, (Position(5, 6), Velocity(7, 8)))

    cell = _sparse_cell(world, e1, Position)
    address = _sparse_pointer(world, e1, Position)
    add_components!(world, e1, (Health(9),))
    @test cell === _sparse_cell(world, e1, Position)
    @test address == _sparse_pointer(world, e1, Position)
    @test get_components(world, e1, (Position, Velocity, Health)) ==
          (Position(1, 2), Velocity(3, 4), Health(9))

    set_components!(world, e1, (Position(10, 11), Health(12)))
    @test get_components(world, e1, (Position, Health)) == (Position(10, 11), Health(12))
    @test cell === _sparse_cell(world, e1, Position)
    @test address == _sparse_pointer(world, e1, Position)

    remove_components!(world, e1, (Velocity,))
    @test !has_components(world, e1, (Velocity,))
    @test get_components(world, e1, (Position, Health)) == (Position(10, 11), Health(12))

    copied = copy_entity!(world, e1)
    @test get_components(world, copied, (Position, Health)) == (Position(10, 11), Health(12))
    @test _sparse_cell(world, copied, Position) !== cell

    add_components!(world, e1, (Velocity(13, 14),))
    @test get_components(world, e1, (Velocity,)) == (Velocity(13, 14),)
    remove_entity!(world, e2)
    @test !is_alive(world, e2)

    reset!(world)
    @test count_entities(world, Filter(world, (Position,))) == 0
end

@testset "Sparse copy modes" begin
    world = TestWorld(
        NoIsBits => (sparse=true,),
        MutableComponent => (sparse=true,);
        allow_mutable=true,
    )
    entity = new_entity!(world, (NoIsBits([1, 2]), MutableComponent(3)))
    mutable_value = world[entity][MutableComponent]
    no_isbits_value = world[entity][NoIsBits]

    ref_copy = copy_entity!(world, entity; mode=:ref)
    @test world[ref_copy][MutableComponent] === mutable_value
    @test world[ref_copy][NoIsBits].v === no_isbits_value.v

    deep_copy = copy_entity!(world, entity; mode=:deepcopy)
    @test world[deep_copy][MutableComponent] !== mutable_value
    @test world[deep_copy][NoIsBits].v !== no_isbits_value.v
end

@testset "Sparse batch operations" begin
    world = TestWorld(Position => (sparse=true,), Velocity, Health => (sparse=true,))
    new_entities!(world, 3, (Position(1, 2), Velocity(3, 4), Health(5)))
    new_entities!(world, 2, (Position, Velocity, Health)) do (entities, positions, velocities, healths)
        for i in eachindex(entities)
            positions[i] = Position(i, i + 1)
            velocities[i] = Velocity(i, i + 1)
            healths[i] = Health(i)
        end
    end
    @test count_entities(world, Filter(world, (Position, Velocity, Health))) == 5

    field_world = TestWorld(Position => (sparse=true,))
    new_entities!(field_world, 2, (Position,)) do (entities, positions)
        xs, ys = unpack(positions)
        for i in eachindex(entities)
            xs[i] = i
            ys[i] = i + 1
            @test positions[i] == Position(i, i + 1)
        end
    end
    @test count_entities(field_world, Filter(field_world, (Position,))) == 2

    other = TestWorld(Position => (sparse=true,), Velocity, Health => (sparse=true,))
    entities = [new_entity!(other, (Position(i, i), Velocity(i, i))) for i in 1:8]
    add_components!(other, Filter(other, (Position, Velocity)), (Health(7),))
    remove_components!(other, Filter(other, (Position, Velocity, Health)), (Velocity,))
    for entity in entities
        @test has_components(other, entity, (Position, Health))
        @test !has_components(other, entity, (Velocity,))
        @test get_components(other, entity, (Health,)) == (Health(7),)
    end
    remove_entities!(other, Filter(other, (Position, Health)))
    @test count_entities(other, Filter(other, (Position, Health))) == 0
    recycled = new_entity!(other, (Position(20, 21), Health(22)))
    @test get_components(other, recycled, (Position, Health)) == (Position(20, 21), Health(22))
end

@testset "Sparse queries" begin
    world = TestWorld(
        Position => (sparse=true,),
        Velocity,
        Health => (sparse=true,),
        Dummy => (sparse=true,),
    )
    new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    new_entity!(world, (Position(5, 6),))
    new_entity!(world, (Position(7, 8), Velocity(9, 10), Health(11), Dummy()))

    for (entities, positions, velocities) in Query(world, (Position, Velocity))
        for i in eachindex(entities)
            old_velocity = velocities[i]
            positions[i] = Position(positions[i].x + 1, positions[i].y + 1)
            @test velocities[i] == old_velocity
        end
    end

    optional_seen = false
    for (entities, positions, healths) in Query(world, (Position,); optional=(Health,))
        for i in eachindex(entities)
            optional_seen = true
            if has_components(world, entities[i], (Health,))
                @test healths !== nothing
                @test healths[i] == get_components(world, entities[i], (Health,))[1]
            else
                @test healths === nothing
            end
        end
    end
    @test optional_seen

    for (_, positions) in Query(world, (Const(Position),))
        @test positions isa ReadOnly
        @test_throws Exception setindex!(positions, Position(0, 0), 1)
    end

    for columns in Query(world, (Position,))
        @unpack entities, (x, y) = columns
        @test x isa FieldView
        @test y isa FieldView
        @test length(x) == length(y)
        before = [get_components(world, entity, (Position,))[1] for entity in entities]
        x .+= 1
        for i in eachindex(entities)
            @test get_components(world, entities[i], (Position,))[1].x == before[i].x + 1
        end
        source = [Position(i + 10, i + 20) for i in eachindex(entities)]
        copyto!(columns[2], source)
        for i in eachindex(entities)
            @test get_components(world, entities[i], (Position,))[1] == source[i]
        end
    end

    for (_, labels) in Query(world, (Dummy,))
        @test labels[1] == Dummy()
    end
end

@testset "Sparse relations" begin
    world = TestWorld(Position => (sparse=true,), Relation{ChildOf} => (sparse=true,))
    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    child = new_entity!(world, (Position(1, 2), ChildOf() => parent1))
    cell = _sparse_cell(world, child, ChildOf)

    set_relations!(world, child, (ChildOf => parent2,))
    @test cell === _sparse_cell(world, child, ChildOf)
    @test get_relations(world, child, (ChildOf,)) == (parent2,)
    @test get_components(world, child, (Position,)) == (Position(1, 2),)

    remove_entity!(world, parent2)
    @test get_relations(world, child, (ChildOf,)) == (zero_entity,)
    @test get_components(world, child, (Position,)) == (Position(1, 2),)
end

@testset "Sparse row permutations" begin
    world = TestWorld(Position => (sparse=true,), Velocity)
    entities = [new_entity!(world, (Position(i, i), Velocity(10i, 10i))) for i in 1:30]
    remove_entity!(world, entities[3])
    cells = Dict(entity._id => _sparse_cell(world, entity, Position) for entity in entities if is_alive(world, entity))

    shuffle_entities!(Xoshiro(42), world, Filter(world, (Position, Velocity)))
    for entity in entities
        is_alive(world, entity) || continue
        position, velocity = get_components(world, entity, (Position, Velocity))
        @test position.x * 10 == velocity.dx
        @test cells[entity._id] === _sparse_cell(world, entity, Position)
    end

    sort_entities!(world, Filter(world, (Position, Velocity)); by=entity -> entity._id)
    for (entities_in_order, positions, velocities) in Query(world, (Position, Velocity))
        for i in eachindex(entities_in_order)
            entity = entities_in_order[i]
            @test positions[i].x * 10 == velocities[i].dx
            @test cells[entity._id] === _sparse_cell(world, entity, Position)
        end
    end

    partition_entities!(world, Filter(world, (Position, Velocity)); pred=entity -> isodd(entity._id))
    for entity in entities
        is_alive(world, entity) || continue
        position, velocity = get_components(world, entity, (Position, Velocity))
        @test position.x * 10 == velocity.dx
        @test cells[entity._id] === _sparse_cell(world, entity, Position)
    end
end
