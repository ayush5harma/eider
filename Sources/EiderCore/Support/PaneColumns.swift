/// How many columns of cards a page shows.
public enum PaneColumns {
    /// As many columns of at least `minimum` points as `width` holds, but
    /// never more than `items` (a lone card takes the whole width) and never
    /// fewer than one.
    public static func count(width: Double, minimum: Double, spacing: Double, items: Int) -> Int {
        let fitting = Int((width + spacing) / (minimum + spacing))
        return max(1, min(fitting, items))
    }
}
