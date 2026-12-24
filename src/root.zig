//! koko-idl: native-first, runtime-neutral WebIDL compiler.
//! Unsupported grammar returns explicit diagnostics; JavaScript/V8 execution
//! remains outside this package's scope.
pub const lexer = @import("lexer.zig");
pub const ast = @import("ast.zig");
pub const parser = @import("parser.zig");
pub const semantic = @import("semantic.zig");
pub const ir = @import("ir.zig");
pub const codegen = @import("codegen.zig");
pub const binding_codegen = @import("binding_codegen.zig");

pub const conversion = @import("conversion.zig");

pub const strings = @import("strings.zig");
pub const runtime = @import("runtime.zig");
pub const binding = @import("binding.zig");
pub const composite = @import("composite.zig");
pub const diagnostic = @import("diagnostic.zig");
pub const compiler = @import("compiler.zig");
pub const fuzz = @import("fuzz.zig");

test {
    _ = lexer;
    _ = ast;
    _ = parser;
    _ = semantic;
    _ = ir;
    _ = codegen;
    _ = binding_codegen;
    _ = conversion;
    _ = strings;
    _ = runtime;
    _ = binding;
    _ = composite;
    _ = diagnostic;
    _ = compiler;
    _ = fuzz;
    _ = @import("reference_vectors.zig");
}
