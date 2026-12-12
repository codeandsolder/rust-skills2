#[test]
fn style_is_still_strict() {
    let value = "1".parse::<u8>().unwrap();
    const EXPECTED: u8 = 1;
    assert_eq!(value, EXPECTED);
}

#[test]
fn unsafe_documentation_is_still_strict() {
    let value = 1_u8;
    let read = unsafe { std::ptr::read(&raw const value) };
    assert_eq!(read, value);
}

#[test]
#[expect(clippy::items_after_statements, reason = "intentionally stale fixture")]
fn stale_expectation_is_still_strict() {
    assert_eq!("1".parse::<u8>().unwrap(), 1);
}

/// Returns the supplied value.
pub unsafe fn missing_safety_documentation(value: u8) -> u8 {
    value
}
