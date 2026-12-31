// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The conversation with one assistant on the computer. Looks like the cloud assistant's; the answer comes in parts.
struct AssistantChatView: View {
    private struct Poll: Equatable { let visible: Bool; let wake: Int; let up: Bool }
    private static let bottom = "assistants.bottom"

    @Bindable var chat: AssistantChatModel
    let matter: String?
    let visible: Bool
    @State private var sendTick = 0
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canSend: Bool { chat.composer == .enabled && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            if chat.showOpeners { openers } else { conversation }
            footer
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
        .task(id: Poll(visible: visible, wake: chat.wake, up: MaintenanceState.shared.line == nil)) {
            while visible, !Task.isCancelled {
                await chat.refresh()
                if MaintenanceState.shared.line != nil { return }
                try? await Task.sleep(for: chat.pollDelay)
            }
        }
    }

    // MARK: Conversation

    private var arrival: AnyTransition { reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)) }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Only what has been said is lazy: a lazy stack keeps the place of a row that leaves, and the message on its
                // way and the working line leave with every answer.
                VStack(alignment: .leading, spacing: T.Sp.s5) {
                    if !chat.loaded, chat.problem == nil, chat.messages.isEmpty { LoadingSlot() }
                    if chat.earlier {
                        Text(tr("assistants.chat.earlier")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("assistants.chat.earlier")
                    }
                    if !chat.rows.isEmpty {
                        LazyVStack(alignment: .leading, spacing: T.Sp.s5) {
                            ForEach(chat.rows) { row in
                                Group {
                                    switch row {
                                    case .message(let message) where message.role == "assistant":
                                        AssistantAnswerView(blocks: chat.blocks(message), note: message.truncated == true ? tr("assistants.chat.truncated") : nil, end: message.end)
                                    case .message(let message):
                                        PersonalMessageView(message: PersonalMessage(role: message.role, content: message.text, createdAt: message.id))
                                    case .question(let question, let chosen):
                                        AssistantQuestionCard(question: question, chosen: chosen, answering: chat.answering, enabled: chat.problem?.desktopAway != true) { option in
                                            sendTick += 1
                                            Task { await chat.answer(option) }
                                        }
                                    }
                                }
                                // The user's own message takes the place of the one on its way, which looks the same: nothing moves.
                                .transition(row.isFromUser ? .identity : arrival)
                            }
                        }
                    }
                    if let outgoing = chat.outgoing {
                        PersonalMessageView(
                            message: PersonalMessage(role: "user", content: outgoing.text, createdAt: outgoing.requestId),
                            failed: outgoing.failure != nil,
                            failureReason: outgoing.failure.flatMap { $0 == "personal.notSent" ? nil : MaintenanceState.shared.words($0) },
                            retry: { sendTick += 1; Task { await chat.resend() } }
                        )
                        .disabled(chat.composer != .enabled)
                        .transition(.asymmetric(insertion: arrival, removal: .identity))
                    }
                    if let working = chat.working {
                        AssistantWorkingLine(text: working).transition(.opacity)
                    }
                    if let reason = AssistantsText.failure(chat.failed) {
                        Text(reason.text ?? tr(reason.key ?? "")).font(T.F.body()).foregroundStyle(T.LD.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("assistants.chat.failure")
                            .transition(.opacity)
                    }
                    if let reason = chat.actionFailed.flatMap({ MaintenanceState.shared.words($0) }) {
                        StatusLine(text: reason, isError: true).transition(.opacity)
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.vertical, T.Sp.s4)
                .animation(T.A.arrive, value: chat.rows)
                .animation(T.A.arrive, value: chat.outgoing)
                .animation(T.A.arrive, value: chat.working)
                .animation(T.A.arrive, value: chat.failed)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            .onChange(of: [chat.rows.count, chat.outgoing == nil ? 0 : 1, chat.working == nil ? 0 : 1, chat.failed == nil ? 0 : 1]) { _, _ in
                withAnimation(T.A.arrive) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            }
        }
    }

    // MARK: Opening lines

    private var openers: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    opener(tr("assistants.chat.opener.dates"), id: "assistants.opener.1")
                    opener(matter.map { tr("assistants.chat.opener.newFiles", ["name": $0]) } ?? tr("assistants.chat.opener.standing"), id: "assistants.opener.2")
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.vertical, T.Sp.s6)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
        }
    }

    private func opener(_ text: String, id: String) -> some View {
        Button { sendTick += 1; Task { await chat.send(text) } } label: {
            Text(text)
                .font(T.F.lead())
                .foregroundStyle(T.LD.fg)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, T.Sp.s2)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) { Hairline(color: T.LD.rule) }
        }
        .buttonStyle(PressFeedbackStyle())
        .accessibilityIdentifier(id)
    }

    // MARK: Composer

    private var footer: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            if let problem = chat.problem {
                AssistantsNotice(problem: problem) { Task { await chat.refresh() } }.padding(.horizontal, T.Sp.s2)
            }
            HStack(alignment: .bottom, spacing: T.Sp.s2) {
                let hint = tr("assistants.chat.placeholder")
                TextField(hint, text: $chat.draft, prompt: Text(hint).foregroundStyle(T.LD.fgFaint), axis: .vertical)
                    .font(T.F.lead())
                    .foregroundStyle(T.LD.fg)
                    .tint(T.LD.accentText)
                    .lineLimit(1...5)
                    .focused($focused)
                    .padding(.vertical, 11)
                    .disabled(chat.composer != .enabled)
                    .accessibilityIdentifier("assistants.input")
                // While it is answering, Stop takes the send button's place.
                if chat.composer == .busy {
                    Button(tr("assistants.chat.stop")) { Task { await chat.stop() } }
                        .buttonStyle(TextButtonStyle(font: T.F.body().weight(.semibold)))
                        .disabled(!chat.canStop)
                        .padding(.trailing, T.Sp.s4)
                        .accessibilityIdentifier("assistants.stop")
                } else {
                    RoundSendButton(enabled: canSend) { focused = false; sendTick += 1; Task { await chat.send() } }
                        .accessibilityLabel(tr("personal.send"))
                        .accessibilityIdentifier("assistants.send")
                }
            }
            .padding(.leading, T.Sp.s4)
            .frame(minHeight: 44)
            .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.field, style: .continuous))
        }
        .padding(.horizontal, T.Sp.s3)
        .padding(.top, T.Sp.s2)
        .padding(.bottom, T.Sp.s3)
        .animation(T.A.arrive, value: chat.problem)
    }
}

/// What the assistant is doing now, where the answer will come.
private struct AssistantWorkingLine: View {
    let text: String
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: T.Sp.s2) {
            Circle().fill(T.LD.accentText).frame(width: 8, height: 8).opacity(dim ? 0.35 : 1).accessibilityHidden(true)
            Text(text).font(T.F.body()).foregroundStyle(T.LD.fgMuted).lineLimit(2)
                .contentTransition(.opacity)
                .accessibilityIdentifier("assistants.working")
        }
        .frame(minHeight: T.touchMin)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
    }
}

/// A question the assistant needs answered before it goes on. Every option weighs the same. Once answered the card
/// stays, with one line for the options.
private struct AssistantQuestionCard: View {
    let question: AssistantQuestion
    let chosen: AssistantQuestion.Option?
    let answering: String?
    let enabled: Bool
    let choose: (AssistantQuestion.Option) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s3) {
            Text(question.text).font(T.F.lead()).lineSpacing(4).foregroundStyle(T.LD.fg)
                .fixedSize(horizontal: false, vertical: true)
            if let chosen {
                Text(AssistantsText.chosen(chosen)).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("assistants.answered")
                    .transition(.opacity)
            } else {
                VStack(spacing: T.Sp.s2) {
                    ForEach(question.options) { option in
                        Button { choose(option) } label: {
                            ZStack {
                                Text(option.label).lineLimit(nil).multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, T.Sp.s2)
                                    .opacity(answering == option.id ? 0 : 1)
                                if answering == option.id { ProgressView().controlSize(.small).tint(T.LD.fgFaint) }
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(answering != nil || !enabled)
                        .accessibilityIdentifier("assistants.option.\(option.id)")
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(T.Sp.s4)
        .overlay(RoundedRectangle(cornerRadius: T.R.lg, style: .continuous).stroke(T.LD.rule, lineWidth: 1))
    }
}
