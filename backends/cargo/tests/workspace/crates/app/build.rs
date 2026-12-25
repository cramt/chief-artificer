fn main() {
    let hits = memchr::memchr_iter(b'a', b"banana").count();
    println!("cargo:rustc-env=BANANA_AS={hits}");
}
