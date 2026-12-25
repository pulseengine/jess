"""validate_component — run the toolchain's wasm-tools on one component, as a build step.

Two checks, and the build fails if either does:
  1. `wasm-tools validate`: the file is well-formed and every function type-checks.
  2. `wasm-tools component wit`: the file is a component. Check 1 alone also accepts a core module.

The only output is the component's interface as wasm-tools printed it.
"""

load("@rules_wasm_component//providers:providers.bzl", "WasmComponentInfo")

def _validate_component_impl(ctx):
    wasm_tools = ctx.toolchains["@rules_wasm_component//toolchains:wasm_tools_toolchain_type"].wasm_tools
    wasm = ctx.attr.component[WasmComponentInfo].wasm_file
    wit = ctx.actions.declare_file(ctx.label.name + ".wit")
    ctx.actions.run_shell(
        command = 'set -eu; "$1" validate "$2"; "$1" component wit "$2" -o "$3"; test -s "$3"',
        arguments = [wasm_tools.path, wasm.path, wit.path],
        inputs = [wasm],
        tools = [wasm_tools],
        outputs = [wit],
        mnemonic = "ValidateComponent",
        progress_message = "Validating %s with wasm-tools" % wasm.short_path,
    )
    return [DefaultInfo(files = depset([wit]))]

validate_component = rule(
    implementation = _validate_component_impl,
    doc = "Fail the build unless wasm-tools accepts the file and it is a component.",
    attrs = {
        "component": attr.label(providers = [WasmComponentInfo], mandatory = True),
    },
    toolchains = ["@rules_wasm_component//toolchains:wasm_tools_toolchain_type"],
)
