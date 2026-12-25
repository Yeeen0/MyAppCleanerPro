import Foundation

/// Squarified treemap: rectangles whose areas are proportional to the values and as close to squares as possible.
public enum TreemapLayout {
    public struct Rect: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public var area: Double { width * height }

        public func contains(x px: Double, y py: Double) -> Bool {
            px >= x && px < x + width && py >= y && py < y + height
        }
    }

    /// - Parameter values: must be sorted from largest to smallest.
    /// - Returns: one rectangle per value, in the same order. Non-positive values get an empty rectangle.
    public static func squarify(_ values: [Double], in bounds: Rect) -> [Rect] {
        let empty = Rect(x: bounds.x, y: bounds.y, width: 0, height: 0)
        var result = [Rect](repeating: empty, count: values.count)
        let positive = values.indices.filter { values[$0] > 0 && values[$0].isFinite }
        let total = positive.reduce(0.0) { $0 + values[$1] }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return result }

        let scale = bounds.area / total
        var free = bounds
        var next = 0
        while next < positive.count {
            let side = min(free.width, free.height)
            var row: [Int] = []
            var sum = 0.0
            var largest = 0.0
            var smallest = Double.infinity
            var worst = Double.infinity
            while next < positive.count {
                let area = values[positive[next]] * scale
                let newSum = sum + area
                let newLargest = max(largest, area)
                let newSmallest = min(smallest, area)
                let ratio = max(
                    side * side * newLargest / (newSum * newSum),
                    newSum * newSum / (side * side * newSmallest)
                )
                if !row.isEmpty && ratio > worst { break }
                row.append(positive[next])
                (sum, largest, smallest, worst) = (newSum, newLargest, newSmallest, ratio)
                next += 1
            }

            let thickness = side > 0 ? sum / side : 0
            var offset = 0.0
            for index in row {
                let length = thickness > 0 ? values[index] * scale / thickness : 0
                result[index] = free.width >= free.height
                    ? Rect(x: free.x, y: free.y + offset, width: thickness, height: length)
                    : Rect(x: free.x + offset, y: free.y, width: length, height: thickness)
                offset += length
            }
            if free.width >= free.height {
                free.x += thickness
                free.width = max(0, free.width - thickness)
            } else {
                free.y += thickness
                free.height = max(0, free.height - thickness)
            }
        }
        return result
    }
}

/// Safe ancestor path builder for disk explorer breadcrumbs.
/// Avoids macOS `URL(fileURLWithPath: "/").deletingLastPathComponent()` returning `/..` forever.
public enum DiskPathBreadcrumbs {
    public static func urls(for url: URL) -> [URL] {
        let components = url.standardizedFileURL.pathComponents
        guard !components.isEmpty else { return [URL(fileURLWithPath: "/")] }
        var result: [URL] = []
        var current = URL(fileURLWithPath: "/")
        result.append(current)
        for component in components where component != "/" && !component.isEmpty {
            current = current.appendingPathComponent(component)
            result.append(current)
        }
        return result
    }
}
