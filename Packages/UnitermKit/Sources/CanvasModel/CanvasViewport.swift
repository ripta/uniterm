import CoreGraphics

/// The user's view of a scene: the extent fitted to the pane with its aspect ratio kept, then the
/// user's zoom and pan on top. The pane's coordinates have their origin at the top left and y
/// growing down, as the scene's do.
public struct CanvasViewport: Equatable, Sendable {
  /// How far the user zoomed past the fit. One is the fit.
  public private(set) var zoom: Double = 1

  /// How far the user dragged the scene, in pane points.
  public private(set) var pan = CGPoint.zero

  public static let zoomRange: ClosedRange<Double> = 0.1...40

  public init() {}

  /// The scale that fits `extent` inside `size` whole, the same along both axes.
  public static func fitScale(extent: CanvasSize, in size: CGSize) -> Double {
    guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0 else { return 1 }

    return min(size.width / extent.width, size.height / extent.height)
  }

  /// Scene coordinates to pane coordinates. At a zoom of one and no pan, the extent sits centered
  /// in the pane and touches two of its edges.
  public func transform(extent: CanvasSize, in size: CGSize) -> CGAffineTransform {
    let scale = Self.fitScale(extent: extent, in: size) * zoom
    let x = (size.width - extent.width * scale) / 2 + pan.x
    let y = (size.height - extent.height * scale) / 2 + pan.y

    return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y)
  }

  /// The scene point under a pane point.
  public func scenePoint(at point: CGPoint, extent: CanvasSize, in size: CGSize) -> CGPoint {
    point.applying(transform(extent: extent, in: size).inverted())
  }

  public mutating func drag(by delta: CGVector) {
    pan.x += delta.dx
    pan.y += delta.dy
  }

  /// Zooms by `factor` about a pane point, so the scene point under it stays under it. The zoom
  /// stays inside `zoomRange`.
  public mutating func zoom(
    by factor: Double, about point: CGPoint, extent: CanvasSize, in size: CGSize
  ) {
    guard factor.isFinite, factor > 0 else { return }

    let anchor = scenePoint(at: point, extent: extent, in: size)
    let next = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)

    guard next != zoom else { return }

    zoom = next

    let moved = anchor.applying(transform(extent: extent, in: size))

    pan.x += point.x - moved.x
    pan.y += point.y - moved.y
  }

  /// Back to the fit: no zoom and no pan.
  public mutating func reset() {
    zoom = 1
    pan = .zero
  }
}
