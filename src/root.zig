//! koko-idl: native-first interface definition compiler.
//! Experimental subset of WebIDL; unsupported grammar returns errors.
pub const lexer = @import("lexer.zig");
pub const ast = @import("ast.zig");
pub const parser = @import("parser.zig");
pub const semantic = @import("semantic.zig");
pub const ir = @import("ir.zig");
pub const codegen = @import("codegen.zig");

pub const conversion = @import("conversion.zig");

pub const strings = @import("strings.zig");
pub const runtime = @import("runtime.zig");

test {
    _ = lexer;
    _ = ast;
    _ = parser;
    _ = semantic;
    _ = ir;
    _ = codegen;
    _ = conversion;
    _ = strings;
    _ = runtime;
}
