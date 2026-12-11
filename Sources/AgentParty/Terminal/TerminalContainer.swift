import AppKit
import SwiftUI

final class TerminalHostView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        for v in subviews where v.frame != bounds { v.frame = bounds }
        onLayout?()
    }
}

/// 把所有角色的終端都放進同一個 NSView，切換時只改 isHidden。
/// 不能用 SwiftUI 的 if / switch 切換，否則 view 被重建、CLI 行程會被殺掉。
struct TerminalContainer: NSViewRepresentable {
    let roles: [Role]
    let selectedID: UUID?
    /// 只是讓 SwiftUI 在終端被移除或重建時重新呼叫 updateNSView
    let generation: Int

    final class Coordinator {
        var roles: [Role] = []
        var selectedID: UUID?
        var focusedID: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView()
        let coordinator = context.coordinator
        host.onLayout = { [weak host] in
            DispatchQueue.main.async {
                guard let host else { return }
                Self.startSelected(host: host, coordinator: coordinator)
            }
        }
        return host
    }

    func updateNSView(_ host: TerminalHostView, context: Context) {
        let coordinator = context.coordinator
        coordinator.roles = roles
        coordinator.selectedID = selectedID

        let registry = TerminalRegistry.shared
        var wanted = Set<ObjectIdentifier>()
        for role in roles {
            let session = registry.session(for: role.id)
            wanted.insert(ObjectIdentifier(session.view))
            if session.view.superview !== host {
                session.view.frame = host.bounds
                host.addSubview(session.view)
            }
            session.view.isHidden = role.id != selectedID
        }
        for sub in host.subviews where !wanted.contains(ObjectIdentifier(sub)) {
            sub.removeFromSuperview()
        }

        let selected = selectedID
        DispatchQueue.main.async {
            Self.startSelected(host: host, coordinator: coordinator)
            // 只在切換角色時把鍵盤焦點交給終端，避免搶走其他欄位的焦點
            guard let window = host.window, coordinator.focusedID != selected,
                  let id = selected, let session = registry.existing(id) else { return }
            window.makeFirstResponder(session.view)
            coordinator.focusedID = id
        }
    }

    @MainActor
    private static func startSelected(host: TerminalHostView, coordinator: Coordinator) {
        guard let id = coordinator.selectedID,
              let role = coordinator.roles.first(where: { $0.id == id }),
              let session = TerminalRegistry.shared.existing(id) else { return }
        if session.view.frame != host.bounds { session.view.frame = host.bounds }
        session.startIfNeeded(role: role)
    }
}
