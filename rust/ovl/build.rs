// Every overlay bin links with the C overlays' script: entry first,
// the 1 KB cap, the no-.data/.bss ASSERT.
fn main() {
    let dir = std::env::var("CARGO_MANIFEST_DIR").unwrap();
    println!("cargo:rustc-link-arg=-T{dir}/../../overlays/link.ld");
    println!("cargo:rerun-if-changed={dir}/../../overlays/link.ld");
}
