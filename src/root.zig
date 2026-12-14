//! Core library for the SAY programming language.
//!
//! This package currently provides the bootstrap surface plus the M1
//! frontend (`source` lexer and `syntax` parser). Semantic checking and
//! later pipeline stages will be introduced in subsequent milestones.

const std = @import("std");

/// Source loading and lexing: spans, tokens, and `SAY-LEX-###`
/// diagnostics (Milestone 1, lexer slice).
pub const source = @import("source.zig");

/// Parser and spanned AST: full core grammar (§4) and `SAY-PARSE-###`
/// diagnostics (Milestone 1, parser slice).
pub const syntax = @import("syntax.zig");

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
    // Reference the frontend modules so their test blocks (LEX/GR
    // fixtures, §13 parse tests, mutation and fuzz properties tests)
    // are discovered by `zig build test`.
    _ = @import("source.zig");
    _ = @import("syntax.zig");
}
