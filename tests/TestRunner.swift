import Darwin
import Foundation

public struct TestFailure: Error, CustomStringConvertible {
    public let message: String
    public let file: String
    public let line: UInt

    public var description: String {
        "\(file):\(line): \(message)"
    }
}

public final class TestRunner {
    public struct TestCase {
        public let name: String
        public let body: () throws -> Void
    }

    private var tests: [TestCase] = []
    private var passedCount = 0
    private var failedCount = 0

    public init() {}

    public func register(_ name: String, _ body: @escaping () throws -> Void) {
        tests.append(TestCase(name: name, body: body))
    }

    public func runAll() -> Int32 {
        print("Running \(tests.count) test(s)...")
        for test in tests {
            do {
                try test.body()
                passedCount += 1
                print("  [PASS] \(test.name)")
            } catch let failure as TestFailure {
                failedCount += 1
                print("  [FAIL] \(test.name) -> \(failure)")
            } catch {
                failedCount += 1
                print("  [FAIL] \(test.name) -> Unexpected error: \(error)")
            }
        }
        print("")
        print("Test Summary: \(passedCount) passed, \(failedCount) failed, \(tests.count) total")
        return failedCount == 0 ? 0 : 1
    }
}

// MARK: - Zero-Dependency Assertions

public func failTest(
    _ message: String = "Test failed",
    file: StaticString = #file,
    line: UInt = #line
) throws -> Never {
    throw TestFailure(message: message, file: "\(file)", line: line)
}

public func assertTrue(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "Expected condition to be true",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(message: message(), file: "\(file)", line: line)
    }
}

public func assertFalse(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "Expected condition to be false",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    if condition() {
        throw TestFailure(message: message(), file: "\(file)", line: line)
    }
}

public func assertEqual<T: Equatable>(
    _ actual: @autoclosure () -> T,
    _ expected: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    let lhs = actual()
    let rhs = expected()
    if lhs != rhs {
        let prefix = message()
        let detail = "Expected \(String(describing: lhs)) to equal \(String(describing: rhs))"
        let full = prefix.isEmpty ? detail : "\(prefix): \(detail)"
        throw TestFailure(message: full, file: "\(file)", line: line)
    }
}

public func assertNotEqual<T: Equatable>(
    _ actual: @autoclosure () -> T,
    _ unexpected: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    let lhs = actual()
    let rhs = unexpected()
    if lhs == rhs {
        let prefix = message()
        let detail = "Expected \(String(describing: lhs)) not to equal \(String(describing: rhs))"
        let full = prefix.isEmpty ? detail : "\(prefix): \(detail)"
        throw TestFailure(message: full, file: "\(file)", line: line)
    }
}

public func assertNil<T>(
    _ value: @autoclosure () -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    if let val = value() {
        let prefix = message()
        let detail = "Expected nil, got \(String(describing: val))"
        let full = prefix.isEmpty ? detail : "\(prefix): \(detail)"
        throw TestFailure(message: full, file: "\(file)", line: line)
    }
}

@discardableResult
public func assertNotNil<T>(
    _ value: @autoclosure () -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #file,
    line: UInt = #line
) throws -> T {
    guard let val = value() else {
        let prefix = message()
        let detail = "Expected non-nil value"
        let full = prefix.isEmpty ? detail : "\(prefix): \(detail)"
        throw TestFailure(message: full, file: "\(file)", line: line)
    }
    return val
}

public func assertApproxEqual(
    _ actual: Double,
    _ expected: Double,
    accuracy: Double = 1e-6,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #file,
    line: UInt = #line
) throws {
    if abs(actual - expected) > accuracy {
        let prefix = message()
        let detail = "Expected \(actual) to be within \(accuracy) of \(expected)"
        let full = prefix.isEmpty ? detail : "\(prefix): \(detail)"
        throw TestFailure(message: full, file: "\(file)", line: line)
    }
}

@main
public struct FlickdTestMain {
    public static func main() {
        // Isolate Logger.shared to a temporary file unless caller already overrode FLICKD_LOG_PATH,
        // so running tests never pollutes ~/Library/Logs/flickd.log.
        var autoTempLogPath: String? = nil
        if ProcessInfo.processInfo.environment["FLICKD_LOG_PATH"]?.isEmpty ?? true {
            let path = FileManager.default.temporaryDirectory
                .appendingPathComponent("flickd-test-shared-\(UUID().uuidString).log").path
            setenv("FLICKD_LOG_PATH", path, 1)
            autoTempLogPath = path
        }

        let runner = TestRunner()
        let isBundledMode = Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
            || CommandLine.arguments.contains("--bundle-mode")

        if isBundledMode {
            AppBundleForwardFlowTests.registerInBundleTests(in: runner)
        } else {
            ConfigTests.register(in: runner)
            GestureFilterTests.register(in: runner)
            LocalizationTests.register(in: runner)
            SystemIntegrationTests.register(in: runner)
            StatusBarTests.register(in: runner)
            EngineForwardFlowTests.register(in: runner)
            AppBundleForwardFlowTests.registerCLIHostTests(in: runner)
        }

        let code = runner.runAll()
        if let path = autoTempLogPath {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".1")
        }
        exit(code)
    }
}
