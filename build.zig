const std = @import("std");
const airlock_build = @import("airlock");
const retrofit = @import("retrofit");

/// What a project that depends on zcgltf builds: the static `zcgltf` library,
/// one C translation unit of cgltf, and the `zcgltf` module over it.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lib = library(b, target, optimize, .off);
    // Registered unconditionally: `std.Build.Dependency.artifact` scans the
    // dependency's install step, so an artifact not installed here is one
    // `dep.artifact("zcgltf")` cannot find. A dependency's install step runs
    // only when something depends on it, so a consumer's prefix stays clean.
    b.installArtifact(lib);

    // The Zig module. No include path: the wrapper hand-writes its externs
    // rather than translating the header, so nothing Zig-side compiles C.
    const module = b.addModule("zcgltf", .{
        .root_source_file = b.path("src/zcgltf.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true, // src/file.zig and src/memory.zig use its malloc and free
        .imports = moduleImports(b, target, optimize),
    });
    module.linkLibrary(lib);
}

/// The C library: one translation unit instantiating cgltf's
/// implementation-in-header parser and writer (src/cgltf_impl.c), upstream
/// at the pinned commit with exactly the series in `patches/cgltf` applied.
/// Static only: upstream declares no export macro (docs/design.md, Layers).
/// `sanitize` is `.off` in what ships: Zig's C sanitizer calls into a
/// runtime linked only into a compilation that is itself sanitized.
fn library(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, sanitize: std.zig.SanitizeC) *std.Build.Step.Compile {
    const cgltf = retrofit.patched(b, b.dependency("cgltf", .{}).path(""), b.path("patches/cgltf"));
    const lib = b.addLibrary(.{
        .name = "zcgltf",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = sanitize }),
    });
    lib.root_module.addIncludePath(cgltf);
    lib.root_module.addCSourceFile(.{ .file = b.path("src/cgltf_impl.c"), .flags = &.{"-std=c99"} });
    // C consumers get upstream's headers without reaching into any source
    // tree: linking the artifact puts them on the include path.
    lib.installHeader(cgltf.path(b, "cgltf.h"), "cgltf.h");
    lib.installHeader(cgltf.path(b, "cgltf_write.h"), "cgltf_write.h");
    return lib;
}

/// What `src/` imports: the packages it is built on, and `zcgltf_options`,
/// which carries build.zig.zon's version so `version()` holds no literal. The
/// value is named for the package: Zig names the generated file by its bytes,
/// and two packages at one version would otherwise share it.
fn moduleImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const options = b.addOptions();
    options.addOption([]const u8, "zcgltf_version", @import("build.zig.zon").version);
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "zcgltf_options", .module = options.createModule() },
        .{ .name = "aegis", .module = b.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
        .{ .name = "airlock", .module = b.dependency("airlock", .{ .target = target, .optimize = optimize }).module("airlock") },
    }) catch @panic("OOM");
}

/// zcgltf's development: its tests, examples and checks, under preflight's
/// gate. Run through bay. The package is reached as a dependency here, the way
/// a consumer reaches it, so the artifact, its installed headers and the
/// module are the ones a consumer gets.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const preflight = tools.preflight;
    const package = b.dependency("zcgltf", .{ .target = target, .optimize = optimize });
    const p = package.builder;

    const test_step = b.step("test", "Run the zcgltf tests");
    const check_step = b.step("check", "Compile the zcgltf tests and examples without running them");
    // The one binary the hardened tier fuzzes: Zig keeps a fuzz test's corpus
    // by its name, so the same properties in two binaries contend for one.
    const ubsan_step = b.step("test-ubsan", "Run the zcgltf tests against the sanitized C alone");
    const filters: []const []const u8 = if (b.option([]const u8, "test-filter", "Select tests by name")) |filter| b.allocator.dupe([]const u8, &.{filter}) catch @panic("OOM") else &.{};

    //=====================================================================
    // Tests, once against the C under Zig's undefined-behaviour sanitizer
    // (`test-ubsan` alone) and once against the C a consumer gets, which is
    // the dependency's own artifact.
    //=====================================================================

    for ([_]std.zig.SanitizeC{ .full, .off }) |sanitize| {
        const sanitized = sanitize == .full;
        const lib = if (sanitized) library(p, target, optimize, sanitize) else package.artifact("zcgltf");
        const tests = b.addTest(.{
            .name = if (sanitized) "zcgltf-tests-ubsan" else "zcgltf-tests",
            .filters = filters,
            .root_module = b.createModule(.{
                .root_source_file = p.path("src/tests.zig"),
                .target = target,
                .optimize = optimize,
                .imports = moduleImports(p, target, optimize),
            }),
        });
        const shakedown = b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown");
        tests.root_module.addImport("shakedown", shakedown);
        // airlock's raw calls pass the tests' `Io` by; its seam hands them over.
        tests.root_module.addImport("airlock.testing", airlock_build.testing(p.dependency("airlock", .{ .target = target, .optimize = optimize }), shakedown));
        tests.root_module.linkLibrary(lib);
        // The sanitized C calls into the sanitizer's runtime, which Zig
        // bundles by itself only into a Debug compilation.
        tests.bundle_ubsan_rt = sanitized;
        // The ABI cross-check reads the installed headers translated as
        // `cgltf_h`: src/cgltf_impl.h includes cgltf_write.h and that
        // cgltf.h, so one translation holds all. On the test module alone, never on the shipped one. No macro
        // goes with it: no cgltf configuration macro changes a type's layout.
        const headers = lib.getEmittedIncludeTree();
        const header = b.addTranslateC(.{ .root_source_file = p.path("src/cgltf_impl.h"), .target = target, .optimize = optimize });
        header.addIncludePath(headers);
        tests.root_module.addImport("cgltf_h", header.createModule());
        // Their text, whose notices THIRD-PARTY-NOTICES.txt repeats.
        for ([_][]const u8{ "cgltf.h", "cgltf_write.h" }) |name| tests.root_module.addAnonymousImport(name, .{ .root_source_file = headers.path(b, name) });
        const run = b.addRunArtifact(tests);
        // The tests read the checked-in asset by its path from the package.
        run.setCwd(p.path("."));
        test_step.dependOn(&run.step);
        if (sanitized) ubsan_step.dependOn(&run.step);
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

    for (checks) |c| withAegis(p, preflight.addCheck(b, p, c.name, c.source));
    // The build a consumer gets, fetching nothing.
    preflight.addConsumerCheck(b, p, .{
        .package = "zcgltf",
        .program = p.path("ci/consumer.zig"),
    });
    // zcgltf runs no threads of its own; its fuzz properties are in
    // src/testing/fuzz.zig.
    preflight.addCi(b, p, .{
        .tests = test_step,
        .hardened = .{ .fuzz_step = "test-ubsan" },
        // Each binding against the same cgltf work written in C.
        .bench = .{
            .programs = &.{.{ .name = "zcgltf-bench", .source = "bench/binding.zig" }},
            .imports = preflight.Bench.importsFrom(benchImports),
            .target = target,
            .optimize = optimize,
        },
    });
}

/// What the bench imports, in the mode it builds in: an imported module keeps
/// its own mode, so a ReleaseFast bench over a Debug zcgltf would time the
/// Debug one. `baseline` is the bench's C twin, bench/baseline.c, compiled
/// against the installed header and linked to the same library.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const package = b.dependency("zcgltf", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const zcgltf = package.module("zcgltf");
    const baseline = b.createModule(.{
        .root_source_file = p.path("bench/baseline.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zcgltf", .module = zcgltf }},
    });
    baseline.addIncludePath(package.artifact("zcgltf").getEmittedIncludeTree());
    baseline.addCSourceFile(.{ .file = p.path("bench/baseline.c"), .flags = &.{"-std=c99"} });
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "zcgltf", .module = zcgltf },
        .{ .name = "baseline", .module = baseline },
    }) catch @panic("OOM");
}

/// Every example, listed rather than globbed: a build graph that scans a
/// directory is not reproducible from the manifest alone.
const example_sources = [_][]const u8{
    "examples/usage.zig",
};

/// The repository checks: each is built, its tests run, then it runs over the
/// tree from the repository root. ci/preflight.json names each under `checks`.
const checks = [_]struct { name: []const u8, source: []const u8 }{
    .{ .name = "check-comments", .source = "ci/comments.zig" },
    .{ .name = "check-coverage", .source = "ci/coverage.zig" },
    .{ .name = "check-ignored", .source = "ci/ignored.zig" },
};

/// Gives a repository check aegis, whose `own.readFile` reads a file whole
/// with a limit (preflight's P006 holds every package to it).
fn withAegis(p: *std.Build, exe: *std.Build.Step.Compile) void {
    exe.root_module.addImport("aegis", p.dependency("aegis", .{ .target = exe.root_module.resolved_target.?, .optimize = .debug }).module("aegis"));
}
