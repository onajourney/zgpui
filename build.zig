const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zgpui_mod = b.addModule("zgpui", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Core + adversarial unit test suite (headless via TestPlatform + NullGpu + SoftGpu)
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/all_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    const unit_tests = b.addTest(.{
        .root_module = test_mod,
        .filters = b.option([]const []const u8, "test-filter", "Filter tests by name") orelse &.{},
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    run_unit_tests.has_side_effects = true;
    b.step("test", "Run full headless zgpui test and fuzz suite").dependOn(&run_unit_tests.step);

    // Flagship zgpui Workbench executable (supports --screenshot, --record-demo, --wayland on Linux, native D3D11 on Windows)
    const workbench_mod = b.createModule(.{
        .root_source_file = b.path("examples/workbench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zgpui", .module = zgpui_mod },
        },
    });
    if (target.result.os.tag == .windows) {
        workbench_mod.link_libc = true;
        workbench_mod.linkSystemLibrary("user32", .{});
        workbench_mod.linkSystemLibrary("gdi32", .{});
        workbench_mod.linkSystemLibrary("d3d11", .{});
        workbench_mod.linkSystemLibrary("dxgi", .{});
        workbench_mod.linkSystemLibrary("d3dcompiler_47", .{});
        workbench_mod.linkSystemLibrary("imm32", .{});
    }
    const workbench_exe = b.addExecutable(.{
        .name = "zgpui-workbench",
        .root_module = workbench_mod,
    });
    if (target.result.os.tag == .windows) {
        workbench_exe.subsystem = .windows;
    }
    b.installArtifact(workbench_exe);

    const run_workbench = b.addRunArtifact(workbench_exe);
    run_workbench.has_side_effects = true;
    run_workbench.addPassthruArgs();
    b.step("workbench", "Run the zgpui workbench app").dependOn(&run_workbench.step);

    // Cross-compile Windows x86_64 Win32 + Direct3D 11 GPU executable
    const win_target = b.resolveTargetQuery(.{
        .cpu_arch = .x86_64,
        .os_tag = .windows,
        .abi = .gnu,
    });
    const win_zgpui_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = win_target,
        .optimize = optimize,
    });
    const win_wb_mod = b.createModule(.{
        .root_source_file = b.path("examples/workbench.zig"),
        .target = win_target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zgpui", .module = win_zgpui_mod },
        },
    });
    win_wb_mod.link_libc = true;
    win_wb_mod.linkSystemLibrary("user32", .{});
    win_wb_mod.linkSystemLibrary("gdi32", .{});
    win_wb_mod.linkSystemLibrary("d3d11", .{});
    win_wb_mod.linkSystemLibrary("dxgi", .{});
    win_wb_mod.linkSystemLibrary("d3dcompiler_47", .{});
    win_wb_mod.linkSystemLibrary("imm32", .{});
    const win_exe = b.addExecutable(.{
        .name = "zgpui-workbench-win64",
        .root_module = win_wb_mod,
    });
    win_exe.subsystem = .windows;
    const install_win = b.addInstallArtifact(win_exe, .{});
    b.step("windows", "Cross-compile native Windows x86_64 Win32+D3D11 executable").dependOn(&install_win.step);

    // Performance & zero-steady-state-allocation benchmark
    const bench_mod = b.createModule(.{
        .root_source_file = b.path("examples/bench.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{
            .{ .name = "zgpui", .module = b.createModule(.{
                .root_source_file = b.path("src/root.zig"),
                .target = target,
                .optimize = .ReleaseFast,
            }) },
        },
    });
    const bench_exe = b.addExecutable(.{
        .name = "zgpui-bench",
        .root_module = bench_mod,
    });
    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.has_side_effects = true;
    b.step("bench", "Run 100k-row virtual list and frame allocation floor benchmark").dependOn(&run_bench.step);
}
