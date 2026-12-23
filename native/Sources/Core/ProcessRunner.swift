import Darwin
import Foundation

/// Runs external tools (ffmpeg/ffprobe) with posix_spawn.
///
/// Both pipes are drained before waiting, so large outputs can't deadlock, and
/// POSIX_SPAWN_CLOEXEC_DEFAULT keeps concurrent spawns from inheriting each other's pipes.
enum ProcessRunner {
    struct Output {
        var status: Int32
        var stdout: Data
        var stderr: Data
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> Output {
        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw ToolError.processFailed("pipe() failed") }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw ToolError.processFailed("pipe() failed")
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &actions, &attributes, argv, environ)
        close(outPipe[1])
        close(errPipe[1])
        guard spawnResult == 0 else {
            close(outPipe[0]); close(errPipe[0])
            throw ToolError.processFailed("Could not launch \(executable): \(String(cString: strerror(spawnResult)))")
        }

        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        let errFD = errPipe[0]
        DispatchQueue.global(qos: .utility).async {
            errData = readAll(errFD)
            errDone.signal()
        }
        let outData = readAll(outPipe[0])
        errDone.wait()
        close(outPipe[0])
        close(errPipe[0])

        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let exitCode: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return Output(status: exitCode, stdout: outData, stderr: errData)
    }

    /// Runs a tool and returns stdout, throwing with stderr when it exits non-zero.
    static func check(_ executable: String, _ arguments: [String]) throws -> Data {
        let output = try run(executable, arguments)
        guard output.status == 0 else {
            let message = String(decoding: output.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ToolError.processFailed(message.isEmpty ? "\((executable as NSString).lastPathComponent) exited with status \(output.status)" : message)
        }
        return output.stdout
    }

    private static func readAll(_ fd: Int32) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 || errno != EINTR {
                break
            }
        }
        return data
    }
}
