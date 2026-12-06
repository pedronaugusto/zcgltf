const std = @import("std");

/// What a project that depends on zcgltf builds: the static `zcgltf` library,
/// one C translation unit of the vendored cgltf, and the `zcgltf` module over it.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Off by default, and deliberately NOT tied to `optimize`: Zig's C
    // sanitizer emits calls into a runtime linked only into a compilation
    // that is itself sanitized, so defaulting it on in Debug hands a consumer
    // who forgot to forward `optimize` a link failure naming a __ubsan symbol.
    const sanitize_c = b.option(bool, "sanitize_c", "Compile the C with Zig's undefined-behaviour sanitizer") orelse false;

    //=====================================================================
    // The C library: one translation unit instantiating the vendored
    // implementation-in-header parser and writer (src/cgltf_impl.c).
    // Static only: upstream declares no export macro, so a shared build
    // would be editing upstream's contract (docs/design.md, Scope).
    //=====================================================================

    const lib = b.addLibrary(.{
        .name = "zcgltf",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    lib.root_module.addIncludePath(b.path("libs/cgltf"));
    lib.root_module.addCSourceFile(.{ .file = b.path("src/cgltf_impl.c"), .flags = &.{"-std=c99"} });
    lib.root_module.sanitize_c = if (sanitize_c) .full else .off;
    // C consumers get the vendored headers without reaching into the source
    // tree: linking the artifact puts them on the include path.
    lib.installHeader(b.path("libs/cgltf/cgltf.h"), "cgltf.h");
    lib.installHeader(b.path("libs/cgltf/cgltf_write.h"), "cgltf_write.h");
    // Registered unconditionally: `std.Build.Dependency.artifact` scans the
    // dependency's install step, so an artifact not installed here is one
    // `dep.artifact("zcgltf")` cannot find. A dependency's install step runs
    // only when something depends on it, so a consumer's prefix stays clean.
    b.installArtifact(lib);

    //=====================================================================
    // The Zig module. No include path: the wrapper hand-writes its externs
    // rather than translating the header, so nothing Zig-side compiles C.
    //=====================================================================

    const module = b.addModule("zcgltf", .{
        .root_source_file = b.path("src/zcgltf.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zcgltf_options", .module = optionsModule(b, sanitize_c) },
            .{ .name = "aegis", .module = b.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
        },
    });
    module.linkLibrary(lib);
}

/// How the C was built, plus the package version, as the `zcgltf_options`
/// module: the wrapper re-exports it, so it can never disagree with the build,
/// and `version()` reports build.zig.zon's field rather than a literal.
fn optionsModule(b: *std.Build, sanitize_c: bool) *std.Build.Module {
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    options.addOption(bool, "sanitize_c", sanitize_c);
    return options.createModule();
}

/// zcgltf's development: its tests, examples and checks, under preflight's
/// gate. Run through bay. The package is reached as a dependency here, the way
/// a consumer reaches it, so the artifact, its installed headers and the
/// module are the ones a consumer gets.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const preflight = tools.preflight;
    const package = b.dependency("zcgltf", .{ .target = target, .optimize = optimize, .sanitize_c = false });
    const p = package.builder;

    const test_step = b.step("test", "Run the zcgltf tests");
    const check_step = b.step("check", "Compile the zcgltf tests and examples without running them");
    // The suite against the sanitized C alone: the one binary the hardened tier fuzzes. Zig keeps
    // a fuzz test's corpus by its name, so the same properties fuzzed in two binaries would
    // contend for one corpus, which preflight's campaign refuses by name.
    const ubsan_step = b.step("test-ubsan", "Run the zcgltf tests against the C under the undefined-behaviour sanitizer alone");
    const filters: []const []const u8 = if (b.option([]const u8, "test-filter", "Select tests by name")) |filter| b.allocator.dupe([]const u8, &.{filter}) catch @panic("OOM") else &.{};

    //=====================================================================
    // Tests, once against the C under Zig's undefined-behaviour sanitizer
    // and once against the C a consumer gets by default. The suite's C is
    // the dependency's artifact, so the C a consumer links is the C tested.
    //=====================================================================

    for ([_]bool{ true, false }) |sanitize_c| {
        const library = b.dependency("zcgltf", .{ .target = target, .optimize = optimize, .sanitize_c = sanitize_c }).artifact("zcgltf");
        const tests = b.addTest(.{
            .name = if (sanitize_c) "zcgltf-tests-ubsan" else "zcgltf-tests",
            .filters = filters,
            .root_module = b.createModule(.{
                .root_source_file = p.path("src/tests.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zcgltf_options", .module = optionsModule(b, sanitize_c) },
                    .{ .name = "aegis", .module = p.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
                    .{ .name = "shakedown", .module = b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown") },
                },
            }),
        });
        tests.root_module.linkLibrary(library);
        // The sanitized C calls into the sanitizer's runtime, which Zig
        // bundles by itself only into a Debug compilation.
        tests.bundle_ubsan_rt = sanitize_c;
        // The ABI cross-check reads the vendored headers translated as
        // `cgltf_h`: cgltf_write.h includes cgltf.h, so one translation holds
        // both. On the test module alone, never on the shipped one. No macro
        // goes with it: no cgltf configuration macro changes a type's layout.
        const header = b.addTranslateC(.{ .root_source_file = p.path("libs/cgltf/cgltf_write.h"), .target = target, .optimize = optimize });
        header.addIncludePath(p.path("libs/cgltf"));
        tests.root_module.addImport("cgltf_h", header.createModule());
        // The vendored files, their upstream twins and the patches between
        // them, for src/testing/vendor.zig.
        const upstream = b.dependency("cgltf", .{});
        for ([_][]const u8{ "cgltf.h", "cgltf_write.h", "LICENSE" }) |name| {
            tests.root_module.addAnonymousImport(b.fmt("vendored/{s}", .{name}), .{ .root_source_file = p.path(b.fmt("libs/cgltf/{s}", .{name})) });
            tests.root_module.addAnonymousImport(b.fmt("upstream/{s}", .{name}), .{ .root_source_file = upstream.path(name) });
        }
        for (vendor_patches) |name| tests.root_module.addAnonymousImport(b.fmt("patch/{s}", .{name}), .{ .root_source_file = p.path(b.fmt("libs/patches/{s}", .{name})) });
        tests.root_module.addAnonymousImport("build.zig.zon", .{ .root_source_file = p.path("build.zig.zon") });
        tests.root_module.addAnonymousImport("vendor record", .{ .root_source_file = p.path("docs/design.md") });
        const run = b.addRunArtifact(tests);
        // The tests read the checked-in asset by its path from the package.
        run.setCwd(p.path("."));
        test_step.dependOn(&run.step);
        if (sanitize_c) ubsan_step.dependOn(&run.step);
        check_step.dependOn(&tests.step);
    }

    // The C boundary on its own, with no Zig in the picture: plain C that
    // includes <cgltf.h> through the artifact's installed headers.
    const c_smoke = b.addExecutable(.{
        .name = "zcgltf-c-smoke",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    c_smoke.root_module.addCSourceFile(.{ .file = p.path("tests/c_smoke.c"), .flags = &.{"-std=c99"} });
    c_smoke.root_module.linkLibrary(package.artifact("zcgltf"));
    test_step.dependOn(&b.addRunArtifact(c_smoke).step);
    check_step.dependOn(&c_smoke.step);

    //=====================================================================
    // Examples, built AND run against the module a consumer gets.
    // examples/usage.zig is also where README.md's Usage block comes from
    // (`bay docs -- usage`), so the snippet a reader copies is code the
    // tests execute.
    //=====================================================================

    const examples_step = b.step("examples", "Build and run the examples");
    for (example_sources) |source| {
        const example = b.addExecutable(.{
            .name = std.Io.Dir.path.stem(source),
            .root_module = b.createModule(.{
                .root_source_file = p.path(source),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "zcgltf", .module = package.module("zcgltf") }},
            }),
        });
        const run = b.addRunArtifact(example);
        run.setCwd(p.path("."));
        examples_step.dependOn(&run.step);
        check_step.dependOn(&example.step);
    }
    test_step.dependOn(examples_step);

    //=====================================================================
    // CI wiring
    //=====================================================================

    for (checks) |c| _ = preflight.addCheck(b, p, c.name, c.source);
    // The hardened tier fuzzes the parse properties in src/testing/fuzz.zig in
    // the sanitized binary alone (`test-ubsan`), so the C under the fuzzer is
    // checked for undefined behaviour; zcgltf runs no threads of its own.
    preflight.addCi(b, p, .{
        .tests = test_step,
        .hardened = .{ .fuzz_step = "test-ubsan" },
        // Each binding against the same cgltf work written in C.
        .bench = .{
            .programs = &.{.{ .name = "zcgltf-bench", .source = "bench/binding.zig" }},
            .imports = benchImports,
            .target = target,
            .optimize = optimize,
        },
    });
    // The build a consumer gets: the module, the library and aegis, fetching
    // nothing.
    preflight.addConsumerCheck(b, p, .{
        .package = "zcgltf",
        .program = p.path("ci/consumer.zig"),
        .packages = &.{p.dependency("aegis", .{})},
    });
}

/// What the bench imports, in the mode it builds in: an imported module keeps
/// its own mode, so a ReleaseFast bench over a Debug zcgltf would time the
/// Debug one. `baseline` is the bench's C twin, bench/baseline.c, compiled
/// against the vendored header and linked to the same library.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const package = b.dependency("zcgltf", .{ .target = target, .optimize = optimize, .sanitize_c = false });
    const p = package.builder;
    const zcgltf = package.module("zcgltf");
    const baseline = b.createModule(.{
        .root_source_file = p.path("bench/baseline.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zcgltf", .module = zcgltf }},
    });
    baseline.addIncludePath(p.path("libs/cgltf"));
    baseline.addCSourceFile(.{ .file = p.path("bench/baseline.c"), .flags = &.{"-std=c99"} });
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "zcgltf", .module = zcgltf },
        .{ .name = "baseline", .module = baseline },
    }) catch @panic("OOM");
}

/// The patches libs/cgltf carries over upstream, which src/testing/vendor.zig
/// applies to upstream's files to prove the vendored ones.
const vendor_patches = [_][]const u8{
    "cgltf-attribute-count.patch",
    "cgltf-aligned-reads.patch",
};

/// Every example, listed rather than globbed: a build graph that scans a
/// directory is not reproducible from the manifest alone.
const example_sources = [_][]const u8{
    "examples/usage.zig",
};

/// The repository checks: each is built, its tests run, then it runs over the
/// tree from the repository root. ci/preflight.json runs each as an extra check.
const checks = [_]struct { name: []const u8, source: []const u8 }{
    .{ .name = "check-comments", .source = "ci/comments.zig" },
    .{ .name = "check-coverage", .source = "ci/coverage.zig" },
    .{ .name = "check-ignored", .source = "ci/ignored.zig" },
};
