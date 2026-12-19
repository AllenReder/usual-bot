#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing

    @testable import HermesKit
    @testable import UsualUI

    @MainActor struct QuickMessageHistoryTests {
        private func transcript(in view: NSView) -> TranscriptScrollView? {
            if let scroll = view as? TranscriptScrollView { return scroll }
            return view.subviews.lazy.compactMap { transcript(in: $0) }.first
        }

        @Test(arguments: ["Atlas", "Launch crew"])
        func opensAtLatestWithoutSendingAndReturnsThereOnReopen(name: String) throws {
            let model = AppModel.demo()
            let unused = Contact(id: "unused", name: "Unused")
            model.contacts.append(unused)
            let contact = try #require(model.sidebarContacts.first { $0.name == name })
            let suite = UUID().uuidString
            let settings = try #require(UserDefaults(suiteName: suite))
            defer { settings.removePersistentDomain(forName: suite) }
            settings.set(contact.id, forKey: AppModel.quickRecipientKey)
            func panel(_ date: Date?) -> some View {
                QuickMessageView(model: model, shownAt: date, openChat: { _ in }, close: {})
                    .defaultAppStorage(settings)
            }

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 680), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: panel(.distantPast))
            host.sizingOptions = []
            window.contentView = host
            func history() throws -> TranscriptScrollView {
                host.layoutSubtreeIfNeeded()
                let scroll = try #require(transcript(in: host))
                // The transcript measures its messages in a second hosting view.
                let deadline = Date().addingTimeInterval(2)
                while scroll.viewport.end == 0 && Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    host.layoutSubtreeIfNeeded()
                }
                try #require(scroll.viewport.height > 0)
                try #require(scroll.viewport.end > 0)
                #expect(scroll.viewport.isNearEnd)
                return scroll
            }
            let scroll = try history()
            scroll.startLiveScroll()
            scroll.scroll(toOffset: 0)
            scroll.endLiveScroll()
            #expect(!scroll.viewport.isNearEnd)
            host.rootView = panel(nil)
            host.layoutSubtreeIfNeeded()
            #expect(transcript(in: host) == nil)
            model.link = .offline("Offline")
            host.rootView = panel(.now)
            let offline = try history()
            model.link = .online(.legacy)
            settings.set(unused.id, forKey: AppModel.quickRecipientKey)
            host.layoutSubtreeIfNeeded()
            #expect(transcript(in: host) !== offline)
            // A thread created by browsing would be opened by the next roster refresh.
            #expect(model.threads[unused.id] == nil)
            settings.set(contact.id, forKey: AppModel.quickRecipientKey)
            _ = try history()
        }
    }
#endif
