// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit

struct EditorSheetWindowConfigurator: NSViewRepresentable {
    let minimumSize: NSSize
    let defaultSize: NSSize
    let storageKind: String

    private var widthKey: String { "GhostSocket.EditorWindow.\(storageKind).Width" }
    private var heightKey: String { "GhostSocket.EditorWindow.\(storageKind).Height" }

    @MainActor
    final class Coordinator {
        weak var window: NSWindow?
        nonisolated(unsafe) var resizeObserver: NSObjectProtocol?
        nonisolated(unsafe) var closeObserver: NSObjectProtocol?
        nonisolated(unsafe) var resetObserver: NSObjectProtocol?
        var configuredKind: String?
        var animationGeneration: UInt = 0

        deinit {
            for observer in [resizeObserver, closeObserver, resetObserver] {
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
        }

        func removeObservers() {
            for observer in [resizeObserver, closeObserver, resetObserver] {
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
            resizeObserver = nil
            closeObserver = nil
            resetObserver = nil
            window = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        scheduleConfiguration(for: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        scheduleConfiguration(for: nsView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.animationGeneration &+= 1
        coordinator.removeObservers()
    }

    private func scheduleConfiguration(for view: NSView, coordinator: Coordinator) {
        DispatchQueue.main.async {
            guard let window = view.window else {
                DispatchQueue.main.async {
                    guard let window = view.window else { return }
                    configure(window, coordinator: coordinator)
                }
                return
            }
            configure(window, coordinator: coordinator)
        }
    }

    private func configure(_ window: NSWindow, coordinator: Coordinator) {
        window.styleMask.insert([.resizable, .titled, .closable])
        window.minSize = minimumSize
        window.contentMinSize = minimumSize
        if window.frame.width < minimumSize.width || window.frame.height < minimumSize.height {
            var frame = window.frame
            frame.size.width = max(frame.size.width, minimumSize.width)
            frame.size.height = max(frame.size.height, minimumSize.height)
            window.setFrame(frame, display: true)
        }
        let unlimitedSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        window.maxSize = unlimitedSize
        window.contentMaxSize = unlimitedSize
        window.contentResizeIncrements = NSSize(width: 1, height: 1)
        window.standardWindowButton(.zoomButton)?.isEnabled = true

        // The SwiftUI hosting view must not publish its current intrinsic size as
        // the maximum size of the sheet. Otherwise AppKit allows shrinking but
        // refuses enlargement beyond the size used when the sheet was opened.
        window.contentView?.setContentHuggingPriority(.defaultLow, for: .horizontal)
        window.contentView?.setContentHuggingPriority(.defaultLow, for: .vertical)

        if coordinator.window !== window || coordinator.configuredKind != storageKind {
            installObservers(on: window, coordinator: coordinator)
            coordinator.configuredKind = storageKind

            // The initial size is already supplied by EditorSheet before presentation.
            // Never resize or animate the sheet during its first configuration.
            coordinator.animationGeneration &+= 1
        }
    }

    private func installObservers(on window: NSWindow, coordinator: Coordinator) {
        coordinator.removeObservers()
        coordinator.window = window

        coordinator.resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard NSApp.isRunning else { return }
                if window.frame.width < minimumSize.width || window.frame.height < minimumSize.height {
                    var frame = window.frame
                    frame.size.width = max(frame.size.width, minimumSize.width)
                    frame.size.height = max(frame.size.height, minimumSize.height)
                    window.setFrame(frame, display: true)
                }
                saveSize(of: window)
            }
        }

        coordinator.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard NSApp.isRunning else { return }
                saveSize(of: window)
            }
        }

        coordinator.resetObserver = NotificationCenter.default.addObserver(
            forName: .editorWindowResetSize, object: nil, queue: .main
        ) { notification in
            let kind = notification.userInfo?["storageKind"] as? String
            MainActor.assumeIsolated {
                guard kind == storageKind else { return }
                UserDefaults.standard.removeObject(forKey: widthKey)
                UserDefaults.standard.removeObject(forKey: heightKey)
                coordinator.animationGeneration &+= 1
                let generation = coordinator.animationGeneration
                animate(defaultSize, in: window, generation: generation, coordinator: coordinator) {
                    saveSize(of: window)
                }
            }
        }
    }

    private func saveSize(of window: NSWindow) {
        let size = window.contentLayoutRect.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        UserDefaults.standard.set(Double(max(size.width, minimumSize.width)), forKey: widthKey)
        UserDefaults.standard.set(Double(max(size.height, minimumSize.height)), forKey: heightKey)
    }

    private func animate(
        _ requestedSize: NSSize,
        in window: NSWindow,
        generation: UInt,
        coordinator: Coordinator,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        let maxContentSize: NSSize
        if let visibleFrame {
            maxContentSize = window.contentRect(forFrameRect: visibleFrame).size
        } else {
            maxContentSize = requestedSize
        }

        let contentSize = NSSize(
            width: min(max(requestedSize.width, minimumSize.width), maxContentSize.width),
            height: min(max(requestedSize.height, minimumSize.height), maxContentSize.height)
        )
        let currentFrame = window.frame
        var targetFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        targetFrame.origin.x = currentFrame.midX - targetFrame.width / 2
        targetFrame.origin.y = currentFrame.midY - targetFrame.height / 2

        if let visibleFrame {
            targetFrame.origin.x = min(max(targetFrame.origin.x, visibleFrame.minX), visibleFrame.maxX - targetFrame.width)
            targetFrame.origin.y = min(max(targetFrame.origin.y, visibleFrame.minY), visibleFrame.maxY - targetFrame.height)
        }

        let unchanged = abs(currentFrame.width - targetFrame.width) < 0.5
            && abs(currentFrame.height - targetFrame.height) < 0.5
            && abs(currentFrame.minX - targetFrame.minX) < 0.5
            && abs(currentFrame.minY - targetFrame.minY) < 0.5
        guard !unchanged else { completion?(); return }

        guard window.isVisible else {
            window.setFrame(targetFrame, display: true)
            completion?()
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.4
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(targetFrame, display: true)
        } completionHandler: {
            MainActor.assumeIsolated {
                guard coordinator.animationGeneration == generation else { return }
                completion?()
            }
        }
    }
}

/// Royal TSX-style modal editor: categories on the left, form on the right,
/// Discard / Apply&Close buttons at the bottom of the window.
