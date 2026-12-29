// The resident links with the same script as the C build: the 1 KB code
// cap, the no-.data ASSERT, __global_pointer$, all shared.
fn main() {
    let dir = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    println!("cargo:rustc-link-arg=-T{dir}/../monitor/link.ld");
    println!("cargo:rerun-if-changed={dir}/../monitor/link.ld");
}
