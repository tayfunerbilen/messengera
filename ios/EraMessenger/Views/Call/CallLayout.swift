import SwiftUI

/// Where the parts of the call screen stand, in the coordinates of the whole window.
struct CallLayout: Equatable {
    /// The pictures or the mascot, when they have a side of their own. It reaches to the edges of the window.
    var aside: CGRect?
    /// Name, question and buttons, inside the safe area.
    var column: CGRect
    /// Little height: smaller buttons.
    var isLow: Bool
    /// Between the column and what stands in it. The room beside a status bar at the side is enough.
    var margin: CGFloat

    /// Room for four buttons and a question beside a picture.
    static let columnWidth: CGFloat = 360

    /// `fold`: the hinge of a half open iPhone Duo. Nothing lies on it.
    init(window: CGSize, insets: EdgeInsets, fold: CGRect? = nil, hasPictures: Bool) {
        var rest = CGRect(origin: .zero, size: window)
        if let fold, fold.height >= fold.width {
            aside = CGRect(x: 0, y: 0, width: fold.minX, height: window.height)
            rest = CGRect(x: fold.maxX, y: 0, width: window.width - fold.maxX, height: window.height)
        } else if let fold {
            aside = CGRect(x: 0, y: 0, width: window.width, height: fold.minY)
            rest = CGRect(x: 0, y: fold.maxY, width: window.width, height: window.height - fold.maxY)
        } else if hasPictures, window.width > window.height, window.width >= Self.columnWidth + 240 {
            let width = Self.columnWidth + insets.trailing
            aside = CGRect(x: 0, y: 0, width: window.width - width, height: window.height)
            rest = CGRect(x: window.width - width, y: 0, width: width, height: window.height)
        }
        let isBeside = rest.minX > 0, top = rest.minY > 0 ? 0 : insets.top
        // The folded iPhone Duo has its status bar at one side. The same room on the other one keeps the column in the middle.
        let side = max(insets.leading, insets.trailing)
        column = CGRect(x: rest.minX + (isBeside ? 0 : side), y: rest.minY + top,
                        width: rest.width - (isBeside ? insets.trailing : 2 * side), height: rest.height - top - insets.bottom)
        isLow = rest.height < 700
        margin = !isBeside && side > Space.xl ? 0 : Space.xl
    }

    /// Too low for two rows of buttons.
    var isFlat: Bool { column.height < 500 }
}

extension GeometryProxy {
    /// Only while the device is half open.
    var fold: CGRect? {
        if #available(iOS 27.1, *) { reservedRegions(kind: .division).first?.frame } else { nil }
    }
}
