import HermesKit
import SwiftUI

/// The quick message panel: pick an agent or room, send, and read the answer without leaving what
/// you're doing. Below the message box, anything waiting on your decision.
public struct QuickMessageView: View {
    let model: AppModel
    /// A new opening starts at the latest message. Nil while the panel is hidden.
    let shownAt: Date?
    /// What you've added from the screen (Mac); `nil` where the panel can't take from it.
    let screen: ScreenContext?
    let openChat: (Contact.ID) -> Void
    let close: () -> Void
    /// Report a Problem from an error's Report link: the panel closes for the main app's window.
    let reportProblem: (@MainActor (ErrorCode?) -> Void)?

    public init(
        model: AppModel, shownAt: Date?, screen: ScreenContext? = nil, openChat: @escaping (Contact.ID) -> Void,
        close: @escaping () -> Void, reportProblem: (@MainActor (ErrorCode?) -> Void)? = nil
    ) {
        self.model = model
        self.shownAt = shownAt
        self.screen = screen
        self.openChat = openChat
        self.close = close
        self.reportProblem = reportProblem
    }

    /// The panel remembers the last selection independently of the main window.
    @AppStorage(AppModel.quickRecipientKey) var recipientID: Contact.ID?
    @State var text = ""
    /// A message held until its chat opens.
    @State var queued: Queued?
    /// Why the last message didn't send; it's still in the box.
    @State var problem: String?
    /// Pictures from the screen going up to the gateway.
    @State var uploading = false
    /// Long pastes, as text files to send with the message (`PastedText`).
    @State var pastes: [Attachment] = []
    @State var longPaste = LongPaste()
    @FocusState private var fieldFocused: Bool

    struct Queued: Equatable {
        let contactID: Contact.ID
        let text: String
        /// Pictures and long pastes, still in the box until they're up.
        var files: [Attachment] = []
    }

    public var body: some View {
        let contact = recipient
        let thread = shownAt == nil ? nil : contact.flatMap(model.threadForHistory(of:))
        let room = contact.flatMap(model.room(for:))
        let waiting = !(thread?.approvals.isEmpty ?? true) || !(room?.approvals.isEmpty ?? true)
        VStack(spacing: 0) {
            recipientRow
            Divider()
            if let contact, let shownAt {
                QuickHistory(model: model, contact: contact, thread: thread, room: room, agents: agentsByProfile)
                    .id(contact.id)
                    .id(shownAt)
                    .environment(\.chatContact, contact.kind == .agent ? contact : nil)
                    .environment(\.mediaProfile, contact.details?.profile ?? contact.id)
                    // Too small for a file: it opens beside the chat in the main window.
                    .environment(
                        \.openFile,
                        FileOpener(place: "main window, \(contact.id)") { file in
                            model.requestedFile = FileRequest(
                                contactID: contact.id, source: file.source, name: file.name, profile: file.profile)
                            openChat(contact.id)
                        })
            }
            if contact?.pausedSince != nil {
                Text("Paused. Messages still reach it.")
                    .scaledFont(size: 12.5)
                    .foregroundStyle(Theme.secondaryInk)
            }
            messageField(
                placeholder: waiting
                    ? String(localized: "Answer the card above")
                    : String(localized: "Message \(contact?.name ?? "")"))
            WaitingOnYou(model: model, contacts: contacts, openChat: openChat)
            keyHints
        }
        .zoomedFrame(width: 640)
        .environment(\.bubblesOnGlass, true)
        // Liquid Glass over whatever's behind the panel, as Spotlight floats.
        .glassBehind(in: RoundedRectangle(cornerRadius: 24))
        .tint(Theme.ink)
        .padding(.horizontal, 40)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // A click beside the panel dismisses it, as clicking away does.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture(perform: close))
        .onAppear(perform: appeared)
        .onChange(of: shownAt) { appeared() }
        .onChange(of: queuedReadiness) { _, readiness in sendQueued(readiness) }
        .onChange(of: model.link) { _, link in
            guard case .online = link else { return }
            problem = nil
            // Chats open only while online, so one asked for while connecting opens now.
            if let contact = queuedContact, model.room(for: contact) == nil { model.openThread(for: contact) }
        }
        .onChange(of: recipientID) { problem = nil }
        #if os(macOS)
            .onChange(of: screen?.status) { _, status in
                if let words = ScreenContextStatus.announcement(status) {
                    AccessibilityNotification.Announcement(words).post()
                }
            }
            .onChange(of: screen?.clips.count ?? 0) { before, after in
                guard after > before else { return }
                AccessibilityNotification.Announcement(String(localized: "Added to your message")).post()
            }
        #endif
        .appPreferences()
        .environment(\.botPictures, model.pictures)
        // Offline, an approval's answer couldn't reach its Bot (`WaitingRow`).
        .environment(\.gatewayOnline, model.isOnline)
        .environment(\.media, model.media)
        .environment(\.trackedLinks, model.trackedLinks)
        .environment(\.playbackScope, "panel")
        // A widget runs in the chat, which the panel is too small and short-lived for.
        .environment(\.runsWidgets, false)
        .environment(\.reportProblem, reportProblem.map(ReportProblemAction.init))
        #if os(macOS)
            .onExitCommand(perform: close)
        #endif
    }

    // MARK: - Composing

    /// Agents and rooms, in sidebar order.
    var contacts: [Contact] {
        model.sections.ordered(model.sidebarContacts)
    }

    var recipient: Contact? {
        // A Bot renamed on the gateway stays the one you last wrote to.
        let id = recipientID.map(model.currentID(for:))
        return contacts.first { $0.id == id } ?? contacts.first
    }

    /// With hidden Bots, which still speak in rooms.
    private var agentsByProfile: [Contact.ID: Contact] {
        Dictionary(
            (contacts + model.hiddenBots).filter { $0.kind == .agent }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
    }

    private var recipientRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(contacts) { contact in
                        RecipientButton(
                            contact: contact, members: members(of: contact), isSelected: contact.id == recipient?.id
                        ) { recipientID = contact.id }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 12)
            }
            .onChange(of: recipient?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Send to"))
    }

    private func members(of contact: Contact) -> [Contact] {
        guard case .room(let ids) = contact.kind else { return [] }
        return ids.compactMap { agentsByProfile[$0] }
    }

    private func messageField(placeholder: String) -> some View {
        VStack(spacing: 0) {
            #if os(macOS)
                if let screen { ScreenClipChips(screen: screen) }
            #endif
            if !pastes.isEmpty {
                AttachmentChips(attachments: $pastes) { paste, words in
                    pastes.removeAll { $0.id == paste.id }
                    longPaste.expect(text + words)
                    text += words
                    fieldFocused = true
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
            messageBox(placeholder: placeholder)
            #if os(macOS)
                if let screen { ScreenContextStatus(screen: screen) }
            #endif
            QuickSendStatus(waitingFor: queuedContact?.name, problem: problem) {
                // Files wait with the box as it was, so only words come back.
                if text.isEmpty, let queued, queued.files.isEmpty { text = queued.text }
                queued = nil
            }
        }
    }

    private func messageBox(placeholder: String) -> some View {
        HStack(spacing: 8) {
            #if os(macOS)
                if let screen { ScreenGrabMenu(screen: screen).padding(.leading, -8) }
            #endif
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .textInputTint()
                .scaledFont(size: 17)
                .focused($fieldFocused)
                .onSubmit(submit)
                .onChange(of: text) { old, new in
                    guard
                        let paste = longPaste.changed(
                            from: old, to: new, owner: "panel", typing: fieldFocused && takesPastes)
                    else { return }
                    pastes.append(paste.attachment)
                    text = paste.restore
                }
                .undoesLongPaste(enabled: longPaste.undo != nil && fieldFocused) {
                    guard let undo = longPaste.takeUndo(text: text, attachments: pastes) else { return false }
                    pastes.removeAll { $0.id == undo.attachmentID }
                    text = undo.after
                    return true
                }
                #if os(macOS)
                    .onKeyPress(.tab, phases: .down) { press in
                        recipientID = Self.cycle(
                            contacts.map(\.id), from: recipient?.id, by: press.modifiers.contains(.shift) ? -1 : 1)
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command), let id = recipient?.id else {
                            return .ignored
                        }
                        openChat(id)
                        return .handled
                    }
                #endif
            Button(action: submit) {
                Group {
                    if uploading {
                        ProgressView().controlSize(.small).tint(Theme.primaryInk)
                    } else {
                        Image(systemName: "arrow.up")
                    }
                }
                .zoomedFont(size: 14, weight: .bold)
                .foregroundStyle(Theme.primaryInk)
                .zoomedFrame(width: 36, height: 36)
                .background(Theme.primary, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.clickable)
            .opacity(canSubmit || uploading ? 1 : 0.35)
            .disabled(!canSubmit)
            .macTip(
                uploading ? String(localized: "Sending") : String(localized: "Send"),
                shortcut: uploading ? nil : TipShortcut(.return, modifiers: []), hint: false
            )
            .accessibilityLabel(uploading ? Text("Sending") : Text("Send"))
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        // A field on the glass, not glass on glass.
        .background(.fill.tertiary, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    private var keyHints: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 18) {
                KeyHint(key: "⇥", label: String(localized: "Next chat"))
                KeyHint(key: "↵", label: String(localized: "Send"))
                Button {
                    if let id = recipient?.id { openChat(id) }
                } label: {
                    KeyHint(key: "⌘↵", label: String(localized: "Open chat"))
                }
                .buttonStyle(.clickable)
                .disabled(recipient == nil)
                Spacer()
                KeyHint(key: "esc", label: String(localized: "Close"))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
        }
    }

    /// The panel stays alive while hidden. Stop anything playing in it.
    public static func panelClosed() {
        MediaPlayback.shared.stop(in: "panel")
    }

    private func appeared() {
        guard shownAt != nil else { return }
        longPaste.begin("panel")
        fieldFocused = true
    }

    /// The next recipient for ⇥ (or the previous for ⇧⇥), wrapping around.
    nonisolated static func cycle(_ ids: [Contact.ID], from current: Contact.ID?, by step: Int) -> Contact.ID? {
        guard !ids.isEmpty else { return nil }
        let index = current.flatMap { ids.firstIndex(of: $0) } ?? 0
        return ids[(index + step + ids.count) % ids.count]
    }
}

/// An agent or room to send to: its avatar and name, ringed when picked.
private struct RecipientButton: View {
    let contact: Contact
    let members: [Contact]
    let isSelected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 6) {
                Group {
                    switch contact.kind {
                    case .agent: AgentAvatar(contact: contact, size: 40)
                    case .room: RoomAvatar(members: members, size: 40, activity: contact.activity)
                    }
                }
                .padding(2)
                .overlay(Circle().strokeBorder(isSelected ? Theme.ink : .clear, lineWidth: 2))
                Text(contact.name)
                    .scaledFont(size: 12)
                    .foregroundStyle(isSelected ? Theme.ink : Theme.secondaryInk)
                    .lineLimit(1)
                    .zoomedFrame(maxWidth: 64)
            }
            .zoomedFrame(width: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.clickable)
        // The name under the picture is cut short past 64 pt.
        .tip(contact.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            KeyCap(key: key)
            Text(label)
        }
        .scaledFont(size: 12)
        .foregroundStyle(Theme.secondaryInk)
    }
}

struct KeyCap: View {
    let key: String

    var body: some View {
        Text(key)
            .scaledFont(size: 12)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 5))
    }
}
