pub fn is_ident_start(c: char) -> bool {
    unicode_ident::is_xid_start(c)
}

#[cfg(feature = "fancy")]
pub fn words(s: &str) -> smallvec::SmallVec<[&str; 4]> {
    s.split(' ').collect()
}

#[cfg(feature = "serde")]
#[derive(serde::Serialize)]
pub struct Greeting<'a> {
    pub to: &'a str,
}
