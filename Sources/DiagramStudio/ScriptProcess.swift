import Darwin
import Foundation

/// Runs a script file as a process with the input on standard input, and
/// collects standard output and standard error. The process gets its own
/// process group, so `stop()` also ends the programs that the script
/// started, such as the awk of a shell script.
///
/// The app does not use NSUserUnixTask, the system's API for scripts in
/// ~/Library/Application Scripts. It runs each script through a system
/// service that passes no environment variables to the script and cannot
/// stop it, and the Scripts menu needs both.
final class ScriptProcess: @unchecked Sendable {
    struct Result: Equatable {
        var exit: ScriptExit
        var output: Data
        var error: Data
    }

    enum LaunchError: LocalizedError, Equatable {
        case notExecutable(String)
        case failed(String, Int32)

        var errorDescription: String? {
            switch self {
            case .notExecutable(let name):
                String(localized: "“\(name)” is not an executable file. In Terminal, make it executable with chmod +x, and give a script a first line such as #!/bin/zsh.")
            case .failed(let name, let code):
                String(localized: "“\(name)” could not start: \(String(cString: strerror(code))).")
            }
        }
    }

    private let lock = NSLock()
    private var processID: pid_t = 0
    private var finished = false

    /// Starts `executable` with `arguments` and waits until it ends and has
    /// closed its output. `arguments` does not include the program's name.
    func run(_ executable: URL, arguments: [String] = [], environment: [String: String], directory: URL?, input: Data) async throws -> Result {
        let (pid, stdinWrite, stdoutRead, stderrRead) = try launch(executable, arguments: arguments, environment: environment, directory: directory)
        lock.withLock { processID = pid }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let group = DispatchGroup()
                var output = Data(), error = Data()
                // The script may stop reading early; the write then fails
                // instead of raising SIGPIPE in the app.
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.write(input, to: stdinWrite)
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    output = Self.readAll(stdoutRead)
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    error = Self.readAll(stderrRead)
                    group.leave()
                }
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                // A program that the script started can keep the output
                // open; stop() still reaches it through the process group.
                group.wait()
                self.lock.withLock { self.finished = true }
                let exit: ScriptExit = (status & 0x7f) == 0 ? .exited((status >> 8) & 0xff) : .signaled(status & 0x7f)
                continuation.resume(returning: Result(exit: exit, output: output, error: error))
            }
        }
    }

    /// Ends the script and the programs it started: first politely, and
    /// after two seconds for certain.
    func stop() {
        let pid = lock.withLock { finished ? 0 : processID }
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            let pid = lock.withLock { finished ? 0 : processID }
            if pid > 0 { kill(-pid, SIGKILL) }
        }
    }

    // MARK: Launch

    private func launch(_ executable: URL, arguments: [String], environment: [String: String], directory: URL?) throws -> (pid_t, Int32, Int32, Int32) {
        let name = executable.lastPathComponent
        guard access(executable.path, X_OK) == 0 else { throw LaunchError.notExecutable(name) }
        var stdinPipe: [Int32] = [0, 0], stdoutPipe: [Int32] = [0, 0], stderrPipe: [Int32] = [0, 0]
        guard pipe(&stdinPipe) == 0 else { throw LaunchError.failed(name, errno) }
        guard pipe(&stdoutPipe) == 0 else { close(stdinPipe[0]); close(stdinPipe[1]); throw LaunchError.failed(name, errno) }
        guard pipe(&stderrPipe) == 0 else {
            for descriptor in stdinPipe + stdoutPipe { close(descriptor) }
            throw LaunchError.failed(name, errno)
        }
        _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory.path) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own process group for stop(), no other open files of the app,
        // and the default signal handling, whatever the app changed.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals)
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        close(stdinPipe[0]); close(stdoutPipe[1]); close(stderrPipe[1])
        guard result == 0 else {
            close(stdinPipe[1]); close(stdoutPipe[0]); close(stderrPipe[0])
            throw result == ENOEXEC || result == EACCES ? LaunchError.notExecutable(name) : LaunchError.failed(name, result)
        }
        return (pid, stdinPipe[1], stdoutPipe[0], stderrPipe[0])
    }

    private static func write(_ data: Data, to descriptor: Int32) {
        data.withUnsafeBytes { buffer in
            guard var pointer = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    break
                }
                remaining -= written
                pointer += written
            }
        }
        close(descriptor)
    }

    private static func readAll(_ descriptor: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 { data.append(buffer, count: count) }
            else if count < 0 && errno == EINTR { continue }
            else { break }
        }
        close(descriptor)
        return data
    }
}
