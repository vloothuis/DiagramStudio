import DiagramStudioCore
import SwiftUI

/// The Comments tab of the inspector: the writer's comments in document
/// order. See docs/comments-design.md.
struct CommentsPanel: View {
    @ObservedObject var session: CommentSession
    @State private var confirmsDeleteAll = false

    var body: some View {
        VStack(spacing: 0) {
            if let problem = session.loadProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Divider()
            }
            if session.comments.comments.isEmpty {
                ContentUnavailableView("No Comments", systemImage: "text.bubble",
                                       description: Text("Select text and choose Edit > Add Comment."))
            } else {
                List(session.ordered) { comment in
                    CommentRow(session: session, comment: comment, isOutdated: session.locations[comment.id] == nil)
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text(storageLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if !session.comments.comments.isEmpty {
                    Button("Delete All…") { confirmsDeleteAll = true }
                        .controlSize(.small)
                }
            }
            .padding(8)
        }
        .confirmationDialog("Delete all comments of this document?", isPresented: $confirmsDeleteAll) {
            Button("Delete All", role: .destructive) { session.deleteAll() }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var storageLine: String {
        session.file == nil ? String(localized: "Comments are kept when the document is saved.")
            : String(localized: "Comments are kept on this Mac, not in the document. Moving the document loses them.")
    }
}

private struct CommentRow: View {
    @ObservedObject var session: CommentSession
    let comment: DocumentComment
    let isOutdated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(comment.quote)
                .font(.caption).italic().foregroundStyle(.secondary).lineLimit(2)
                .strikethrough(isOutdated)
            Text(comment.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(comment.modified, format: .dateTime.day().month().hour().minute())
                if comment.isResolved { Text("Resolved") }
                if isOutdated { Text("Text deleted") }
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .opacity(comment.isResolved ? 0.55 : 1)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { session.reveal(comment) }
        .accessibilityElement(children: .combine)
        .accessibilityAction { session.reveal(comment) }
        .contextMenu { actions }
        .accessibilityActions { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Edit…") { session.edit(comment) }
        if comment.isResolved {
            Button("Reopen") { session.setResolved(false, of: comment.id) }
        } else {
            Button("Resolve") { session.setResolved(true, of: comment.id) }
        }
        Button("Delete", role: .destructive) { session.delete(comment.id) }
    }
}

/// Edit > Add Comment…, and Edit… of a comment.
struct CommentSheet: View {
    @ObservedObject var session: CommentSession
    @State var draft: CommentSession.Draft
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.editing == nil ? "Add Comment" : "Edit Comment").font(.headline)
            Text(draft.quote)
                .font(.callout).italic().foregroundStyle(.secondary).lineLimit(4)
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
            TextEditor(text: $draft.text)
                .font(.body)
                .frame(minHeight: 100)
                .focused($focused)
                .accessibilityLabel("Comment")
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(.separator) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { session.draft = nil }
                    .keyboardShortcut(.cancelAction)
                Button(draft.editing == nil ? "Add" : "Save") { session.commit(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { focused = true }
    }
}
