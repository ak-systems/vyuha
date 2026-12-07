/// True when version `a` is later than `b`, comparing the dotted numbers one
/// by one ("0.10.0" is later than "0.9.2"; a leading "v" is ignored; a
/// missing part counts as 0). Anything that is not a number counts as 0.
public func isVersion(_ a: String, newerThan b: String) -> Bool {
    func parts(_ version: String) -> [Int] {
        version.drop { $0 == "v" || $0 == "V" }.split(separator: ".").map { Int($0) ?? 0 }
    }
    let x = parts(a), y = parts(b)
    for index in 0..<max(x.count, y.count) {
        let (left, right) = (index < x.count ? x[index] : 0, index < y.count ? y[index] : 0)
        if left != right { return left > right }
    }
    return false
}
