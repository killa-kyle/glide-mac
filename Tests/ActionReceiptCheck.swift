#if RECEIPT_CHECK
import AppKit
@main struct ActionReceiptCheck {
    static func main() {
        precondition(ActionFailure.classify("Focus changed before shortcut dispatch.", unresolved: false, covered: false) == .focus)
        precondition(ActionFailure.classify("private", unresolved: true, covered: false) == .labelMissingOrAmbiguous)
        precondition(ActionFailure.classify("private", unresolved: false, covered: false) == .other)
        precondition(RowNavigation.needsObservation(moves: 3, role: "AXOutline"))
        precondition(!RowNavigation.needsObservation(moves: 1, role: "AXTable"))
        precondition(!RowNavigation.needsObservation(moves: 3, role: "AXTextArea"))
        var history = TypingHistory()
        func send(_ checked: Bool = true, window: CGWindowID = 1) -> TypingHistory.Entry? {
            history.record("test-value", action: 2, pid: 3, window: window, verifiedNonSecure: checked)
        }
        precondition(send(false) == nil)
        let first = send()!
        precondition(first.pendingEditNotice(dispatched: 2)?.contains("last action typed") == true)
        precondition(first.pendingEditNotice(dispatched: 3) == nil)
        precondition(first.pendingEditNotice(dispatched: 1) == nil)
        precondition(first.count == 1 && first.report(in: "row test-value").contains("text: visible"))
        precondition(first.report(in: "other").contains("not visible"))
        precondition(send()!.report(in: "").contains("2 times"))
        precondition(send(window: 2)!.count == 1)
        history = .init()
        precondition(send()!.count == 1)
        precondition(first.report(in: nil).contains("not checked"))
        precondition(ActionFailure.classify("private", unresolved: false, covered: true) == .covered)
        print("Receipt checks passed")
    }
}
#endif
