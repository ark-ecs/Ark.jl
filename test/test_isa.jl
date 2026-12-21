@testset "IsA basic inheritance" begin
    world = TestWorld(Position, Health, Velocity, Dummy, Relation{IsA})

    base = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    orc1 = new_entity!(world, (Position(10.0, 20.0), IsA() => base))
    orc2 = new_entity!(world, (Position(15.0, 22.0), IsA() => base))

    # Inherited values resolve through the IsA target, stored once on the base.
    @test get_components(world, orc1, (Health, Velocity)) == (Health(100.0), Velocity(1.0, 2.0))
    @test get_components(world, orc2, (Health,)) == (Health(100.0),)
    @test has_components(world, orc1, (Position, Health, Velocity))
    @test !has_components(world, orc1, (Position, Health, Velocity, Dummy,))

    # Both orcs share one table (same archetype, same IsA target).
    @test count_tables(world, Query(world, (Position,); with=(IsA => base,))) == 1
    @test count_entities(world, Filter(world, (Position,); with=(IsA => base,))) == 2

    # `with` components may be inherited; required (base tuple) components
    # must be owned, so a bare (Position, Health) query does not match orcs.
    @test count_entities(world, Filter(world, (Position,); with=(Health,))) == 2
    @test count_entities(world, Filter(world, (Position, Health))) == 0
    # Required components must be owned: only the base owns Health.
    @test count_entities(world, Filter(world, (Health,))) == 1

    positions = Position[]
    for (_, poss) in Query(world, (Position,); with=(Health,))
        append!(positions, poss)
    end
    @test sort!(positions, by=p -> p.x) == [Position(10.0, 20.0), Position(15.0, 22.0)]

    # Mutating the prototype is visible to all non-shadowing children.
    set_components!(world, base, (Health(42.0),))
    @test get_components(world, orc1, (Health,)) == (Health(42.0),)
    @test get_components(world, orc2, (Health,)) == (Health(42.0),)

    # Inherited values are read-only through set_components!.
    @test_throws ArgumentError set_components!(world, orc1, (Health(1.0),))
    @test get_components(world, orc1, (Health,)) == (Health(42.0),)
end

@testset "IsA shadowing" begin
    world = TestWorld(Position, Health, Velocity, Relation{IsA})

    base = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    orc1 = new_entity!(world, (Position(10.0, 20.0), IsA() => base))
    orc2 = new_entity!(world, (Position(15.0, 22.0), IsA() => base))

    # Adding a component shadows the inherited value for this entity only.
    add_components!(world, orc1, (Velocity(9.0, 9.0),))
    @test get_components(world, orc1, (Velocity,)) == (Velocity(9.0, 9.0),)
    @test get_components(world, orc2, (Velocity,)) == (Velocity(1.0, 2.0),)
    set_components!(world, orc1, (Velocity(8.0, 8.0),))
    @test get_components(world, orc1, (Velocity,)) == (Velocity(8.0, 8.0),)

    # Removing the shadow falls back to the inherited value.
    remove_components!(world, orc1, (Velocity,))
    @test get_components(world, orc1, (Velocity,)) == (Velocity(1.0, 2.0),)

    # A shadowed entity still inherits the components it does not own.
    add_components!(world, orc1, (Velocity(5.0, 5.0),))
    @test get_components(world, orc1, (Health, Velocity)) == (Health(100.0), Velocity(5.0, 5.0))
end

@testset "IsA transitivity" begin
    world = TestWorld(Position, Health, Velocity, Relation{IsA})

    grandbase = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    mid = new_entity!(world, (IsA() => grandbase,))
    leaf = new_entity!(world, (Position(1.0, 1.0), IsA() => mid))

    @test get_components(world, leaf, (Health, Velocity)) == (Health(100.0), Velocity(1.0, 2.0))
    @test has_components(world, leaf, (Health,))
    @test count_entities(world, Filter(world, (Position,); with=(Health,))) == 1

    set_components!(world, grandbase, (Velocity(3.0, 4.0),))
    @test get_components(world, leaf, (Velocity,)) == (Velocity(3.0, 4.0),)
end

@testset "IsA retargeting" begin
    world = TestWorld(Position, Health, Relation{IsA})

    base1 = new_entity!(world, (Health(100.0),))
    base2 = new_entity!(world, (Health(200.0),))
    orc = new_entity!(world, (Position(1.0, 1.0), IsA() => base1))
    @test get_components(world, orc, (Health,)) == (Health(100.0),)

    set_relations!(world, orc, (IsA => base2,))
    @test get_components(world, orc, (Health,)) == (Health(200.0),)
    @test get_relations(world, orc, (IsA,)) == (base2,)

    set_relations!(world, orc, (IsA => base1,))
    @test get_components(world, orc, (Health,)) == (Health(100.0),)

    # Batch retargeting through a filter.
    orc2 = new_entity!(world, (Position(2.0, 2.0), IsA() => base1))
    set_relations!(world, Filter(world, (Position,); with=(IsA => base1,)), (IsA => base2,))
    @test get_components(world, orc, (Health,)) == (Health(200.0),)
    @test get_components(world, orc2, (Health,)) == (Health(200.0),)

    # Removing IsA removes the inheritance.
    remove_components!(world, orc, (IsA,))
    @test !has_components(world, orc, (Health,))
end

@testset "IsA base removal" begin
    world = TestWorld(Position, Health, Velocity, Relation{IsA})

    base = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    orc1 = new_entity!(world, (Position(10.0, 20.0), IsA() => base))
    orc2 = new_entity!(world, (Position(15.0, 22.0), IsA() => base))
    add_components!(world, orc2, (Velocity(7.0, 7.0),))

    remove_entity!(world, base)

    @test get_relations(world, orc1, (IsA,)) == (zero_entity,)
    @test !has_components(world, orc1, (Health, Velocity))
    @test_throws ArgumentError get_components(world, orc1, (Health,))
    @test count_entities(world, Filter(world, (Position,); with=(Health,))) == 0
    # Shadowed components survive the removal of the prototype.
    @test get_components(world, orc2, (Velocity,)) == (Velocity(7.0, 7.0),)
end

@testset "IsA cycles" begin
    world = TestWorld(Position, Health, Relation{IsA})

    base = new_entity!(world, (Health(100.0),))
    mid = new_entity!(world, (IsA() => base,))
    leaf = new_entity!(world, (Position(1.0, 1.0), IsA() => mid))

    @test_throws ArgumentError set_relations!(world, base, (IsA => leaf,))
    @test_throws ArgumentError set_relations!(world, base, (IsA => mid,))
    @test_throws ArgumentError set_relations!(world, leaf, (IsA => leaf,))
    @test_throws ArgumentError add_components!(world, base, (IsA() => leaf,))

    # The rejected operations leave the existing chains intact.
    @test get_components(world, leaf, (Health,)) == (Health(100.0),)
    @test_throws ArgumentError get_relations(world, base, (IsA,))
end

@testset "IsA exclusion" begin
    world = TestWorld(Position, Health, Velocity, Relation{IsA})

    base = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    new_entity!(world, (Position(10.0, 20.0), IsA() => base))
    new_entity!(world, (Position(15.0, 22.0), IsA() => base))

    # Inherited components count for `without` and `exclusive`.
    @test count_entities(world, Filter(world, (Position,); without=(Health,))) == 0
    @test count_entities(world, Filter(world, (Position,); without=(Velocity,))) == 0
    @test count_entities(world, Filter(world, (Position,); exclusive=true)) == 0
    @test count_entities(world, Filter(world, (Position,); with=(Health,), without=(Velocity,))) == 0
end

@testset "IsA query accessors" begin
    world = TestWorld(Position, Health, Velocity, Relation{IsA})

    base = new_entity!(world, (Health(100.0), Velocity(1.0, 2.0)))
    orc = new_entity!(world, (Position(1.0, 2.0), IsA() => base))

    query = Query(world, (Position,); with=(Health,))
    @test get_components(query, orc, (Position,)) == (Position(1.0, 2.0),)
    @test has_components(query, orc, (Position,))
    set_components!(query, orc, (Position(3.0, 4.0),))
    @test get_components(world, orc, (Position,)) == (Position(3.0, 4.0),)
    close!(query)

    # Optional inherited components resolve through the chain.
    query = Query(world, (Position,); optional=(Health,))
    @test get_components(query, orc, (Health,)) == (Health(100.0),)
    @test has_components(query, orc, (Health,))
    close!(query)
end

@testset "IsA batch creation" begin
    world = TestWorld(Position, Health, Relation{IsA})

    base = new_entity!(world, (Health(100.0),))
    new_entities!(world, 10, (Position, IsA => base)) do (_, positions, isas)
        for i in eachindex(positions, isas)
            positions[i] = Position(i, i)
            isas[i] = IsA()
        end
    end

    @test count_entities(world, Filter(world, (Position,); with=(Health,))) == 10
    @test count_tables(world, Query(world, (Position,); with=(Health,))) == 1
end

@testset "IsA registered filters rejected" begin
    world = TestWorld(Position, Health, Relation{IsA})

    @test_throws ArgumentError Filter(world, (Position,); register=true)
end
