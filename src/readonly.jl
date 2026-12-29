
"""
    Const(T)

Marks component `T` as read-only in a [`Query`](@ref) or [`Filter`](@ref).

Queries and filters still match entities by the underlying component type `T`,
but the returned component column is a read-only view.

`Const` is an aliasing hint and a guardrail against accidental writes, not
memory safety: a determined user can still reach the live storage through
internals.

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

@generated function _check_readonly_component(::Type{T}) where {T}
    # Exception hooks can only skip checks, so a structurally valid type stays valid.
    if _is_readonly_impl(T, Val(false))
        return :($T)
    end
    message = "cannot mark $T as Const: not a valid read-only component type"
    return quote
        if !_is_readonly($T)
            throw(ArgumentError($message))
        end
        return $T
    end
end

function _is_exception_readonly(::Type)
    return false
end

const _READONLY_MAX_DEPTH = 4

function _is_readonly(@nospecialize(T::Type))::Bool
    return _is_readonly_impl(T, Val(true))
end

# The generated check disables hooks for its fast path; runtime checks keep them enabled.
function _is_readonly_impl(@nospecialize(T::Type), ::Val{EXCEPTIONS}) where {EXCEPTIONS}
    (T isa DataType && isconcretetype(T)) || return false
    seen = Type[]
    level = Type[T]
    depth = 0
    while !isempty(level)
        next = Type[]
        i = 0
        while i < length(level)
            i += 1
            S = level[i]
            if S isa Union
                push!(level, S.a, S.b)
                continue
            end
            (S isa DataType && isconcretetype(S)) || return false
            (S <: Ptr || S === Cstring) && return false
            if S === String || S === Symbol || (EXCEPTIONS && _is_exception_readonly(S))
                continue
            end
            ismutabletype(S) && return false
            if isprimitivetype(S)
                S <: Union{Number,Char,Enum} || return false
                continue
            end
            S in seen && continue
            depth >= _READONLY_MAX_DEPTH && return false
            push!(seen, S)
            for ft in fieldtypes(S)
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
