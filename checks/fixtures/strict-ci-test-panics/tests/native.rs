#[test]
fn native_panic_policy_applies_to_integration_tests() {
    let parsed = "11".parse::<usize>().expect("literal integer parses");
    assert_eq!(parsed, 11);
    assert_eq!("7".parse::<usize>().unwrap(), 7);
    if parsed == 0 {
        panic!("unexpected zero");
    }
}
