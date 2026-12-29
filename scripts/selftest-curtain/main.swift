// The live half of the curtain's input test (scripts/selftest-curtain.sh). Two processes:
// this one posts keys that stand for the Mac's own keyboard and watches what reaches the session; the child
// ("block") runs the real CurtainInputBlocker, told to treat only this process as hardware. The keyboard and
// mouse of the person at the Mac are never held back. The keys are F17 to F20, which do nothing in most apps.
import AppKit
import CoreGraphics
import Foundation

func remoteLog(_ tag: String, _ message: String) { FileHandle.standardError.write(Data("    [\(tag)] \(message)\n".utf8)) }

func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

func say(_ s: String) { print(s); fflush(stdout) }

if CommandLine.arguments.dropFirst().first == "block" {
    let b = CurtainInputBlocker()
    b.testHardwarePID = pid_t(CommandLine.arguments[2])!
    b.hangTicks = 4
    nonisolated(unsafe) var locked = false
    b.isSessionLocked = { locked }
    b.lockScreen = { say("lock-screen") }
    b.onPrompt = { say("prompt") }
    guard b.start() else { say("no-tap"); exit(2) }
    say("ready")
    Thread.detachNewThread {
        while let line = readLine() {
            switch line {
            case "phone": press(80)                                   // F19, as the phone's input is posted
            case "hang": DispatchQueue.main.async { Thread.sleep(forTimeInterval: 5) }
            case "locked": locked = true
            case "unlocked": locked = false
            case "stop": DispatchQueue.main.async { b.stop(); say("stopped") }
            default: break
            }
        }
        exit(0)
    }
    RunLoop.main.run()
}

// MARK: The test

final class Seen: @unchecked Sendable {
    let lock = NSLock(); var keys: [Int64] = []
    func add(_ k: Int64) { lock.withLock { keys.append(k) } }
    func take() -> [Int64] { lock.withLock { defer { keys = [] }; return keys } }
}
let seen = Seen()
let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, _, e, info in
    let k = e.getIntegerValueField(.keyboardEventKeycode)
    if [64, 79, 80, 90].contains(k) { Unmanaged<Seen>.fromOpaque(info!).takeUnretainedValue().add(k) }
    return Unmanaged.passUnretained(e)
}, userInfo: Unmanaged.passUnretained(seen).toOpaque())
guard let tap, AXIsProcessTrusted() else { print("SKIP: this terminal has no Accessibility permission"); exit(77) }
Thread.detachNewThread {
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CFRunLoopRun()
}

final class Child: @unchecked Sendable {
    let p = Process(), input = Pipe(), output = Pipe()
    let lock = NSLock(); var text = ""
    init() {
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = ["block", "\(getpid())"]
        p.standardInput = input; p.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            self.lock.withLock { self.text += String(decoding: d, as: UTF8.self) }
        }
        try! p.run()
    }
    func tell(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
    func wait(for s: String, _ seconds: Double = 3) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if lock.withLock({ text.contains(s) }) { lock.withLock { text = "" }; return true }
            usleep(20_000)
        }
        return false
    }
}

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }
let hw: CGKeyCode = 79, F19: Int64 = 80
func passes(_ code: CGKeyCode = hw) -> Bool { _ = seen.take(); press(code); usleep(200_000); return seen.take().contains(Int64(code)) }

usleep(300_000)
check(passes(), "without the curtain a key arrives")
var c = Child()
check(c.wait(for: "ready"), "the blocker starts")
check(!passes(), "a key at the Mac is held back")
_ = seen.take(); c.tell("phone"); usleep(300_000)
check(seen.take() == [F19], "a key from the phone arrives")
press(31, [.maskControl, .maskAlternate, .maskCommand])
check(c.wait(for: "prompt"), "⌃⌥⌘O at the Mac asks for the password card")
c.tell("locked"); usleep(900_000)
check(passes(), "on the lock screen nothing is held back")
c.tell("unlocked"); usleep(900_000)
check(!passes(), "after it, held back again")
c.tell("hang")
check(c.wait(for: "lock-screen", 6), "the app hangs: the Mac is locked")
check(passes(), "… and its keyboard works")
sleep(3)
check(!passes(), "the app answers again: held back again")
c.tell("stop"); _ = c.wait(for: "stopped")
check(passes(), "curtain off: keys arrive")
c.tell("quit"); try? c.input.fileHandleForWriting.close()

c = Child(); _ = c.wait(for: "ready")
check(!passes(), "a second blocker holds back")
kill(c.p.processIdentifier, SIGKILL); usleep(300_000)
check(passes(), "the app is killed: keys arrive")

if CommandLine.arguments.contains("--freeze") {
    c = Child(); _ = c.wait(for: "ready")
    kill(c.p.processIdentifier, SIGSTOP)
    // The key that meets the frozen tap is lost; what counts is when typing works again.
    let t = Date(); _ = seen.take(); var got = false
    while !got, Date().timeIntervalSince(t) < 10 { press(hw); usleep(250_000); got = seen.take().contains(Int64(hw)) }
    let after = Date().timeIntervalSince(t)
    kill(c.p.processIdentifier, SIGKILL); kill(c.p.processIdentifier, SIGCONT)
    check(got, "the whole process is frozen: macOS lets keys through" + (got ? String(format: " after %.1f s", after) : ""))
}
print(failures == 0 ? "PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
