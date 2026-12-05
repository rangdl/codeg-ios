import SwiftUI

/// What the session screen adds for editing a sent message and asking about
/// a passage (codeg 0.49): the actions the transcript's messages read, the
/// sheets they open, and the conversation links an ask's mention makes.
///
/// - Edit is offered only where the live connection said it rewinds
///   (``SessionDetailViewModel/offersEdit``) — never by version.
/// - Ask is version-gated and closes in place on codeg's 501
///   (`ServerCapabilities.shows(.askConversations)`).
/// - Both sheets close when the selected server's identity changes; the
///   editor also when the screen's conversation does.
struct EditAndAskChrome: ViewModifier {
    @ObservedObject var model: SessionDetailViewModel
    /// Opens a new draft session (an ask's); nil where the host can't navigate.
    let onOpenSession: ((NewSessionRequest) -> Void)?
    @EnvironmentObject private var capabilities: ServerCapabilities
    @Environment(\.openCodegConversation) private var openConversation
    /// The editor is up (its draft lives in the view model, so closing and
    /// reopening the sheet finds it as it was).
    @State private var editorShown = false
    @State private var asking: AskSelectionTarget?
    /// The ask picked in the selection sheet, opened once the sheet is gone
    /// (a push under a closing sheet is not reliable) — and only on the
    /// server it was picked on.
    @State private var pickedAsk: (draft: AskDraft, epoch: Int?)?

    private var editAction: TranscriptEditAction? {
        guard model.offersEdit else { return nil }
        return TranscriptEditAction(
            firstUserTurnID: model.firstUserTurnID,
            hold: model.editHold,
            request: { turn in if model.beginEdit(turn) { editorShown = true } }
        )
    }

    private var askAction: TranscriptAskAction? {
        guard onOpenSession != nil, capabilities.shows(.askConversations), model.canAskFromHere
        else { return nil }
        return TranscriptAskAction { text in
            asking = AskSelectionTarget(text: text, conversationID: model.conversationID)
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.transcriptEdit, editAction)
            .environment(\.transcriptAsk, askAction)
            // A conversation link in the transcript (an ask's mention of the
            // conversation it came from, the desktop's `@` session mentions)
            // opens that conversation here, on top of this one.
            .environment(\.openURL, OpenURLAction { url in
                if let id = Route.conversationID(linkedBy: url), let openConversation {
                    if id != model.conversationID { openConversation(id) }
                    return .handled
                }
                return .systemAction
            })
            // One `.sheet` for both: iOS 16 honours only the last modifier on a
            // view, so two would silently disable the edit sheet.
            .sheet(item: chromeSheet, onDismiss: { chromeSheetDismissed() }) { route in
                switch route {
                case .edit:
                    EditMessageSheet(model: model)
                case .ask(let target):
                    AskSelectionSheet(target: target) { passage in
                        // The screen may have moved on while the sheet was up.
                        guard target.conversationID == model.conversationID,
                              let draft = model.askDraft(about: passage) else { return }
                        pickedAsk = (draft, capabilities.identityEpoch)
                    }
                }
            }
            .closesOnServerIdentityChange($editorShown)
            .closesOnServerIdentityChange($asking)
            .onAppear { model.capabilities = capabilities }
            .onChange(of: capabilities.identityEpoch) { _ in model.capabilities = capabilities }
    }

    /// Up while asked for AND there is a draft: an edit the server admitted
    /// closes it.
    /// Both sheets this chrome can present, behind one `.sheet` (iOS 16 keeps
    /// only the last modifier on a view).
    private enum ChromeSheet: Identifiable {
        case edit
        case ask(AskSelectionTarget)

        var id: String {
            switch self {
            case .edit: return "edit"
            case .ask(let t): return "ask-\(t.id)"
            }
        }
    }

    private var chromeSheet: Binding<ChromeSheet?> {
        Binding(
            get: {
                if editorPresented.wrappedValue { return .edit }
                if let asking { return .ask(asking) }
                return nil
            },
            set: { route in
                if route == nil {
                    editorShown = false
                    asking = nil
                }
            }
        )
    }

    private func chromeSheetDismissed() {
        // The edit sheet's own close hook still runs when it was the one shown.
        if editorShown { model.editorClosed() }
        openPickedAsk()
    }

    private var editorPresented: Binding<Bool> {
        Binding(get: { editorShown && model.editDraft != nil }, set: { editorShown = $0 })
    }

    private func openPickedAsk() {
        guard let picked = pickedAsk else { return }
        pickedAsk = nil
        guard picked.epoch == capabilities.identityEpoch,
              picked.draft.parentConversationID == model.conversationID else { return }
        onOpenSession?(NewSessionRequest(ask: picked.draft))
    }
}
