import AppKit
import SwiftUI

/// The Share Live View sheet: the server, the device approval while the Mac is
/// linked, then the link with Copy and Stop Sharing.
struct LiveViewSheet: View {
    @ObservedObject var session: LiveViewSession
    /// Starts sharing the window's diagram.
    let start: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Share Live View").font(.headline)
            content
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder private var content: some View {
        switch session.state {
        case .off:
            Text("Anyone with the link can watch this diagram in a web browser while this window is open. They see each change you make. They cannot edit it.")
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("Tin Can server") {
                TextField("https://tincan.example.com", text: $session.server)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if session.canStart { start() } }
            }
            buttons {
                Button("Cancel") { session.isSheetPresented = false }.keyboardShortcut(.cancelAction)
                Button("Start Sharing", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canStart)
            }
        case .starting:
            ProgressView("Starting…").frame(maxWidth: .infinity)
            buttons {
                Button("Cancel") { session.stop() }.keyboardShortcut(.cancelAction)
            }
        case .linking(let request):
            Text("Approve this Mac in Tin Can. The approval page opened in your browser. If it did not, open it and check that it shows this code:")
                .fixedSize(horizontal: false, vertical: true)
            Text(request.code)
                .font(.system(.title, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text("Code \(request.code)"))
            buttons {
                Button("Cancel") { session.stop() }.keyboardShortcut(.cancelAction)
                Button("Open Approval Page") { NSWorkspace.shared.open(request.approvalURL) }
            }
        case .sharing(let url):
            Text("This diagram is shared. Anyone with the link can watch it until you stop sharing or close the window.")
                .fixedSize(horizontal: false, vertical: true)
            Text(url.absoluteString)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
                .truncationMode(.middle)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            buttons {
                Button("Stop Sharing", role: .destructive) { session.stop() }
                Button(copied ? "Copied" : "Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    copied = true
                }
                Button("Done") { session.isSheetPresented = false }.keyboardShortcut(.defaultAction)
            }
        case .failed(let message):
            Text("The diagram could not be shared.").bold()
            Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            buttons {
                Button("Cancel") { session.reset(); session.isSheetPresented = false }.keyboardShortcut(.cancelAction)
                Button("Try Again") { session.reset() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Spacer()
            content()
        }
    }
}
