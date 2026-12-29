import LocalAuthentication

/// Is it the owner holding this iPhone? Face ID or Touch ID, and the iPhone's passcode when that fails.
enum OwnerCheck {
    enum Answer { case yes, no, noPasscode }

    static func ask(_ reason: String) async -> Answer {
        await withCheckedContinuation { c in
            LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
                c.resume(returning: ok ? .yes : (error as? LAError)?.code == .passcodeNotSet ? .noPasscode : .no)
            }
        }
    }
}
