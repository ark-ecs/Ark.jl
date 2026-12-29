
@testset "World creation" begin
    world = TestWorld()
    @test isa(world, World)
    @test isa(_state(world)._registry, _ComponentRegistry)

    !(@isdefined fake_types) && @test isempty(_storage(world)._storages)
    @test length(_state(world)._archetypes) == 1
end

@testset "World creation 2" begin
    world = TestWorld(
        Position,
        Velocity => (storage = Storage{StructArray},),
        Altitude,
        Relation{ChildOf},
    )
    @test isa(world, World)
    params = typeof(world).parameters[1]

    @test _component_index(params, Velocity) == offset_ID + 2
    @test _component_index(params, Position) == offset_ID + 1
    @test_throws(
        "ArgumentError: Component type Health not found in the World",
        _component_index(params, Health))

    position_storage_type = _storage_from_component(world, Position)
    @test isa(_get_component_columns(_storage(world), Position), Vector{position_storage_type})
    @test isa(_get_component_empty(_storage(world), Position), position_storage_type)
    velocity_storage_type = _storage_from_component(world, Velocity)
    @test isa(_get_component_columns(_storage(world), Velocity), Vector{velocity_storage_type})
    @test isa(_get_component_empty(_storage(world), Velocity), velocity_storage_type)
    altitude_storage_type = _storage_from_component(world, Altitude)
    @test isa(_get_component_columns(_storage(world), Altitude), Vector{altitude_storage_type})
    @test isa(_get_component_empty(_storage(world), Altitude), altitude_storage_type)

    world_state = _state(world)
    stores = _storage(world)
    @test length(_get_relations_storage(world_state, Position, stores).archetypes) == 0
    @test length(_get_relations_storage(world_state, Position, stores).targets) == 0
    @test length(_get_relations_storage(world_state, ChildOf, stores).archetypes) == 1
    @test length(_get_relations_storage(world_state, ChildOf, stores).targets) == 1
    @test _get_relations_storage(world_state, ChildOf, stores).archetypes[1] == 0
    @test _get_relations_storage(world_state, ChildOf, stores).targets[1] == _no_entity
end

@testset "World show" begin
    world = TestWorld(
        Position,
        Velocity,
        CompN{1},
        CompN{Int64},
        Float64,
    )
    new_entities!(world, 100, ())

    if offset_ID == 0
        @test string(world) == "World(entities=100, comp_types=(Position, Velocity, CompN{1}, CompN{Int64}, Float64))"
    else
        @test startswith(string(world), "World(entities=100, comp_types=(FakeComp{1}, FakeComp{2}, ")
    end
end

@testset "World storage type" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
    )

    @test isa(
        _get_component_columns(_storage(world), Position),
        Vector{_storage_from_component(world, Position)},
    )
    @test isa(
        _get_component_columns(_storage(world), Velocity),
        Vector{_storage_from_component(world, Velocity)},
    )
end

"""
@static if RUN_JET
    @testset "World creation JET" begin
        # TODO: type instability here. Add benchmarks for world creation.
        @test_opt TestWorld(
            Position,
            Velocity => (storage = Storage{StructArray},),
        )
    end
end
"""

@testset "World creation error" begin
    @test_throws(
        "ArgumentError: duplicate component type Velocity during world creation",
        TestWorld(Position, Velocity, Velocity))

    @test_throws(
        "ArgumentError: can't use Relation as component as it is not a concrete type",
        TestWorld(Position, Velocity, Relation))

    @test_throws(
        "ArgumentError: component storage must be Storage{T<:AbstractVector}",
        TestWorld(Position, Velocity, Altitude => (storage = Health,)))

    @test_throws(
        ArgumentError,
        TestWorld(Int64 => (storage = Storage{StructArray},)))

    @test_throws(
        ArgumentError,
        TestWorld(LabelComponent => (storage = Storage{StructArray},)))
end

@testset "World creation large" begin
    world = TestWorld(
        CompN{1}, CompN{2}, CompN{3}, CompN{4}, CompN{5},
        CompN{6}, CompN{7}, CompN{8}, CompN{9}, CompN{10},
        CompN{11}, CompN{12}, CompN{13}, CompN{14}, CompN{15},
        CompN{16}, CompN{17}, CompN{18}, CompN{19}, CompN{20},
        CompN{21}, CompN{22}, CompN{23}, CompN{24}, CompN{25},
        CompN{26}, CompN{27}, CompN{28}, CompN{29}, CompN{30},
        Position, Velocity,
    )

    @test length(_storage(world)._storages) == N_fake + 32
end

@testset "World create table" begin
    world = TestWorld(Position, Velocity)

    table1 = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (offset_ID + 1,),
        (),
        (),
        (),
        _Mask{M_mask}(offset_ID + 1),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test table1 == (2, false)
    @test _state(world)._tables[table1[1]].archetype == 2
    @test length(_state(world)._tables) == 2

    table2 = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (offset_ID + 1, offset_ID + 2),
        (),
        (),
        (),
        _Mask{M_mask}(offset_ID + 1, offset_ID + 2),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test table2 == (3, false)
    @test _state(world)._tables[table2[1]].archetype == 3
    @test length(_state(world)._tables) == 3

    table3 = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (offset_ID + 1,),
        (),
        (),
        (),
        _Mask{M_mask}(offset_ID + 1),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test table3 == table1
    @test length(_state(world)._tables) == 3
end

# The world keeps a component's columns and its empty column in separate containers; these
# tests are about how the two behave together, so they carry them as a pair.
_component_storage(world, ::Type{T}) where {T} = (
    data=_get_component_columns(_storage(world), T),
    empty_column=_get_component_empty(_storage(world), T),
)

_column_or_empty(storage::NamedTuple, table) =
    Ark._column_or_empty(storage.data, storage.empty_column, table)

@testset "World shares inactive storage columns" begin
    world = TestWorld(Position, Velocity => (storage = Storage{StructArray},), Relation{ChildOf})
    pos_storage = _component_storage(world, Position)
    vel_storage = _component_storage(world, Velocity)
    child_storage = _component_storage(world, ChildOf)

    # Nothing is instantiated up front: untouched storages hold no columns at all.
    @test isempty(pos_storage.data)
    @test isempty(vel_storage.data)
    @test isempty(child_storage.data)
    @test _column_or_empty(pos_storage, 1) === pos_storage.empty_column
    @test _column_or_empty(vel_storage, 1) === vel_storage.empty_column
    @test _column_or_empty(child_storage, 1) === child_storage.empty_column

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    child1 = new_entity!(world, (ChildOf() => parent1,))
    child2 = new_entity!(world, (ChildOf() => parent2,))
    child_table1 = _state(world)._entities[child1._id].table
    child_table2 = _state(world)._entities[child2._id].table

    @test child_table1 != child_table2
    for table in (child_table1, child_table2)
        @test _column_or_empty(pos_storage, table) === pos_storage.empty_column
        @test _column_or_empty(vel_storage, table) === vel_storage.empty_column
        @test _column_or_empty(child_storage, table) !== child_storage.empty_column
    end
    @test _column_or_empty(child_storage, child_table1) !== _column_or_empty(child_storage, child_table2)
    # Position and Velocity are still untouched, so they instantiated nothing.
    @test isempty(pos_storage.data)
    @test isempty(vel_storage.data)

    entity1 = new_entity!(world, (Position(1, 1), Velocity(1, 1), ChildOf() => parent1))
    entity2 = new_entity!(world, (Position(2, 2), Velocity(2, 2), ChildOf() => parent2))
    table1 = _state(world)._entities[entity1._id].table
    table2 = _state(world)._entities[entity2._id].table

    @test table1 != table2
    for storage in (pos_storage, vel_storage, child_storage)
        @test _column_or_empty(storage, table1) !== storage.empty_column
        @test _column_or_empty(storage, table2) !== storage.empty_column
        @test _column_or_empty(storage, table1) !== _column_or_empty(storage, table2)
    end

    pos_column = _column_or_empty(pos_storage, table1)
    vel_column = _column_or_empty(vel_storage, table1)
    reset!(world)

    @test _column_or_empty(pos_storage, table1) === pos_column
    @test _column_or_empty(vel_storage, table1) === vel_column
    @test isempty(pos_column)
    @test isempty(vel_column)
    @test isempty(pos_storage.empty_column)
    @test isempty(vel_storage.empty_column)
end

@testset "World grows storage columns lazily" begin
    world = TestWorld(Position, Velocity, Altitude => (storage = Storage{StructArray},))
    pos_storage = _component_storage(world, Position)
    vel_storage = _component_storage(world, Velocity)
    alt_storage = _component_storage(world, Altitude)

    # Several tables, none of which uses Velocity or Altitude.
    entity = new_entity!(world, (Position(1, 1),))
    new_entity!(world, ())
    for _ in 1:3
        remove_components!(world[entity], (Position,))
        add_components!(world[entity], (Position(2, 2),))
    end
    @test length(_state(world)._tables) > 1

    # Table count grew, bookkeeping for the untouched components did not.
    @test isempty(vel_storage.data)
    @test isempty(alt_storage.data)
    @test length(pos_storage.data) <= length(_state(world)._tables)

    # Reads and writes for an absent component still report it as absent rather
    # than indexing past the end of the (short) bookkeeping vector.
    @test !has_components(world, entity, (Velocity,))
    @test !has_components(world, entity, (Velocity, Altitude))
    @test_throws "entity has no Velocity component" world[entity][Velocity]
    @test_throws "entity has no Altitude component" world[entity][Altitude]
    @test_throws "entity has no Velocity component" world[entity][Velocity] = Velocity(1, 1)
    @test isempty(vel_storage.data)
    @test isempty(alt_storage.data)

    # Same for an optional query column that no table has.
    matched = 0
    for (entities, _, velocities) in Query(world, (Position,); optional=(Velocity,))
        matched += 1
        @test length(entities) == 1
        @test velocities === nothing
    end
    @test matched == 1
    @test isempty(vel_storage.data)

    # First actual touch instantiates the column, and only then.
    add_components!(world[entity], (Velocity(3, 3),))
    @test !isempty(vel_storage.data)
    @test world[entity][Velocity] == Velocity(3, 3)
    table = _state(world)._entities[entity._id].table
    @test _column_or_empty(vel_storage, table) !== vel_storage.empty_column
    @test length(_column_or_empty(vel_storage, table)) == 1
    @test isempty(alt_storage.data)
end

@testset "World Component Registration" begin
    world = TestWorld(Int, Position)
    params = typeof(world).parameters[1]

    # Register Int component
    id_int = _component_index(params, Int)
    @test isa(id_int, Int)
    @test _state(world)._registry.types[id_int] == Int
    @test length(_storage(world)._storages) == N_fake + 2
    @test _storage(world)._storages[id_int] isa Vector{_storage_from_component(world, Int)}
    @test _storage(world)._empty_storages[id_int] isa _storage_from_component(world, Int)
    @test isempty(_storage(world)._storages[id_int])

    # Register Position component
    id_pos = _component_index(params, Position)
    @test isa(id_pos, Int)
    @test _state(world)._registry.types[id_pos] == Position
    @test length(_storage(world)._storages) == N_fake + 2
    @test _storage(world)._storages[id_pos] isa Vector{_storage_from_component(world, Position)}
    @test _storage(world)._empty_storages[id_pos] isa _storage_from_component(world, Position)
    @test isempty(_storage(world)._storages[id_pos])

    # Re-register Int component (should not add new storage)
    id_int2 = _component_index(params, Int)
    @test id_int2 == id_int
    @test length(_storage(world)._storages) == N_fake + 2

    @test_throws("ArgumentError: Component type Velocity not found in the World",
        _component_index(params, Velocity))

    @test_throws("ArgumentError: Component type MutableComponent must be immutable unless 'allow_mutable' is used",
        TestWorld(Position, MutableComponent))

    _ = TestWorld(Position, MutableComponent; allow_mutable=true)

    @test_throws("ArgumentError: Component type MutableComponent must be immutable because it uses StructArray storage",
        TestWorld(Position, MutableComponent => (storage = Storage{StructArray},)))
end

@testset "_get_component_columns Tests" begin
    world = TestWorld(Int)
    params = typeof(world).parameters[1]

    columns1 = _get_component_columns(_storage(world), Int)
    @test columns1 isa Vector{_storage_from_component(world, Int)}
    @test _get_component_empty(_storage(world), Int) isa _storage_from_component(world, Int)

    id = _component_index(params, Int)
    columns2 = _get_component_columns(_storage(world), Int)
    @test columns2 isa Vector{_storage_from_component(world, Int)}

    @test columns1 === columns2
    @test _get_component_empty(_storage(world), Int) === _get_component_empty(_storage(world), Int)

    @test_throws("ArgumentError: Component type Float64 not found in the World",
        _get_component_columns(_storage(world), Float64))

    @test_throws("ArgumentError: Component type Float64 not found in the World",
        _get_component_empty(_storage(world), Float64))

    @test_throws("ArgumentError: Component type Float64 not found in the World",
        _get_relations_storage(_state(world), Float64, _storage(world)))
end

@testset "_find_or_create_table! Tests" begin
    world = TestWorld(Position, Velocity)
    params = typeof(world).parameters[1]

    pos_id = _component_index(params, Position)
    @test pos_id == offset_ID + UInt8(1)

    index = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (pos_id,),
        (),
        (),
        (),
        _Mask{M_mask}(pos_id),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test index == (2, false)
    @test length(_state(world)._tables) == 2
    @test length(_state(world)._archetypes) == 2

    vel_id = _component_index(params, Velocity)
    @test vel_id == offset_ID + UInt8(2)

    index = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (pos_id, vel_id),
        (),
        (),
        (),
        _Mask{M_mask}(pos_id, vel_id),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test index == (3, false)
    @test length(_state(world)._tables) == 3
    @test length(_state(world)._archetypes) == 3

    index = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (pos_id, vel_id),
        (),
        (),
        (),
        _Mask{M_mask}(pos_id, vel_id),
        _Mask{M_mask}(),
        _UseMap(),
        Val(false),
    )
    @test index == (3, false)
    @test length(_state(world)._tables) == 3
    @test length(_state(world)._archetypes) == 3

    @test _state(world)._archetypes[2].components == [pos_id]
    @test _state(world)._archetypes[3].components == [pos_id, vel_id]

    @test length(_storage(world)._storages) == N_fake + 2
    @test length(_state(world)._registry.types) == N_fake + 2

    pos_storage = _component_storage(world, Position)
    vel_storage = _component_storage(world, Velocity)

    @test isa(pos_storage.data, Vector{_storage_from_component(world, Position)})
    @test isa(vel_storage.data, Vector{_storage_from_component(world, Velocity)})
    @test length(pos_storage.data) == 3
    @test length(vel_storage.data) == 3
end

@testset "_create_entity! Tests" begin
    world = TestWorld(Position, Velocity)
    params = typeof(world).parameters[1]
    pos_id = _component_index(params, Position)
    vel_id = _component_index(params, Velocity)
    table_index = _find_or_create_table!(
        _state(world),
        _storage(world),
        _state(world)._tables[1],
        (pos_id, vel_id),
        (),
        (),
        (),
        _Mask{M_mask}(pos_id, vel_id),
        _Mask{M_mask}(),
        _NoUseMap(),
        Val(false),
    )
    @test table_index == (2, false)

    entity, index = _create_entity!(_state(world), table_index[1])
    push!(_component_storage(world, Position).data[table_index[1]], Position(0, 0))
    push!(_component_storage(world, Velocity).data[table_index[1]], Velocity(0, 0))
    @test entity == _new_entity(2, 0)
    @test index == 1
    @test _state(world)._entities == [_EntityIndex(typemax(UInt32), 0), _EntityIndex(table_index[1], UInt32(1))]

    remove_entity!(world, entity)
    entity, index = _create_entity!(_state(world), table_index[1])
    push!(_component_storage(world, Position).data[table_index[1]], Position(0, 0))
    push!(_component_storage(world, Velocity).data[table_index[1]], Velocity(0, 0))
    @test entity == _new_entity(2, 1)

    pos_storage = _component_storage(world, Position)
    vel_storage = _component_storage(world, Velocity)

    @test length(pos_storage.data[table_index[1]]) == 1
    @test length(vel_storage.data[table_index[1]]) == 1
end

@testset "World get/set components" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
    )

    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    e2 = new_entity!(world, ())

    pos, vel = get_components(world, e1, (Position, Velocity))
    @test pos == Position(1, 2)
    @test vel == Velocity(3, 4)

    # TODO: do we want that, or do we want it to return `nothing`?
    @test_throws("ArgumentError: entity has no Position component",
        get_components(world, e2, (Position, Velocity)))
    @test_throws("ArgumentError: entity has no Position component",
        set_components!(world, e2, (Position(0, 0),)))
    @test_throws("ArgumentError: can't get components of a dead entity",
        get_components(world, zero_entity, (Position, Velocity)))

    t = get_components(world, e1, ())
    @test t == ()

    set_components!(world, e1, (Position(5, 6), Velocity(7, 8)))
    pos, vel = get_components(world, e1, (Position, Velocity))
    @test pos == Position(5, 6)
    @test vel == Velocity(7, 8)
end

@static if RUN_JET
    @testset "World get/set components JET" begin
        world = TestWorld(
            Position,
            Velocity => (storage = Storage{StructArray},),
        )
        e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))

        #@test_opt get_components(world, e1, (Position, Velocity))
        @test_opt set_components!(world, e1, (Position(5, 6), Velocity(7, 8)))
    end
end

@testset "World new_entity! Tests" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
    )

    entity = new_entity!(world, ())
    @test entity == _new_entity(2, 0)
    @test is_alive(world, entity) == true

    entity = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    @test entity == _new_entity(3, 0)
    @test is_alive(world, entity) == true
    @test length(_storage(world)._storages[offset_ID+2][2]) == 1
    @test length(_storage(world)._storages[offset_ID+3][2]) == 1

    pos, vel = get_components(world, entity, (Position, Velocity))
    @test pos == Position(1, 2)
    @test vel == Velocity(3, 4)

    @test_throws(
        "ArgumentError: duplicate component types: Position",
        new_entity!(world, (Position(1, 2), Position(3, 4)))
    )

    remove_entity!(world, entity)
    @test is_alive(world, entity) == false
end

@static if RUN_JET
    @testset "World new_entity! JET" begin
        world = TestWorld(
            Position,
            Velocity => (storage = Storage{StructArray},),
        )

        using FunctionWrappers
        excluded = Set([
            FunctionWrappers.gen_fptr,
            Base.unsafe_convert,
            Base.setproperty!,
        ])
        function_filter(@nospecialize f) = !(f in excluded)

        rep = JET.@report_opt function_filter = function_filter new_entity!(world, (Position(1, 2), Velocity(3, 4)))
        reports = filter(!is_known_false_positive, JET.get_reports(rep))
        isempty(reports) || println(reports)
        @test isempty(reports)
    end
end

@testset "World new_entity! relations" begin
    world = TestWorld(
        Dummy,
        Position,
        Relation{ChildOf},
        Velocity => (storage = Storage{StructArray},),
    )

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    dead_parent = new_entity!(world, ())
    remove_entity!(world, dead_parent)

    @test _state(world)._targets[parent1._id] == false

    e1 = new_entity!(world, (Position(0, 0), ChildOf() => parent1))
    e2 = new_entity!(world, (Position(0, 0), ChildOf() => parent2))
    e3 = new_entity!(world, (Position(0, 0), ChildOf() => parent2))

    @test _state(world)._targets[parent1._id] == true

    @test length(_state(world)._archetypes) == 2
    @test length(_state(world)._tables) == 3

    arch = _state(world)._archetypes[2]
    @test length(arch.index[1]) == 2
    @test arch.index[1][parent1._id].ids == [2]
    @test arch.index[1][parent2._id].ids == [3]

    e4 = new_entity!(world, (Position(0, 0), ChildOf() => parent2))
    @test get_relations(world, e4, (ChildOf,)) == get_relations(world, e2, (ChildOf,))

    @test_throws(
        "ArgumentError: relation targets must be fully specified",
        new_entity!(world, (Position(0, 0), ChildOf()))
    )
    @test_throws(
        "ArgumentError: component Position is not a relationship",
        new_entity!(world, (Position(0, 0) => parent1,))
    )
    @test_throws(
        "ArgumentError: duplicate component types: ChildOf",
        new_entity!(world, (ChildOf() => parent1, ChildOf() => parent2))
    )
    @test_throws(
        "ArgumentError: can't use a dead entity as relation target, except for the zero entity",
        new_entity!(world, (Position(0, 0), ChildOf() => dead_parent)),
    )
end

@testset "World new_entity! multiple relations" begin
    world = TestWorld(
        Dummy,
        Position,
        Relation{ChildOf},
        Relation{ChildOf2},
    )

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())

    e1 = new_entity!(world, (Position(0, 0), ChildOf() => parent1, ChildOf2() => parent2))
    e2 = new_entity!(world, (Position(0, 0), ChildOf() => parent2, ChildOf2() => parent1))
    e3 = new_entity!(world, (Position(0, 0), ChildOf() => parent1, ChildOf2() => parent2))

    @test length(_state(world)._archetypes[2].tables) == 2
    @test get_relations(world, e1, (ChildOf, ChildOf2)) == (parent1, parent2)
    @test get_relations(world, e2, (ChildOf, ChildOf2)) == (parent2, parent1)
    @test get_relations(world, e3, (ChildOf, ChildOf2)) == (parent1, parent2)

    remove_entity!(world, parent1)
    remove_entity!(world, parent2)

    @test length(_state(world)._archetypes[2].tables) == 1

    @test get_relations(world, e1, (ChildOf, ChildOf2)) == (zero_entity, zero_entity)
    @test get_relations(world, e2, (ChildOf, ChildOf2)) == (zero_entity, zero_entity)
    @test get_relations(world, e3, (ChildOf, ChildOf2)) == (zero_entity, zero_entity)
end

@testset "World get/set relations" begin
    world = TestWorld(
        Dummy,
        Position,
        Relation{ChildOf},
        Relation{ChildOf2},
    )

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    dead_parent = new_entity!(world, ())
    remove_entity!(world, dead_parent)

    entity1 = new_entity!(world, (Position(0, 0), ChildOf() => parent1))
    entity2 = new_entity!(world, (Position(0, 0), ChildOf() => parent1))
    entity3 = new_entity!(world, (Position(0, 0), ChildOf2() => parent1, ChildOf() => parent2))

    @test get_relations(world, entity1, (ChildOf,)) == (parent1,)
    @test get_relations(world, entity3, (ChildOf,)) == (parent2,)

    @test get_relations(world, entity3, (ChildOf2,)) == (parent1,)

    @test get_relations(world, entity3, (ChildOf, ChildOf2)) == (parent2, parent1)

    set_relations!(world, entity1, (ChildOf => parent2,))
    @test get_relations(world, entity1, (ChildOf,)) == (parent2,)
    @test get_relations(world, entity2, (ChildOf,)) == (parent1,)

    @test get_relations(world, entity2, ()) == ()

    set_relations!(world, entity1, (ChildOf => parent2,))
    @test get_relations(world, entity1, (ChildOf,)) == (parent2,)

    @test_throws(
        "ArgumentError: duplicate component types: ChildOf",
        get_relations(world, entity1, (ChildOf, ChildOf)),
    )
    @test_throws(
        "ArgumentError: component Position is not a relationship",
        get_relations(world, entity1, (Position,)),
    )
    @test_throws(
        "ArgumentError: entity does not have relationship component ChildOf2",
        get_relations(world, entity1, (ChildOf2,)),
    )
    @test_throws(
        "ArgumentError: can't get relations of a dead entity",
        get_relations(world, zero_entity, (ChildOf,)),
    )

    @test_throws(
        "ArgumentError: duplicate component types: ChildOf",
        set_relations!(world, entity1, (ChildOf => parent1, ChildOf => parent1)),
    )
    @test_throws(
        "ArgumentError: component Position is not a relationship",
        set_relations!(world, entity1, (Position => parent1,)),
    )
    @test_throws(
        "ArgumentError: entity does not have the requested relationship component",
        set_relations!(world, entity1, (ChildOf2 => parent1,)),
    )
    @test_throws(
        "ArgumentError: can't set relation targets of a dead entity",
        set_relations!(world, zero_entity, (ChildOf => parent1,)),
    )
    @test_throws(
        "ArgumentError: can't use a dead entity as relation target, except for the zero entity",
        set_relations!(world, entity1, (ChildOf => dead_parent,)),
    )
end

@testset "World set relations batch" begin
    world = TestWorld(
        Dummy,
        Position,
        Relation{ChildOf},
        Relation{ChildOf2},
    )
    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    parent3 = new_entity!(world, ())
    parent4 = new_entity!(world, ())
    dead_parent = new_entity!(world, ())
    remove_entity!(world, dead_parent)

    filter1 = Filter(world, (ChildOf => parent1,); register=true)
    filter2 = Filter(world, (ChildOf,); register=true)

    e1 = new_entity!(world, (Position(1, 1), ChildOf() => parent1))
    e2 = new_entity!(world, (Position(2, 2), ChildOf() => parent1))
    e3 = new_entity!(world, (Position(3, 3), ChildOf() => parent2))
    e4 = new_entity!(world, (Position(4, 4), ChildOf() => parent2))
    e5 = new_entity!(world, (Position(5, 5), ChildOf() => parent3))
    e6 = new_entity!(world, (Position(6, 6), ChildOf() => parent3))

    count = 0
    set_relations!(world, filter1, (ChildOf => parent2,)) do entities
        @test length(entities) == 2
        count += 1
    end
    @test count == 1

    @test get_relations(world, e1, (ChildOf,)) == (parent2,)
    @test get_relations(world, e2, (ChildOf,)) == (parent2,)

    count = 0
    total = 0
    set_relations!(world, Filter(world, (ChildOf,)), (ChildOf => parent1,)) do entities
        count += 1
        total += length(entities)
    end
    @test count == 2
    @test total == 6
    for (i, e) in enumerate([e1, e2, e3, e4, e5, e6])
        @test get_relations(world, e, (ChildOf,)) == (parent1,)
        @test get_components(world, e, (Position,)) == (Position(i, i),)
    end

    count = 0
    set_relations!(world, Filter(world, (ChildOf => parent2,)), (ChildOf => parent1,)) do entities
        count += 1
    end
    @test count == 0

    count = 0
    set_relations!(world, filter1, (ChildOf => parent1,)) do entities
        count += 1
    end
    @test count == 0

    set_relations!(world, filter2, (ChildOf => parent4,))
    for (i, e) in enumerate([e1, e2, e3, e4, e5, e6])
        @test get_relations(world, e, (ChildOf,)) == (parent4,)
        @test get_components(world, e, (Position,)) == (Position(i, i),)
    end
    @test _state(world)._targets[parent4._id] == true

    @test_throws(
        "ArgumentError: can't use a dead entity as relation target, except for the zero entity",
        set_relations!(world, filter2, (ChildOf => dead_parent,))
    )

    @test count_entities(world, Filter(world, (ChildOf,))) == 6
end

@testset "World copy_entity!" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        Relation{ChildOf},
        NoIsBits2 => (storage = Storage{StructArray},),
    )

    counter = 0
    observe!(world, OnCreateEntity; with=(Position,)) do entity
        @test entity._id == counter + 3
        counter += 1
    end
    counter_rel = 0
    observe!(world, OnAddRelations; with=(Position,)) do entity
        @test entity._id == counter_rel + 3
        counter_rel += 1
    end

    parent = new_entity!(world, ())

    entity = new_entity!(world, (Position(1, 2), Velocity(3, 4), ChildOf() => parent, NoIsBits2([[1]])))
    entity2 = copy_entity!(world, entity)

    @test counter == 2
    @test counter_rel == 2

    @test entity2._id == entity._id + 1
    @test entity2._id == 4
    @test _state(world)._tables[2].entities == [entity, entity2]
    @test length(_storage(world)._storages[offset_ID+2][2]) == 2
    @test length(_storage(world)._storages[offset_ID+3][2]) == 2

    pos, vel = get_components(world, entity2, (Position, Velocity))
    @test pos == Position(1, 2)
    @test vel == Velocity(3, 4)

    @test get_relations(world, entity2, (ChildOf,)) == (parent,)

    @test_throws "can't copy a dead entity" copy_entity!(world, zero_entity)

    @test_throws "can't copy a dead entity" copy_entity!(world, zero_entity; add=(Dummy(),))

    entity3 = copy_entity!(world, entity; mode=:ref)
    get_components(world, entity3, (NoIsBits2,))[1].v[1][1] = 2
    @test get_components(world, entity3, (NoIsBits2,))[1].v[1][1] == 2
    @test get_components(world, entity, (NoIsBits2,))[1].v[1][1] == 2

    entity4 = copy_entity!(world, entity; mode=:deepcopy)
    get_components(world, entity4, (NoIsBits2,))[1].v[1][1] = 3
    @test get_components(world, entity4, (NoIsBits2,))[1].v[1][1] == 3
    @test get_components(world, entity, (NoIsBits2,))[1].v[1][1] == 2
end

@testset "World copy_entity! with exchange" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        Altitude,
        Relation{ChildOf},
    )

    counter = 0
    observe!(world, OnCreateEntity; with=(Altitude,)) do entity
        @test entity._id == 4
        counter += 1
    end
    counter_rel = 0
    observe!(world, OnAddRelations, (ChildOf,)) do entity
        @test entity._id == 4
        counter_rel += 1
    end

    parent = new_entity!(world, ())

    entity = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
    entity2 = copy_entity!(world, entity;
        add=(Altitude(5), ChildOf() => parent), remove=(Position,),
    )
    @test counter == 1
    @test counter_rel == 1

    @test entity2._id == entity._id + 1
    @test has_components(world, entity2, (Position,)) == false

    vel, alt = get_components(world, entity2, (Velocity, Altitude))
    @test vel == Velocity(3, 4)
    @test alt == Altitude(5)
end

@testset "World copy_entity! copy modes" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        NoIsBits,
        MutableComponent,
        MutableNoIsBits;
        allow_mutable=true,
    )

    e1 = new_entity!(
        world,
        (
            Position(0, 0),
            Velocity(0, 0),
            NoIsBits([]),
            MutableComponent(1),
            MutableNoIsBits([MutableComponent(1)]),
        ),
    )
    mut1, mut_ni1 = get_components(world, e1, (MutableComponent, MutableNoIsBits))

    e2 = copy_entity!(world, e1)
    mut2, mut_ni2 = get_components(world, e2, (MutableComponent, MutableNoIsBits))
    @test mut1 !== mut2
    @test mut_ni1 !== mut_ni2
    @test mut_ni1.v[1] === mut_ni2.v[1]

    e2 = copy_entity!(world, e1; mode=:ref)
    mut2, mut_ni2 = get_components(world, e2, (MutableComponent, MutableNoIsBits))
    @test mut1 === mut2
    @test mut_ni1 === mut_ni2
    @test mut_ni1.v[1] === mut_ni2.v[1]

    e2 = copy_entity!(world, e1; mode=:copy)
    mut2, mut_ni2 = get_components(world, e2, (MutableComponent, MutableNoIsBits))
    @test mut1 !== mut2
    @test mut_ni1 !== mut_ni2
    @test mut_ni1.v[1] === mut_ni2.v[1]

    e2 = copy_entity!(world, e1; mode=:deepcopy)
    mut2, mut_ni2 = get_components(world, e2, (MutableComponent, MutableNoIsBits))
    @test mut1 !== mut2
    @test mut_ni1 !== mut_ni2
    @test mut_ni1.v[1] !== mut_ni2.v[1]

    @test_throws(
        "ArgumentError: :foobar is not a valid copy mode, must be :ref, :copy or :deepcopy",
        copy_entity!(world, e1; mode=:foobar)
    )
end

@testset "copy_entity! with more than 192 component types" begin
    world = TestWorld(
        Position,
        Velocity => (storage = Storage{StructArray},),
        Health,
        [CompN{i} for i in 1:197]...,
    )

    # few components: copying falls back to the component loop
    e1 = new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    e2 = copy_entity!(world, e1)
    @test get_components(world, e2, (Position, Velocity)) == (Position(1, 1), Velocity(1, 1))
    @test has_components(world, e2, (Health,)) == false

    e3 = copy_entity!(world, e1; add=(Health(3),), remove=(Velocity,))
    @test get_components(world, e3, (Position, Health)) == (Position(1, 1), Health(3))
    @test has_components(world, e3, (Velocity,)) == false
    @test get_components(world, e1, (Position, Velocity)) == (Position(1, 1), Velocity(1, 1))

    # many components: copying uses the unrolled pass
    dense_values = (Position(4, 4), Velocity(4, 4), Health(4), ntuple(j -> CompN{j}(), 5)...)
    d1 = new_entity!(world, dense_values)
    d2 = copy_entity!(world, d1)
    @test get_components(world, d2, (Position, Velocity, Health)) ==
          (Position(4, 4), Velocity(4, 4), Health(4))
    @test has_components(world, d2, (CompN{1}, CompN{3}, CompN{5})) == true
    @test has_components(world, d2, (CompN{6},)) == false

    d3 = copy_entity!(world, d1; add=(CompN{6}(),), remove=(CompN{1}, Health))
    @test get_components(world, d3, (Position, Velocity)) == (Position(4, 4), Velocity(4, 4))
    @test has_components(world, d3, (CompN{2}, CompN{5}, CompN{6})) == true
    @test has_components(world, d3, (CompN{1},)) == false
    @test has_components(world, d3, (Health,)) == false
    @test get_components(world, d1, (Position, Velocity, Health)) ==
          (Position(4, 4), Velocity(4, 4), Health(4))
end

@testset "Corrupted copy of special mutable types issue #514" begin
    world = TestWorld(String; allow_mutable=true)

    e1 = new_entity!(world, ("Original Data",))
    e2 = copy_entity!(world, e1)

    val1 = get_components(world, e1, (String,))
    val2 = get_components(world, e2, (String,))

    @test val1 == val2
end

@testset "World new_entities! with types" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        Altitude,
    )

    new_entity!(world, (Position(1, 1), Velocity(3, 4)))
    e = new_entity!(world, (Position(1, 1), Velocity(3, 4)))
    remove_entity!(world, e)

    cnt = 0
    new_entities!(world, 0, (Position, Velocity)) do (ent, pos_col, vel_col)
        cnt += length(ent)
    end

    new_entities!(world, 100, (Position, Velocity)) do (ent, pos_col, vel_col)
        @test length(ent) == 100
        @test length(pos_col) == 100
        @test length(vel_col) == 100
        for i in eachindex(ent)
            @test is_alive(world, ent[i]) == true
            pos_col[i] = Position(i + 1, i + 1)
            vel_col[i] = Velocity(i + 1, i + 1)
            cnt += 1
        end
        @test is_locked(world) == true
    end

    @test cnt == 100
    @test is_locked(world) == false
    @test length(_state(world)._tables[2].entities) == 101
    @test length(_storage(world)._storages[offset_ID+2][2]) == 101
    @test length(_storage(world)._storages[offset_ID+3][2]) == 101

    cnt = 0
    for (ent, pos_col, vel_col) in Query(world, (Position, Velocity))
        for i in eachindex(ent)
            @test is_alive(world, ent[i]) == true
            @test pos_col[i] == Position(i, i)
            cnt += 1
        end
    end
    @test cnt == 101
end

@testset "World new_entities! with values" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        Altitude,
    )

    new_entity!(world, (Position(1, 1), Velocity(3, 4)))
    e = new_entity!(world, (Position(1, 1), Velocity(3, 4)))
    remove_entity!(world, e)

    count = 0
    new_entities!(world, 0, (Position(99, 99), Velocity(99, 99))) do (ent, pos_col, vel_col)
        count += length(ent)
    end
    new_entities!(world, 0, (Position(99, 99), Velocity(99, 99)))
    new_entities!(world, 0, ())
    @test_throws("ArgumentError: can't add a negative number of entities.", new_entities!(world, -1, ()))
    @test_throws("ArgumentError: can't add a negative number of entities.", new_entities!(identity, world, -1, ()))
    @test_throws(
        "ArgumentError: components must be either all values or all types",
        new_entities!(identity, world, 1, (Position, Velocity(99, 99)))
    )

    new_entities!(world, 100, (Position(99, 99), Velocity(99, 99))) do (ent, pos_col, vel_col)
        @test length(ent) == 100
        @test length(pos_col) == 100
        @test length(vel_col) == 100
        @test pos_col isa FieldViewable
        @test vel_col isa StructArrayView
        for i in eachindex(ent)
            @test is_alive(world, ent[i]) == true
            @test pos_col[i] == Position(99, 99)
            @test vel_col[i] == Velocity(99, 99)
            pos_col[i] = Position(i + 1, i + 1)
            vel_col[i] = Velocity(i + 1, i + 1)
            count += 1
        end
        @test is_locked(world) == true
    end
    @test count == 100
    @test is_locked(world) == false
    @test length(_state(world)._tables[2].entities) == 101
    @test length(_storage(world)._storages[offset_ID+2][2]) == 101
    @test length(_storage(world)._storages[offset_ID+3][2]) == 101

    count = 0
    for (ent, pos_col, vel_col) in Query(world, (Position, Velocity))
        for i in eachindex(ent)
            @test is_alive(world, ent[i]) == true
            @test pos_col[i] == Position(i, i)
            count += 1
        end
    end
    @test count == 101

    new_entities!(world, 100, (Position(13, 13), Velocity(13, 13)))
    @test is_locked(world) == false

    count = 0
    for (ent, pos_col, vel_col) in Query(world, (Position, Velocity))
        for i in eachindex(ent)
            @test is_alive(world, ent[i]) == true
            if i <= 101
                @test pos_col[i] == Position(i, i)
            else
                @test pos_col[i] == Position(13, 13)
            end
            count += 1
        end
    end
    @test count == 201

    new_entities!(world, 100, ()) do (ent,)
        @test length(ent) == 100
    end
end

@testset "World new_entities! with relations" begin
    world = TestWorld(
        Dummy,
        Position,
        Relation{ChildOf},
        Relation{ChildOf2},
    )
    parent = new_entity!(world, ())
    parent2 = new_entity!(world, ())

    new_entities!(world, 100, (Position, ChildOf => parent)) do (_, positions, children)
        for i in eachindex(positions, children)
            positions[i] = Position(1, 1)
            children[i] = ChildOf()
        end
    end

    new_entities!(world, 100, (Position(0, 0), ChildOf() => parent))

    new_entities!(world, 25, (Position, ChildOf => parent, ChildOf2 => parent2)) do (_, positions, children, children2)
        for (n, i) in enumerate(eachindex(positions, children, children2))
            positions[i] = Position(n, -n)
            children[i] = ChildOf()
            children2[i] = ChildOf2()
        end
    end

    count = 0
    for (entities, positions, children, children2) in Query(world, (Position, ChildOf, ChildOf2))
        for (n, i) in enumerate(eachindex(entities, positions, children, children2))
            @test positions[i] == Position(n, -n)
            @test children[i] == ChildOf()
            @test children2[i] == ChildOf2()
            @test get_relations(world, entities[i], (ChildOf, ChildOf2)) == (parent, parent2)
            count += 1
        end
    end
    @test count == 25

    for (entities, children) in Query(world, (ChildOf,))
        for i in eachindex(entities)
            parents = get_relations(world, entities[i], (ChildOf,))
            @test parents == (parent,)
        end
    end
end

@static if RUN_JET
    @testset "World new_entities! JET" begin
        world = TestWorld(
            Position,
            Velocity => (storage = Storage{StructArray},),
        )
        using FunctionWrappers
        excluded = Set([
            FunctionWrappers.gen_fptr,
            Base.unsafe_convert,
            Base.setproperty!,
        ])
        function_filter(@nospecialize f) = !(f in excluded)

        #@test_opt function_filter = function_filter new_entities!(world, 100, (Position, Velocity))
        rep = JET.@report_opt function_filter = function_filter new_entities!(
            world,
            100,
            (Position(13, 13), Velocity(13, 13)),
        )
        reports = filter(!is_known_false_positive, JET.get_reports(rep))
        isempty(reports) || println(reports)
        @test isempty(reports)
    end
end

@testset "World add/remove components" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity => (storage = Storage{StructArray},),
        Altitude,
        Health,
    )

    e1 = new_entity!(world, ())
    add_components!(world, e1, (Position(1, 2), Velocity(3, 4)))

    e2 = new_entity!(world, (Position(5, 6), Velocity(7, 8)))

    add_components!(world, e1, (Altitude(1), Health(2)))
    add_components!(world, e2, (Altitude(3), Health(4)))

    pos, vel, a, h = get_components(world, e1, (Position, Velocity, Altitude, Health))
    @test pos == Position(1, 2)
    @test vel == Velocity(3, 4)
    @test a == Altitude(1)
    @test h == Health(2)

    @test has_components(world, e1, (Position, Velocity)) == true
    @test has_components(world, e1, (Position, Velocity, Altitude)) == true
    @test has_components(world, e1, (Position, Velocity, Dummy)) == false

    pos, vel, a, h = get_components(world, e2, (Position, Velocity, Altitude, Health))
    @test pos == Position(5, 6)
    @test vel == Velocity(7, 8)
    @test a == Altitude(3)
    @test h == Health(4)

    remove_components!(world, e1, (Position, Velocity))
    @test has_components(world, e1, (Position, Velocity)) == false

    @test_throws("ArgumentError: can't set components of a dead entity",
        set_components!(world, zero_entity, (Position(1, 2), Velocity(3, 4))))
    @test_throws("ArgumentError: can't add components on a dead entity",
        add_components!(world, zero_entity, (Position(1, 2), Velocity(3, 4))))
    @test_throws("ArgumentError: can't remove components on a dead entity",
        remove_components!(world, zero_entity, (Position, Velocity)))
    @test_throws("ArgumentError: can't check components of a dead entity",
        has_components(world, zero_entity, (Position, Velocity)))
end

@testset "Issue #561" begin
    world = TestWorld(Position)

    e1 = new_entity!(world, (Position(1.0, 1.0),))

    @test_throws(
        "ArgumentError: entity already has component to add",
        add_components!(world, e1, (Position(2.0, 2.0),)),
    )

    world = TestWorld(Position)

    e1 = new_entity!(world, ())

    @test_throws(
        "ArgumentError: entity does not have component to remove",
        remove_components!(world, e1, (Position,)),
    )
end

@testset "Issue #430" begin
    world = TestWorld(Position, Velocity)

    entity1 = new_entity!(world, (Position(1.0, 2.0), Velocity(3.0, 4.0)))
    entity2 = new_entity!(world, (Position(5.0, 6.0), Velocity(7.0, 8.0)))

    @test get_components(world, entity1, (Position, Velocity)) == (Position(1.0, 2.0), Velocity(3.0, 4.0))
    @test get_components(world, entity2, (Position, Velocity)) == (Position(5.0, 6.0), Velocity(7.0, 8.0))

    remove_components!(world, entity1, (Position,))

    @test get_components(world, entity1, (Velocity,)) == (Velocity(3.0, 4.0),)
    @test get_components(world, entity2, (Position, Velocity)) == (Position(5.0, 6.0), Velocity(7.0, 8.0))

    remove_components!(world, entity1, (Velocity,))

    @test get_components(world, entity1, ()) == ()
    @test get_components(world, entity2, (Position, Velocity)) == (Position(5.0, 6.0), Velocity(7.0, 8.0))

    remove_components!(world, entity2, (Position,))

    @test get_components(world, entity1, ()) == ()
    @test get_components(world, entity2, (Velocity,)) == (Velocity(7.0, 8.0),)

    remove_components!(world, entity2, (Velocity,))

    @test get_components(world, entity1, ()) == ()
    @test get_components(world, entity2, ()) == ()
end

@testset "World add/remove components with relations" begin
    world = TestWorld(
        Dummy,
        Position,
        Velocity,
        Relation{ChildOf},
        Relation{ChildOf2},
    )

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())

    e1 = new_entity!(world, ())

    add_components!(world, e1, (Position(1, 2), ChildOf() => parent1))
    @test get_relations(world, e1, (ChildOf,)) == (parent1,)

    add_components!(world, e1, (ChildOf2() => parent2,))
    @test get_relations(world, e1, (ChildOf, ChildOf2)) == (parent1, parent2)
    @test get_relations(world, e1, (ChildOf2, ChildOf)) == (parent2, parent1)

    remove_components!(world, e1, (Position,))
    @test get_relations(world, e1, (ChildOf, ChildOf2)) == (parent1, parent2)

    remove_components!(world, e1, (ChildOf,))
    @test has_components(world, e1, (ChildOf,)) == false
    @test get_relations(world, e1, (ChildOf2,)) == (parent2,)

    add_components!(world, e1, (Position(0, 0),))
    @test get_relations(world, e1, (ChildOf2,)) == (parent2,)

    @test_throws(
        "ArgumentError: relation targets must be fully specified",
        add_components!(world, e1, (ChildOf(),)),
    )
    @test_throws(
        "ArgumentError: relation targets must be fully specified",
        add_components!(world, e1, (Velocity(0, 0), ChildOf())),
    )

    # test with recycled table
    remove_entity!(world, parent1)
    @test_throws(
        "ArgumentError: relation targets must be fully specified",
        add_components!(world, e1, (ChildOf(),)),
    )
end

@testset "World add/remove components batch" begin
    world = TestWorld(
        Dummy,
        Position => (storage = Storage{StructArray},),
        Velocity,
        Altitude,
        Health,
        LabelComponent,
    )

    new_entities!(world, 10, (Position(1, 1), Velocity(1, 1), Altitude(100)))
    new_entities!(world, 10, (Position(1, 1), Velocity(1, 1), Health(100)))

    filter1 = Filter(world, (Health,))
    remove_components!(world, filter1, (Health,))

    @test count_entities(world, filter1) == 0

    filter2 = Filter(world, (Altitude,))
    remove_components!(world, filter2, (Altitude,)) do entities
        @test length(entities) == 10
    end

    filter3 = Filter(world, (Velocity,))
    add_components!(world, filter3, (Altitude(100),)) do (entities, altitudes)
        @test length(entities) == 20
        @test length(altitudes) == 20
        for i in eachindex(entities, altitudes)
            @test altitudes[i] == Altitude(100)
        end
    end

    add_components!(world, filter3, (LabelComponent(),))

    add_components!(world, filter3, (Health,)) do (entities, healths)
        for i in eachindex(entities, healths)
            healths[i] == Health(99)
        end
    end

    query = Query(world, (Position, Velocity, Altitude, Health, LabelComponent))
    @test count_entities(world, query) == 20

    @testset "with relations and callback" begin
        world_rel = TestWorld(
            Dummy,
            Position => (storage = Storage{StructArray},),
            Velocity,
            Relation{ChildOf},
        )

        parent = new_entity!(world_rel, ())
        new_entities!(world_rel, 10, (Position(1, 1),))

        filter_rel = Filter(world_rel, (Position,))
        add_components!(world_rel, filter_rel, (Velocity, ChildOf => parent)) do (entities, velocities, children)
            @test length(entities) == 10
            @test length(velocities) == 10
            @test length(children) == 10
            for (n, i) in enumerate(eachindex(entities, velocities, children))
                velocities[i] = Velocity(n, n + 1)
                children[i] = ChildOf()
            end
        end

        count = 0
        for (entities, positions, velocities, children) in Query(world_rel, (Position, Velocity, ChildOf))
            for (n, i) in enumerate(eachindex(entities, positions, velocities, children))
                @test positions[i] == Position(1, 1)
                @test velocities[i] == Velocity(n, n + 1)
                @test children[i] == ChildOf()
                @test get_relations(world_rel, entities[i], (ChildOf,)) == (parent,)
                count += 1
            end
        end
        @test count == 10
    end
end

@static if RUN_JET
    @testset "World add/remove component JET" begin
        world = TestWorld(
            Dummy,
            Position,
            Velocity => (storage = Storage{StructArray},),
        )
        using FunctionWrappers
        excluded = Set([
            FunctionWrappers.gen_fptr,
            Base.unsafe_convert,
            Base.setproperty!,
        ])
        function_filter(@nospecialize f) = !(f in excluded)

        e1 = new_entity!(world, ())
        rep = JET.@report_opt function_filter = function_filter add_components!(
            world,
            e1,
            (Position(1, 2), Velocity(3, 4)),
        )
        reports = filter(!is_known_false_positive, JET.get_reports(rep))
        isempty(reports) || println(reports)
        @test isempty(reports)
        #@test_opt function_filter = function_filter has_components(world, e1, (Position, Velocity))
        #@test_opt function_filter = function_filter remove_components!(world, e1, (Position, Velocity))
    end
end

@testset "World exchange components" begin
    world = TestWorld(Dummy, Position, Velocity, Altitude, Health)

    e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))

    exchange_components!(world, e1; add=(Altitude(1),), remove=(Position,))
    alt, = get_components(world, e1, (Altitude,))
    @test alt == Altitude(1)
    @test has_components(world, e1, (Position,)) == false

    exchange_components!(world, e1; add=(Health(5),))
    h, = get_components(world, e1, (Health,))
    @test h == Health(5)

    exchange_components!(world, e1; remove=(Velocity,))
    @test has_components(world, e1, (Velocity,)) == false

    @test_throws("ArgumentError: can't exchange components on a dead entity",
        exchange_components!(world, zero_entity; add=(Altitude(1),), remove=(Position,)))

    @test_throws("either components to add or to remove must be given for exchange_components!",
        exchange_components!(world, e1))
end

@testset "World exchange components with relations" begin
    world = TestWorld(Dummy, Relation{ChildOf}, Position, Velocity)

    parent = new_entity!(world, ())
    e1 = new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    exchange_components!(world, e1; remove=(Velocity,), add=(ChildOf() => parent,))

    parents = get_relations(world, e1, (ChildOf,))
    @test parents == (parent,)
end

@testset "World exchange components batch" begin
    world = TestWorld(
        Dummy,
        Position => (storage = Storage{StructArray},),
        Velocity,
        Altitude,
        Health => (storage = Storage{StructArray},),
    )

    new_entities!(world, 10, (Position(1, 1), Altitude(100)))
    new_entities!(world, 10, (Position(1, 1), Velocity(1, 1)))

    # create empty table
    remove_entity!(world, new_entity!(world, (Position(1, 1), Velocity(1, 1), Altitude(100))))

    filter1 = Filter(world, (Velocity,); register=true) # register, to include empty tables.
    count = 0
    exchange_components!(world, filter1; add=(Altitude(101),), remove=(Velocity,)) do (entities, altitudes)
        @test length(entities) == 10
        @test length(altitudes) == 10
        for i in eachindex(entities, altitudes)
            @test altitudes[i] == Altitude(101)
            count += 1
        end
    end
    @test count == 10

    filter2 = Filter(world, (Position,))
    exchange_components!(world, filter2; add=(Health(101),), remove=(Position,))

    @test count_entities(world, filter2) == 0

    count = 0
    for (entities, healths) in Query(world, (Health,))
        for i in eachindex(entities, healths)
            @test healths[i] == Health(101)
            count += 1
        end
    end
    @test count == 20

    filter3 = Filter(world, (Altitude,))
    exchange_components!(world, filter3; add=(Position,), remove=(Altitude,)) do (entities, positions)
        for i in eachindex(entities, positions)
            positions[i] = Position(i, i)
        end
    end

    count = 0
    for (entities, positions) in Query(world, (Position,))
        for i in eachindex(entities, positions)
            @test positions[i] == Position(i, i)
            count += 1
        end
    end
    @test count == 20

    @testset "with relations and callback" begin
        world_rel = TestWorld(
            Dummy,
            Position => (storage = Storage{StructArray},),
            Velocity,
            Altitude,
            Relation{ChildOf},
        )

        parent = new_entity!(world_rel, ())
        new_entities!(world_rel, 10, (Position(1, 1), Altitude(100)))

        filter_rel = Filter(world_rel, (Altitude,))
        exchange_components!(
            world_rel,
            filter_rel;
            add=(Velocity, ChildOf => parent),
            remove=(Altitude,),
        ) do (entities, velocities, children)
            @test length(entities) == 10
            @test length(velocities) == 10
            @test length(children) == 10
            for (n, i) in enumerate(eachindex(entities, velocities, children))
                velocities[i] = Velocity(n, -n)
                children[i] = ChildOf()
            end
        end

        count = 0
        for (entities, positions, velocities, children) in Query(world_rel, (Position, Velocity, ChildOf))
            for (n, i) in enumerate(eachindex(entities, positions, velocities, children))
                @test positions[i] == Position(1, 1)
                @test velocities[i] == Velocity(n, -n)
                @test children[i] == ChildOf()
                @test has_components(world_rel, entities[i], (Altitude,)) == false
                @test get_relations(world_rel, entities[i], (ChildOf,)) == (parent,)
                count += 1
            end
        end
        @test count == 10
    end
end

"""
@static if RUN_JET
    @testset "World exchange component JET" begin
        world = TestWorld(Dummy, Position, Velocity, Altitude, Health)

        using FunctionWrappers
        excluded = Set([
            FunctionWrappers.gen_fptr,
            Base.unsafe_convert,
            Base.setproperty!,
        ])
        function_filter(@nospecialize f) = !(f in excluded)

        ex = (e::Entity) -> exchange_components!(world, e; add=(Altitude(1),), remove=(Position,))

        e1 = new_entity!(world, (Position(1, 2), Velocity(3, 4)))
        rep = JET.@report_opt function_filter = function_filter ex(e1)
        reports = filter(!is_known_false_positive, JET.get_reports(rep))
        isempty(reports) || println(reports)
        @test isempty(reports)
    end
end
"""

@testset "remove_entity! Tests" begin
    world = TestWorld(Dummy, Position, Velocity)

    e1 = new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    e2 = new_entity!(world, (Position(2, 2), Velocity(1, 1)))
    e3 = new_entity!(world, (Position(3, 3), Velocity(1, 1)))

    remove_entity!(world, e2)
    @test is_alive(world, e1) == true
    @test is_alive(world, e2) == false
    @test is_alive(world, e1) == true

    pos, = get_components(world, e1, (Position,))
    @test pos == Position(1, 1)

    pos, = get_components(world, e3, (Position,))
    @test pos == Position(3, 3)

    @test_throws("ArgumentError: can't remove a dead entity",
        remove_entity!(world, zero_entity))
end

@testset "remove_entity! with more than 32 component types" begin
    world = TestWorld(
        Position,
        Velocity => (storage = Storage{StructArray},),
        Health,
        [CompN{i} for i in 1:30]...,
    )

    # few components: removal falls back to the component loop
    e1 = new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    e2 = new_entity!(world, (Position(2, 2), Velocity(2, 2)))
    e3 = new_entity!(world, (Position(3, 3), Velocity(3, 3)))

    remove_entity!(world, e1)
    @test is_alive(world, e1) == false
    @test get_components(world, e2, (Position, Velocity)) == (Position(2, 2), Velocity(2, 2))
    @test get_components(world, e3, (Position, Velocity)) == (Position(3, 3), Velocity(3, 3))

    # many components: removal uses the unrolled pass
    dense_values(i) = (Position(i, i), Velocity(i, i), Health(i), ntuple(j -> CompN{j}(), 30)...)
    d1 = new_entity!(world, dense_values(1))
    d2 = new_entity!(world, dense_values(2))
    d3 = new_entity!(world, dense_values(3))

    remove_entity!(world, d1)
    @test is_alive(world, d1) == false
    @test get_components(world, d2, (Position, Velocity, Health)) ==
          (Position(2, 2), Velocity(2, 2), Health(2))
    @test get_components(world, d3, (Position, Velocity, Health)) ==
          (Position(3, 3), Velocity(3, 3), Health(3))
    @test has_components(world, d2, (CompN{1}, CompN{15}, CompN{30})) == true

    remove_entity!(world, d3)
    remove_entity!(world, d2)
    @test is_alive(world, d2) == false
    @test is_alive(world, d3) == false
    @test get_components(world, e2, (Position, Velocity)) == (Position(2, 2), Velocity(2, 2))
    @test count_entities(world, Filter(world, ())) == 2
end

@testset "component exchange with more than 32 component types" begin
    world = TestWorld(
        Position,
        Velocity => (storage = Storage{StructArray},),
        Health,
        [CompN{i} for i in 1:31]...,
    )

    e1 = new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    e2 = new_entity!(world, (Position(2, 2), Velocity(2, 2)))
    e3 = new_entity!(world, (Position(3, 3), Velocity(3, 3)))

    add_components!(world, e1, (Health(10), CompN{1}()))
    @test get_components(world, e1, (Position, Velocity, Health)) ==
          (Position(1, 1), Velocity(1, 1), Health(10))
    @test get_components(world, e3, (Position, Velocity)) == (Position(3, 3), Velocity(3, 3))

    remove_components!(world, e1, (Velocity, CompN{1}))
    @test has_components(world, e1, (Velocity,)) == false
    @test get_components(world, e1, (Position, Health)) == (Position(1, 1), Health(10))

    exchange_components!(world, e2; add=(Health(20),), remove=(Position,))
    @test has_components(world, e2, (Position,)) == false
    @test get_components(world, e2, (Velocity, Health)) == (Velocity(2, 2), Health(20))
    @test get_components(world, e3, (Position, Velocity)) == (Position(3, 3), Velocity(3, 3))

    dense_values = (Position(4, 4), Velocity(4, 4), Health(4), ntuple(j -> CompN{j}(), 31)...)
    e4 = new_entity!(world, dense_values)
    remove_components!(world, e4, (CompN{8},))
    @test has_components(world, e4, (CompN{8},)) == false
    @test get_components(world, e4, (Position, Velocity, Health)) ==
          (Position(4, 4), Velocity(4, 4), Health(4))
    @test has_components(world, e4, (CompN{1}, CompN{31})) == true

    add_components!(world, e4, (CompN{8}(),))
    @test has_components(world, e4, (CompN{8},)) == true
    @test get_components(world, e4, (Position, Velocity, Health)) ==
          (Position(4, 4), Velocity(4, 4), Health(4))
end

@testset "remove_entities! Tests" begin
    world = TestWorld(Dummy, Position, Velocity, Altitude, Relation{ChildOf})

    count = 0
    obs1 = observe!(world, OnRemoveEntity) do entity
        @test is_locked(world) == true
        @test is_alive(world, entity) == true
        count += 1
    end
    count_rel = 0
    obs2 = observe!(world, OnRemoveRelations) do entity
        @test is_locked(world) == true
        @test is_alive(world, entity) == true
        count_rel += 1
    end
    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())

    e1 = new_entity!(world, (Position(1, 1),))
    e2 = new_entity!(world, (Velocity(1, 1),))
    e3 = new_entity!(world, (Position(2, 2), Velocity(1, 1)))

    filter1 = Filter(world, (Position, Velocity))
    remove_entities!(world, filter1)

    @test is_alive(world, e1) == true
    @test is_alive(world, e2) == true
    @test is_alive(world, e3) == false
    @test count == 1
    @test count_rel == 0

    @test length(_state(world)._tables[4].entities) == 0

    entities1 = Entity[]
    new_entities!(world, 10, (Position(0, 0), Velocity(0, 0), ChildOf() => parent1)) do (entities, _, _, _)
        append!(entities1, entities)
    end

    entities2 = Entity[]
    new_entities!(world, 10, (Position(0, 0), Velocity(0, 0), ChildOf() => parent2)) do (entities, _, _, _)
        append!(entities2, entities)
    end

    # create an archetype without tables
    parent3 = new_entity!(world, ())
    remove_entity!(world, new_entity!(world, (Position(0, 0), ChildOf() => parent3)))
    remove_entity!(world, parent3)

    filter2 = Filter(world, (ChildOf => parent1,))
    remove_entities!(world, filter2)

    @test count == 13
    @test count_rel == 11

    for entity in entities1
        @test is_alive(world, entity) == false
    end

    for entity in entities2
        @test is_alive(world, entity) == true
    end

    filter3 = Filter(world, ())
    remove_entities!(world, filter3)

    @test count == 27
    @test count_rel == 21

    @test count_entities(world, Filter(world, ())) == 0
end

@testset "remove_entities! callback" begin
    world = TestWorld(Dummy, Position, Velocity, Altitude)

    new_entity!(world, (Position(1, 1),))
    new_entity!(world, (Position(2, 2),))

    filter = Filter(world, (Position,))

    counter = 0
    remove_entities!(world, filter) do entities
        @test is_locked(world) == true
        @test entities isa Entities
        @test length(entities) == 2
        counter += 1
    end
    @test counter == 1
end

@testset "remove_entities! cached filter" begin
    world = TestWorld(Dummy, Position, Velocity, Relation{ChildOf})
    filter = Filter(world, (Position,); register=true)

    parent = new_entity!(world, ())

    new_entity!(world, (Position(1, 1),))
    new_entity!(world, (Position(2, 2),))

    # Create an empty table
    remove_entity!(world, new_entity!(world, (Position(1, 1), Velocity(0, 0))))

    counter = 0
    remove_entities!(world, filter) do entities
        @test is_locked(world) == true
        @test entities isa Entities
        @test length(entities) == 2
        counter += 1
    end
    @test counter == 1

    @test length(filter._filter.tables) == 2

    new_entity!(world, (Position(1, 1), ChildOf() => parent))
    new_entity!(world, (Position(2, 2), ChildOf() => parent))

    counter = 0
    remove_entities!(world, filter) do entities
        @test is_locked(world) == true
        @test entities isa Entities
        @test length(entities) == 2
        counter += 1
    end
    @test counter == 1
end

@testset "World reset!" begin
    world = TestWorld(Dummy, Position, Velocity, Relation{ChildOf})

    obs = observe!(world, OnAddComponents, (Position,)) do _
    end

    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())
    new_entity!(world, (Position(1, 1),))
    new_entity!(world, (Velocity(1, 1),))
    new_entity!(world, (Position(1, 1), Velocity(1, 1)))
    new_entity!(world, (Position(1, 1), ChildOf() => parent1))
    new_entity!(world, (Position(1, 1), ChildOf() => parent2))

    filter = Filter(world, (Position,); register=true)

    reset!(world)

    @test length(_state(world)._entities) == 1
    @test length(_state(world)._entity_pool.gens) == 1
    @test length(_state(world)._cache.filters) == 0
    @test filter._filter.id[] == 0
    @test length(filter._filter.tables) == 0

    for t in 2:6
        @test length(_state(world)._tables[t].entities) == 0
        @test length(_state(world)._tables[t].filters[]) == 0
    end

    for s in 2:4
        storage = (
            data=_storage(world)._storages[offset_ID+s],
            empty_column=_storage(world)._empty_storages[offset_ID+s],
        )
        for t in 2:6
            @test length(_column_or_empty(storage, t)) == 0
        end
    end

    @test length(_state(world)._archetypes[1].tables) == 1
    @test length(_state(world)._archetypes[2].tables) == 1
    @test length(_state(world)._archetypes[3].tables) == 1
    @test length(_state(world)._archetypes[4].tables) == 1
    @test length(_state(world)._archetypes[5].tables) == 0
    @test length(_state(world)._archetypes[5].free_tables) == 2

    @test obs._id.id == 0
    @test !_has_observers(_state(world)._event_manager, OnAddComponents)

    e = new_entity!(world, (Position(1, 1),))
    @test e._id == 2
    @test e._gen == 0

    q = Query(world, ())
    @test_throws(
        "InvalidStateException: cannot modify a locked world: " *
        "collect entities into a vector and apply changes after query iteration has completed",
        reset!(world))

    close!(q)
    reset!(world)
end

@testset "World relations index" begin
    world = TestWorld(Dummy, Relation{ChildOf}, Position, Velocity, Relation{ChildOf2})
    parent1 = new_entity!(world, ())
    parent2 = new_entity!(world, ())

    new_entity!(world, (Position(0, 0), Velocity(0, 0), ChildOf() => parent1))
    new_entity!(world, (Position(0, 0), Velocity(0, 0), ChildOf() => parent2))
    new_entity!(world, (Position(0, 0), ChildOf2() => parent2, ChildOf() => parent1))
    new_entity!(world, (Position(0, 0), ChildOf2() => parent1, ChildOf() => parent2))

    world_state = _state(world)
    stores = _storage(world)
    pos_relations = _get_relations_storage(world_state, Position, stores)
    child_relations = _get_relations_storage(world_state, ChildOf, stores)
    child2_relations = _get_relations_storage(world_state, ChildOf2, stores)

    @test length(pos_relations.archetypes) == 0
    @test length(pos_relations.targets) == 0

    @test length(child_relations.archetypes) == 3
    @test length(child_relations.targets) == 5
    @test child_relations.archetypes[1] == 0
    @test child_relations.archetypes[2] == 1
    @test child_relations.archetypes[3] == 1

    @test child_relations.targets[1] == _no_entity
    @test child_relations.targets[2] == parent1
    @test child_relations.targets[3] == parent2
    @test child_relations.targets[4] == parent1
    @test child_relations.targets[5] == parent2

    @test length(child2_relations.archetypes) == 3
    @test length(child2_relations.targets) == 5
    @test child2_relations.archetypes[1] == 0
    @test child2_relations.archetypes[2] == 0
    @test child2_relations.archetypes[3] == 2

    @test child2_relations.targets[1] == _no_entity
    @test child2_relations.targets[2] == _no_entity
    @test child2_relations.targets[3] == _no_entity
    @test child2_relations.targets[4] == parent2
    @test child2_relations.targets[5] == parent1

    @test _state(world)._archetypes[1].num_relations == 0
    @test _state(world)._archetypes[2].num_relations == 1
    @test _state(world)._archetypes[3].num_relations == 2
end

@testset "World add/remove resources Tests" begin
    world = TestWorld(Dummy, Position, Velocity)

    @test has_resource(world, Tick) == false

    add_resource!(world, Tick(0))
    @test has_resource(world, Tick) == true
    res = get_resource(world, Tick)
    @test res isa Tick && res.time == 0
    @test_throws "ArgumentError: World already contains a resource of type Tick" add_resource!(world, Tick(1))
    @inferred Tick get_resource(world, Tick)

    set_resource!(world, Tick(2))
    res = get_resource(world, Tick)
    @test res isa Tick && res.time == 2

    remove_resource!(world, Tick)
    @test has_resource(world, Tick) == false
    @test_throws "KeyError: key Tick not found" get_resource(world, Tick)

    @test_throws "ArgumentError: World does not contain a resource of type Tick" set_resource!(world, Tick(2))
end

@static if RUN_JET
    @testset "Resources JET" begin
        world = TestWorld()

        f = () -> begin
            _ = has_resource(world, Tick)
            add_resource!(world, Tick(0))
            _ = has_resource(world, Tick)
            _ = get_resource(world, Tick)
            set_resource!(world, Tick(2))
            remove_resource!(world, Tick)
        end

        @test_opt f()
    end
end
