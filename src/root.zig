//! koko-idl: native-first interface definition compiler.
//! Experimental subset of WebIDL; unsupported grammar returns errors.
pub const lexer = @import("lexer.zig");
pub const parser = @import("parser.zig");

test {
    _ = lexer;
    _ = parser;
}
