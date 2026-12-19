import HermesKit
import SwiftUI

/// The same messages and scrolling as the chat, with the panel's compact working row and cards.
/// Opening the panel leaves the main window's selection and unread markers alone.
struct QuickHistory: View {
    let model: AppModel
    let contact: Contact
    let thread: ChatThread?
    let room: RoomThread?
    let agents: [Contact.ID: Contact]
    @State private var window = TranscriptWindow()
    @AppStorage(AppPreferences.advancedViewKey) private var showsTools = false

    var body: some View {
        let items = room?.state.items ?? thread?.state.items ?? []
        let load = thread?.transcriptLoad ?? 0
        let start = window.start(in: items)
        ConversationScroll(
            reload: load,
            arrival: {
                if let room {
                    return [room.state.items.count, room.pending.count, room.working.count, room.approvals.count]
                }
                guard let thread else { return [] }
                return [
                    thread.state.items.count, thread.state.isRunning ? 1 : 0, thread.approvals.count,
                    thread.questions.count, thread.secrets.count, thread.vaultPrompts.count,
                    thread.connection == nil ? 0 : 1, thread.lostTurns.count,
                ]
            },
            sent: MessageCount(load: load, count: items.count(where: \.isYours) + (room?.pending.count ?? 0)),
            received: MessageCount(load: load, count: items.count(where: \.isFromOthers)),
            earlier: { window.showEarlier($0, in: items) },
            hasEarlier: { window.start(in: items) > 0 },
            loading: thread?.isOpening ?? false, held: thread?.heldByYou ?? 0
        ) {
            if let problem = thread?.phase.failure ?? room?.phase.failure {
                NoticeLine(text: problem)
            } else if items.isEmpty, thread?.phase == .loading || room?.phase == .loading {
                if model.isOnline {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else {
                    NoticeLine(text: String(localized: "Offline"))
                }
            } else if items.isEmpty, contact.activity == .idle, room?.pending.isEmpty != false {
                NoticeLine(text: String(localized: "No messages yet"))
            }
            if let room {
                roomAnswer(room, start: start)
            } else if let thread {
                chatAnswer(thread, start: start)
            }
        }
        .onAppear { window.hold(items) }
        .onChange(of: load) { window.reset(items) }
        .onChange(of: items.isEmpty) { window.reset(items) }
        .onChange(of: model.isOnline ? contact.chatID : nil, initial: true) { _, id in
            if id != nil, thread != nil { model.openThread(for: contact) }
        }
    }

    @ViewBuilder private func chatAnswer(_ thread: ChatThread, start: Int) -> some View {
        let items = thread.state.items
        // Another Bot's exchange folds here as in the chat, what it does inside it.
        let forABot = thread.state.isRunning && thread.turnIsForABot
        let rows = TranscriptView.rows(
            of: items, cardsAt: items.count, from: min(start, items.count), folding: BotExchange.all(in: items),
            showingTools: showsTools,
            keeping: showsTools ? [] : items.unansweredFailures(running: thread.state.isRunning))
        ForEach(rows.filter { $0.items != nil }, id: \.id) { row in
            Group {
                switch row {
                case .item(let index, _):
                    if let failure = thread.state.failure, failure.noticeID == items[index].id {
                        TurnFailureCard(thread: thread, failure: failure, agentName: contact.name)
                    } else {
                        ItemView(
                            item: TranscriptView.shown(items, at: index), agentName: contact.name,
                            spokenTexts: TranscriptView.spokenTexts(in: items, at: index),
                            sources: ThreadState.sources(in: items, replyAt: index),
                            isWriting: thread.state.isRunning && index == items.count - 1)
                    }
                case .exchange(let exchange, _):
                    let running = forABot && exchange.items.upperBound == items.count
                    BotExchangeLine(
                        exchange: exchange, items: items, agentName: contact.name, running: running)
                case .live, .cards:
                    EmptyView()
                }
            }
            .row(of: row.id)
            .accessibilityElement(children: .contain)
        }
        .environment(\.waitingAsks, thread.waitingAsks)
        if forABot {
            // Shown in the exchange's line.
        } else if thread.state.isRunning, thread.approvals.isEmpty, thread.questions.isEmpty, thread.secrets.isEmpty,
            thread.vaultPrompts.isEmpty, thread.connection == nil
        {
            WorkingRow(WorkingRow.words(for: thread.state))
        }
        ForEach(thread.lostTurns) { turn in
            LostTurnCard(turn: turn) { Task { await thread.discard(turn) } }
        }
        VaultCards(thread: thread, agentName: contact.name)
        if let card = thread.connection { ConnectCard(thread: thread, card: card, agentName: contact.name) }
        ForEach(thread.approvals) { approval in
            ApprovalCard(approval: approval, agentName: contact.name) { thread.answer(approval, with: $0) }
        }
        ForEach(thread.questions) { prompt in
            QuestionCard(
                prompt: prompt, agentName: contact.name, answer: { thread.answer(prompt, with: $0) },
                skip: { thread.skip(prompt) },
                answersFromBox: thread.questionTheBoxAnswers?.id == prompt.id)
        }
        ForEach(thread.secrets) { prompt in
            SecretCard(
                prompt: prompt, agentName: contact.name, isUnencrypted: thread.isLinkUnencrypted,
                answer: { thread.answer(prompt, with: $0) }, skip: { thread.skip(prompt) })
        }
    }

    @ViewBuilder private func roomAnswer(_ room: RoomThread, start: Int) -> some View {
        ForEach(
            room.state.items.dropFirst(min(start, room.state.items.count)).filter { showsTools || !$0.isToolActivity }
        ) { item in
            VStack(alignment: .leading, spacing: 6) {
                if let files = room.state.files[item.id] {
                    ForEach(files) { file in
                        Label(file.name, systemImage: "paperclip")
                            .scaledFont(size: 12.5)
                            .frame(maxWidth: .infinity, alignment: item.isYours ? .trailing : .leading)
                    }
                }
                if item.content != .user("") {
                    ItemView(
                        item: item, agentName: contact.name, author: item.memberID.flatMap { author(in: room, $0) },
                        isWriting: room.isBusy && item.id == room.state.items.last?.id)
                }
            }
            .row(of: item.id)
            .accessibilityElement(children: .contain)
        }
        ForEach(room.pending) { message in
            UserBubble(text: message.text).opacity(0.6)
        }
        if room.isBusy {
            WorkingWords(text: replyingLine(room))
        }
        ForEach(room.approvals) { approval in
            ApprovalCard(approval: approval.prompt, agentName: room.state.name(approval.memberID)) {
                room.answer(approval, with: $0)
            }
        }
    }

    private func replyingLine(_ room: RoomThread) -> String {
        let names = room.working.sorted().map { author(in: room, $0)?.name ?? room.state.name($0) }
        if names.isEmpty { return String(localized: "Bots are replying…") }
        return String(localized: "\(ListFormatter.localizedString(byJoining: names)) replying…")
    }

    private func author(in room: RoomThread, _ memberID: String) -> MemberAuthor? {
        guard let member = room.state.anyMember(memberID) else { return nil }
        if let profile = member.profile, var agent = agents[profile] {
            agent.activity = .idle
            return MemberAuthor(name: agent.name, contact: agent)
        }
        return MemberAuthor(
            name: room.state.name(memberID), contact: Contact(id: member.profile ?? member.id, name: member.handle))
    }
}
