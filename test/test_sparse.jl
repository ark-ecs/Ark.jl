using Random

@testset "Sparse world construction" begin
    world = TestWorld(
        Position => (sparse=true,),
        Velocity => (storage=StructArray,),
        Altitude,
        Health => (sparse=false,),
    )
    @test world isa World
    @test _storage_from_component(world, Position) === Sparse{Position,Vector{Position}}
    @test !(_storage_from_component(world, Velocity) <: Sparse)

    @test TestWorld(Position => (storage = Sparse,)) isa World
    @test TestWorld(Position => (storage=Sparse,)) isa World
    @test TestWorld(Position, Velocity => (storage = StructArray,), Health => (sparse=true,)) isa World
    explicit_vector = TestWorld(Position => (storage=Vector,))
    @test _storage_from_component(explicit_vector, Position) === Vector{Position}
    sparse_vector = TestWorld(Position => (sparse=true, storage=Vector,))
    sparse_structarray = TestWorld(Position => (sparse=true, storage=StructArray,))
    @test _storage_from_component(sparse_vector, Position) === Sparse{Position,Vector{Position}}
    @test _storage_from_component(sparse_structarray, Position) === Sparse{Position,_StructArray_type(Position)}
    @test typeof(TestWorld(Position => (sparse=true,))) == typeof(sparse_vector)
    @test TestWorld(Position => (sparse=true, storage=Sparse,)) isa World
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
    @test_throws ArgumentError TestWorld(Dummy => (sparse=true, storage=StructArray,))
    @test_throws ArgumentError TestWorld(MutableComponent => (sparse=true, storage=StructArray,); allow_mutable=true)
    @test_throws ArgumentError TestWorld(Position => (sparse=true, storage=GPUVector{:CPU},))
    @test_throws ArgumentError TestWorld(Position => (sparse=true, storage=GPUStructArray{:CPU},))
    @test_throws ArgumentError TestWorld(Position => (sparse=false, storage=Sparse))
end

@testset "Sparse storage interface" begin
    storage = Sparse{Position}()
    e1 = _new_entity(1, 0)
    e2 = _new_entity(2, 0)

    @test isempty(storage)
    @test iterate(storage) === nothing
    @test eachindex(storage) == Base.OneTo(0)

    storage[e1] = Position(1, 2)
    storage[e2] = Position(3, 4)
    @test storage[e1] == Position(1, 2)
    @test storage[e2] == Position(3, 4)
    @test Ark._sparse_has(storage, e1)
    @test Ark._sparse_has(storage, e2)
    @test length(storage) == 2
    @test eachindex(storage) == Base.OneTo(2)
    @test collect(storage) == [Position(1, 2), Position(3, 4)]
    @test_throws BoundsError storage[_new_entity(3, 0)]

    storage[e1] = Position(5, 6)
    @test storage[e1] == Position(5, 6)
    @test pop!(storage) == Position(3, 4)
    @test !Ark._sparse_has(storage, e2)
    @test storage[e1] == Position(5, 6)

    empty!(storage)
    @test isempty(storage)
    @test iterate(storage) === nothing
end

@testset "Sparse storage entity mapping" begin
    storage = Sparse{Position}()
    e1 = _new_entity(1, 0)
    e2 = _new_entity(2, 0)
    e3 = _new_entity(3, 0)
    storage[e1] = Position(1, 1)
    storage[e2] = Position(2, 2)
    storage[e3] = Position(3, 3)

    @test Ark._sparse_remove_entity!(storage, e2)
    @test !Ark._sparse_has(storage, e2)
    @test storage[e1] == Position(1, 1)
    @test storage[e3] == Position(3, 3)
    @test !Ark._sparse_remove_entity!(storage, e2)

    storage[e2] = Position(4, 4)
    @test storage[e2] == Position(4, 4)
    old = _new_entity(4, 0)
    new = _new_entity(4, 1)
    storage[old] = Position(5, 5)
    @test !Ark._sparse_has(storage, new)
    storage[new] = Position(6, 6)
    @test storage[new] == Position(6, 6)
    @test !Ark._sparse_has(storage, old)

    non_isbits = Sparse{NoIsBits}()
    entity = _new_entity(10, 0)
    Ark._sparse_ensure_entity!(non_isbits, entity)
    @test_throws UndefRefError non_isbits[entity]
    non_isbits[entity] = NoIsBits([7])
    @test non_isbits[entity].v == [7]
    @test Ark._sparse_zero_value(NoIsBits) === nothing
end

@testset "Sparse component access and structural changes" begin
    world = TestWorld(Position => (sparse=true,), Velocity, Health => (sparse=true,))
    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    e2 = new_entity!(world, (Position(5, 6), Velocity(7, 8)))

    add_components!(world, e1, (Health(9),))
    @test get_components(world, e1, (Position, Velocity, Health)) ==
          (Position(1, 2), Velocity(3, 4), Health(9))

    set_components!(world, e1, (Position(10, 11), Health(12)))
    @test get_components(world, e1, (Position, Health)) == (Position(10, 11), Health(12))

    remove_components!(world, e1, (Velocity,))
    @test !has_components(world, e1, (Velocity,))
    @test get_components(world, e1, (Position, Health)) == (Position(10, 11), Health(12))

    copied = copy_entity!(world, e1)
    @test get_components(world, copied, (Position, Health)) == (Position(10, 11), Health(12))

    add_components!(world, e1, (Velocity(13, 14),))
    @test get_components(world, e1, (Velocity,)) == (Velocity(13, 14),)
    remove_entity!(world, e2)
    @test !is_alive(world, e2)

    reset!(world)
    @test count_entities(world, Filter(world, (Position,))) == 0
end

@testset "Sparse entity-keyed storage across tables" begin
    world = TestWorld(Position => (sparse=true,), Velocity, Health)
    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    e2 = new_entity!(world, (Position(5, 6), Health(7)))
    storage = _get_component_columns(_storage(world), Position)
    @test storage isa Sparse{Position}

    add_components!(world, e1, (Health(8),))
    remove_components!(world, e2, (Health,))
    @test _get_component_columns(_storage(world), Position) === storage
    @test get_components(world, e1, (Position, Health)) == (Position(1, 2), Health(8))
    @test get_components(world, e2, (Position,)) == (Position(5, 6),)

    remove_components!(world, e1, (Position,))
    @test !has_components(world, e1, (Position,))
    add_components!(world, e1, (Position(20, 21),))
    @test get_components(world, e1, (Position,)) == (Position(20, 21),)

    old = e2
    remove_entity!(world, old)
    recycled = new_entity!(world, (Position(30, 31),))
    @test get_components(world, recycled, (Position,)) == (Position(30, 31),)
    @test !Ark._sparse_has(storage, old)
    if recycled._id == old._id
        @test recycled._gen != old._gen
    end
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

@testset "Sparse batch removal and reinsertion" begin
    world = TestWorld(Position => (sparse=true,), Velocity, Health => (sparse=true,))
    entities = [new_entity!(world, (Position(i, i), Velocity(i, i), Health(i))) for i in 1:4]
    health_storage = _get_component_columns(_storage(world), Health)

    remove_components!(world, Filter(world, (Position, Velocity, Health)), (Health,))
    for (i, entity) in enumerate(entities)
        @test !has_components(world, entity, (Health,))
        @test !Ark._sparse_has(health_storage, entity)
        @test get_components(world, entity, (Position, Velocity)) ==
              (Position(i, i), Velocity(i, i))
    end

    add_components!(world, Filter(world, (Position, Velocity)), (Health(9),))
    for entity in entities
        @test get_components(world, entity, (Health,)) == (Health(9),)
        @test Ark._sparse_has(health_storage, entity)
    end

    remove_entities!(world, Filter(world, (Position, Velocity, Health)))
    @test isempty(health_storage)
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

    set_relations!(world, child, (ChildOf => parent2,))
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

    shuffle_entities!(Xoshiro(42), world, Filter(world, (Position, Velocity)))
    for entity in entities
        is_alive(world, entity) || continue
        position, velocity = get_components(world, entity, (Position, Velocity))
        @test position.x * 10 == velocity.dx
    end

    sort_entities!(world, Filter(world, (Position, Velocity)); by=entity -> entity._id)
    for (entities_in_order, positions, velocities) in Query(world, (Position, Velocity))
        for i in eachindex(entities_in_order)
            entity = entities_in_order[i]
            @test positions[i].x * 10 == velocities[i].dx
        end
    end

    partition_entities!(world, Filter(world, (Position, Velocity)); pred=entity -> isodd(entity._id))
    for entity in entities
        is_alive(world, entity) || continue
        position, velocity = get_components(world, entity, (Position, Velocity))
        @test position.x * 10 == velocity.dx
    end
end

@testset "Sparse StructArray value container" begin
    storage = Sparse{Position,_StructArray_type(Position)}()
    @test storage.values isa StructArray
    e1 = _new_entity(1, 0)
    e2 = _new_entity(2, 0)
    storage[e1] = Position(1, 2)
    storage[e2] = Position(3, 4)
    @test storage[1] == Position(1, 2)
    @test storage.entities[1] == e1
    @test storage.values[1] == Position(1, 2)
    @test pop!(storage) == Position(3, 4)
    @test !Ark._sparse_has(storage, e2)
    @test storage[e1] == Position(1, 2)
    empty!(storage)
    @test isempty(storage)
    sizehint!(storage, 8)
    @test isempty(storage)

    non_isbits = Sparse{NoIsBits,_StructArray_type(NoIsBits)}()
    entity = _new_entity(10, 0)
    Ark._sparse_ensure_entity!(non_isbits, entity)
    @test_throws UndefRefError non_isbits[entity]
    non_isbits[entity] = NoIsBits([7])
    @test non_isbits[entity].v == [7]
end

@testset "Sparse StructArray world operations" begin
    world = TestWorld(
        Position => (sparse=true, storage=StructArray,),
        Velocity => (storage=StructArray,),
        Health => (sparse=true, storage=StructArray,),
    )
    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4), Health(5)))
    e2 = new_entity!(world, (Position(5, 6), Velocity(7, 8)))
    @test get_components(world, e1, (Position, Velocity, Health)) ==
          (Position(1, 2), Velocity(3, 4), Health(5))
    add_components!(world, e2, (Health(9),))
    @test get_components(world, e2, (Health,)) == (Health(9),)
    remove_components!(world, e1, (Health,))
    @test !has_components(world, e1, (Health,))
    copied = copy_entity!(world, e1)
    @test get_components(world, copied, (Position, Velocity)) == (Position(1, 2), Velocity(3, 4))

    for (_, positions) in Query(world, (Const(Position),))
        @test positions isa ReadOnly
        @test_throws Exception setindex!(positions, Position(0, 0), 1)
    end
    for (entities, positions) in Query(world, (Position,))
        @unpack entities, (x, y) = (entities, positions)
        x .+= 1
    end
    @test get_components(world, e1, (Position,))[1] == Position(2, 2)
    @test get_components(world, e2, (Position,))[1] == Position(6, 6)
    @test get_components(world, copied, (Position,))[1] == Position(2, 2)

    new_entities!(world, 2, (Position, Velocity, Health)) do (entities, positions, velocities, healths)
        for i in eachindex(entities)
            positions[i] = Position(i, i + 1)
            velocities[i] = Velocity(i, i + 1)
            healths[i] = Health(i)
        end
    end
    @test count_entities(world, Filter(world, (Position, Velocity, Health))) == 3
    remove_entities!(world, Filter(world, (Position, Velocity, Health)))
    @test count_entities(world, Filter(world, (Position,))) == 2
    reset!(world)
    @test isempty(_get_component_columns(_storage(world), Position))
end

@testset "Sparse StructArray copy modes" begin
    world = TestWorld(NoIsBits => (sparse=true, storage=StructArray,))
    entity = new_entity!(world, (NoIsBits([1, 2]),))
    value = get_components(world, entity, (NoIsBits,))[1]
    ref_copy = copy_entity!(world, entity; mode=:ref)
    deep_copy = copy_entity!(world, entity; mode=:deepcopy)
    @test get_components(world, ref_copy, (NoIsBits,))[1].v === value.v
    @test get_components(world, deep_copy, (NoIsBits,))[1].v !== value.v
end

@testset "Sparse CommandBuffer new_entity!" begin
    # Deferred creation takes the preallocated entity path, which must still
    # initialize sparse storage for the entity.
    world = TestWorld(Position => (sparse=true,), Velocity)
    buf = CommandBuffer(world, (NewEntityCommand((Position, Velocity)),))
    e = new_entity!(buf, (Position(1.0, 2.0), Velocity(3.0, 4.0)))
    @test !is_alive(world, e)
    apply!(buf)
    @test is_alive(world, e)
    @test get_components(world, e, (Position, Velocity)) ==
          (Position(1.0, 2.0), Velocity(3.0, 4.0))
    storage = _get_component_columns(_storage(world), Position)
    @test Ark._sparse_has(storage, e)
    @test length(storage) == 1
end

@testset "StructArray permutation cycle" begin
    # Sorting a table reorders rows via cycle permutations. A dense StructArray
    # column takes the SoA cycle branch, while a sparse column is a no-op;
    # both must keep every component aligned with its entity.
    world = TestWorld(
        Position => (sparse=true, storage=StructArray,),
        Velocity => (storage=StructArray,),
    )
    entities = [new_entity!(world, (Position(i, 2i), Velocity(10i, 20i))) for i in 1:40]
    # Make the stored order differ from sorted order so cycles are non-trivial.
    for (i, entity) in enumerate(entities)
        set_components!(world, entity, (Position(length(entities) - i + 1, 0), Velocity(1, 1)))
    end
    sort_entities!(world, Filter(world, (Position, Velocity)); by=entity -> entity._id)
    for entity in entities
        position, velocity = get_components(world, entity, (Position, Velocity))
        @test position.x == length(entities) - findfirst(==(entity), entities) + 1
        @test velocity == Velocity(1, 1)
    end
    @test count_entities(world, Filter(world, (Position, Velocity))) == 40
end

@testset "Sparse storage iteration and guards" begin
    storage = Sparse{Position}()
    @test iterate(storage) === nothing
    @test isempty(storage)
    e1 = _new_entity(1, 0)
    e2 = _new_entity(2, 0)
    storage[e1] = Position(1, 2)
    storage[e2] = Position(3, 4)
    # Non-empty iteration over the dense values, in storage order.
    first_state = iterate(storage)
    @test first_state[1] == Position(1, 2)
    second_state = iterate(storage, first_state[2])
    @test second_state[1] == Position(3, 4)
    @test iterate(storage, second_state[2]) === nothing
    @test collect(storage) == [Position(1, 2), Position(3, 4)]
    @test !isempty(storage)
    # Removing an out-of-range dense index must throw rather than corrupt state.
    @test_throws BoundsError Ark._sparse_remove_at!(storage, 3)
    @test_throws BoundsError Ark._sparse_remove_at!(storage, 0)
    @test length(storage) == 2

    # isempty on a bare sparse view (unwrapped, so it dispatches to SparseView).
    world = TestWorld(Position => (sparse=true,))
    entity = new_entity!(world, (Position(1, 2),))
    storage = _get_component_columns(_storage(world), Position)
    table_id = _state(world)._entities[entity._id].table
    entities = _state(world)._tables[table_id].entities
    view = Ark._sparse_view(storage, entities)
    @test !isempty(view)
    @test length(view) == 1
    @test collect(view) == [Position(1, 2)]
    @test first(view) == Position(1, 2)
    # IndexLinear vectors are iterated via getindex, so the 1-arg iterate is
    # only reached through an explicit iterate call.
    view_state = iterate(view)
    @test view_state[1] == Position(1, 2)
    @test iterate(view, view_state[2]) === nothing
    # A second entity exercises the continuation step of iteration.
    e2 = new_entity!(world, (Position(5, 6),))
    view2 = Ark._sparse_view(storage, entities)
    @test length(view2) == 2
    s1 = iterate(view2)
    s2 = iterate(view2, s1[2])
    @test s2[1] == get_components(world, e2, (Position,))[1]
    @test iterate(view2, s2[2]) === nothing
    empty_view = Ark._sparse_view(storage, Base.view(entities, 1:0))
    @test isempty(empty_view)
    @test iterate(empty_view) === nothing
    @test Ark._sparse_optional_view(storage, Base.view(entities, 1:0)) === nothing
end
