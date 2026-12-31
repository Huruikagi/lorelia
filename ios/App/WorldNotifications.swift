import SwiftUI
import UserNotifications

@MainActor
final class WorldInbox: ObservableObject {
    static let shared = WorldInbox()
    @Published var target: String?
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let id = WorldNotice.destination(response.notification.request.identifier) else { return }
        await MainActor.run { WorldInbox.shared.target = id }
    }
}

enum WorldNotice {
    static let prefix = "lorelia.world."

    static func destination(_ identifier: String) -> String? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let id = String(identifier.dropFirst(prefix.count))
        return UUID(uuidString: id) == nil ? nil : id
    }

    static func request(kind: GenerationKind, savedID: String?, background: Bool,
                        status: UNAuthorizationStatus) -> UNNotificationRequest? {
        guard kind == .world, background, let id = savedID,
              status == .authorized || status == .provisional || status == .ephemeral else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "新しい世界ができました"
        content.body = "タップして舞台設定を確認できます。"
        return UNNotificationRequest(identifier: prefix + id, content: content, trigger: nil)
    }

    @MainActor static func send(kind: GenerationKind, savedID: String?) async {
        guard kind == .world, UIApplication.shared.applicationState == .background else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard !Task.isCancelled,
              let notice = request(kind: kind, savedID: savedID,
                                   background: UIApplication.shared.applicationState == .background,
                                   status: settings.authorizationStatus) else { return }
        // A notification failure must never retry or roll back a saved world.
        try? await center.add(notice)
    }
}

// Permission is optional. A denied or unanswered request never gates generation.
struct WorldNotificationOption: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var permission: UNAuthorizationStatus?
    @State private var asking = false

    var body: some View {
        Group {
            if let permission {
                if permission == .notDetermined {
                    Button("別のアプリを使っている間の完成通知を許可", systemImage: "bell") {
                        asking = true
                        Task {
                            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                            await refresh()
                            asking = false
                        }
                    }.disabled(asking)
                } else {
                    Button(permission == .denied ? "世界の完成通知はオフです" : "世界の完成通知はオンです",
                           systemImage: permission == .denied ? "bell.slash" : "bell") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    .accessibilityHint("iPhoneの通知設定を開きます")
                }
            } else { Color.clear.frame(height: 1) }
        }
        .font(.footnote)
        .task(id: phase) { if phase == .active { await refresh() } }
    }

    private func refresh() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

struct WorldNotificationRoute: ViewModifier {
    @ObservedObject var book: Book
    @ObservedObject private var inbox = WorldInbox.shared
    @Environment(\.scenePhase) private var phase
    @State private var confirm: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: phase) { _, value in
                if value == .background { book.lifetime?.enterBackground() }
                if value == .active { route() }
            }
            .onChange(of: inbox.target, initial: true) { _, _ in route() }
            .onChange(of: book.busy) { _, _ in route() }
            .onChange(of: book.panel) { _, _ in route() }
            .confirmationDialog("未保存の編集や下書きを破棄して、通知の世界を開きますか？",
                isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                titleVisibility: .visible, presenting: confirm) { id in
                Button("破棄して開く", role: .destructive) { book.showSavedWorld(id) }
                Button("キャンセル", role: .cancel) {}
            }
    }

    private func route() {
        guard phase == .active, !book.busy, book.panel == nil, let story = book.story,
              let id = inbox.target else { return }
        inbox.target = nil
        if story.worldId == id && book.screen != .newWorld {
            if book.reading { book.screen = .settings }
        } else if book.unsaved || book.proposal != nil || !book.draft.isEmpty ||
                    !book.request.isEmpty || (book.creating && !book.idea.isEmpty) {
            confirm = id
        } else { book.showSavedWorld(id) }
    }
}

extension Book {
    func showSavedWorld(_ id: String) {
        guard !busy, let story, let local else { return }
        run("通知の世界を確認中") {
            let list = try await local.list(savesFor: nil)
            guard list.contains(where: { $0.id == id }) else {
                throw Failure("このアカウントに通知の世界が見つかりません。")
            }
            self.display(try await local.apply(.select(id, copy: false), to: story))
            if self.reading { self.screen = .settings }
        }
    }
}
