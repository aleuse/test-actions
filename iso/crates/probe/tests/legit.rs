#[test]
fn legit_renders_a_number() {
    assert_eq!(iso_probe::render(42), "42");
}
