//
//  Fold.swift
//  VoiceAgentApp
//
//  Where a folded iPhone Duo's hinge runs through a view, so content can sit on either side of it.
//

import SwiftUI

// MARK: - Fold

/// The active fold across a view, from its reserved regions (iOS 27.1): none (closed, open flat, or any phone
/// without a fold), a vertical one splitting the view into leading and trailing parts (held like a book), or a
/// horizontal one splitting it into top and bottom (propped like a laptop). The range is the fold's own span in the
/// view's coordinates, margins included, so content kept outside it is clear of the curve.
nonisolated enum Fold: Equatable {
    case none
    case vertical(ClosedRange<CGFloat>)
    case horizontal(ClosedRange<CGFloat>)

    /// The fold across the view `proxy` measures.
    init(_ proxy: GeometryProxy) {
        self = .none
        #if compiler(>=6.4)
        guard #available(iOS 27.1, *) else { return }
        let regions = proxy.reservedRegions(kind: .division, options: [], layoutDirectionBehavior: .mirrors)
        guard let fold = regions.first(where: { $0.isActive && !$0.frame.isEmpty }) else { return }
        let frame = fold.frame
        let size = proxy.size
        if frame.height >= frame.width {
            guard frame.minX > 0, frame.maxX < size.width else { return }
            self = .vertical(frame.minX...frame.maxX)
        } else {
            guard frame.minY > 0, frame.maxY < size.height else { return }
            self = .horizontal(frame.minY...frame.maxY)
        }
        #endif
    }

    var isVertical: Bool {
        if case .vertical = self { true } else { false }
    }
}
