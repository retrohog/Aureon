import Foundation
import CoreGraphics

func recapPageTests() -> [(String, TestFn)] {
    let t = RecapPageTests()
    return [("recap.cable", t.cableStaysInItsBox)]
}

struct RecapPageTests {
    func cableStaysInItsBox() {
        let months = [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 1]
        for (size, dac) in [(CGSize(width: 560, height: 286), CGFloat(118)), (CGSize(width: 1148, height: 331), CGFloat(158))] {
            for through in [0, 5, 11] {
                let c = RecapCable.make(months, size: size, dacWidth: dac, through: through)
                expect(c.points.count == 12 && zip(c.points, c.points.dropFirst()).allSatisfy { $1.x > $0.x }, "one x per month, left to right")
                expect(zip(c.points, c.points.dropFirst()).prefix(through).allSatisfy { $1.y < $0.y }, "a rising month is a higher point")
                expect(c.points.dropFirst(through + 1).allSatisfy { $0.y == c.plugY }, "months to come run flat")
                expect(c.plugStart > c.points[11].x && c.plugEnd + dac <= size.width, "the plug and the DAC come after December")
                for path in [c.lit, c.dim] where !path.isEmpty {
                    let b = path.boundingBoxOfPath
                    expect(b.minX >= -20 && b.maxX <= size.width && b.minY >= 0 && b.maxY <= size.height, "inside the box: \(b)")
                }
            }
        }
    }
}
