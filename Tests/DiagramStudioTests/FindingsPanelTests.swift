import AppKit
import Testing
@testable import DiagramStudio

/// The findings panel's selection reveals each finding in the editor, as
/// Xcode's issue navigator does. A recorder stands in for the editor.
@MainActor
@Suite struct FindingsPanelSelectionTests {
    /// The reveals that the session asked the editor for: id and focus.
    final class Recorder {
        var reveals: [(id: String, focus: Bool)] = []
    }

    private func session(_ recorder: Recorder, shows: Bool = true) -> CheckerSession {
        // VoiceOver's announcements go to the app.
        _ = NSApplication.shared
        let session = CheckerSession()
        session.revealInEditor = { id, focus in
            recorder.reveals.append((id, focus))
            return shows ? CheckerSession.RevealedFinding(message: "Message of \(id)", checker: "Vale") : nil
        }
        return session
    }

    @Test func selectingARowRevealsItsFindingWithoutTheFocus() async {
        let recorder = Recorder()
        let session = session(recorder)
        session.panelSelection.wrappedValue = "vale#1#2"
        await session.waitForPanelReveal()
        #expect(session.selectedFindingID == "vale#1#2")
        #expect(recorder.reveals.map(\.id) == ["vale#1#2"])
        #expect(recorder.reveals.map(\.focus) == [false])
        // Tests run in parallel, so other announcements can follow.
        #expect(AccessibilityAnnouncer.history.contains("Message of vale#1#2 From Vale."))
    }

    @Test func theSameSelectionAgainRevealsNothingAndNoSelectionNothing() async {
        let recorder = Recorder()
        let session = session(recorder)
        session.selectFinding("a")
        session.selectFinding("a")
        await session.waitForPanelReveal()
        session.selectFinding(nil)
        await session.waitForPanelReveal()
        #expect(recorder.reveals.map(\.id) == ["a"])
        #expect(session.selectedFindingID == nil)
    }

    @Test func eachSelectionRevealsInOrderAndTheLastOneWins() async {
        let recorder = Recorder()
        let session = session(recorder)
        // As the arrow keys do: one selection after the other.
        for id in ["a", "b", "c"] { session.selectFinding(id) }
        await session.waitForPanelReveal()
        #expect(recorder.reveals.last?.id == "c")
        #expect(recorder.reveals.map(\.id) == recorder.reveals.map(\.id).sorted())
        #expect(session.selectedFindingID == "c")
    }

    @Test func aClickOnTheSelectedFindingRevealsItAgain() async {
        let recorder = Recorder()
        let session = session(recorder)
        // Nothing is selected, so there is nothing to reveal again.
        session.revealSelectedFinding()
        await session.waitForPanelReveal()
        #expect(recorder.reveals.isEmpty)
        session.selectFinding("a")
        await session.waitForPanelReveal()
        session.revealSelectedFinding()
        await session.waitForPanelReveal()
        #expect(recorder.reveals.map(\.id) == ["a", "a"])
        #expect(recorder.reveals.map(\.focus) == [false, false])
        #expect(session.selectedFindingID == "a")
    }

    @Test func returnOrADoubleClickMovesTheFocusToTheEditor() async {
        let recorder = Recorder()
        let session = session(recorder)
        session.selectFinding("a")
        await session.waitForPanelReveal()
        session.openFinding("a")
        await session.waitForPanelReveal()
        #expect(recorder.reveals.map(\.focus) == [false, true])
        #expect(session.selectedFindingID == "a")
    }

    @Test func aFindingThatTheEditorDoesNotShowIsNotAnnounced() async {
        let recorder = Recorder()
        let session = session(recorder, shows: false)
        #expect(await session.reveal(id: "gone", focus: false) == false)
        #expect(!AccessibilityAnnouncer.history.contains { $0.contains("gone") })
    }
}

/// The rows of the panel's list, which the debug server selects.
@Test func findingsPanelRowsFollowTheGrouping() {
    func finding(_ id: String, rule: String?, severity: FindingSeverity, line: Int) -> PanelFinding {
        PanelFinding(id: id, checker: rule == nil ? "Probe" : "Vale", rule: rule, severity: severity, message: id, text: id, line: line, fixes: [])
    }
    let findings = [
        finding("1", rule: "Style.Zeta", severity: .note, line: 1),
        finding("2", rule: nil, severity: .error, line: 2),
        finding("3", rule: "Style.Alpha", severity: .warning, line: 3),
        finding("4", rule: "Style.Zeta", severity: .error, line: 4),
    ]
    // By rule: the rules' names in order, a header row before each.
    #expect(FindingsPanel.tableRows(of: findings, by: .rule) == [nil, "2", nil, "3", nil, "1", "4"])
    #expect(FindingsPanel.order(of: findings, by: .rule).map(\.id) == ["2", "3", "1", "4"])
    // By severity: errors first.
    #expect(FindingsPanel.tableRows(of: findings, by: .severity) == [nil, "2", "4", nil, "3", nil, "1"])
}
