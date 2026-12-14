import SwiftUI
#if canImport(AppKit)
import AppKit
#endif


enum TranscriptKeyboardAction {
    case togglePlayPause
    case pause
    case seekBackward
    case seekForward
    case export
    case deleteSession
}

struct TranscriptKeyboardShortcutMonitor: View {
    let onAction: (TranscriptKeyboardAction) -> Void

    var body: some View {
        #if canImport(AppKit)
        TranscriptKeyboardShortcutBridge(onAction: onAction)
            .frame(width: 0, height: 0)
        #else
        EmptyView()
        #endif
    }
}

#if canImport(AppKit)
struct TranscriptKeyboardShortcutBridge: NSViewRepresentable {
    let onAction: (TranscriptKeyboardAction) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAction: onAction)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.installIfNeeded()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onAction = onAction
        context.coordinator.installIfNeeded()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class Coordinator {
        var onAction: (TranscriptKeyboardAction) -> Void
        private var monitor: Any?

        init(onAction: @escaping (TranscriptKeyboardAction) -> Void) {
            self.onAction = onAction
        }

        func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let isBlockingShortcutContext = MainActor.assumeIsolated { Self.isBlockingShortcutContext }
                guard !isBlockingShortcutContext else { return event }
                guard let action = Self.map(event) else { return event }
                self.onAction(action)
                return nil
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        @MainActor
        private static var isBlockingShortcutContext: Bool {
            if NSApp.keyWindow?.attachedSheet != nil { return true }
            guard let responder = NSApp.keyWindow?.firstResponder else { return false }
            if let textView = responder as? NSTextView {
                return textView.isEditable
            }
            return responder is NSTextField || responder is NSSearchField || responder is NSComboBox
        }

        private static func map(_ event: NSEvent) -> TranscriptKeyboardAction? {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let normalizedFlags = flags.subtracting([.capsLock, .numericPad, .help, .function])
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

            if normalizedFlags == [.command], chars == "e" {
                return .export
            }

            let unmodified = normalizedFlags.isEmpty || normalizedFlags == [.shift]
            guard unmodified else { return nil }

            switch event.keyCode {
            case 49: return .togglePlayPause // space
            case 51, 117: return .deleteSession // delete / forward delete
            default: break
            }

            switch chars {
            case "j": return .seekBackward
            case "k": return .pause
            case "l": return .seekForward
            default: return nil
            }
        }
    }
}
#endif
