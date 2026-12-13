import Foundation
import Darwin

/// One bounded run of a local program: its own process group, a fixed
/// working directory, an explicit environment, the input on stdin and both
/// output pipes read in parallel with limits. Cancel and deadline stop the
/// whole group (SIGTERM, SIGKILL after 2 s); the child is always reaped and
/// exactly one result is returned. No file descriptor, ignored signal or
/// signal mask of the app is inherited.
struct PatchChildProcess {
    struct Output: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    enum Failure: Error, Equatable { case launch, timedOut, cancelled, stdoutTooLarge }

    final class Control: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func cancel() { lock.lock(); flag = true; lock.unlock() }
    }

    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let directory: String
    var input = Data()
    var stdoutLimit = 1024 * 1024
    var stderrLimit = 64 * 1024
    /// `waitpid(pid, &status, WNOHANG)`; replaced in tests to simulate a lost child.
    var waiter: @Sendable (pid_t, UnsafeMutablePointer<Int32>) -> pid_t = { waitpid($0, $1, WNOHANG) }
    /// Exit status reported when the child could not be waited for (already reaped elsewhere).
    static let lostStatus: Int32 = 255

    /// Monotonic "now" (seconds since boot); deadlines below are on this clock.
    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func run(deadline: Date) async throws -> Output {
        try await run(until: Self.now() + deadline.timeIntervalSinceNow)
    }

    /// Runs until `end` on the monotonic clock (`now()`).
    func run(until end: TimeInterval) async throws -> Output {
        let control = Control()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try self.runBlocking(until: end, control: control) })
                }
            }
        } onCancel: { control.cancel() }
    }

    func runBlocking(until end: TimeInterval, control: Control) throws -> Output {
        var stdinPipe: [Int32] = [-1, -1], stdoutPipe: [Int32] = [-1, -1], stderrPipe: [Int32] = [-1, -1]
        guard pipe(&stdinPipe) == 0 else { throw Failure.launch }
        guard pipe(&stdoutPipe) == 0 else { closeAll(stdinPipe); throw Failure.launch }
        guard pipe(&stderrPipe) == 0 else { closeAll(stdinPipe + stdoutPipe); throw Failure.launch }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)
        // Own process group (so a stop reaches grandchildren) and no inherited descriptors.
        // Default signal handling and an empty mask, whatever the app ignores or blocks (else a stop could be ignored).
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(stdinPipe[0]); close(stdoutPipe[1]); close(stderrPipe[1])
        let inFD = stdinPipe[1], outFD = stdoutPipe[0], errFD = stderrPipe[0]
        guard spawned == 0 else { closeAll([inFD, outFD, errFD]); throw Failure.launch }

        for fd in [inFD, outFD, errFD] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        _ = fcntl(inFD, F_SETNOSIGPIPE, 1)

        var inOpen = true, outOpen = true, errOpen = true
        var written = 0
        var out = Data(), err = Data()
        var failure: Failure?
        // Monotonic clock: a changed wall clock cannot stretch or shorten the run.
        func now() -> TimeInterval { Self.now() }
        var stopSent: TimeInterval?, killSent = false
        var exited = false, lost = false, exitStatus: Int32 = 0, exitedAt = TimeInterval.infinity
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)

        func closeInput() { if inOpen { close(inFD); inOpen = false } }
        if input.isEmpty { closeInput() }

        while true {
            if failure == nil {
                if control.isCancelled { failure = .cancelled } else if now() >= end { failure = .timedOut }
            }
            if failure != nil, stopSent == nil, !exited { kill(-pid, SIGTERM); stopSent = now() }
            if let stopSent, !killSent, now() - stopSent > 2 { kill(-pid, SIGKILL); killSent = true }

            if !exited {
                var status: Int32 = 0
                let result = waiter(pid, &status)
                if result == pid {
                    exited = true; exitStatus = status; exitedAt = now()
                    kill(-pid, SIGKILL)  // anything left in the group
                } else if result == -1 && errno != EINTR {
                    // ECHILD or worse: the child can no longer be waited for. Stop the group and end the run.
                    exited = true; lost = true; exitedAt = now()
                    kill(-pid, SIGKILL)
                }
            }
            if exited && (failure != nil || (!outOpen && !errOpen) || now() - exitedAt > 1) { break }

            var fds: [pollfd] = []
            if inOpen { fds.append(pollfd(fd: inFD, events: Int16(POLLOUT), revents: 0)) }
            if outOpen { fds.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)) }
            if errOpen { fds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }
            if fds.isEmpty { usleep(20_000); continue }
            _ = poll(&fds, nfds_t(fds.count), 50)

            for entry in fds where entry.revents != 0 {
                if entry.fd == inFD {
                    let n = input.withUnsafeBytes { raw in write(inFD, raw.baseAddress! + written, min(raw.count - written, 64 * 1024)) }
                    if n > 0 { written += n; if written >= input.count { closeInput() } }
                    else if n < 0 && errno != EAGAIN { closeInput() }
                } else {
                    let n = read(entry.fd, &buffer, buffer.count)
                    if n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR) {
                        if entry.fd == outFD { close(outFD); outOpen = false } else { close(errFD); errOpen = false }
                    } else if n > 0 {
                        if entry.fd == outFD {
                            if out.count + n > stdoutLimit { if failure == nil { failure = .stdoutTooLarge } }
                            else { out.append(contentsOf: buffer[0..<n]) }
                        } else if err.count < stderrLimit {
                            err.append(contentsOf: buffer[0..<min(n, stderrLimit - err.count)])
                        }
                    }
                }
            }
        }
        closeInput()
        if outOpen { close(outFD) }
        if errOpen { close(errFD) }
        if let failure { throw failure }
        let code: Int32 = lost ? Self.lostStatus : (exitStatus & 0x7f) == 0 ? (exitStatus >> 8) & 0xff : 128 + (exitStatus & 0x7f)
        return Output(status: code, stdout: out, stderr: err)
    }

    private func closeAll(_ fds: [Int32]) { fds.filter { $0 >= 0 }.forEach { close($0) } }
}
