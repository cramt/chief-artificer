fn main() -> anyhow::Result<()> {
    assert_eq!(app::bananas(), env!("BANANA_AS"));
    let words = base::words("hello from nix");
    let json = serde_json::to_string(&base::Greeting { to: words[2] })?;
    let mut buf = fmt_int::Buffer::new();
    let pid_ok = unsafe { libc::getpid() } > 0;
    println!(
        "{json} {} {} {pid_ok} {} {}",
        buf.format(words.len()),
        app::bananas(),
        memchr::memchr(b'x', b"nix").is_some(),
        base::is_ident_start('n')
    );
    Ok(())
}
