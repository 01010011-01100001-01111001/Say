//! Core library for the SAY programming language.
//!
//! This package currently provides only the bootstrap surface. The compiler
//! pipeline will be introduced in later milestones.

const std = @import("std");

/// Compiler version reported by the `say` executable.
pub const version = "0.0.0";

/// Returns the sum of two integers.
pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

test "add returns the sum" {
    try std.testing.expectEqual(@as(i32, 7), add(3, 4));
}
