//! Where the core under every sidecar is (`libsidecar_core.a`,
//! `packages/core/sidecar_core.h`): the folder `SIDECAR_CORE_LIB` names,
//! which whoever builds a program gives (`kissly build`, and this
//! repository's `zig build test-rust`). Without it nothing is linked: the
//! crate still checks and documents, and a program that calls the core
//! does not link.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=SIDECAR_CORE_LIB");
    let Ok(folder) = std::env::var("SIDECAR_CORE_LIB") else {
        return;
    };
    println!("cargo:rerun-if-changed={folder}/libsidecar_core.a");
    println!("cargo:rustc-link-search=native={folder}");
    println!("cargo:rustc-link-lib=static=sidecar_core");
}
