/// Returns the fixture value.
#[must_use = "the returned fixture value is the result"]
pub const fn value() -> u8 {
    1
}

#[cfg(test)]
mod tests {
    #[test]
    fn strict_member_must_not_unwrap() {
        let value = "1".parse::<u8>();
        assert_eq!(value.unwrap(), 1);
    }
}
