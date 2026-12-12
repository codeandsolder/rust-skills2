#[test]
fn native_panic_policy_applies_to_integration_tests() {
    let parsed = "11".parse::<usize>().expect("literal integer parses");
    assert_eq!(parsed, 11);
    assert_eq!("7".parse::<usize>().unwrap(), 7);
}

#[test]
#[should_panic(expected = "intentional test panic")]
fn native_panic_policy_allows_explicit_panic() {
    panic!("intentional test panic");
}
