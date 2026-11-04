import Foundation

/// Asks the model for a diagram and renders each answer. An answer that
/// fails to render goes back to the model with its error, up to `attempts`
/// tries in all. Suggest Fix and Diagram from Description use it; see
/// docs/assistant-design.md.
struct AssistantDiagramLoop {
    /// A diagram that renders.
    struct Result: Equatable {
        var source: String
        var svg: String
        /// The tries it took, from 1.
        var attempts: Int
    }

    enum Failure: LocalizedError, Equatable {
        /// No answer rendered. `error` is the last render error.
        case noRender(attempts: Int, error: String)
        /// The model gave the same code that failed.
        case unchanged

        var errorDescription: String? {
            switch self {
            case .noRender(let attempts, let error):
                String(localized: "The assistant could not make a diagram that renders in \(attempts) tries. The last error: \(error)")
            case .unchanged:
                String(localized: "The assistant gave back the same diagram, so it has no fix.")
            }
        }
    }

    var attempts = 3
    /// Sends a request and gives the answer.
    var send: (AssistantRequest) async throws -> String
    /// Renders a diagram's source, or throws its render error.
    var render: (String) async throws -> String
    /// Reports the try that starts, from 1.
    var progress: (Int) -> Void = { _ in }

    /// Runs the loop from a first request. `retry` makes the message that
    /// answers a failed render; `original` is code that does not count as
    /// an answer, such as the diagram that is being fixed.
    func run(_ first: AssistantRequest, original: String? = nil, retry: (_ error: String) throws -> String) async throws -> Result {
        var request = first
        var lastError = ""
        for attempt in 1...max(1, attempts) {
            try Task.checkCancellation()
            progress(attempt)
            let answer = try await send(request)
            let code = AssistantReplies.code(in: answer)
            if let original, Self.normalized(code) == Self.normalized(original), attempt == attempts {
                throw Failure.unchanged
            }
            do {
                let svg = try await render(code)
                return Result(source: code, svg: svg, attempts: attempt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error.localizedDescription
                request.messages.append(.init(role: .assistant, text: answer))
                request.messages.append(.init(role: .user, text: try retry(lastError)))
            }
        }
        throw Failure.noRender(attempts: max(1, attempts), error: lastError)
    }

    private static func normalized(_ code: String) -> String {
        code.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
