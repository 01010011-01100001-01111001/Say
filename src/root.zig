//! Core library for the SAY programming language.
//!
//! This package currently provides the bootstrap surface plus the M1
//! lexer slice (`source`). The parser and later pipeline stages will be
//! introduced in subsequent milestones.

const std = @import("std");

/// Source loading and lexing: spans, tokens, and `SAY-LEX-###`
/// diagnostics (Milestone 1, lexer slice).
pub const source = @import("source.zig");

/// Compiler version reported by the `say` executable.
pub const version = "0.0.0";

/// Returns the sum of two integers.
pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

test "add returns the sum" {
    try std.testing.expectEqual(@as(i32, 7), add(3, 4));
}

test {
    // Reference the lexer module so its test blocks (LEX fixtures and
    // the fuzz properties test) are discovered by `zig build test`.
    _ = @import("source.zig");
}
