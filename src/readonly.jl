
# (`Const` itself is exported from Ark.jl, next to Query and Filter)
export is_readonly_component

"""
    Const(T)

Marks component `T` as read-only in a [`Query`](@ref) or [`Filter`](@ref): the
column is returned as a read-only view (writes through the view API error),
while matching still uses `T` itself.

`Const` admits a component only when its type graph attests to immutability: `T` must be
a concrete `DataType` through whose fields no unattested mutable state is reachable —
raw-pointer, mutable, abstract and uninspectable types are rejected, `String` and `Symbol`
are exempted by Ark (their Julia representation is mutable, `ismutabletype(String) === true`
on Julia >= 1.10, but nothing reachable from a value is writable), and other types only by
*attestation*; [`is_readonly_component`](@ref) states the exact rule. Attestation is an entry
in the unexported `Ark._READONLY_ATTESTED` set, added at load time by the owning package's Ark
extension: `ArkReverseDiffInterop` / `ArkGTPSAInterop` attest the AD scalars
`ReverseDiff.TrackedReal` / `GTPSA.TPS`, whose mutation is private tape bookkeeping. Attesting
a type the user can mutate is unsound, and attestation makes admissibility
environment-dependent: it holds only once the attesting package (hence its extension) loaded.

The check runs in `Const(T)` and again when a `Query`/`Filter` is built, so the
curly form `Const{T}` (used internally, e.g. when displaying filters) cannot
smuggle an inadmissible component into a read-only column.

`Const` is an aliasing/AD hint and a guardrail against accidental writes, not
memory safety: a determined user can still reach the live storage through
`getfield` on the view (or through any other copy of the column), which the
language offers no way to prevent. Use [`is_readonly_component`](@ref) to ask
whether a type is admitted (the rejection error text is intentionally generic).

```julia
for (_, positions, velocities) in Query(world, (Const(Position), Velocity))
    pos = positions[1]            # allowed
    velocities[1] = velocities[1] # allowed
    positions[1] = pos            # errors
end
```
"""
struct Const{T}
    function Const(::Type{T}) where {T}
        _check_readonly_component(T)
        return Const{T}
    end
end

"""
    is_readonly_component(T::Type)::Bool

Whether [`Const`](@ref) admits `T` (see its docstring for the semantics). The rule
walks the field graph of `T`, up to `_READONLY_MAX_DEPTH` levels, and checks every
type it finds: raw-pointer types (`Ptr`, `Cstring`) are denied, `String`, `Symbol`
and types attested by the package that owns them are accepted, mutable types are
denied, primitives must be value-carrying (`Number` incl. `Bool`, `Char`, `Enum`:
an `@enum` type is `<: Enum` but not `<: Integer`), and every other type is opened
and its field types queued (`Union` members are checked at the same depth, a type
already walked is a cycle and passes). Everything that is not reached -- deeper
than the bound, non-concrete, abstract, `UnionAll`, `TypeVar`, or a type whose
fields cannot be listed -- is denied.
"""
function is_readonly_component(@nospecialize(T::Type))::Bool
    T isa DataType && isconcretetype(T) || return false
    # Snapshot the exemptions under the lock, then walk without holding it: the set is what is
    # shared with a package being loaded on another thread, and the walk asks the type system
    # for field types, which is not something to do while holding a lock an extension's
    # `__init__` also takes. The snapshot also keeps one check internally consistent.
    attested = lock(_READONLY_ATTESTED_LOCK) do
        copy(_READONLY_ATTESTED)
    end
    return _is_readonly(T, attested)
end

# `Const(T)` is user-facing; `Const{T}` is built internally after validation.
# Validate both the component type and every read-only column of a query/filter.
function _check_readonly_component(@nospecialize(T::Type))
    is_readonly_component(T) ||
        throw(ArgumentError("cannot mark $T as Const: not a valid read-only component type"))
    return T
end

# Attestation slice, separable: delete it (plus the two interop extensions and their
# Project.toml wiring) and the rule is simply value primitives ∪ {String, Symbol} ∪
# field graph, with `Const` unavailable on ReverseDiff/GTPSA components.
# Entries are matched with `<:` because they are *families*: `TrackedReal` is a nested
# `UnionAll` and `TPS{N,T}` takes an order `N` the user picks at run time, so an
# extension cannot list the instantiations it means to exempt. An attestation therefore
# claims only that a type's own fields are inert -- an abstract or container type would
# claim that of everything below it, so extensions must attest leaf types. Pointers stay
# denied whatever is attested (the pointer test runs first), and nothing can be revoked.
# Written at package-load time (Julia serializes loading under `Base.require_lock`; this
# lock additionally orders a late load against a concurrent reader).
const _READONLY_ATTESTED = Set{Type}()
const _READONLY_ATTESTED_LOCK = ReentrantLock()

# `String`/`Symbol` are represented mutably yet expose nothing writable through a value,
# and reflection cannot derive that; every other exemption comes from the set above.
function _is_exempt(@nospecialize(S::Type), attested)::Bool
    S === String && return true
    S === Symbol && return true
    for A in attested
        S <: A && return true
    end
    return false
end

# How many field levels the walk opens below the component type: one is enough for
# `EPos{TrackedReal}`, two for a `Tuple{String,Int}` field, and four leaves room for the
# composites in between. A bound is needed because a parametric family can mint a new type at
# every level (`struct F{T} v::F{Vector{T}} end`), so its graph has no finite depth to walk:
# what the bound does not reach is denied, which is the safe direction, and the walk's work
# per check stays bounded. (Asking Julia to instantiate such deeper types is expensive and can
# exhaust its C stack on its own; the bound also limits how much of that the walk requests.)
const _READONLY_MAX_DEPTH = 4

function _is_readonly(@nospecialize(T::Type), attested)::Bool
    # Iterative, level by level (a `Union` does not count as a level: its members are
    # checked at the depth of the union), so the walk never grows the Julia stack.
    seen = Type[]                      # types already accepted for expansion
    level = Type[T]                    # types to check at the current depth
    depth = 0
    while !isempty(level)
        next = Type[]                  # field types of this level: one depth down
        i = 0
        while i < length(level)        # `level` grows as unions are split
            i += 1
            S = level[i]
            if S isa Union
                push!(level, S.a, S.b)
                continue
            end
            (S isa DataType && isconcretetype(S)) || return false
            # Raw pointers alias writable memory that no field graph can show. `Ptr` is a
            # `UnionAll`, so the family test is `<:`; `Cstring` is pointer-shaped but is
            # not `<: Ptr`, hence the identity test. First test: no exemption admits one.
            (S <: Ptr || S === Cstring) && return false
            _is_exempt(S, attested) && continue
            ismutabletype(S) && return false
            # Primitives are opaque bits: accept only value-carrying ones (`Bool`/numbers
            # via `Number`, `Char`, enums). Bitstype *composites* are not accepted here
            # (`struct P p::Ptr{Float64} end` is bitstype): only the field walk, or an
            # attestation, can admit them.
            if isprimitivetype(S)
                S <: Union{Number, Char, Enum} || return false
                continue
            end
            # A type reached again is a cycle (`struct N n::Union{N,Nothing} end`): it was
            # accepted on its own merits the first time, so it adds no mutable state here.
            S in seen && continue
            depth >= _READONLY_MAX_DEPTH && return false
            fts = try
                fieldtypes(S)
            catch
                return false
            end
            push!(seen, S)
            for ft in fts
                push!(next, ft)
            end
        end
        level = next
        depth += 1
    end
    return true
end

function Base.show(io::IO, ::Type{<:Const{T}}) where T
    return print(io, "Const($T)")
end

function _unwrap_const_type(::Type{Const{T}}) where {T}
    return T
end

function _unwrap_const_type(::Type{T}) where {T}
    return T
end

function _is_const_type(::Type{Const{T}}) where {T}
    return true
end

function _is_const_type(::Type{T}) where {T}
    return false
end

function _format_type(::Type{<:Const{T}}) where T
    return "Const($(_format_type(T)))"
end

struct ReadOnly{T,V<:AbstractVector{T}} <: AbstractVector{T}
    a::V
end

_readonly_type(::Type{V}) where {T,V<:AbstractVector{T}} = ReadOnly{T,V}

Base.IndexStyle(::Type{<:ReadOnly{T,V}}) where {T,V} = IndexStyle(V)

Base.size(C::ReadOnly) = size(getfield(C, :a))

Base.axes(C::ReadOnly) = axes(getfield(C, :a))

Base.@propagate_inbounds Base.getindex(A::ReadOnly, i::Integer) = getfield(A, :a)[i]

function Base.getproperty(A::ReadOnly, name::Symbol)
    return ReadOnly(getproperty(getfield(A, :a), name))
end
