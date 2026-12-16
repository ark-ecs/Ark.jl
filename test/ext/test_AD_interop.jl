
using Test

include(joinpath(@__DIR__, "ad_models.jl"))

@testset "Compute gradients through Ark features (extended)" begin
    EXPECTED_WRONG = (
        (:CommandBuffer, :EnzymeRev),
        (:BaseRefAccum, :EnzymeRev),
        (:CreateReadInterleave, :EnzymeRev),
        (:QueryReadInterleave, :EnzymeRev),
        (:RelationReadback, :EnzymeFwd),
        (:StrRelation, :EnzymeFwd),
    )

    EXPECTED_CRASH = (
        (:StrComponent, :Mooncake),
    )
    # ConstColumn with ReverseDiff/GTPSA used to crash here: `Const` gated on `isbitstype(T)`
    # while `TrackedReal` and `TPS` are mutable by design. `is_readonly_component` now walks the
    # component's field graph and the ArkReverseDiffInterop / ArkGTPSAInterop extensions attest
    # those scalars, so the gradient is correct and the pair is an ordinary test.
    # It requires the extensions to load, i.e. a manifest resolved against the Project.toml that
    # declares them; `Pkg.instantiate()` in CI does that.

    EXPECTED_ABORT = (
        (:CustomEvent, :EnzymeFwd),
    )

    is_pair(set, feat, name) = ((feat, name) in set)

    only_pairs = String[s for s in split(get(ENV, "ARK_AD_PAIRS", ""), ',') if !isempty(strip(s))]
    function wanted(feat::Symbol, name::Symbol)
        isempty(only_pairs) && return true
        fname, bname = String(feat), String(name)
        return any(only_pairs) do p
            occursin('|', p) ? (p == "$fname|$bname") : (p == fname || p == bname)
        end
    end

    function abort_child_ok(feat::Symbol, name::Symbol)
        timeout_s = parse(Int, get(ENV, "ARK_AD_ABORT_TIMEOUT", "1800"))
        code = "include($(repr(joinpath(@__DIR__, "ad_models.jl")))); ark_ad_report_pair(:$feat, :$name)"
        julia = `$(joinpath(Sys.BINDIR, Base.julia_exename())) --project=$(Base.active_project()) -e $code`
        out = read(pipeline(ignorestatus(`timeout $timeout_s $julia`), stderr=devnull), String)
        return occursin(r"ARK_AD_RESULT \S+ ok\s*$"m, out)
    end

    for (name, backend) in pairs(BACKENDS)
        @testset "$name" begin
            for (feat, f) in pairs(FEATURE_MODELS)
                wanted(feat, name) || continue
                if is_pair(EXPECTED_ABORT, feat, name)
                    @test_broken abort_child_ok(feat, name)
                elseif is_pair(EXPECTED_WRONG, feat, name)
                    g = Float64.(DifferentiationInterface.gradient(f, backend, point))
                    @test all(isfinite, g)
                    @test_broken begin
                        ra, rb = ratios(f, backend)
                        (0.99 < ra < 1.01) && (0.99 < rb < 1.01)
                    end
                elseif is_pair(EXPECTED_CRASH, feat, name)
                    @test_broken begin
                        ra, rb = ratios(f, backend)
                        (0.99 < ra < 1.01) && (0.99 < rb < 1.01)
                    end
                else
                    ra, rb = ratios(f, backend)
                    @test 0.99 < ra < 1.01
                    @test 0.99 < rb < 1.01
                end
            end
        end
    end
end
