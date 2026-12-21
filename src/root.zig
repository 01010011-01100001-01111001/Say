//! Core library for the SAY programming language.
//!
//! This package currently provides the bootstrap surface plus the M1
//! frontend (`source` lexer and `syntax` parser), the M2 semantic
//! checker (`check`, producing Typed HIR), and the M2 reference
//! interpreter (`eval`). Resource accounting and later pipeline stages
//! will follow.

const std = @import("std");

/// Source loading and lexing: spans, tokens, and `SAY-LEX-###`
/// diagnostics (Milestone 1, lexer slice).
pub const source = @import("source.zig");

/// Parser and spanned AST: full core grammar (§4) and `SAY-PARSE-###`
/// diagnostics (Milestone 1, parser slice).
pub const syntax = @import("syntax.zig");

/// Semantic checker and Typed HIR: resolved symbols, exact types, and
/// `SAY-SEM-###` diagnostics (Milestone 2, checker slice).
pub const check = @import("check.zig");

/// Reference interpreter over Typed HIR (Milestone 2, interpreter slice).
pub const eval = @import("eval.zig");

/// Agent IR documents: strict JSON parsing and closed-schema decoding
/// (Milestone 3, parser slice).
pub const agent_ir = @import("agent_ir.zig");

/// Internal Compiler IR: HIR lowering and the structural verifier
/// (Milestone 4).
pub const icir = @import("icir.zig");

/// Native backend: ICIR → generated Zig source with runtime helpers
/// (Milestone 5).
pub const native = @import("native.zig");

/// ICIR optimizer: identity skeleton and the whitelisted TFOLD-01 and
/// DCE-01 transforms with optimization reports (Milestone 6, gate G5).
pub const optimize = @import("optimize.zig");

/// Command-line interface over the library surfaces (Milestone 7).
pub const cli = @import("cli.zig");

/// Host operations over Agent IR documents and Typed HIR with G3
/// permission levels (Milestone 7).
pub const host = @import("host.zig");

/// Wire protocol over stdio (JSON Lines, `say serve`) — decision in
/// `docs/agent-ir/wire-api-decision.md`.
pub const wire = @import("wire.zig");

/// Compiler version reported by the `say` executable.
pub const version = "0.1.0";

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
    _ = @import("check.zig");
    _ = @import("eval.zig");
    _ = @import("agent_ir.zig");
    _ = @import("icir.zig");
    _ = @import("native.zig");
    _ = @import("optimize.zig");
    _ = @import("cli.zig");
    _ = @import("host.zig");
    _ = @import("wire.zig");
}
