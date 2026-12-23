const std = @import("std");
const builtin = @import("builtin");

const ArchiveKind = enum {
    tar_gz,
    zip,
};

const Target = struct {
    name: []const u8,
    bin_name: []const u8,
    exec_name: []const u8,
    archive: ArchiveKind,
    target_query: std.Target.Query,
};

const ReleaseStep = struct {
    step: std.Build.Step,
    b: *std.Build,
    release_version: []const u8,
    targets: []const Target,

    pub fn create(
        b: *std.Build,
        release_version: []const u8,
        all_step: *std.Build.Step,
        targets: []const Target,
    ) *ReleaseStep {
        const self = b.allocator.create(ReleaseStep) catch @panic("OOM");
        self.* = .{
            .step = std.Build.Step.init(.{
                .id = .custom,
                .name = "release-assets",
                .owner = b,
                .makeFn = make,
            }),
            .b = b,
            .release_version = b.dupe(release_version),
            .targets = targets,
        };
        self.step.dependOn(all_step);
        return self;
    }

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        _ = options;
        const self: *ReleaseStep = @fieldParentPtr("step", step);
        const io = self.b.graph.io;

        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const allocator = arena.allocator();

        const root_path = self.b.pathFromRoot(".");
        var root_dir = try std.Io.Dir.openDirAbsolute(io, root_path, .{ .iterate = true });
        defer root_dir.close(io);

        const release_rel = "zig-out/release";
        const bin_rel = "zig-out/bin";
        const dist_rel = try std.fs.path.join(allocator, &.{ release_rel, self.release_version });
        const work_rel = try std.fs.path.join(allocator, &.{ release_rel, ".work" });
        const dist_abs = try std.fs.path.join(allocator, &.{ root_path, dist_rel });

        try deleteTreeIfExists(&root_dir, io, work_rel);
        try root_dir.createDirPath(io, dist_rel);
        try root_dir.createDirPath(io, work_rel);

        for (self.targets) |target| {
            const bin_src_rel = try std.fs.path.join(allocator, &.{ bin_rel, target.bin_name });
            const bin_dist_rel = try std.fs.path.join(allocator, &.{ dist_rel, target.bin_name });
            try root_dir.copyFile(bin_src_rel, root_dir, bin_dist_rel, io, .{});

            const dir_rel = try std.fs.path.join(allocator, &.{ work_rel, target.name });
            try deleteTreeIfExists(&root_dir, io, dir_rel);
            try root_dir.createDirPath(io, dir_rel);

            var iter = root_dir.iterate();
            while (try iter.next(io)) |entry| {
                if (entry.kind != .file) continue;
                const name = entry.name;
                if (std.mem.endsWith(u8, name, ".nu") or
                    std.mem.endsWith(u8, name, ".toml") or
                    std.mem.endsWith(u8, name, ".cue") or
                    std.mem.eql(u8, name, "mise.lock") or
                    std.mem.eql(u8, name, "VERSION") or
                    std.mem.eql(u8, name, "saytw") or
                    std.mem.eql(u8, name, "saytw.ps1"))
                {
                    const dest_rel = try std.fs.path.join(allocator, &.{ dir_rel, name });
                    try root_dir.copyFile(name, root_dir, dest_rel, io, .{});
                }
            }

            // sayt.nu re-execs a `say.self.version` pin through the wrapper
            // beside it, so the bundle ships it runnable.
            if (target.archive == .tar_gz and builtin.os.tag != .windows) {
                const saytw_rel = try std.fs.path.join(allocator, &.{ dir_rel, "saytw" });
                try setExecutable(&root_dir, io, saytw_rel);
            }

            const bin_exec_rel = try std.fs.path.join(allocator, &.{ dir_rel, target.exec_name });
            try root_dir.copyFile(bin_src_rel, root_dir, bin_exec_rel, io, .{});
            if (target.archive == .tar_gz and builtin.os.tag != .windows) {
                try setExecutable(&root_dir, io, bin_exec_rel);
            }

            const dir_abs = try std.fs.path.join(allocator, &.{ root_path, dir_rel });
            switch (target.archive) {
                .tar_gz => {
                    const tar_name = try std.fmt.allocPrint(allocator, "{s}.tar", .{target.name});
                    const tgz_name = try std.fmt.allocPrint(allocator, "{s}.tar.gz", .{target.name});
                    const tar_abs = try std.fs.path.join(allocator, &.{ dist_abs, tar_name });
                    const tgz_abs = try std.fs.path.join(allocator, &.{ dist_abs, tgz_name });
                    try createTarGz(step, io, allocator, dir_abs, tar_abs, tgz_abs);
                },
                .zip => {
                    const zip_name = try std.fmt.allocPrint(allocator, "{s}.zip", .{target.name});
                    const zip_abs = try std.fs.path.join(allocator, &.{ dist_abs, zip_name });
                    try createZip(step, io, allocator, dir_abs, zip_abs);
                },
            }
        }

        try deleteTreeIfExists(&root_dir, io, work_rel);
    }

    fn deleteTreeIfExists(dir: *std.Io.Dir, io: std.Io, path: []const u8) !void {
        try dir.deleteTree(io, path);
    }

    fn deleteFileIfExists(io: std.Io, path: []const u8) !void {
        std.Io.Dir.deleteFileAbsolute(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    fn setExecutable(dir: *std.Io.Dir, io: std.Io, path: []const u8) !void {
        const file = try dir.openFile(io, path, .{});
        defer file.close(io);
        try file.setPermissions(io, .executable_file);
    }

    fn createTarGz(
        step: *std.Build.Step,
        io: std.Io,
        allocator: std.mem.Allocator,
        dir_abs: []const u8,
        tar_abs: []const u8,
        tgz_abs: []const u8,
    ) !void {
        try deleteFileIfExists(io, tar_abs);
        try deleteFileIfExists(io, tgz_abs);
        try runCommand(step, io, allocator, &.{ "7zz", "a", "-ttar", tar_abs, "." }, .{ .path = dir_abs });
        try runCommand(step, io, allocator, &.{ "7zz", "a", "-tgzip", tgz_abs, tar_abs }, .inherit);
        try deleteFileIfExists(io, tar_abs);
    }

    fn createZip(
        step: *std.Build.Step,
        io: std.Io,
        allocator: std.mem.Allocator,
        dir_abs: []const u8,
        zip_abs: []const u8,
    ) !void {
        try deleteFileIfExists(io, zip_abs);
        try runCommand(step, io, allocator, &.{ "7zz", "a", "-tzip", zip_abs, "." }, .{ .path = dir_abs });
    }

    fn runCommand(
        step: *std.Build.Step,
        io: std.Io,
        allocator: std.mem.Allocator,
        argv: []const []const u8,
        cwd: std.process.Child.Cwd,
    ) !void {
        const result = std.process.run(allocator, io, .{
            .argv = argv,
            .cwd = cwd,
            .stdout_limit = .limited(1024 * 1024),
            .stderr_limit = .limited(1024 * 1024),
        }) catch |err| {
            return step.fail("failed to run {s}: {s}", .{ argv[0], @errorName(err) });
        };
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);

        switch (result.term) {
            .exited => |code| {
                if (code != 0) {
                    if (result.stdout.len > 0) try step.addError("{s}", .{result.stdout});
                    if (result.stderr.len > 0) try step.addError("{s}", .{result.stderr});
                    return step.fail("command failed ({d}): {s}", .{ code, argv[0] });
                }
            },
            else => {
                if (result.stdout.len > 0) try step.addError("{s}", .{result.stdout});
                if (result.stderr.len > 0) try step.addError("{s}", .{result.stderr});
                return step.fail("command failed: {s}", .{ argv[0] });
            },
        }
    }
};

const release_targets = [_]Target{
    .{
        .name = "sayt-linux-x64",
        .bin_name = "sayt-linux-x64",
        .exec_name = "sayt",
        .archive = .tar_gz,
        .target_query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl },
    },
    .{
        .name = "sayt-linux-arm64",
        .bin_name = "sayt-linux-arm64",
        .exec_name = "sayt",
        .archive = .tar_gz,
        .target_query = .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .musl },
    },
    .{
        .name = "sayt-linux-armv7",
        .bin_name = "sayt-linux-armv7",
        .exec_name = "sayt",
        .archive = .tar_gz,
        .target_query = .{ .cpu_arch = .arm, .os_tag = .linux, .abi = .musleabihf },
    },
    .{
        .name = "sayt-macos-x64",
        .bin_name = "sayt-macos-x64",
        .exec_name = "sayt",
        .archive = .tar_gz,
        .target_query = .{ .cpu_arch = .x86_64, .os_tag = .macos },
    },
    .{
        .name = "sayt-macos-arm64",
        .bin_name = "sayt-macos-arm64",
        .exec_name = "sayt",
        .archive = .tar_gz,
        .target_query = .{ .cpu_arch = .aarch64, .os_tag = .macos },
    },
    .{
        .name = "sayt-windows-x64",
        .bin_name = "sayt-windows-x64.exe",
        .exec_name = "sayt.exe",
        .archive = .zip,
        .target_query = .{ .cpu_arch = .x86_64, .os_tag = .windows },
    },
    .{
        .name = "sayt-windows-arm64",
        .bin_name = "sayt-windows-arm64.exe",
        .exec_name = "sayt.exe",
        .archive = .zip,
        .target_query = .{ .cpu_arch = .aarch64, .os_tag = .windows },
    },
};

pub fn build(b: *std.Build) void {
    const native_target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Set by goreleaser from the git tag.
    const version = b.option([]const u8, "version", "Version string (e.g., v0.1.0). Overrides DEFAULT_VERSION at compile time.");

    const version_options = b.addOptions();
    if (version) |v| {
        version_options.addOption([]const u8, "version", v);
    }

    const native_module = b.createModule(.{
        .root_source_file = b.path("sayt.zig"),
        .target = native_target,
        .optimize = optimize,
        .link_libc = false,
    });
    native_module.addOptions("build_options", version_options);
    const exe = b.addExecutable(.{
        .name = "sayt",
        .root_module = native_module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the sayt binary");
    run_step.dependOn(&run_cmd.step);

    const all_step = b.step("all", "Build for all target platforms");

    for (release_targets) |target| {
        const cross_module = b.createModule(.{
            .root_source_file = b.path("sayt.zig"),
            .target = b.resolveTargetQuery(target.target_query),
            .optimize = .ReleaseSmall,
            .link_libc = false,
            .strip = true,
        });
        cross_module.addOptions("build_options", version_options);
        const cross_exe = b.addExecutable(.{
            .name = target.name,
            .root_module = cross_module,
        });

        const install_step = b.addInstallArtifact(cross_exe, .{});
        all_step.dependOn(&install_step.step);
    }

    const test_module = b.createModule(.{
        .root_source_file = b.path("sayt.zig"),
        .target = native_target,
        .optimize = optimize,
        .link_libc = false,
    });
    test_module.addOptions("build_options", version_options);
    const unit_tests = b.addTest(.{
        .root_module = test_module,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);

    const release_version = b.option([]const u8, "release-version", "Release version tag (vX.Y.Z)") orelse "v0.0.0";
    const release_task = ReleaseStep.create(b, release_version, all_step, release_targets[0..]);
    const release_step = b.step("release", "Build release assets");
    release_step.dependOn(&release_task.step);
}
