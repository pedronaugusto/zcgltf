//! Comptime cross-check: the hand-written externs in `src/c/` against the
//! installed `cgltf.h` + `cgltf_write.h`, translated by the build for the test
//! module alone as `cgltf_h` (the shipped module stays translate-c-free),
//! compared per declaration via reflection; an unclassified declaration
//! errors at compile time.
//!
//! Naming conventions are load-bearing: extern functions carry the C name
//! itself, type `BufferView` pairs with `cgltf_buffer_view` (snake case),
//! an enum's `upstream_prefix` decl plus its field name reconstructs each
//! enumerator, and the scalar typedefs pair through `scalar_typedefs`
//! below (`Bool32` is `cgltf_bool`), each row itself verified. The reverse
//! sweep is the completeness gate: every header function must be bound.
//! Pointees compare by size and alignment only; function pointers and the
//! union compare deep.

const std = @import("std");
const c = @import("../c.zig");

const h = @import("cgltf_h");

/// What a comparison found: null where the two sides agree, else what
/// drifted, naming both sides. Every comparison returns one, so the drift
/// tests below can hold each to the message it gives; the sweep test makes
/// a drift a compile error.
const Drift = ?[]const u8;

fn num(comptime value: anytype) []const u8 {
    return std.fmt.comptimePrint("{d}", .{value});
}

//=============================================================================
// Name conventions, computed rather than tabulated
//=============================================================================

/// `BufferView` -> `buffer_view`, `Ior` -> `ior`.
fn snake(comptime name: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (name, 0..) |ch, i| {
            if (std.ascii.isUpper(ch)) {
                if (i != 0) out = out ++ "_";
                out = out ++ [_]u8{std.ascii.toLower(ch)};
            } else {
                out = out ++ [_]u8{ch};
            }
        }
        return out;
    }
}

fn typeCName(comptime name: []const u8) []const u8 {
    return "cgltf_" ++ snake(name);
}

/// The scalar typedef aliases, whose Zig names cannot be derived from the C
/// names mechanically (`Bool32` guards against `bool`-sized mistakes,
/// `SSize` would snake to `s_size`). Each row is verified against the real
/// typedef, and a scalar alias missing here is a drift.
const scalar_typedefs = .{
    .{ "Size", "cgltf_size" },
    .{ "SSize", "cgltf_ssize" },
    .{ "Float", "cgltf_float" },
    .{ "Int", "cgltf_int" },
    .{ "Uint", "cgltf_uint" },
    .{ "Bool32", "cgltf_bool" },
};

fn scalarCName(comptime name: []const u8) ?[]const u8 {
    inline for (scalar_typedefs) |row| {
        if (comptime std.mem.eql(u8, row[0], name)) return row[1];
    }
    return null;
}

//=============================================================================
// Comparison primitives
//=============================================================================

/// A drift when `Header` does not declare `name`, which `because` expects.
fn missing(comptime Header: type, comptime name: []const u8, comptime because: []const u8) Drift {
    if (@hasDecl(Header, name)) return null;
    return "`" ++ because ++ "` expects `" ++ name ++ "` from the C headers, which do not declare it";
}

fn sameSizeAndAlign(comptime what: []const u8, comptime Ours: type, comptime Theirs: type) Drift {
    if (@sizeOf(Ours) != @sizeOf(Theirs)) {
        return what ++ " is " ++ num(@sizeOf(Ours)) ++ " bytes on the Zig side but " ++
            num(@sizeOf(Theirs)) ++ " in the C header";
    }
    if (@alignOf(Ours) != @alignOf(Theirs)) {
        return what ++ " has alignment " ++ num(@alignOf(Ours)) ++ " on the Zig side but " ++
            num(@alignOf(Theirs)) ++ " in the C header";
    }
    return null;
}

/// The scalar a type really is at the boundary, with the Zig-side wrapper
/// removed. translate-c renders every C enum as a plain integer; this side
/// keeps enums as `enum(...)`, so each is resolved to its backing integer
/// first: an `enum(u32)` against a C `int` enum is a real signedness
/// disagreement, and this is what surfaces it.
fn ScalarIdentity(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .@"enum" => |e| e.tag_type,
        .@"struct" => |st| st.backing_integer orelse T,
        else => T,
    };
}

/// A `*const fn`/`?*const fn` unwrapped to the fn type, or null when the
/// type is not a function pointer. translate-c makes every C function
/// pointer optional; both sides unwrap the same way.
fn fnPointee(comptime T: type) ?type {
    const Base = switch (@typeInfo(T)) {
        .optional => |o| o.child,
        else => T,
    };
    if (@typeInfo(Base) == .pointer and @typeInfo(@typeInfo(Base).pointer.child) == .@"fn") {
        return @typeInfo(Base).pointer.child;
    }
    return null;
}

/// Size and alignment, plus the scalar identity they do not carry: a
/// `size_t` declared `isize` or a `float` declared `u32` passes both and
/// silently reinterprets every value. Function pointers on both sides
/// compare signature-deep (upstream names no callback typedefs, so this is
/// where a callback's shape is held to the header); a union recurses per
/// member.
fn sameScalar(comptime what: []const u8, comptime Ours: type, comptime Theirs: type) Drift {
    if (sameSizeAndAlign(what, Ours, Theirs)) |d| return d;
    if (fnPointee(Ours)) |OursFn| {
        const TheirsFn = fnPointee(Theirs) orelse
            return what ++ " is a function pointer on the Zig side but not in the C header";
        return checkFnType(what ++ " (callback)", OursFn, TheirsFn);
    }
    if (fnPointee(Theirs) != null) return what ++ " is a function pointer in the C header but not on the Zig side";
    if (@typeInfo(Ours) == .@"union" or @typeInfo(Theirs) == .@"union") {
        if (@typeInfo(Ours) != .@"union" or @typeInfo(Theirs) != .@"union") {
            return what ++ " is a union on one side of the boundary only";
        }
        return checkUnionLayout(what, Ours, Theirs);
    }
    const oi = @typeInfo(ScalarIdentity(Ours));
    const ti = @typeInfo(ScalarIdentity(Theirs));
    // Signedness, EXCEPT across an enum: C leaves an enum's underlying type
    // to the implementation (clang and gcc pick unsigned when no enumerator
    // is negative, MSVC uses `int`). Skipping it is sound only while every
    // enumerator is non-negative, which `checkEnumValues` holds.
    const across_enum = ScalarIdentity(Ours) != Ours or ScalarIdentity(Theirs) != Theirs;
    if (!across_enum and oi == .int and ti == .int and oi.int.signedness != ti.int.signedness) {
        return what ++ " is " ++ @tagName(oi.int.signedness) ++ " on the Zig side but " ++
            @tagName(ti.int.signedness) ++ " in the C header";
    }
    if ((oi == .int) != (ti == .int) or (oi == .float) != (ti == .float)) {
        return what ++ " is a " ++ @tagName(oi) ++ " on the Zig side but a " ++
            @tagName(ti) ++ " in the C header";
    }
    return null;
}

/// Compares two function types by what translate-c preserves: how many
/// parameters there are, how each is passed, and whether it is variadic.
fn checkFnType(comptime what: []const u8, comptime Ours: type, comptime Theirs: type) Drift {
    const ours = @typeInfo(Ours).@"fn";
    const theirs = @typeInfo(Theirs).@"fn";
    if (ours.param_types.len != theirs.param_types.len) {
        return what ++ " takes " ++ num(ours.param_types.len) ++ " parameters on the Zig side but " ++
            num(theirs.param_types.len) ++ " in the C header";
    }
    if (ours.attrs.varargs != theirs.attrs.varargs) return what ++ " is variadic on one side of the boundary only";
    inline for (ours.param_types, theirs.param_types, 0..) |op, tp, i| {
        const OP = op orelse return what ++ " has an untyped parameter on the Zig side";
        const TP = tp orelse return what ++ " has an untyped parameter in the C header";
        if (sameScalar(what ++ " parameter " ++ num(i), OP, TP)) |d| return d;
    }
    const OR = ours.return_type orelse return what ++ " has no return type on the Zig side";
    const TR = theirs.return_type orelse return what ++ " has no return type in the C header";
    return sameScalar(what ++ " return value", OR, TR);
}

//=============================================================================
// Hazard shapes
//
// Two caller shapes zmeshopt's docs/design.md records as miscompiled: a
// float argument after more than 6 integer-class parameters, and a small
// all-float struct returned by value. cgltf's surface has neither, so this
// package needs no forwarding shim; both counts are pinned at 0 below so a
// new pin that introduces one reopens that decision explicitly.
//=============================================================================

const max_int_class_params_before_float = 6;

/// True when `Fn` passes a float after more than 6 integer-class parameters.
fn hasLateFloat(comptime Fn: type) bool {
    comptime {
        var int_class: usize = 0;
        for (@typeInfo(Fn).@"fn".param_types) |param| {
            const P = param orelse continue;
            switch (@typeInfo(ScalarIdentity(P))) {
                .float, .vector => if (int_class > max_int_class_params_before_float) return true,
                else => int_class += 1,
            }
        }
        return false;
    }
}

/// True when `Fn` returns a struct or union by value.
fn hasAggregateReturn(comptime Fn: type) bool {
    const R = @typeInfo(Fn).@"fn".return_type orelse return false;
    return switch (@typeInfo(ScalarIdentity(R))) {
        .@"struct", .@"union" => true,
        else => false,
    };
}

//=============================================================================
// Struct, union and enum comparisons
//=============================================================================

/// Struct layout, compared field by NAME rather than by position: two
/// same-sized adjacent fields swapping places leave the sequence of offsets
/// identical, so a positional comparison passes a swap that silently
/// reinterprets both; pairing each name with its own offset catches it.
fn checkStructLayout(comptime what: []const u8, comptime Ours: type, comptime Theirs: type) Drift {
    if (sameSizeAndAlign(what, Ours, Theirs)) |d| return d;
    const ours = @typeInfo(Ours).@"struct";
    const theirs = switch (@typeInfo(Theirs)) {
        .@"struct" => |s| s,
        else => return what ++ " is a struct in src/c/ but not in the C header",
    };
    if (ours.field_names.len != theirs.field_names.len) {
        return what ++ " has " ++ num(ours.field_names.len) ++ " fields in src/c/ but " ++
            num(theirs.field_names.len) ++ " in the C header";
    }
    inline for (ours.field_names, ours.field_types) |name, Field| {
        if (!@hasField(Theirs, name)) return what ++ " has field `" ++ name ++ "` in src/c/, which the C header does not";
        if (@offsetOf(Ours, name) != @offsetOf(Theirs, name)) {
            return what ++ "." ++ name ++ " is at byte " ++ num(@offsetOf(Ours, name)) ++ " in src/c/ but " ++
                num(@offsetOf(Theirs, name)) ++ " in the C header";
        }
        if (sameScalar(what ++ "." ++ name, Field, @FieldType(Theirs, name))) |d| return d;
    }
    return null;
}

/// Union layout, member by name. Upstream's one union is anonymous, so the
/// check reaches it through the struct field embedding it; every member
/// starts at byte 0, leaving names, member types and the size to hold.
fn checkUnionLayout(comptime what: []const u8, comptime Ours: type, comptime Theirs: type) Drift {
    const ours = @typeInfo(Ours).@"union";
    const theirs = @typeInfo(Theirs).@"union";
    if (ours.layout != .@"extern") return what ++ " is a union without extern layout, so it has no defined ABI";
    if (ours.field_names.len != theirs.field_names.len) {
        return what ++ " has " ++ num(ours.field_names.len) ++ " members in src/c/ but " ++
            num(theirs.field_names.len) ++ " in the C header";
    }
    inline for (ours.field_names, ours.field_types) |name, Field| {
        if (!@hasField(Theirs, name)) return what ++ " has member `" ++ name ++ "` in src/c/, which the C header does not";
        if (sameScalar(what ++ "." ++ name, Field, @FieldType(Theirs, name))) |d| return d;
    }
    return null;
}

/// Enumerator values, paired by `prefix` ++ the field name: cgltf's
/// enumerators are snake case, so the field name IS the suffix. translate-c
/// flattens a C enum to an integer alias and loses which enumerators belong
/// to it; the prefix convention is what puts them back together.
fn checkEnumValues(comptime Header: type, comptime what: []const u8, comptime Ours: type, comptime prefix: []const u8) Drift {
    const info = @typeInfo(Ours).@"enum";
    inline for (info.field_names, info.field_values) |name, value| {
        const cname = prefix ++ name;
        if (missing(Header, cname, what ++ "." ++ name)) |d| return d;
        // The precondition that lets sameScalar skip signedness across an
        // enum: the underlying type is unobservable only while every
        // enumerator is non-negative.
        if (value < 0) {
            return what ++ "." ++ name ++ " is negative, which makes the enum's underlying type " ++
                "observable; C leaves that to the implementation and MSVC and clang choose differently";
        }
        if (@as(i128, @field(Header, cname)) != @as(i128, value)) {
            return what ++ "." ++ name ++ " is " ++ num(value) ++ " in src/c/ but " ++ cname ++ " is " ++
                num(@field(Header, cname)) ++ " in the C header";
        }
    }
    return null;
}

//=============================================================================
// The sweep
//=============================================================================

const Counts = struct {
    types: usize = 0,
    functions: usize = 0,
    fields: usize = 0,
    enumerators: usize = 0,
    late_float_fns: usize = 0,
    aggregate_return_fns: usize = 0,
};

const Swept = struct { counts: Counts = .{}, drift: Drift = null };

/// Every public declaration in `modules`, classified and compared against
/// `Header`. A declaration this does not know how to check is a drift: a
/// hole in the guard stops the build rather than counting as a pass.
fn sweepOurs(comptime modules: anytype, comptime Header: type) Swept {
    comptime {
        var n: Counts = .{};
        for (modules, 0..) |m, mi| for (@typeInfo(m).@"struct".decl_names) |name| {
            // A name an EARLIER module already declared is a re-export,
            // checked once where it is declared, and must stay the same one.
            var earlier = false;
            for (modules, 0..) |other, oi| {
                if (oi >= mi or !@hasDecl(other, name)) continue;
                if (@TypeOf(@field(other, name)) == type and @TypeOf(@field(m, name)) == type and
                    @field(other, name) != @field(m, name))
                {
                    return .{ .drift = "`" ++ name ++ "` is declared in two of src/c.zig's modules and they are not the same declaration" };
                }
                earlier = true;
            }
            if (earlier) continue;
            const Decl = @TypeOf(@field(m, name));
            if (Decl == type) {
                if (sweepType(Header, name, @field(m, name), &n)) |d| return .{ .drift = d };
            } else if (@typeInfo(Decl) == .@"fn") {
                if (sweepFn(Header, name, Decl, &n)) |d| return .{ .drift = d };
            } else {
                return .{ .drift = "src/c/ declares `" ++ name ++ "` as a " ++ @tagName(@typeInfo(Decl)) ++
                    ", which this check does not know how to compare; add a case rather than leaving it unchecked" };
            }
        };
        return .{ .counts = n };
    }
}

/// One type declaration of src/c/, against its header counterpart.
fn sweepType(comptime Header: type, comptime name: []const u8, comptime Ours: type, comptime n: *Counts) Drift {
    const what = "type " ++ name;
    n.types += 1;
    switch (@typeInfo(Ours)) {
        .@"struct" => |s| switch (s.layout) {
            .@"extern" => {
                if (missing(Header, typeCName(name), what)) |d| return d;
                n.fields += s.field_names.len;
                return checkStructLayout(what, Ours, @field(Header, typeCName(name)));
            },
            .@"packed" => return what ++ " is a packed struct; cgltf has no bit masks, so nothing here " ++
                "knows how to pair one; add a mask check before introducing it",
            .auto => return what ++ " has automatic layout, so it has no defined ABI; declare it extern",
        },
        // Anonymous upstream: no header name to pair with. The union is held
        // to the header at every struct field embedding it, and its members
        // are types with entries of their own.
        .@"union" => |u| {
            if (u.layout != .@"extern") return what ++ " is a union without extern layout, so it has no defined ABI";
            n.fields += u.field_names.len;
            return null;
        },
        .@"enum" => |e| {
            if (missing(Header, typeCName(name), what)) |d| return d;
            if (!@hasDecl(Ours, "upstream_prefix")) {
                return what ++ " has no `upstream_prefix` decl, so its enumerators cannot be paired with the header's constants";
            }
            n.enumerators += e.field_names.len;
            if (sameSizeAndAlign(what, Ours, @field(Header, typeCName(name)))) |d| return d;
            return checkEnumValues(Header, what, Ours, Ours.upstream_prefix);
        },
        // A scalar typedef alias; the C name comes from the verified table
        // because it cannot be derived.
        .int, .float => {
            const cname = scalarCName(name) orelse
                return what ++ " is a scalar alias missing from scalar_typedefs, so it cannot be paired with its C typedef";
            if (missing(Header, cname, what)) |d| return d;
            return sameScalar(what, Ours, @field(Header, cname));
        },
        // A callback alias of the binding's own. Upstream declares its
        // function-pointer fields inline and names no typedef; the signature
        // is checked, deep, at every field that carries it.
        .pointer => return if (fnPointee(Ours) == null) what ++ " is a non-function pointer alias, which this check does not know how to compare" else null,
        else => return what ++ " is a " ++ @tagName(@typeInfo(Ours)) ++ ", which this check does not know how to compare against the header",
    }
}

/// One function declaration of src/c/. A Zig helper is allowed, but not on
/// a boundary name: the reverse sweep only checks that a name exists, so a
/// helper on an exported symbol's name would satisfy it while the extern it
/// displaced vanishes.
fn sweepFn(comptime Header: type, comptime name: []const u8, comptime Decl: type, comptime n: *Counts) Drift {
    if (@typeInfo(Decl).@"fn".attrs.@"callconv" == .auto) {
        if (!std.mem.startsWith(u8, name, "cgltf_")) return null;
        return "src/c/ declares `" ++ name ++ "` as a Zig function, not an extern; the `cgltf_` prefix " ++
            "is reserved for the C boundary here, so rename the helper";
    }
    const what = "function " ++ name;
    if (missing(Header, name, what)) |d| return d;
    if (hasLateFloat(Decl)) n.late_float_fns += 1;
    if (hasAggregateReturn(Decl)) n.aggregate_return_fns += 1;
    n.functions += 1;
    return checkFnType(what, Decl, @TypeOf(@field(Header, name)));
}

const Bound = struct { functions: usize = 0, drift: Drift = null };

/// The other direction, the completeness gate: a function `Header` declares
/// that `modules` never bound is invisible to the sweep above, which walks
/// only what src/c/ has.
fn sweepTheirs(comptime modules: anytype, comptime Header: type) Bound {
    comptime {
        var found: usize = 0;
        for (@typeInfo(Header).@"struct".decl_names) |name| {
            // Filter by name BEFORE touching the value: translate-c emits
            // `@compileError` declarations for system macros it cannot render.
            if (!std.mem.startsWith(u8, name, "cgltf_") and !std.mem.startsWith(u8, name, "zcgltf_")) continue;
            if (@typeInfo(@TypeOf(@field(Header, name))) != .@"fn") continue;
            found += 1;
            var home: ?type = null;
            for (modules) |m| {
                if (@hasDecl(m, name)) home = m;
            }
            const m = home orelse return .{ .drift = "the C headers declare `" ++ name ++ "` but no module in " ++
                "src/c.zig binds it; the binding is complete by contract, so declare it in the module its header region names" };
            // The name must resolve to something that links: the forward
            // sweep refuses helpers on boundary names first, and this is the
            // backstop, which depends only on the header.
            const Ours = @TypeOf(@field(m, name));
            if (@typeInfo(Ours) != .@"fn") {
                return .{ .drift = "the C headers declare `" ++ name ++ "` but src/c/ declares that name as a " ++
                    @tagName(@typeInfo(Ours)) ++ " rather than a function" };
            }
            if (@typeInfo(Ours).@"fn".attrs.@"callconv" == .auto) {
                return .{ .drift = "the C headers declare `" ++ name ++ "` but src/c/ declares that name as a " ++
                    "Zig function rather than an extern, so nothing binds the symbol" };
            }
        }
        return .{ .functions = found };
    }
}

//=============================================================================
// The tests
//
// The first holds the real binding to the real headers; reaching its body
// means no comparison drifted, so what is left to assert is that the sweeps
// ran: one matching nothing would read the same as one matching everything.
// The rest give the guard one deliberate drift each, of a kind a review
// would miss, and require it to name it.
//=============================================================================

test "ABI: src/c/ agrees with cgltf's headers, and binds all of them" {
    @setEvalBranchQuota(8_000_000);
    const modules = c.modules ++ .{@import("../c/impl.zig")};
    const ours = comptime sweepOurs(modules, h);
    const theirs = comptime sweepTheirs(modules, h);
    if (ours.drift) |d| @compileError("zcgltf ABI drift: " ++ d);
    if (theirs.drift) |d| @compileError("zcgltf ABI drift: " ++ d);

    // The counted surface of cgltf v1.15. Floors, not equalities, for all but
    // functions: the reverse sweep fails on an unbound function, so
    // `functions == theirs` pins completeness exactly.
    try std.testing.expect(ours.counts.types >= 70);
    try std.testing.expect(ours.counts.functions >= 40);
    try std.testing.expect(ours.counts.fields >= 340);
    try std.testing.expect(ours.counts.enumerators >= 90);
    try std.testing.expectEqual(ours.counts.functions, theirs.functions);
    // The two hazard shapes. cgltf has neither, so the package ships no
    // forwarding shim; a new pin that adds one fails here.
    try std.testing.expectEqual(@as(usize, 0), ours.counts.late_float_fns);
    try std.testing.expectEqual(@as(usize, 0), ours.counts.aggregate_return_fns);
}

fn expectDrift(comptime drift: Drift, comptime says: []const u8) !void {
    const found = drift orelse return error.DriftNotCaught;
    if (std.mem.find(u8, found, says) == null) {
        std.log.err("expected a drift saying \"{s}\", got: {s}", .{ says, found });
        return error.WrongDrift;
    }
}

/// The position of the field called `name`.
fn fieldIndex(comptime names: []const [:0]const u8, comptime name: []const u8) usize {
    for (names, 0..) |field, k| {
        if (std.mem.eql(u8, field, name)) return k;
    }
    @compileError("no field " ++ name);
}

/// `T` with fields `a` and `b` exchanged in declaration order.
fn Swapped(comptime T: type, comptime a: []const u8, comptime b: []const u8) type {
    const s = @typeInfo(T).@"struct";
    var names = s.field_names[0..s.field_names.len].*;
    var types = s.field_types[0..s.field_types.len].*;
    const i = fieldIndex(&names, a);
    const j = fieldIndex(&names, b);
    std.mem.swap([:0]const u8, &names[i], &names[j]);
    std.mem.swap(type, &types[i], &types[j]);
    return @Struct(s.layout, null, &names, &types, s.field_attrs);
}

/// `T` with field `name` of type `F`, a struct or a union.
fn Retyped(comptime T: type, comptime name: []const u8, comptime F: type) type {
    switch (@typeInfo(T)) {
        inline .@"struct", .@"union" => |s, tag| {
            var types = s.field_types[0..s.field_types.len].*;
            for (s.field_names, 0..) |field, k| {
                if (std.mem.eql(u8, field, name)) types[k] = F;
            }
            const attrs = s.field_attrs[0..s.field_attrs.len];
            return if (tag == .@"struct") @Struct(s.layout, null, s.field_names, &types, attrs) else @Union(s.layout, null, s.field_names, &types, attrs);
        },
        else => @compileError("Retyped takes a struct or a union"),
    }
}

/// Enum `E` over tag type `Tag`, with enumerator `name` (if given) set to `value`.
fn Reenumerated(comptime E: type, comptime Tag: type, comptime name: ?[]const u8, comptime value: comptime_int) type {
    const e = @typeInfo(E).@"enum";
    var values: [e.field_values.len]Tag = undefined;
    for (e.field_values, &values) |v, *slot| slot.* = v;
    if (name) |n| values[fieldIndex(e.field_names, n)] = value;
    return @Enum(Tag, e.mode, e.field_names, &values);
}

/// `T` with a field `name` of type `F` added first.
fn Prepended(comptime T: type, comptime name: [:0]const u8, comptime F: type) type {
    const s = @typeInfo(T).@"struct";
    const names = [_][:0]const u8{name} ++ s.field_names[0..s.field_names.len].*;
    const types = [_]type{F} ++ s.field_types[0..s.field_types.len].*;
    const attrs = [_]@TypeOf(s.field_attrs[0]){.{}} ++ s.field_attrs[0..s.field_attrs.len].*;
    return @Struct(s.layout, null, &names, &types, &attrs);
}

test "two same-sized fields swapped are caught by their offsets" {
    @setEvalBranchQuota(100_000);
    // offset and size are both cgltf_size, so the offset sequence is unchanged.
    const Ours = Swapped(c.types.MeshoptCompression, "offset", "size");
    try expectDrift(comptime checkStructLayout("type MeshoptCompression", Ours, h.cgltf_meshopt_compression), "is at byte");
}

test "a callback's parameter narrowed is caught through the function pointer" {
    @setEvalBranchQuota(100_000);
    const Narrowed = Retyped(c.types.MemoryOptions, "alloc_func", ?*const fn (?*anyopaque, u32) callconv(.c) ?*anyopaque);
    try expectDrift(comptime checkStructLayout("type MemoryOptions", Narrowed, h.cgltf_memory_options), "alloc_func (callback) parameter 1 is 4 bytes");
}

test "a parameter dropped, or its signedness flipped, is caught" {
    const t = c.types;
    const Dropped = fn (*const t.Accessor, t.Size, [*]t.Float) callconv(.c) t.Bool32;
    try expectDrift(comptime checkFnType("function cgltf_accessor_read_float", Dropped, @TypeOf(h.cgltf_accessor_read_float)), "takes 3 parameters");
    const Flipped = fn (*const t.Primitive, t.AttributeType, t.Uint) callconv(.c) ?*const t.Accessor;
    try expectDrift(comptime checkFnType("function cgltf_find_accessor", Flipped, @TypeOf(h.cgltf_find_accessor)), "parameter 2 is unsigned");
}

test "an enumerator renumbered, a tag narrowed and a prefix misspelled are caught" {
    @setEvalBranchQuota(100_000);
    const filter = @typeInfo(c.types.FilterType).@"enum";
    const Renumbered = Reenumerated(c.types.FilterType, filter.tag_type, "nearest", 9727);
    try expectDrift(comptime checkEnumValues(h, "type FilterType", Renumbered, c.types.FilterType.upstream_prefix), "nearest is 9727");
    const Narrowed = Reenumerated(c.types.Result, u8, null, 0);
    try expectDrift(comptime sameSizeAndAlign("type Result", Narrowed, h.cgltf_result), "is 1 bytes");
    try expectDrift(comptime checkEnumValues(h, "type Result", c.types.Result, "cgltf_results_"), "expects `cgltf_results_success`");
}

test "the union's members exchanged, which keeps its size, are caught by name" {
    @setEvalBranchQuota(100_000);
    const t = c.types;
    const Exchanged = Retyped(Retyped(t.CameraData, "perspective", t.CameraOrthographic), "orthographic", t.CameraPerspective);
    try expectDrift(comptime checkUnionLayout("type CameraData", Exchanged, @FieldType(h.cgltf_camera, "data")), "perspective is ");
}

test "a scalar typedef's signedness flipped is caught by its verified row" {
    try expectDrift(comptime sameScalar("type Bool32", u32, h.cgltf_bool), "is unsigned on the Zig side but signed");
}

test "header-side drift: a field added, retyped signed, or retyped float" {
    @setEvalBranchQuota(200_000);
    const t = c.types;
    try expectDrift(comptime checkStructLayout("type BufferView", t.BufferView, Prepended(h.cgltf_buffer_view, "intruder", c_int)), "bytes on the Zig side");
    try expectDrift(comptime checkStructLayout("type Accessor", t.Accessor, Retyped(h.cgltf_accessor, "stride", isize)), "stride is unsigned on the Zig side but signed");
    try expectDrift(comptime checkStructLayout("type Accessor", t.Accessor, Retyped(h.cgltf_accessor, "is_sparse", f32)), "is_sparse is a int on the Zig side but a float");
}

test "the reverse sweep refuses a header function no module binds" {
    @setEvalBranchQuota(100_000);
    // A header function no C object defines: an exported stub, read by its
    // type as an extern is, so no linker is left a symbol to resolve.
    const Header = struct {
        pub export fn cgltf_future_thing(kind: c.types.Type) c.types.Size {
            _ = kind;
            return 0;
        }
    };
    try expectDrift(comptime sweepTheirs(c.modules, Header).drift, "declare `cgltf_future_thing` but no module");
}

test "a Zig helper wearing an exported symbol's name is refused both ways" {
    @setEvalBranchQuota(100_000);
    const Helper = struct {
        // glint-ignore: Z001 -- the test's subject is a helper wearing the C symbol's name
        pub fn cgltf_num_components(kind: c.types.Type) c.types.Size {
            _ = kind;
            return 4;
        }
    };
    try expectDrift(comptime sweepOurs(.{Helper}, h).drift, "as a Zig function, not an extern");
    const Header = struct {
        pub extern fn cgltf_num_components(kind: c.types.Type) c.types.Size;
    };
    try expectDrift(comptime sweepTheirs(.{Helper}, Header).drift, "rather than an extern");
}

test "the hazard shapes are recognised" {
    try std.testing.expect(comptime hasLateFloat(fn (u8, u8, u8, u8, u8, u8, u8, f32) callconv(.c) void));
    try std.testing.expect(!comptime hasLateFloat(fn (u8, u8, u8, u8, u8, u8, f32) callconv(.c) void));
    try std.testing.expect(comptime hasAggregateReturn(fn () callconv(.c) extern struct { x: f32, y: f32 }));
    try std.testing.expect(!comptime hasAggregateReturn(@TypeOf(h.cgltf_num_components)));
}
