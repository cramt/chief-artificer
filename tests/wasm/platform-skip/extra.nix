# fsevents is an optional, darwin-only dependency: pnpm skips it on Linux,
# and browserslist loses the dependency on it.
{
  target = {
    os = "linux";
    cpu = "x64";
    libc = "glibc";
    nodeVersion = "22.0.0";
  };
}
