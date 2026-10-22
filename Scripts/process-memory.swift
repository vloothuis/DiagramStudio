// Prints the memory footprint of a process and of the helper processes that
// macOS counts as its own, such as WebKit's web content, GPU and networking
// processes. Each line has the process ID, the footprint in bytes and the
// name; the app comes first. The footprint is the figure that Activity
// Monitor shows as Memory. Scripts/measure-performance.sh uses it.
//
//   swiftc -O Scripts/process-memory.swift -o process-memory
//   ./process-memory <pid>
import Darwin

guard CommandLine.arguments.count == 2, let app = pid_t(CommandLine.arguments[1]) else {
    fputs("Usage: process-memory <pid>\n", stderr)
    exit(2)
}

// The process that macOS holds responsible for another, as Activity Monitor
// groups them. The function is in libSystem but has no header.
typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
    fputs("responsibility_get_pid_responsible_for_pid is missing.\n", stderr)
    exit(1)
}
let responsible = unsafeBitCast(symbol, to: ResponsibleFunction.self)

func footprint(_ pid: pid_t) -> UInt64? {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? info.ri_phys_footprint : nil
}

func name(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "?" }
    return String(cString: buffer).split(separator: "/").last.map(String.init) ?? "?"
}

var pids = [pid_t](repeating: 0, count: 8192)
let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
let helpers = pids.prefix(max(count, 0)).filter { $0 > 0 && $0 != app && responsible($0) == app }
for pid in [app] + helpers.sorted() {
    guard let bytes = footprint(pid) else { continue }
    print(pid, bytes, name(pid))
}
