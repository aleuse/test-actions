pub fn render(n: u32) -> String {
    let mut buf = itoa::Buffer::new();
    buf.format(n).to_string()
}
