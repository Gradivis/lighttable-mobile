import CoreGraphics

/// A named arrangement of cells, each a rect in fractions of the content area (inside the border), top-left origin.
/// The orientation names the canvas the layout is made for: its grid gives cells nearest to square on that canvas.
public struct CollageLayout: Identifiable, Equatable, Sendable {
    public enum Orientation: String, CaseIterable, Codable, Sendable { case portrait, landscape, square }

    public let id: String
    public let orientation: Orientation
    public let defaultAspect: CollageAspect
    public let cells: [CGRect]

    public static func named(_ id: String) -> CollageLayout? { all.first { $0.id == id } }

    /// Columns x rows for the portrait, landscape and square variant of each family.
    private static let grids: [(family: String, variants: [(columns: Int, rows: Int)])] = [
        ("diptych", [(1, 2), (2, 1), (2, 1)]),
        ("triptych", [(1, 3), (3, 1), (3, 1)]),
        ("grid4", [(2, 2), (2, 2), (2, 2)]),
        ("grid6", [(2, 3), (3, 2), (3, 2)]),
        ("grid9", [(3, 3), (3, 3), (3, 3)]),
        ("grid12", [(3, 4), (4, 3), (4, 3)]),
    ]

    public static let all: [CollageLayout] = grids.flatMap { entry -> [CollageLayout] in
        zip(Orientation.allCases, entry.variants).map { orientation, size -> CollageLayout in
            grid(id: "\(entry.family)-\(orientation.rawValue)", orientation: orientation, columns: size.columns, rows: size.rows)
        }
    }

    private static func grid(id: String, orientation: Orientation, columns: Int, rows: Int) -> CollageLayout {
        let aspect: CollageAspect = switch orientation {
        case .portrait: .portrait4x5
        case .landscape: .landscape3x2
        case .square: .square
        }
        let cells = (0..<rows).flatMap { row in
            (0..<columns).map { column in
                CGRect(x: Double(column) / Double(columns), y: Double(row) / Double(rows),
                       width: 1 / Double(columns), height: 1 / Double(rows))
            }
        }
        return CollageLayout(id: id, orientation: orientation, defaultAspect: aspect, cells: cells)
    }
}
