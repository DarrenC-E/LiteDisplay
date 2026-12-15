// LiteDisplay — tiny native brightness tool for the MacBook Pro XDR panel.
// One slider: software dim → hardware brightness → XDR boost (nits readout).
// Plus a warmth (blue-light) slider. Menu bar only, no dependencies.
import AppKit
import Metal
import QuartzCore
import ServiceManagement

// MARK: - Private DisplayServices (hardware brightness of the built-in panel)

private final class DisplayServices {
    typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private func sym<T>(_ name: String) -> T? {
        guard let h = handle, let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    private lazy var getFn: Get? = sym("DisplayServicesGetBrightness")
    private lazy var setFn: Set? = sym("DisplayServicesSetBrightness")
    var available: Bool { getFn != nil && setFn != nil }
    func get(_ id: CGDirectDisplayID) -> Float? {
        var v: Float = 0
        guard let f = getFn, f(id, &v) == 0 else { return nil }
        return v
    }
    func set(_ id: CGDirectDisplayID, _ v: Float) { _ = setFn?(id, max(0, min(1, v))) }
}

// MARK: - EDR overlay: a 2×2 px HDR-white patch that makes macOS open up XDR headroom

private final class EDROverlay {
    private var window: NSWindow?
    private let queue: MTLCommandQueue?
    private let device = MTLCreateSystemDefaultDevice()
    init() { queue = device?.makeCommandQueue() }

    func show(on screen: NSScreen) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 2, height: 2),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.ignoresMouseEvents = true
            w.isOpaque = true
            w.hasShadow = false
            w.sharingType = .none
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
            v.wantsLayer = true
            let layer = CAMetalLayer()
            layer.device = device
            layer.pixelFormat = .rgba16Float
            layer.wantsExtendedDynamicRangeContent = true
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            layer.framebufferOnly = true
            layer.drawableSize = CGSize(width: 2, height: 2)
            v.layer = layer
            w.contentView = v
            window = w
        }
        guard let w = window else { return }
        if !w.isVisible {
            w.setFrame(NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 2, height: 2), display: false)
            w.orderFrontRegardless()
            render(headroom: Double(min(screen.maximumPotentialExtendedDynamicRangeColorComponentValue, 16)))
        }
    }

    func hide() { window?.orderOut(nil); window = nil }

    private func render(headroom: Double) {
        guard let layer = window?.contentView?.layer as? CAMetalLayer,
              let q = queue, let drawable = layer.nextDrawable() else { return }
        let pd = MTLRenderPassDescriptor()
        pd.colorAttachments[0].texture = drawable.texture
        pd.colorAttachments[0].loadAction = .clear
        pd.colorAttachments[0].storeAction = .store
        pd.colorAttachments[0].clearColor = MTLClearColor(red: headroom, green: headroom, blue: headroom, alpha: 1)
        guard let cb = q.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pd) else { return }
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

// MARK: - Black click-through overlay for the deepest dimming (the gamma table alone can't go as dark)

private final class DimOverlay {
    private var window: NSWindow?
    func set(alpha: Double, on screen: NSScreen) {
        guard alpha > 0.001 else { hide(); return }
        if window == nil {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) - 1)
            w.ignoresMouseEvents = true; w.isOpaque = false; w.hasShadow = false
            w.backgroundColor = .black; w.sharingType = .none
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window = w
        }
        window?.setFrame(screen.frame, display: false)
        window?.alphaValue = CGFloat(alpha)
        window?.orderFrontRegardless()
    }
    func hide() { window?.orderOut(nil); window = nil }
}

// MARK: - Engine: target nits → hardware + gamma + overlay

private final class Engine {
    // The slider is even in nits: far left = 0 (really 0.01, true black would strand you), far right = max boost.
    let sdrPeakNits = 500.0      // M1 Pro 14"/16" SDR full brightness
    let minNits = 1.0            // panel minimum before software dimming
    let floorNits = 0.01

    private let ds = DisplayServices()
    private let overlay = EDROverlay()
    private let dimOverlay = DimOverlay()
    let gammaFloor = 0.35   // encoded value below which the black overlay takes over
    private let defaults = UserDefaults.standard
    private(set) var lastHW: Float = -1
    private var lastApply = Date.distantPast
    /// Fired when the level changes from outside the slider (keys, Control Center) so open UI can follow live.
    var onExternalChange: (() -> Void)?

    var nits: Double { didSet { defaults.set(nits, forKey: "nits") } }
    var warmth: Double { didSet { defaults.set(warmth, forKey: "warmth") } }
    /// Dimify-style extra dim, 0…1 (black overlay on top of whatever brightness is set).
    var extraDim: Double { didSet { defaults.set(extraDim, forKey: "extraDim") } }
    var dimFactor: Double { 1 - 0.95 * extraDim }   // encoded multiplier, 1 → 0.05
    var maxBoost: Double { didSet { defaults.set(maxBoost, forKey: "maxBoost"); nits = min(nits, maxNits) } }
    var maxNits: Double { sdrPeakNits * maxBoost }
    var estimatedNits: Double { nits * pow(dimFactor, 2.2) }

    /// Slider position 0…1, even in nits.
    var level: Double {
        get { nits / maxNits }
        set { nits = max(floorNits, min(maxNits, newValue * maxNits)) }
    }

    let displayID: CGDirectDisplayID

    init() {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        displayID = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
        warmth = defaults.double(forKey: "warmth")
        extraDim = min(0.8, defaults.double(forKey: "extraDim"))   // never launch stranded in the dark
        let mb = defaults.double(forKey: "maxBoost")
        maxBoost = mb >= 1 ? mb : 1.6
        if defaults.object(forKey: "nits") != nil {
            nits = max(5, min(500 * maxBoost, defaults.double(forKey: "nits")))   // always launch visible
        } else {
            nits = 1 + Double(ds.get(displayID) ?? 0.8) * 499
        }
    }

    var screen: NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID }
    }

    // target nits → (hardware 0…1, encoded software dim 0…1, boost ≥1)
    func split(_ n: Double) -> (hw: Double, soft: Double, boost: Double) {
        if n >= sdrPeakNits { return (1, 1, n / sdrPeakNits) }
        if n >= minNits { return ((n - minNits) / (sdrPeakNits - minNits), 1, 1) }
        // Below the panel minimum: dim in light, then convert to the encoded value the gamma table scales.
        return (0, pow(max(n, floorNits) / minNits, 1 / 2.2), 1)
    }

    static func nitsText(_ n: Double) -> String { n < 0.05 ? "0" : n < 10 ? String(format: "%.1f", n) : "\(Int(n.rounded()))" }

    /// Brightness keys: steps are proportional (fine at the dark end, coarser up high).
    func stepKey(up: Bool, fine: Bool) {
        let k = fine ? 1.08 : 1.3
        nits = up ? min(maxNits, nits * k + (nits < 1 ? 0.05 : 0)) : max(floorNits, nits / k)
        apply()
        onExternalChange?()
    }

    func apply() {
        lastApply = Date()
        let s = split(nits)
        ds.set(displayID, Float(s.hw))
        lastHW = Float(s.hw)
        let soft = max(s.soft * dimFactor, 0.05)
        let gammaSoft = max(soft, gammaFloor)
        let f = Float(gammaSoft * s.boost)
        // Warmth: pull blue harder than green (≈6500K → ≈3500K at 100%).
        let g = f * Float(1 - 0.22 * warmth), b = f * Float(1 - 0.52 * warmth)
        // The formula API clamps (and fails) above 1.0; the table API accepts >1 on XDR panels.
        let n = 256
        var rt = [CGGammaValue](repeating: 0, count: n), gt = rt, bt = rt
        for i in 0..<n { let x = Float(i) / Float(n - 1); rt[i] = x * f; gt[i] = x * g; bt[i] = x * b }
        CGSetDisplayTransferByTable(displayID, UInt32(n), &rt, &gt, &bt)
        if let scr = screen { dimOverlay.set(alpha: 1 - soft / gammaSoft, on: scr) }
        if s.boost > 1.001, let scr = screen { overlay.show(on: scr) }
        else if nits < sdrPeakNits * 0.9 { overlay.hide() }   // hysteresis: no flicker at the boundary
    }

    /// Normal range follows Control Center / auto-brightness; dim and boost ranges hold the panel where we put it.
    func syncFromHardware() {
        guard Date().timeIntervalSince(lastApply) > 1.2, let hw = ds.get(displayID), lastHW >= 0, abs(hw - lastHW) > 0.02 else { return }
        if nits >= minNits && nits <= sdrPeakNits {
            nits = minNits + Double(hw) * (sdrPeakNits - minNits)
            apply()
            onExternalChange?()
        } else {
            ds.set(displayID, lastHW)
        }
    }

    /// After wake / display change macOS drops our gamma + overlay: rebuild both.
    func reapply() { overlay.hide(); dimOverlay.hide(); apply() }

    func reset() { nits = 250; warmth = 0; extraDim = 0; apply() }
    func restoreSystem() { overlay.hide(); dimOverlay.hide(); CGDisplayRestoreColorSyncSettings() }

    func probe() {
        print("display id:", displayID, "builtin:", CGDisplayIsBuiltin(displayID) != 0)
        print("DisplayServices available:", ds.available, "hw brightness:", ds.get(displayID) ?? -1)
        if let s = screen {
            print("EDR headroom now:", s.maximumExtendedDynamicRangeColorComponentValue,
                  "potential:", s.maximumPotentialExtendedDynamicRangeColorComponentValue)
        }
        print("metal device:", MTLCreateSystemDefaultDevice()?.name ?? "none")
    }
}

// MARK: - Brightness OSD (replaces the native one, which can't show dim/boost)

private final class HUD {
    private let panel: NSPanel
    private let fill = NSView(), track = NSView(), label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private let barW: CGFloat = 164
    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 64),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true; panel.hasShadow = true; panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let bounds = panel.contentRect(forFrameRect: panel.frame)
        let content = NSView(frame: bounds)
        let icon = NSImageView(frame: NSRect(x: 16, y: 20, width: 24, height: 24))
        icon.image = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: "Brightness")
        icon.contentTintColor = .labelColor
        track.frame = NSRect(x: 52, y: 38, width: barW, height: 6)
        track.wantsLayer = true; track.layer?.cornerRadius = 3
        fill.frame = NSRect(x: 52, y: 38, width: 0, height: 6)
        fill.wantsLayer = true; fill.layer?.cornerRadius = 3
        label.frame = NSRect(x: 52, y: 14, width: barW, height: 16)
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); label.textColor = .labelColor
        for v in [icon, track, fill, label] { content.addSubview(v) }
        if #available(macOS 26.0, *) {
            // Liquid Glass: system material that adapts to what is behind it (light or dark).
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = 20
            glass.contentView = content
            panel.contentView = glass
        } else {
            let fx = NSVisualEffectView(frame: bounds)
            fx.material = .hudWindow; fx.state = .active; fx.wantsLayer = true
            fx.layer?.cornerRadius = 16; fx.layer?.masksToBounds = true
            fx.addSubview(content)
            panel.contentView = fx
        }
    }
    /// Bar colours follow light/dark glass instead of being fixed white.
    private func updateBarColors() {
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            track.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.25).cgColor
            fill.layer?.backgroundColor = NSColor.labelColor.cgColor
        }
    }
    func show(level: Double, nits: Double, on screen: NSScreen?) {
        updateBarColors()
        fill.frame.size.width = barW * CGFloat(level)
        label.stringValue = "≈ \(Engine.nitsText(nits)) nits"
        if let f = (screen ?? NSScreen.main)?.frame {
            panel.setFrameOrigin(NSPoint(x: f.midX - 120, y: f.minY + 90))
        }
        hideWork?.cancel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let w = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; self?.panel.animator().alphaValue = 0 },
                                                 completionHandler: { self?.panel.orderOut(nil) })
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: w)
    }
}

// MARK: - Menu UI

private final class SliderRow: NSView {
    let title = NSTextField(labelWithString: "")
    let value = NSTextField(labelWithString: "")
    let slider = NSSlider()
    var onChange: ((Double) -> Void)?
    init(name: String, min: Double, max: Double) {
        super.init(frame: NSRect(x: 0, y: 0, width: 270, height: 50))
        title.stringValue = name
        title.font = .systemFont(ofSize: 12, weight: .medium)
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        slider.minValue = min; slider.maxValue = max
        slider.isContinuous = true
        slider.target = self; slider.action = #selector(changed)
        for v in [title, value, slider] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            value.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            slider.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { onChange?(slider.doubleValue) }
}

private func keyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info = info else { return Unmanaged.passUnretained(event) }
    let d = Unmanaged<AppDelegate>.fromOpaque(info).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = d.tap { CGEvent.tapEnable(tap: t, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
        return Unmanaged.passUnretained(event)
    }
    let keyCode = (ns.data1 & 0xFFFF0000) >> 16
    let flags = ns.data1 & 0x0000FFFF
    guard keyCode == 2 || keyCode == 3 else { return Unmanaged.passUnretained(event) }   // brightness up / down
    if ((flags & 0xFF00) >> 8) == 0xA {   // key down (incl. auto-repeat)
        d.brightnessKey(up: keyCode == 2, fine: ns.modifierFlags.contains([.shift, .option]))
    }
    return nil   // swallow so the native (limited) brightness doesn't also move
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let engine = Engine()
    var item: NSStatusItem!
    let brightnessRow = SliderRow(name: "Brightness", min: 0, max: 1)
    let dimRow = SliderRow(name: "Extra dim", min: 0, max: 1)
    let warmthRow = SliderRow(name: "Warmth", min: 0, max: 1)
    var boostItems: [NSMenuItem] = []
    var loginItem: NSMenuItem!
    var keysItem: NSMenuItem!
    var tap: CFMachPort?
    let hud = HUD()

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "LiteDisplay")
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false

        let head = NSMenuItem(title: "Built-in display", action: nil, keyEquivalent: ""); head.isEnabled = false
        menu.addItem(head)
        let b = NSMenuItem(); b.view = brightnessRow; menu.addItem(b)
        let d = NSMenuItem(); d.view = dimRow; menu.addItem(d)
        let w = NSMenuItem(); w.view = warmthRow; menu.addItem(w)
        dimRow.onChange = { [unowned self] v in engine.extraDim = v; engine.apply(); refresh(dragging: true) }
        brightnessRow.onChange = { [unowned self] v in engine.level = v; engine.apply(); refresh(dragging: true) }
        warmthRow.onChange = { [unowned self] v in engine.warmth = v; engine.apply(); refresh(dragging: true) }
        menu.addItem(.separator())

        let boostMenu = NSMenu()
        for v in [1.2, 1.4, 1.6, 1.8, 2.0] {
            let m = NSMenuItem(title: "\(v)×  (≈\(Int(engine.sdrPeakNits * v)) nits)", action: #selector(setBoost(_:)), keyEquivalent: "")
            m.target = self; m.representedObject = v
            boostMenu.addItem(m); boostItems.append(m)
        }
        let bs = NSMenuItem(title: "Max XDR boost", action: nil, keyEquivalent: ""); bs.submenu = boostMenu
        menu.addItem(bs)
        loginItem = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: ""); loginItem.target = self
        menu.addItem(loginItem)
        keysItem = NSMenuItem(title: "Enable brightness keys…", action: #selector(openAccessibility), keyEquivalent: ""); keysItem.target = self
        menu.addItem(keysItem)
        let r = NSMenuItem(title: "Reset", action: #selector(reset), keyEquivalent: ""); r.target = self; menu.addItem(r)
        menu.addItem(.separator())
        let q = NSMenuItem(title: "Quit (restores display)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(q)
        item.menu = menu

        engine.apply(); refresh()

        // Brightness keys need Accessibility; keep trying until it's granted.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        installTap()
        engine.onExternalChange = { [weak self] in self?.refresh() }
        let poll = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.tap == nil { self.installTap() }
            self.engine.syncFromHardware()   // Control Center slider / external changes
        }
        RunLoop.main.add(poll, forMode: .common)   // .common: keeps firing while the menu is open

        // Re-apply after display changes and wake (macOS resets gamma on both).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.engine.reapply() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.engine.reapply() }
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { NSApp.terminate(nil) }
            s.resume(); signalSources.append(s)
        }
    }
    var signalSources: [DispatchSourceSignal] = []

    func applicationWillTerminate(_ n: Notification) { engine.restoreSystem() }

    func installTap() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1 << 14), callback: keyTapCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func brightnessKey(up: Bool, fine: Bool) {
        engine.stepKey(up: up, fine: fine)
        refresh()
        hud.show(level: engine.level, nits: engine.estimatedNits, on: engine.screen)
    }

    @objc func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func menuWillOpen(_ menu: NSMenu) {
        engine.syncFromHardware(); refresh()
        keysItem.isHidden = tap != nil
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off   // IPC call: only when the menu opens
    }

    func refresh(dragging: Bool = false) {
        if !dragging { brightnessRow.slider.doubleValue = engine.level }
        brightnessRow.value.stringValue = "≈ \(Engine.nitsText(engine.estimatedNits)) nits"
        if !dragging { warmthRow.slider.doubleValue = engine.warmth }
        dimRow.value.stringValue = engine.extraDim < 0.01 ? "off" : "\(Int(engine.extraDim * 100))%"
        if !dragging { dimRow.slider.doubleValue = engine.extraDim }
        warmthRow.value.stringValue = engine.warmth < 0.01 ? "off" : "\(Int(engine.warmth * 100))%"
        for m in boostItems { m.state = ((m.representedObject as? Double) == engine.maxBoost) ? .on : .off }
    }

    @objc func setBoost(_ s: NSMenuItem) {
        if let v = s.representedObject as? Double { engine.maxBoost = v; engine.apply(); refresh() }
    }
    @objc func reset() { engine.reset(); refresh() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("login item: \(error)") }
        refresh()
    }
}

// MARK: - Entry

if CommandLine.arguments.contains("--probe") {
    _ = NSApplication.shared
    Engine().probe()
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
private let delegate = AppDelegate()
app.delegate = delegate
app.run()
