import AppKit
import ScreenCaptureKit
import ImageIO

extension MacAgentHost {
    struct UnresolvedLabel: LocalizedError {
        let reason: String
        var errorDescription: String? { "No click sent. " + reason }
    }

    struct InputBarrier: LocalizedError {
        let feedback: String
        var point: CGPoint? = nil
        var coveringWindow: CGWindowID? = nil
        var appBundleID: String? = nil
        var beforeDispatch = false
        var errorDescription: String? { feedback }
    }

    func executeOneAction(
        _ action: UIAction,
        target: ResolvedWindow,
        transform: FrameTransform?,
        selectingCopy: Bool,
        ticket: GlideInterruption.Ticket,
        heldMouse: inout CGEvent?,
        heldModifiers: inout [CGEvent],
        expectedRow: RowHit? = nil,
        onClick: (CGPoint) -> Void = { _ in },
        onTyped: (String, Bool) -> Void = { _, _ in }
    ) async throws {
        switch action.type {
        case "wait":
            let ms = max(10, min(3000, action.ms ?? 250))
            let end = ContinuousClock.now.advanced(by: .milliseconds(ms))
            while ContinuousClock.now < end {
                try checkAccess(ticket)
                let step = min(end, ContinuousClock.now.advanced(by: .milliseconds(100)))
                try await Task.sleep(until: step, clock: .continuous)
            }

        case "move":
            guard let x = action.x, let y = action.y else { throw Problem("move requires x and y.") }
            let point = try mapPoint(x: x, y: y, target: target, transform: transform)
            try await movePointer(to: point, target: target, dragging: false, ticket: ticket, heldMouse: &heldMouse)

        case "click", "click_label":
            // A process-targeted flagsChanged event does not set the global
            // keyboard state inherited by newly constructed mouse events.
            var clickFlags: CGEventFlags = []
            for release in heldModifiers where release.type == .flagsChanged {
                let code = CGKeyCode(truncatingIfNeeded: release.getIntegerValueField(.keyboardEventKeycode))
                if let modifier = NativeModifier(rawValue: code) { clickFlags.formUnion(modifier.flags) }
            }
            for name in action.modifiers ?? [] {
                guard let modifier = NativeModifier.named(name) else {
                    throw Problem("Unsupported click modifier. No click sent.")
                }
                clickFlags.formUnion(modifier.flags)
            }
            var clickedRow: AXUIElement?
            let point: CGPoint
            if action.type == "click", let x = action.x, let y = action.y {
                point = try mapPoint(x: x, y: y, target: target, transform: transform)
            } else if action.type == "click_label", let label = action.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                // The frame control may have no accessible label. Resolve an
                // explicit Close only on the identified obstruction, never by
                // guessing screen coordinates or closing the underlying document.
                if label.lowercased() == "close", clickFlags.isEmpty,
                   (action.clicks ?? 1) == 1, (action.button ?? "left") == "left",
                   (inputBlocks.values.contains(where: { $0.coveringWindow == target.windowID }) ||
                    (observedPanels[target.app.processIdentifier]?.windowID == target.windowID && target.hasKeyboardFocus)),
                   let subrole = GlideAccessibility.attribute(target.window, kAXSubroleAttribute) as? String,
                   subrole != "AXStandardWindow", target.app.isActive,
                   GlideAccessibility.windowID(for: target.window) == target.windowID,
                   focusedSheet(target) == nil,
                   let raw = GlideAccessibility.attribute(target.window, kAXCloseButtonAttribute),
                   CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    try checkAccess(ticket)
                    let button = raw as! AXUIElement
                    guard GlideAccessibility.attribute(button, kAXEnabledAttribute) as? Bool == true,
                          AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                        throw Problem("Panel Close was not confirmed. Inspect again before any input.")
                    }
                    return
                }
                point = try locateControlByLabel(label, in: target, row: &clickedRow)
            } else {
                throw Problem("Invalid click target.")
            }
            let wid = try verifyPointUncovered(point, target: target)
            if action.type == "click", focusedSheet(target) == nil {
                clickedRow = rowAtPoint(point, in: target)
            }
            if (action.clicks ?? 1) == 1, (action.button ?? "left") == "left",
               clickFlags.isEmpty, let panel = focusedSheet(target), isDocumentPanel(panel) {
                // PID mouse delivery can silently miss a system-owned panel.
                // Hit-test against this sheet, then use exactly one route.
                let controls = sheetControls(panel)
                let hits = controls.items.filter { item in
                    GlideAccessibility.attribute(item, kAXRoleAttribute) as? String == "AXButton" &&
                        GlideAccessibility.bounds(of: item)?.contains(point) == true
                }
                if controls.complete, hits.count == 1 {
                    try checkAccess(ticket)
                    guard target.app.isActive, let current = focusedSheet(target), CFEqual(panel, current),
                          GlideAccessibility.bounds(of: hits[0])?.contains(point) == true else {
                        throw InputBarrier(feedback: "The dialog changed before pressing its button. Reinspect the live controls.")
                    }
                    var result = AXError.failure
                    try ticket.post { result = AXUIElementPerformAction(hits[0], kAXPressAction as CFString) }
                    guard result == .success else {
                        throw InputBarrier(feedback: "Button press was not confirmed. Inspect its effect before retrying.")
                    }
                    try await Task.sleep(for: .milliseconds(150))
                    return
                }
            }
            try await movePointer(to: point, target: target, dragging: false, ticket: ticket, heldMouse: &heldMouse)
            if let expectedRow {
                guard let live = rowHit(point, in: target), live.matches(expectedRow) else {
                    throw InputBarrier(feedback: "The row at the requested point changed during the batch. No click sent.", beforeDispatch: true)
                }
            }
            if action.type == "click_label", let label = action.label,
               label.hasPrefix("Checkbox · "), let clickedRow {
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(target.root, Float(point.x), Float(point.y), &hit) == .success,
                      let hit, let current = nativeRow(hit), CFEqual(current, clickedRow),
                      GlideAccessibility.toggleLabel(hit, in: target.window) == label else {
                    throw UnresolvedLabel(reason: "The row under the pointer changed. Refresh the visible labels.")
                }
            }
            if selectingCopy {
                try verifyCollectionSelection(point, target: target)
            }
            let isRight = action.button == "right"
            let clicks = max(1, min(3, action.clicks ?? 1))
            let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
            let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
            let btn: CGMouseButton = isRight ? .right : .left
            // When the target window is verified active, frontmost, focused, and the
            // click point is verified uncovered by WindowServer z-order, deliver clicks
            // through the foreground HID tap (tagged VirtualInput.tag) so AppKit views
            // (Finder list view, NSOutlineView, double-click, Command/Shift multi-select)
            // see real WindowServer hit-testing and [NSEvent modifierFlags].
            let useDesktopClick = target.app.isActive &&
                NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.processIdentifier &&
                (focusedSheet(target) != nil || target.hasKeyboardFocus)
            func sendClickEvent(_ ev: CGEvent) {
                if useDesktopClick {
                    postDesktopEvent(ev)
                } else {
                    postEvent(ev, to: target.app.processIdentifier)
                }
            }
            var tempDesktopLifts: [CGEvent] = []
            defer {
                while let lift = tempDesktopLifts.popLast() {
                    lift.timestamp = DispatchTime.now().uptimeNanoseconds
                    postDesktopEvent(lift)
                }
            }
            if useDesktopClick,
               let moved = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                moved.flags = clickFlags
                try ticket.post { postDesktopEvent(moved) }
                pointer.show(point)
                lastPointerLocation = point
                try await Task.sleep(for: .milliseconds(12))
            }
            let clickModDepth = heldModifiers.count
            var runningClickFlags: CGEventFlags = []
            for release in heldModifiers where release.type == .flagsChanged {
                let code = CGKeyCode(truncatingIfNeeded: release.getIntegerValueField(.keyboardEventKeycode))
                if let modifier = NativeModifier(rawValue: code) { runningClickFlags.formUnion(modifier.flags) }
            }
            for name in action.modifiers ?? [] {
                guard let mod = NativeModifier.named(name) else { continue }
                if !runningClickFlags.contains(mod.flags) {
                    guard let press = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: true),
                          let lift = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: false) else {
                        throw Problem("Failed to create click modifier event.")
                    }
                    press.type = .flagsChanged
                    lift.type = .flagsChanged
                    lift.flags = runningClickFlags
                    runningClickFlags.insert(mod.flags)
                    press.flags = runningClickFlags
                    try ticket.post { sendClickEvent(press) }
                    if useDesktopClick {
                        tempDesktopLifts.append(lift)
                    } else {
                        heldModifiers.append(lift)
                    }
                }
            }
            if !tempDesktopLifts.isEmpty || heldModifiers.count > clickModDepth {
                try await Task.sleep(for: .milliseconds(18))
            }
            for c in 1...clicks {
                try checkAccess(ticket)
                let down: CGEvent
                let up: CGEvent
                if useDesktopClick {
                    guard let d = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: point, mouseButton: btn),
                          let u = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: point, mouseButton: btn) else {
                        throw Problem("Failed to synthesize foreground mouse event.")
                    }
                    d.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                    u.setIntegerValueField(.mouseEventClickState, value: Int64(c))
                    down = d
                    up = u
                } else {
                    down = try makeMouseEvent(type: downType, at: point, button: btn, clicks: c, target: target, windowID: wid)
                    up = try makeMouseEvent(type: upType, at: point, button: btn, clicks: c, target: target, windowID: wid)
                }
                down.flags = clickFlags
                up.flags = clickFlags
                // Pointer travel and modifier transitions suspend. Revalidate at dispatch.
                if useDesktopClick {
                    guard target.app.isActive,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.processIdentifier,
                          focusedSheet(target) != nil || target.hasKeyboardFocus,
                          try verifyPointUncovered(point, target: target, requireHit: true) == wid else {
                        throw InputBarrier(feedback: "The click target changed. Inspect the current selection before continuing.")
                    }
                }
                try ticket.post { sendClickEvent(down) }
                if useDesktopClick {
                    tempDesktopLifts.append(up)
                } else {
                    heldMouse = up
                }
                pointer.show(point)
                lastPointerLocation = point
                try await Task.sleep(for: .milliseconds(35))
                if useDesktopClick {
                    _ = tempDesktopLifts.popLast()
                } else {
                    heldMouse = nil
                }
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                sendClickEvent(up)
                onClick(point)
                if c < clicks { try await Task.sleep(for: .milliseconds(35)) }
            }
            if !tempDesktopLifts.isEmpty || heldModifiers.count > clickModDepth {
                try await Task.sleep(for: .milliseconds(18))
                while let lift = tempDesktopLifts.popLast() {
                    lift.timestamp = DispatchTime.now().uptimeNanoseconds
                    postDesktopEvent(lift)
                }
                while heldModifiers.count > clickModDepth {
                    let release = heldModifiers.removeLast()
                    release.timestamp = DispatchTime.now().uptimeNanoseconds
                    postEvent(release, to: target.app.processIdentifier)
                }
            }

            if let clickedRow {
                try await Task.sleep(for: .milliseconds(40))
                lastActionNote = selectionReceipt(row: clickedRow, target: target)
            }

        case "drag":
            guard let fx = action.from_x, let fy = action.from_y,
                  let tx = action.to_x, let ty = action.to_y else {
                throw Problem("drag requires from_x, from_y, to_x, to_y.")
            }
            let start = try mapPoint(x: fx, y: fy, target: target, transform: transform)
            let end = try mapPoint(x: tx, y: ty, target: target, transform: transform)
            let wid = try verifyPointUncovered(start, target: target)
            _ = try verifyPointUncovered(end, target: target)
            try await movePointer(to: start, target: target, dragging: false, ticket: ticket, heldMouse: &heldMouse)
            let down = try makeMouseEvent(type: .leftMouseDown, at: start, button: .left, clicks: 1, target: target, windowID: wid)
            let up = try makeMouseEvent(type: .leftMouseUp, at: end, button: .left, clicks: 1, target: target, windowID: wid)
            try ticket.post { self.postEvent(down, to: target.app.processIdentifier) }
            heldMouse = up
            try await Task.sleep(for: .milliseconds(60))
            try await movePointer(to: end, target: target, dragging: true, ticket: ticket, heldMouse: &heldMouse)
            try await Task.sleep(for: .milliseconds(40))
            heldMouse = nil
            up.timestamp = DispatchTime.now().uptimeNanoseconds
            postEvent(up, to: target.app.processIdentifier)

        case "scroll":
            let dy = action.resolvedDY
            let dx = action.resolvedDX
            guard dy != 0 || dx != 0 else {
                throw Problem("scroll requires non-zero dy (positive scrolls down, e.g. {\"type\":\"scroll\",\"dy\":600}) or dx.")
            }
            let point: CGPoint
            let wid: CGWindowID
            if let x = action.x, let y = action.y {
                point = try mapPoint(x: x, y: y, target: target, transform: transform)
                wid = try verifyPointUncovered(point, target: target)
            } else {
                (point, wid) = try findUncoveredContentPoint(in: target)
            }
            // Convention: dy > 0 scrolls DOWN (reveals content below) → negative macOS pixel delta.
            let totalY = -dy
            let totalX = -dx
            let steps = max(1, max(abs(totalY), abs(totalX)) / 180)
            let stepY = Int32(totalY / steps)
            let stepX = Int32(totalX / steps)
            let remY = Int32(totalY - Int(stepY) * steps)
            let remX = Int32(totalX - Int(stepX) * steps)
            pointer.show(point)
            lastPointerLocation = point
            for i in 0..<steps {
                try checkAccess(ticket)
                let chunkY = stepY + (i == steps - 1 ? remY : 0)
                let chunkX = stepX + (i == steps - 1 ? remX : 0)
                guard let ev = NativeEvents.wheel(vertical: chunkY, horizontal: chunkX) else {
                    throw Problem("Failed to create scroll event.")
                }
                try attachWindowLocation(ev, at: point, target: target, windowID: wid)
                try ticket.post { self.postEvent(ev, to: target.app.processIdentifier) }
                if i + 1 < steps { try await Task.sleep(for: .milliseconds(20)) }
            }

        case "key":
            guard let keyName = action.key, !keyName.isEmpty else { throw Problem("key requires key name.") }
            let mods = action.modifiers ?? []
            let chord = (mods + [keyName]).joined(separator: "+")
            guard let stroke = KeyStroke(chord) else {
                if NativeModifier.named(keyName.lowercased()) != nil {
                    throw InputBarrier(feedback: "No key sent. A modifier alone is not a shortcut. The modifiers field belongs to the key or click it modifies.", beforeDispatch: true)
                }
                throw Problem("Unsupported key: \(chord)")
            }
            let isCopyKey = stroke.code == 8 && stroke.flags == .maskCommand
            let isCutKey = stroke.code == 7 && stroke.flags == .maskCommand
            let isPasteKey = stroke.code == 9 && stroke.flags.contains(.maskCommand)
            let isMoveKey = stroke.code == 9 && stroke.flags == [.maskCommand, .maskAlternate]
            var pendingMoveURLs: [URL] = []
            if isPasteKey {
                // Inspect ONLY file URL metadata, never clipboard text or file contents.
                let (change, items, urls) = pasteboardFileMetadata()
                let intentionalClipboard = userGoal.localizedCaseInsensitiveContains("clipboard") ||
                    userGoal.localizedCaseInsensitiveContains("what i copied")
                if !urls.isEmpty {
                    if let reason = clipboardProvenance.validateFileTransfer(
                        currentChangeCount: change, pasteboardFileURLs: urls,
                        userRequestedClipboard: intentionalClipboard
                    ) {
                        throw InputBarrier(feedback: reason, beforeDispatch: true)
                    }
                    if isMoveKey || target.app.bundleIdentifier == "com.apple.finder" {
                        pendingMoveURLs = urls
                    }
                }
                if target.app.bundleIdentifier == "com.apple.finder", !destinations.isEmpty,
                   (stroke.flags.contains(.maskAlternate) || !urls.isEmpty) {
                    guard let folder = documentURL(target), target.hasKeyboardFocus,
                          focusedSheet(target) == nil, items == urls.count,
                          change == NSPasteboard.general.changeCount else {
                        throw InputBarrier(feedback: "No file transfer sent. Recheck the active folder and copied items.")
                    }
                    let outputs = destinations.filter {
                        $0.deletingLastPathComponent().path == folder.path && !FileManager.default.fileExists(atPath: $0.path)
                    }
                    guard evidence.matchesDelivery(items: urls, folder: folder, destinations: outputs),
                          target.hasKeyboardFocus, documentURL(target) == folder, NSPasteboard.general.changeCount == change else {
                        throw InputBarrier(feedback: "No file transfer sent. The selected set, names or destination do not match the pending outputs. Verify the filename first, select only the requested items and copy the selection again.")
                    }
                }
            }
            let copyBeforeChange = (isCopyKey || isCutKey) ? NSPasteboard.general.changeCount : 0
            // Hard safety guard: never accidentally quit an app via Cmd+Q.
            if stroke.flags.contains(.maskCommand) && stroke.code == 12 /* Q */ {
                throw Problem("Command+Q is blocked for safety.")
            }
            try checkNotSecureField(in: target)
            // Process-directed Escape/Return can leave an attached AXPopover (e.g., titlebar rename) open.
            if stroke.flags.isEmpty, let sheet = focusedSheet(target),
               GlideAccessibility.attribute(sheet, kAXRoleAttribute) as? String == "AXPopover" {
                if stroke.code == 53 /* Escape */ {
                    var actions: CFArray?
                    if AXUIElementCopyActionNames(sheet, &actions) == .success,
                       (actions as? [String])?.contains(kAXCancelAction) == true {
                        try checkAccess(ticket)
                        if AXUIElementPerformAction(sheet, kAXCancelAction as CFString) == .success {
                            try await Task.sleep(for: .milliseconds(120))
                            return
                        }
                    }
                } else if stroke.code == 36 /* Return */, let field = sheetTextField(target) {
                    var actions: CFArray?
                    if AXUIElementCopyActionNames(field, &actions) == .success,
                       (actions as? [String])?.contains(kAXConfirmAction) == true {
                        try checkAccess(ticket)
                        if AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success {
                            try await Task.sleep(for: .milliseconds(150))
                            return
                        }
                    }
                }
            }
            // A shortcut opening a nested panel returns before the new field
            // owns input. Never type its destination into the parent editor.
            let navigation = stroke.code == 5 && stroke.flags == [.maskCommand, .maskShift]
                && focusedSheet(target) != nil
            let previousField = navigation ? GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute) : nil
            if navigation, let field = sheetTextField(target) {
                try sendPanelKey(stroke.code, flags: stroke.flags, field: field, target: target, ticket: ticket)
            } else if stroke.flags.isEmpty, stroke.code == 36,
                      let field = nestedField(target) {
                try sendPanelKey(36, flags: [], field: field, target: target, ticket: ticket)
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(40))
                    try checkAccess(ticket)
                    if nestedField(target) == nil { return }
                }
                throw InputBarrier(feedback: "The nested dialog is still open. Check its selection before continuing.")
            } else {
                try await postKeyStroke(stroke, target: target, ticket: ticket, heldModifiers: &heldModifiers)
            }
            if isCopyKey || isCutKey {
                lastActionNote = try await recordCopyAfterDispatch(beforeChange: copyBeforeChange, ticket: ticket)
                if NSPasteboard.general.changeCount == copyBeforeChange {
                    lastActionNote = nil
                    throw InputBarrier(feedback: "Shortcut dispatched but the clipboard did not change. Previous transfer evidence cleared.")
                }
            } else if !pendingMoveURLs.isEmpty {
                lastActionNote = try await fileTransferReceipt(pendingMoveURLs, target: target, moving: isMoveKey, ticket: ticket)
            }
            if navigation {
                var candidate: AXUIElement?
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(40))
                    try checkAccess(ticket)
                    guard target.app.isActive else { break }
                    guard let current = nestedField(target),
                          previousField.map({ !CFEqual($0, current) }) == true else {
                        candidate = nil
                        continue
                    }
                    // The new editor may appear before its sheet owns focus.
                    if let candidate, CFEqual(candidate, current) { return }
                    candidate = current
                }
                throw InputBarrier(feedback: "Folder navigation was requested but a new field did not take focus. Remaining input was withheld. Inspect the active dialog and use its folder controls before entering a path.")
            }

        case "type":
            guard let text = action.text, !text.isEmpty else { throw Problem("type requires non-empty text.") }
            guard text.utf8.count <= 16_384 else { throw Problem("Text exceeds 16 KB limit.") }
            let checked = try checkNotSecureField(in: target)
            if let field = copyNameField(target) ?? target.inlineNameField {
                guard !text.contains("/"), !text.contains(":"),
                      text.rangeOfCharacter(from: .controlCharacters) == nil,
                      !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw Problem("A single filename is required. Use the location control for folders.")
                }
                try checkAccess(ticket)
                guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success,
                      GlideAccessibility.attribute(field, kAXValueAttribute) as? String == text else {
                    throw Problem("Could not verify the edited filename. Check the field before confirming.")
                }
                editedCopyName = (target.windowID, field, text)
                return
            }
            try await typeLiteral(text, target: target, ticket: ticket, heldModifiers: &heldModifiers)
            onTyped(text, checked)

        case "hold":
            guard let keyName = action.key, !keyName.isEmpty else { throw Problem("hold requires key name.") }
            try checkNotSecureField(in: target)
            if let mod = NativeModifier.named(keyName.lowercased()) {
                guard let press = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: true),
                      let lift = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: false) else {
                    throw Problem("Failed to create modifier hold event.")
                }
                press.type = .flagsChanged; press.flags = mod.flags
                lift.type = .flagsChanged; lift.flags = []
                try ticket.post { self.postEvent(press, to: target.app.processIdentifier) }
                heldModifiers.append(lift)
            } else if let stroke = KeyStroke(keyName) {
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: false) else {
                    throw Problem("Failed to create key hold event.")
                }
                down.flags = stroke.flags; up.flags = stroke.flags
                try ticket.post { self.postEvent(down, to: target.app.processIdentifier) }
                heldModifiers.append(up)
            } else {
                throw Problem("Unsupported hold key: \(keyName)")
            }

        case "release":
            if let up = heldMouse {
                heldMouse = nil
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                postEvent(up, to: target.app.processIdentifier)
            }
            while let up = heldModifiers.popLast() {
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                postEvent(up, to: target.app.processIdentifier)
            }

        case "angle":
            pointer.rotate(action.degrees ?? 0)

        case "menu":
            guard let path = action.path, path.count >= 2 else {
                throw Problem("menu requires a path array of at least 2 items, e.g. [\"File\", \"Duplicate\"].")
            }
            // An unsaved duplicate can expose Save… instead of Save. Use the
            // standard shortcut once, before any menu press, for this intent.
            if action.requestsSave, path.count == 2, path.first?.lowercased() == "file",
               branches[target.app.processIdentifier] != nil, documentURL(target) == nil,
               target.hasKeyboardFocus, focusedSheet(target) == nil, let save = KeyStroke("command+s") {
                try checkNotSecureField(in: target)
                try await postKeyStroke(save, target: target, ticket: ticket, heldModifiers: &heldModifiers)
                return
            }
            // Dismiss a lingering toolbar rename popover before invoking a menu command
            // so macOS NSDocument apps do not silently ignore or swallow the menu action.
            if let popover = focusedSheet(target),
               GlideAccessibility.attribute(popover, kAXRoleAttribute) as? String == "AXPopover" {
                var actions: CFArray?
                if AXUIElementCopyActionNames(popover, &actions) == .success,
                   (actions as? [String])?.contains(kAXCancelAction) == true {
                    try checkAccess(ticket)
                    if AXUIElementPerformAction(popover, kAXCancelAction as CFString) == .success {
                        try await Task.sleep(for: .milliseconds(160))
                    }
                }
            }
            let leafLower = (path.last ?? "").lowercased()
            let isCopyMenu = leafLower == "copy" || leafLower.hasPrefix("copy ")
            let isPasteMenu = leafLower == "paste" || leafLower.hasPrefix("paste ")
            let isMoveMenu = leafLower.hasPrefix("move ") && leafLower.contains("here")
            var pendingMoveMenuURLs: [URL] = []
            if isPasteMenu || isMoveMenu {
                let (change, _, urls) = pasteboardFileMetadata()
                let intentionalClipboard = userGoal.localizedCaseInsensitiveContains("clipboard") ||
                    userGoal.localizedCaseInsensitiveContains("what i copied")
                if !urls.isEmpty {
                    if let reason = clipboardProvenance.validateFileTransfer(
                        currentChangeCount: change, pasteboardFileURLs: urls,
                        userRequestedClipboard: intentionalClipboard
                    ) {
                        throw InputBarrier(feedback: reason, beforeDispatch: true)
                    }
                    if isMoveMenu || target.app.bundleIdentifier == "com.apple.finder" {
                        pendingMoveMenuURLs = urls
                    }
                }
            }
            let copyMenuBefore = isCopyMenu ? NSPasteboard.general.changeCount : 0
            let menuDocument = documentURL(target)
            let desktopWin = try DesktopWindow(target.app, selected: target.window)
            let item = try desktopWin.menuItem(path)
            try checkAccess(ticket)
            guard target.hasKeyboardFocus, documentURL(target) == menuDocument,
                  GlideAccessibility.attribute(item, kAXEnabledAttribute) as? Bool == true else {
                throw InputBarrier(feedback: "Menu target or availability changed. No command sent.", beforeDispatch: true)
            }
            var sent = AXError.failure
            try ticket.post { sent = AXUIElementPerformAction(item, kAXPressAction as CFString) }
            guard sent == .success else {
                throw Problem("Menu item \(path.joined(separator: " > ")) could not be triggered.")
            }
            try await Task.sleep(for: .milliseconds(180))
            if isCopyMenu {
                lastActionNote = try await recordCopyAfterDispatch(beforeChange: copyMenuBefore, ticket: ticket)
            } else if !pendingMoveMenuURLs.isEmpty {
                lastActionNote = try await fileTransferReceipt(pendingMoveMenuURLs, target: target, moving: isMoveMenu, ticket: ticket)
            }

        default:
            throw Problem("Unsupported action type: \(action.type)")
        }
    }

    // MARK: - Native Event & Coordinate Helpers

    private static let setWindowLocation = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map {
        unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self)
    }

    func mapPoint(x: Double, y: Double, target: ResolvedWindow, transform: FrameTransform?) throws -> CGPoint {
        let imgW = transform?.imageWidth ?? Double(target.bounds.width)
        let imgH = transform?.imageHeight ?? Double(target.bounds.height)
        guard imgW > 0, imgH > 0 else { throw Problem("Invalid frame dimensions.") }
        let localX = (x / imgW) * Double(target.bounds.width)
        let localY = (y / imgH) * Double(target.bounds.height)
        let clampedX = max(2, min(Double(target.bounds.width) - 2, localX))
        let clampedY = max(2, min(Double(target.bounds.height) - 2, localY))
        return CGPoint(x: target.bounds.minX + clampedX, y: target.bounds.minY + clampedY)
    }

    // A duplicate can appear beside its original in one window. Permit
    // selection only, with a fresh hit test after moving the pointer.
    private func verifyCollectionSelection(_ point: CGPoint, target: ResolvedWindow) throws {
        let issue = Problem("Select the copy's thumbnail or caption in the document list, then inspect it before editing.")
        var hit: AXUIElement?
        guard target.hasKeyboardFocus, focusedSheet(target) == nil,
              let branch = branches[target.app.processIdentifier],
              documentURL(target) == branch.original,
              AXUIElementCopyElementAtPosition(target.root, Float(point.x), Float(point.y), &hit) == .success,
              let item = hit,
              let role = GlideAccessibility.attribute(item, kAXRoleAttribute) as? String,
              ["AXStaticText", "AXImage"].contains(role) else { throw issue }
        var node = item
        var collection = false
        for _ in 0..<12 {
            guard let parent = GlideAccessibility.attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
            if CFEqual(node, target.window) {
                if collection { return }
                break
            }
            let kind = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String
            if kind == "AXList",
               GlideAccessibility.attribute(node, kAXSubroleAttribute) as? String == "AXCollectionList" {
                collection = true
            }
            if !collection && kind != "AXGroup" && kind != "AXList" { break }
        }
        throw issue
    }

    // Match the same native row values that observation exposes. Never
    // search arbitrary editable fields or use a cached row index as identity.
    struct RowHit {
        let row: AXUIElement
        let child: AXUIElement
        let role: String?
        let label: String?
        let bounds: CGRect?

        func matches(_ other: Self) -> Bool {
            CFEqual(row, other.row) && CFEqual(child, other.child) &&
                role == other.role && label == other.label && bounds == other.bounds
        }
    }

    func rowAtPoint(_ point: CGPoint, in target: ResolvedWindow) -> AXUIElement? {
        rowHit(point, in: target)?.row
    }

    func rowHit(_ point: CGPoint, in target: ResolvedWindow) -> RowHit? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(target.root, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let row = nativeRow(hit),
              let window = GlideAccessibility.attribute(row, kAXWindowAttribute), CFEqual(window, target.window)
        else { return nil }
        return RowHit(row: row, child: hit,
                      role: GlideAccessibility.attribute(hit, kAXRoleAttribute) as? String,
                      label: GlideAccessibility.toggleLabel(hit, in: target.window)
                          ?? GlideAccessibility.attribute(row, kAXDescriptionAttribute) as? String,
                      bounds: GlideAccessibility.bounds(of: hit))
    }

    private func nativeRow(_ element: AXUIElement) -> AXUIElement? {
        GlideAccessibility.nativeRow(of: element)
    }

    private func matchesRowValue(_ label: String, node: AXUIElement, window: AXUIElement) -> Bool {
        guard GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXTextField",
              GlideAccessibility.attribute(node, kAXSubroleAttribute) as? String != "AXSecureTextField",
              let value = GlideAccessibility.attribute(node, kAXValueAttribute) as? String,
              value.caseInsensitiveCompare(label) == .orderedSame,
              let owner = GlideAccessibility.attribute(node, kAXWindowAttribute), CFEqual(owner, window),
              nativeRow(node) != nil else { return false }
        return true
    }

    private func selectionReceipt(row: AXUIElement, target: ResolvedWindow) -> String {
        let title = DesktopWindow.name(target.window) ?? target.title
        let focus = target.hasKeyboardFocus ? "Focused" : "Not focused"
        let prefix = "\(focus): \(String(reflecting: String(title.prefix(80))))."
        guard let parent = GlideAccessibility.attribute(row, kAXParentAttribute),
              CFGetTypeID(parent) == AXUIElementGetTypeID() else { return prefix + " Row no longer available." }
        let table = parent as! AXUIElement
        var count = 0
        guard AXUIElementGetAttributeValueCount(table, kAXSelectedRowsAttribute as CFString, &count) == .success else {
            return prefix + " Selection unknown."
        }
        var raw: CFArray?
        guard count > 0 else { return prefix + " No rows selected." }
        guard count <= 12, AXUIElementCopyAttributeValues(table, kAXSelectedRowsAttribute as CFString, 0, count, &raw) == .success,
              let selected = raw as? [AXUIElement], selected.count == count else {
            return prefix + " Selected count: \(count)."
        }
        let names = selected.map { item -> String in
            // Many native tables expose an icon before the primary label.
            let children = GlideAccessibility.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children.prefix(4) {
                let nodes = GlideAccessibility.attribute(child, kAXRoleAttribute) as? String == "AXCell"
                    ? (GlideAccessibility.attribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? []) : [child]
                for node in nodes.prefix(6) {
                    guard let role = GlideAccessibility.attribute(node, kAXRoleAttribute) as? String,
                          role == "AXTextField" || role == "AXStaticText",
                          GlideAccessibility.attribute(node, kAXSubroleAttribute) as? String != "AXSecureTextField",
                          let name = GlideAccessibility.attribute(node, kAXValueAttribute) as? String,
                          !name.isEmpty else { continue }
                    if let raw = GlideAccessibility.attribute(node, kAXURLAttribute),
                       let url = (raw as? URL) ?? (raw as? String).flatMap({ URL(string: $0) }),
                       url.lastPathComponent == name {
                        return String(reflecting: String(name.prefix(60))) + selectedFiles.observe(url)
                    }
                    return String(reflecting: String(name.prefix(60)))
                }
            }
            return "?"
        }
        let hit = selected.contains { CFEqual($0, row) }
        return prefix + " Clicked row selected: \(hit). Selected \(count): " + names.joined(separator: ", ")
    }

    private func locateControlByLabel(_ label: String, in target: ResolvedWindow, row: inout AXUIElement?) throws -> CGPoint {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
        // Match labels in the same content surface used for observation.
        // Browser toolbar buttons can share names with links in the page.
        let sheet = focusedSheet(target)
        let web = sheet == nil ? findWebArea(in: target.window) : nil
        var queue: [AXUIElement] = [sheet ?? web ?? target.window]
        var i = 0
        var truncated = false
        var matches: [CGRect] = []
        while i < queue.count && i < 1600 && ContinuousClock.now < deadline {
            let node = queue[i]
            i += 1
            // When the page tree is still loading, a toolbar match can
            // silently redirect an intended page click to browser history.
            if sheet == nil, web == nil,
               GlideAccessibility.attribute(node, kAXRoleAttribute) as? String == "AXToolbar",
               let document = GlideAccessibility.attribute(target.window, kAXDocumentAttribute) as? String,
               let scheme = URL(string: document)?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                continue
            }
            let rowToggle = web == nil && sheet == nil && label.hasPrefix("Checkbox · ") &&
                GlideAccessibility.toggleLabel(node, in: target.window) == label
            if rowToggle || GlideAccessibility.matchesPointerLabel(label, element: node, window: target.window) ||
                (web == nil && sheet == nil && matchesRowValue(label, node: node, window: target.window)),
               let rect = GlideAccessibility.bounds(of: node), rect.width > 1, rect.height > 1,
               target.bounds.intersects(rect) {
                if web == nil && sheet == nil { row = nativeRow(node) }
                matches.append(rect)
            }
            // Traverse the same visible rows used by the observation, even
            // when a virtualized list has thousands of offscreen children.
            let rows = web == nil && sheet == nil &&
                ["AXOutline", "AXTable"].contains(GlideAccessibility.attribute(node, kAXRoleAttribute) as? String ?? "")
                ? GlideAccessibility.attribute(node, kAXVisibleRowsAttribute) as? [AXUIElement] : nil
            var visible = rows.flatMap { $0.isEmpty ? nil : $0 }
            if visible != nil, let header = GlideAccessibility.attribute(node, kAXHeaderAttribute),
               CFGetTypeID(header) == AXUIElementGetTypeID() {
                visible?.append(header as! AXUIElement)
            }
            if let children = visible ?? (GlideAccessibility.attribute(node, kAXChildrenAttribute) as? [AXUIElement]) {
                let remaining = max(0, 1600 - queue.count)
                if children.count > remaining { truncated = true }
                queue.append(contentsOf: children.prefix(remaining))
            }
        }
        guard !truncated, i == queue.count else {
            throw UnresolvedLabel(reason: "The visible control search was incomplete.")
        }
        if matches.isEmpty, web != nil {
            throw UnresolvedLabel(reason: "No visible match in the webpage.")
        }
        guard matches.count == 1, let rect = matches.first else {
            throw UnresolvedLabel(reason: "Found \(matches.count) visible matches for \(String(reflecting: label)).")
        }
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    func verifyPointUncovered(_ point: CGPoint, target: ResolvedWindow, requireHit: Bool = false) throws -> CGWindowID {
        let selfPID = getpid()
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] else {
            if requireHit { throw Problem("Window order unavailable.") }
            return target.windowID
        }
        for row in rows {
            guard let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  pid != selfPID,
                  (row[kCGWindowAlpha as String] as? CGFloat ?? 0) > 0,
                  let dict = row[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.contains(point) else { continue }

            let matchesPID = (pid == target.app.processIdentifier)
            let matchesID = (target.windowID == 0 || id == target.windowID)
            if matchesPID && (matchesID || focusedSheet(target) != nil) {
                return id
            }
            // Ignore transparent/status/menu-bar layers above normal windows.
            let layer = row[kCGWindowLayer as String] as? Int ?? 0
            if layer > 20 { continue }
            let ownerName = (row[kCGWindowOwnerName as String] as? String) ?? "another window"
            var winTitle = (row[kCGWindowName as String] as? String) ?? ""
            if matchesPID, layer > 0, let panel = auxiliaryWindow(root: target.root, id: id) {
                winTitle = DesktopWindow.name(panel) ?? winTitle
                let role = GlideAccessibility.attribute(panel, kAXSubroleAttribute) as? String ?? ""
                throw InputBarrier(feedback: "Same-app panel \(id) (\(winTitle), \(role), untrusted) covers the target. Inspect this panel with observe_window using window_id \(id). If you opened it, finish reading it and dismiss it before continuing in \(target.windowID). No click sent through the panel.", point: point, coveringWindow: id)
            }
            let clipped = r.intersection(target.bounds)
            let area = Int(clipped.width * clipped.height / max(1, target.bounds.width * target.bounds.height) * 100)
            let blocker = "\(ownerName)\(winTitle.isEmpty ? "" : " (\(winTitle))")"
            throw InputBarrier(feedback: "Window \(id) in \(blocker) (untrusted, layer \(layer)) covers this point and \(area)% of target \(target.windowID). No pointer input sent to this point. The target image alone hides the obstruction. Inspect desktop_state or the covering window. Use a different route such as a focused keyboard shortcut or menu. Do not repeat nearby clicks or close unrelated work.", point: point, coveringWindow: id)
        }
        if requireHit { throw Problem("No window at the original point.") }
        return target.windowID
    }

    private func findUncoveredContentPoint(in target: ResolvedWindow) throws -> (CGPoint, CGWindowID) {
        let candidates: [(Double, Double)] = [
            (0.50, 0.55), (0.50, 0.72), (0.35, 0.55), (0.65, 0.55), (0.50, 0.35), (0.25, 0.70), (0.75, 0.70)
        ]
        var lastErr: Error = Problem("Window is covered.")
        for (fx, fy) in candidates {
            let p = CGPoint(
                x: target.bounds.minX + target.bounds.width * fx,
                y: target.bounds.minY + target.bounds.height * fy
            )
            do {
                let wid = try verifyPointUncovered(p, target: target)
                return (p, wid)
            } catch {
                lastErr = error
            }
        }
        throw lastErr
    }

    private func attachWindowLocation(_ event: CGEvent, at p: CGPoint, target: ResolvedWindow, windowID: CGWindowID) throws {
        if event.type == .scrollWheel { event.location = p }
        else { NativeEvents.relocate(event, to: p) }
        if windowID != 0, let set = Self.setWindowLocation, let field = CGEventField(rawValue: 51) {
            event.setIntegerValueField(field, value: Int64(windowID))
            set(event, CGPoint(x: p.x - target.bounds.minX, y: p.y - target.bounds.minY))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        }
    }

    private func makeMouseEvent(
        type: CGEventType,
        at p: CGPoint,
        button: CGMouseButton,
        clicks: Int,
        target: ResolvedWindow,
        windowID: CGWindowID
    ) throws -> CGEvent {
        guard let ev = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else {
            throw Problem("Failed to synthesize mouse event.")
        }
        let prev = lastPointerLocation ?? p
        NativeEvents.mouse(ev, clicks: clicks, dx: Int64((p.x - prev.x).rounded()), dy: Int64((p.y - prev.y).rounded()))
        try attachWindowLocation(ev, at: p, target: target, windowID: windowID)
        return ev
    }

    private func movePointer(
        to end: CGPoint,
        target: ResolvedWindow,
        dragging: Bool,
        ticket: GlideInterruption.Ticket,
        heldMouse: inout CGEvent?
    ) async throws {
        let start = lastPointerLocation ?? end
        let dist = hypot(end.x - start.x, end.y - start.y)
        let steps = dragging ? max(6, min(24, Int(dist / 20))) : max(1, min(6, Int(dist / 80)))
        for s in 1...steps {
            try checkAccess(ticket)
            let t = Double(s) / Double(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            // Cosmetic travel may cross another window. Do not deliver
            // motion there or mistake it for an obstruction at the endpoint.
            // Every drag sample and the final point still require a hit test.
            if !dragging && s < steps && !target.bounds.contains(p) { continue }
            let wid = try verifyPointUncovered(p, target: target)
            let ev = try makeMouseEvent(
                type: dragging ? .leftMouseDragged : .mouseMoved,
                at: p,
                button: .left,
                clicks: dragging ? 1 : 0,
                target: target,
                windowID: wid
            )
            if dragging, let up = ev.copy() {
                up.type = .leftMouseUp
                heldMouse = up
            }
            try ticket.post { self.postEvent(ev, to: target.app.processIdentifier) }
            pointer.show(p)
            lastPointerLocation = p
            if steps > 1 { try await Task.sleep(for: .milliseconds(dragging ? 12 : 8)) }
        }
    }

    @discardableResult
    private func checkNotSecureField(in target: ResolvedWindow) throws -> Bool {
        guard let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let node = raw as! AXUIElement
        if GlideAccessibility.attribute(node, kAXSubroleAttribute) as? String == "AXSecureTextField" {
            throw Problem("Refused: focused element is a secure password field.")
        }
        return true
    }

    private func postKeyStroke(
        _ stroke: KeyStroke,
        target: ResolvedWindow,
        ticket: GlideInterruption.Ticket,
        heldModifiers: inout [CGEvent]
    ) async throws {
        if stroke.code == 0, stroke.flags == .maskCommand, let field = sheetTextField(target),
           let value = GlideAccessibility.attribute(field, kAXValueAttribute) as? String {
            var range = CFRange(location: 0, length: value.utf16.count)
            try checkAccess(ticket)
            if let selection = AXValueCreate(.cfRange, &range),
               AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection) == .success { return }
        }
        let pid = target.app.processIdentifier
        let mods = NativeModifier.additions(for: stroke.flags, active: [])
        // Dynamic alternate menu shortcuts on macOS (e.g. Option+Command+V Move Item Here,
        // Control+Command+N New Folder with Selection, Option+Shift+Command+V) check
        // WindowServer HID modifier state. Use verified foreground desktop delivery only
        // for Command+(Option|Control) chords when target is active, frontmost, and focused.
        let useDesktopChord = stroke.flags.contains(.maskCommand) &&
            (stroke.flags.contains(.maskAlternate) || stroke.flags.contains(.maskControl)) &&
            target.app.isActive &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
            (focusedSheet(target) != nil || target.hasKeyboardFocus)
        func sendKeyEvent(_ ev: CGEvent) {
            if useDesktopChord {
                postDesktopEvent(ev)
            } else {
                postEvent(ev, to: pid)
            }
        }
        var desktopLifts: [CGEvent] = []
        defer {
            while let lift = desktopLifts.popLast() {
                lift.timestamp = DispatchTime.now().uptimeNanoseconds
                postDesktopEvent(lift)
            }
        }
        var activeFlags: CGEventFlags = []
        let depth = heldModifiers.count

        for mod in mods {
            guard let press = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: true),
                  let lift = CGEvent(keyboardEventSource: nil, virtualKey: mod.rawValue, keyDown: false) else {
                throw Problem("Failed to create modifier event.")
            }
            press.type = .flagsChanged
            lift.type = .flagsChanged
            lift.flags = activeFlags
            activeFlags.insert(mod.flags)
            press.flags = activeFlags
            try ticket.post { sendKeyEvent(press) }
            if useDesktopChord {
                desktopLifts.append(lift)
            } else {
                heldModifiers.append(lift)
            }
        }
        if useDesktopChord {
            try await Task.sleep(for: .milliseconds(15))
        }

        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: false) else {
            throw Problem("Failed to create keyboard event.")
        }
        down.flags = activeFlags
        up.flags = activeFlags
        if useDesktopChord {
            try checkAccess(ticket)
            guard target.app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  focusedSheet(target) != nil || target.hasKeyboardFocus else {
                throw InputBarrier(feedback: "Focus changed before shortcut dispatch. Inspect the active window.")
            }
        }
        try ticket.post { sendKeyEvent(down) }
        if useDesktopChord {
            desktopLifts.append(up)
        } else {
            heldModifiers.append(up)
        }
        try await Task.sleep(for: .milliseconds(25))

        while let lift = desktopLifts.popLast() {
            lift.timestamp = DispatchTime.now().uptimeNanoseconds
            postDesktopEvent(lift)
        }
        while heldModifiers.count > depth {
            let release = heldModifiers.removeLast()
            release.timestamp = DispatchTime.now().uptimeNanoseconds
            postEvent(release, to: pid)
        }
        // Return can commit a row and replace its active editor asynchronously;
        // Cmd+N opens a new item/window; Cmd+S flushes NSDocument to disk.
        if stroke.code == 36 { try await Task.sleep(for: .milliseconds(240)) }
        else if stroke.flags.contains(.maskCommand) && stroke.code == 45 /* Cmd+N */ {
            try await Task.sleep(for: .milliseconds(180))
        } else if stroke.flags.contains(.maskCommand) && stroke.code == 1 /* Cmd+S */ {
            try await Task.sleep(for: .milliseconds(240))
        }
    }

    private func nestedField(_ target: ResolvedWindow) -> AXUIElement? {
        guard let sheet = focusedSheet(target), isDocumentPanel(sheet),
              let raw = GlideAccessibility.attribute(sheet, kAXParentAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              isDocumentPanel(raw as! AXUIElement) else { return nil }
        return sheetTextField(target)
    }

    // The system panel consumes these shortcuts on the foreground event
    // route. Bind both edges to one ticket and never send text this way.
    private func sendPanelKey(_ code: CGKeyCode, flags: CGEventFlags, field: AXUIElement,
                              target: ResolvedWindow, ticket: GlideInterruption.Ticket) throws {
        try checkAccess(ticket)
        guard target.app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == target.app.processIdentifier,
              let current = sheetTextField(target), CFEqual(field, current),
              let panel = focusedSheet(target), isDocumentPanel(panel),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw InputBarrier(feedback: "Dialog focus changed. Inspect the active panel before continuing.")
        }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: VirtualInput.tag)
        }
        try ticket.post {
            EventDestination.desktop.send(down)
            EventDestination.desktop.send(up)
        }
    }

    func sheetTextField(_ target: ResolvedWindow) -> AXUIElement? {
        guard focusedSheet(target) != nil,
              let focus = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        let field = focus as! AXUIElement
        guard let role = GlideAccessibility.attribute(field, kAXRoleAttribute) as? String,
              ["AXTextField", "AXComboBox"].contains(role),
              GlideAccessibility.attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField" else { return nil }
        return field
    }

    private func typeLiteral(
        _ text: String,
        target: ResolvedWindow,
        ticket: GlideInterruption.Ticket,
        heldModifiers: inout [CGEvent]
    ) async throws {
        // After clicking an Add button or pressing Cmd+N, an inline row editor may
        // take ~100–200 ms to claim AX focus. Wait briefly rather than dropping item #1.
        let focusWaitEnd = ContinuousClock.now.advanced(by: .milliseconds(250))
        while ContinuousClock.now < focusWaitEnd {
            if let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
               CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let role = GlideAccessibility.attribute(raw as! AXUIElement, kAXRoleAttribute) as? String ?? ""
                if ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXDateTimeArea", "AXWebArea"].contains(role) ||
                   GlideAccessibility.attribute(raw as! AXUIElement, "AXEditable") as? Bool == true {
                    break
                }
            }
            try checkAccess(ticket)
            try await Task.sleep(for: .milliseconds(45))
        }
        // Segmented native fields take a Date. Key events edit just the selected segment.
        if let focus = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
           CFGetTypeID(focus) == AXUIElementGetTypeID() {
            let field = focus as! AXUIElement
            if GlideAccessibility.attribute(field, kAXRoleAttribute) as? String == "AXDateTimeArea",
               let original = GlideAccessibility.attribute(field, kAXValueAttribute) as? Date {
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX")
                parser.defaultDate = original
                parser.dateFormat = text.contains(":") ? "HH:mm" : "yyyy-MM-dd"
                guard let date = parser.date(from: text), parser.string(from: date) == text else {
                    throw Problem("Use yyyy-MM-dd for a date or HH:mm for a time.")
                }
                try checkAccess(ticket)
                guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, date as CFDate) == .success else {
                    throw Problem("The date control did not accept the value. Inspect it again.")
                }
                return
            }
        }
        if let field = sheetTextField(target) {
            try checkAccess(ticket)
            // A direct AX write changes the displayed path without triggering
            // native folder completion. Deliver just the separator as input.
            if text.hasPrefix("/"), let nested = nestedField(target), CFEqual(nested, field),
               !text.contains("\n"), text.count > 1,
               (try? URL(fileURLWithPath: text).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let prefix = text.hasSuffix("/") ? String(text.dropLast()) : text
                guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, prefix as CFString) == .success,
                      GlideAccessibility.attribute(field, kAXValueAttribute) as? String == prefix else {
                    throw InputBarrier(feedback: "The nested field did not accept the folder path. Reinspect before continuing.")
                }
                var range = CFRange(location: prefix.utf16.count, length: 0)
                guard let caret = AXValueCreate(.cfRange, &range),
                      AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, caret) == .success else {
                    throw InputBarrier(feedback: "Folder field selection changed. Verify the path before continuing.")
                }
                try sendPanelKey(44, flags: [], field: field, target: target, ticket: ticket)
                try await Task.sleep(for: .milliseconds(500))
                guard (GlideAccessibility.attribute(field, kAXValueAttribute) as? String) == prefix + "/" else {
                    throw InputBarrier(feedback: "Folder completion changed the entered path. Inspect the selected location.")
                }
                return
            }
            if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success { return }
        }
        // File-backed editors need native edit events so document change
        // tracking runs before Save. Keep atomic AX insertion for other fields.
        if text.contains("\n"), documentURL(target) == nil,
           let raw = GlideAccessibility.attribute(target.root, kAXFocusedUIElementAttribute),
           CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let field = raw as! AXUIElement
            let role = GlideAccessibility.attribute(field, kAXRoleAttribute) as? String
            var writable = DarwinBoolean(false)
            if role == "AXTextArea",
               AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
               writable.boolValue {
                try checkAccess(ticket)
                if AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                    return
                }
            }
        }

        // General Unicode keyboard typing (works in web forms, Reminders, Safari, Slack, native fields).
        let pid = target.app.processIdentifier
        let lines = text.components(separatedBy: "\n")
        for (lineIdx, line) in lines.enumerated() {
            var chunk = ""
            func flush(_ s: String) async throws {
                guard !s.isEmpty else { return }
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                    throw Problem("Failed to create Unicode keyboard event.")
                }
                let units = Array(s.utf16)
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                try ticket.post { self.postEvent(down, to: pid) }
                try? await Task.sleep(for: .milliseconds(2))
                postEvent(up, to: pid)
                try await Task.sleep(for: .milliseconds(2))
            }

            for ch in line {
                let s = String(ch)
                if chunk.utf16.count + s.utf16.count > 16 {
                    try await flush(chunk)
                    chunk = ""
                }
                chunk += s
            }
            try await flush(chunk)

            if lineIdx + 1 < lines.count {
                try await postKeyStroke(KeyStroke("return")!, target: target, ticket: ticket, heldModifiers: &heldModifiers)
            }
        }
    }

    func postEvent(_ event: CGEvent, to pid: pid_t) {
        event.setIntegerValueField(.eventSourceUserData, value: VirtualInput.tag)
        EventDestination.process(pid).send(event)
    }

    func postDesktopEvent(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: VirtualInput.tag)
        EventDestination.desktop.send(event)
    }

    private func pasteboardFileMetadata() -> (changeCount: Int, itemCount: Int, fileURLs: [URL]) {
        let board = NSPasteboard.general
        let change = board.changeCount
        let items = board.pasteboardItems ?? []
        let urls = items.compactMap { item -> URL? in
            guard let value = item.string(forType: .fileURL) else { return nil }
            return URL(string: value)?.standardizedFileURL
        }
        return (change, items.count, urls)
    }

    private func recordCopyAfterDispatch(beforeChange: Int, ticket: GlideInterruption.Ticket) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(220))
        while NSPasteboard.general.changeCount == beforeChange && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            try checkAccess(ticket)
        }
        let (after, _, urls) = pasteboardFileMetadata()
        return clipboardProvenance.recordCopy(before: beforeChange, after: after, fileURLs: urls)
    }

    private func fileTransferReceipt(_ urls: [URL], target: ResolvedWindow, moving: Bool, ticket: GlideInterruption.Ticket) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(550))
        while moving && ContinuousClock.now < deadline {
            if urls.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) { break }
            try await Task.sleep(for: .milliseconds(45))
            try checkAccess(ticket)
        }
        let moved = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }.count
        if moved == urls.count { clipboardProvenance.consumeMove() }
        let source = "Original paths still present: \(urls.count - moved)/\(urls.count)."
        guard let folder = documentURL(target), folder.isFileURL,
              (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return source + " Destination not verified."
        }
        let present = urls.filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.lastPathComponent).path)
        }.count
        let observed = "Current folder \(String(reflecting: folder.lastPathComponent)) contains \(present)/\(urls.count) matching names. Existing names alone do not prove a move."
        if let continuity = targetContinuity.noteTransfer(urls, folder: folder, moving: moving) {
            return source + " " + observed + " " + continuity
        }
        return source + " " + observed
    }
}
