// A library next to the binary, both reading the build script's env: the
// pipelined fork builds them as two units, and both need the script's output.
pub fn bananas() -> &'static str {
    env!("BANANA_AS")
}
