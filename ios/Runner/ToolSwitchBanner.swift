import CoreText
import UIKit

/// A single, touch-through status icon owned by the visible Flutter host view.
final class NotesToolSwitchBanner: UIView {
  static let asset = "packages/lucide_icons_flutter/assets/lucide.ttf"
  private let material = UIVisualEffectView()
  let icon = UILabel()
  private var dismissal: DispatchWorkItem?
  private var generation = 0
  private var hostConstraints: [NSLayoutConstraint] = []
  private var reduceTransparency: Bool { UIAccessibility.isReduceTransparencyEnabled }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    translatesAutoresizingMaskIntoConstraints = false
    material.translatesAutoresizingMaskIntoConstraints = false
    material.layer.cornerRadius = 12
    material.layer.cornerCurve = .continuous
    material.clipsToBounds = true
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      material.cornerConfiguration = .corners(radius: 12)
    }
    #endif
    addSubview(material)
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.textAlignment = .center
    icon.isAccessibilityElement = false
    material.contentView.addSubview(icon)
    NSLayoutConstraint.activate([
      material.leadingAnchor.constraint(equalTo: leadingAnchor),
      material.trailingAnchor.constraint(equalTo: trailingAnchor),
      material.topAnchor.constraint(equalTo: topAnchor),
      material.bottomAnchor.constraint(equalTo: bottomAnchor),
      icon.centerXAnchor.constraint(equalTo: material.contentView.centerXAnchor),
      icon.centerYAnchor.constraint(equalTo: material.contentView.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 32),
      icon.heightAnchor.constraint(equalToConstant: 32),
      widthAnchor.constraint(equalToConstant: 60),
      heightAnchor.constraint(equalToConstant: 52),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func request(_ arguments: Any?) -> (glyph: String, label: String, dark: Bool)? {
    guard let args = arguments as? [String: Any],
          let number = args["codePoint"] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
          number.doubleValue > 0, number.doubleValue <= 0x10FFFF,
          let scalar = UnicodeScalar(number.uint32Value),
          !CharacterSet.controlCharacters.contains(scalar),
          let label = args["label"] as? String, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          label.count <= 80, label.rangeOfCharacter(from: .controlCharacters) == nil,
          let darkNumber = args["dark"] as? NSNumber,
          CFGetTypeID(darkNumber) == CFBooleanGetTypeID() else { return nil }
    return (String(scalar), label, darkNumber.boolValue)
  }

  /// Read the actual font's PostScript name rather than assuming its family.
  static func lucideFont(assetKey: String) -> UIFont? {
    guard let url = Bundle.main.url(forResource: assetKey, withExtension: nil),
          let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
          let descriptor = descriptors.first else { return nil }
    // Registration may already have been performed by Flutter or a prior show.
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    let font = CTFontCreateWithFontDescriptor(descriptor, 26, nil)
    return UIFont(name: CTFontCopyPostScriptName(font) as String, size: 26)
  }

  @discardableResult
  func show(in host: UIView, glyph: String, label: String, dark: Bool,
            font: UIFont, duration: TimeInterval = 1.0) -> Bool {
    guard UIApplication.shared.applicationState == .active,
          host.window != nil, !host.isHidden, host.alpha > 0 else { return false }
    generation += 1
    let current = generation
    dismissal?.cancel()
    overrideUserInterfaceStyle = dark ? .dark : .light
    icon.font = font
    icon.text = glyph
    icon.textColor = .label
    accessibilityLabel = label
    let entering = superview !== host
    if entering {
      hide(animated: false)
      host.addSubview(self)
      hostConstraints = [
        centerXAnchor.constraint(equalTo: host.safeAreaLayoutGuide.centerXAnchor),
        topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 8),
      ]
      NSLayoutConstraint.activate(hostConstraints)
      host.layoutIfNeeded()
      icon.alpha = 0
      transform = offscreenTransform()
    }
    // hide() above invalidates older completions; take the final generation now.
    let visibleGeneration = entering ? generation : current
    host.bringSubviewToFront(self)
    let effect = makeEffect()
    material.backgroundColor = reduceTransparency ? .secondarySystemBackground : .clear
    UIView.animate(withDuration: 0.32, delay: 0,
                   options: [.beginFromCurrentState, .curveEaseOut]) {
      // UIVisualEffectView and its ancestors must remain fully opaque.
      // Animate the material itself; only the glyph can cross-fade.
      self.icon.alpha = 1
      self.transform = .identity
      self.material.effect = effect
    }
    UIAccessibility.post(notification: .announcement, argument: label)
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.generation == visibleGeneration else { return }
      self.hide(animated: true)
    }
    dismissal = work
    DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    return true
  }

  func hide(animated: Bool = true) {
    generation += 1
    let current = generation
    dismissal?.cancel()
    dismissal = nil
    guard superview != nil else { return }
    let finish = {
      guard self.generation == current else { return }
      NSLayoutConstraint.deactivate(self.hostConstraints)
      self.hostConstraints = []
      self.removeFromSuperview()
      self.material.effect = nil
    }
    guard animated else {
      layer.removeAllAnimations()
      material.layer.removeAllAnimations()
      finish()
      return
    }
    UIView.animate(withDuration: 0.24, delay: 0,
                   options: [.beginFromCurrentState, .curveEaseIn], animations: {
      self.icon.alpha = 0
      self.transform = self.offscreenTransform()
      self.material.effect = nil
    }, completion: { _ in finish() })
  }

  private func offscreenTransform() -> CGAffineTransform {
    // Include the top safe area, so the entire icon starts above the host.
    CGAffineTransform(translationX: 0, y: -(center.y + bounds.height / 2 + 8))
  }

  private func makeEffect() -> UIVisualEffect? {
    guard !reduceTransparency else { return nil }
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) { return UIGlassEffect(style: .regular) }
    #endif
    return UIBlurEffect(style: .systemMaterial)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil, superview != nil { hide(animated: false) }
  }

  deinit { dismissal?.cancel() }
}
