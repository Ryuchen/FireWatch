import Foundation
import Darwin

private let uvicornLauncherScript = """
import os, sys, time, threading

parent_pid = int(os.environ.get("FIREWATCH_PARENT_PID", "0"))
def watchdog():
    while True:
        time.sleep(2)
        if parent_pid <= 1:
            os._exit(0)
        try:
            os.kill(parent_pid, 0)
        except OSError:
            os._exit(0)
threading.Thread(target=watchdog, daemon=True).start()

import uvicorn
uvicorn.run("server:app", host="127.0.0.1", port=int(sys.argv[1]), log_level="info")
"""

final class BackendLauncher {
    private var process: Process?
    private var logHandle: FileHandle?
    private(set) var baseURL: URL?

    private let applicationSupportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("FireWatch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func start() async -> URL? {
        if let baseURL { return baseURL }
        guard let bundle = Bundle.main.resourceURL else { return nil }
        let runtimePython = bundle.appendingPathComponent("PythonRuntime/bin/python3.13")
        let backendDir = bundle.appendingPathComponent("backend")
        let apiDir = backendDir.appendingPathComponent("apps/api")

        guard FileManager.default.isExecutableFile(atPath: runtimePython.path) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: apiDir.appendingPathComponent("server.py").path) else {
            return nil
        }
        guard let port = freePort() else { return nil }
        let url = URL(string: "http://127.0.0.1:\(port)")!

        let process = Process()
        process.executableURL = runtimePython
        process.currentDirectoryURL = apiDir
        process.arguments = ["-c", uvicornLauncherScript, "\(port)"]

        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "LANG": "en_US.UTF-8",
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONNOUSERSITE": "1",
        ]
        let dataDir = applicationSupportDir.appendingPathComponent("data", isDirectory: true)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        environment["FIREWATCH_TRACKING_DB"] = dataDir.appendingPathComponent("tracking.sqlite3").path
        environment["FIREWATCH_MARKET_DB"] = dataDir.appendingPathComponent("market.sqlite3").path
        environment["FIREWATCH_MODEL_CONFIG"] = dataDir.appendingPathComponent("model-settings.json").path
        environment["FIREWATCH_PARENT_PID"] = "\(ProcessInfo.processInfo.processIdentifier)"
        process.environment = environment

        let logURL = dataDir.appendingPathComponent("python-backend.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: logURL)
        try? logHandle?.truncate(atOffset: 0)
        self.logHandle = logHandle
        process.standardOutput = logHandle
        process.standardError = logHandle

        do {
            try process.run()
        } catch {
            return nil
        }
        self.process = process

        let healthy = await waitForHealth(url: url)
        if healthy {
            self.baseURL = url
            return url
        }
        if process.isRunning { process.terminate() }
        return nil
    }

    func stop() {
        guard let process else { return }
        if process.isRunning {
            process.terminate()
        }
        try? logHandle?.close()
        self.logHandle = nil
        self.process = nil
        self.baseURL = nil
    }

    private func freePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var bound = sockaddr_in()
        let nameResult = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: bound.sin_port))
    }

    private func waitForHealth(url: URL) async -> Bool {
        let deadline = Date().addingTimeInterval(60)
        let healthURL = url.appendingPathComponent("health")
        while Date() < deadline {
            if let process, !process.isRunning { return false }
            do {
                var request = URLRequest(url: healthURL, timeoutInterval: 2)
                request.httpMethod = "GET"
                let (_, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    return true
                }
            } catch {
                // keep polling
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    deinit {
        stop()
    }
}
