import LyktaCore
import Testing

@Test func keepingOnlyCopiesPathsPresentOnBothSides() throws {
    let proposed = try json(#"{"nested":{"one":1,"stays":2},"items":[0,1]}"#)
    let current = try json(#"{"nested":{"one":9,"missing":3},"items":[7,8]}"#)
    let expected = try json(#"{"nested":{"one":9,"stays":2},"items":[0,8]}"#)
    #expect(proposed.keeping(["nested.one", "items.1", "nested.missing", "nested.stays"], from: current) == expected)
}
