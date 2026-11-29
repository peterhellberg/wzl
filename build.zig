const std = @import("std");

pub fn build(b: *std.Build) void {
    const wzl = b.addExecutable(.{
        .name = "wzl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wzl.zig"),
            .strip = true,
            .target = b.standardTargetOptions(.{}),
            .optimize = .safe,
        }),
    });

    b.installArtifact(wzl);
}
