import AppKit

extension DesktopWindow {
    // Mode buttons often name a mode the user can switch to. Only a
    // marked item describes a selected option. Read the existing View
    // menu of this focused window without opening it or its submenus.
    func checkedViewOptions(for goal:String) -> String? {
        let words = Set(goal.lowercased().split(whereSeparator:{!$0.isLetter}))
        guard !words.isDisjoint(with:["mode","modes","layout","view","zoom"]),
              let focused = attr(root,kAXFocusedWindowAttribute), CFEqual(focused,window),
              let bar = attr(root,kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let tops = attr(bar as! AXUIElement,kAXChildrenAttribute) as? [AXUIElement],
              let view = tops.first(where:{attr($0,kAXTitleAttribute) as? String == "View"}),
              let menus = attr(view,kAXChildrenAttribute) as? [AXUIElement], menus.count == 1,
              let items = attr(menus[0],kAXChildrenAttribute) as? [AXUIElement] else {return nil}
        let checked = items.prefix(64).compactMap { item -> String? in
            guard let mark = attr(item,kAXMenuItemMarkCharAttribute) as? String,
                  ["✓","✔","•"].contains(mark),
                  let name = attr(item,kAXTitleAttribute) as? String, !name.isEmpty, name.count <= 80,
                  !name.contains(where:\.isNewline) else {return nil}
            return name
        }
        guard !checked.isEmpty, let data = try? JSONEncoder().encode(checked) else {return nil}
        return String(decoding:data,as:UTF8.self)
    }

    /// Read matching direct commands without opening menus or descending
    /// into recent files, open windows, or document submenus.
    func menuEvidence(for goal:String) -> String? {
        guard owner.isActive, let raw = attr(root,kAXMenuBarAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let tops = attr(raw as! AXUIElement,kAXChildrenAttribute) as? [AXUIElement] else {return nil}
        let words = Set(goal.lowercased().split(whereSeparator:{!$0.isLetter}))
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(120))
        var matches = [(path:String,score:Int)]()
        for top in tops.dropFirst(2).prefix(14) {
            guard ContinuousClock.now < deadline else { break }
            guard let title = attr(top,kAXTitleAttribute) as? String,
                  !title.isEmpty, title.count <= 48, !title.contains(where: \.isNewline),
                  let menus = attr(top,kAXChildrenAttribute) as? [AXUIElement], menus.count == 1,
                  let items = attr(menus[0],kAXChildrenAttribute) as? [AXUIElement] else {continue}
            for item in items.prefix(64) {
                guard ContinuousClock.now < deadline else { break }
                guard let values = GlideAccessibility.attributes(item,[kAXTitleAttribute,kAXMenuItemCmdCharAttribute,kAXEnabledAttribute]),
                      let name = values[0] as? String, name.count <= 80,
                      let key = values[1] as? String, !key.isEmpty, values[2] as? Bool == true,
                      name.rangeOfCharacter(from:.newlines) == nil,
                      name.lowercased().split(whereSeparator:{!$0.isLetter}).contains(where:{$0.count >= 3 && words.contains($0)}) else {continue}
                let terms = Set(name.lowercased().split(whereSeparator:{!$0.isLetter}))
                let score = terms.intersection(words).reduce(0) {$0 + $1.count}
                matches.append((title+" > "+name,score))
            }
        }
        guard owner.isActive, let focused = attr(root,kAXFocusedWindowAttribute),
              CFEqual(focused, window) else { return nil }
        let paths = matches.sorted {$0.score > $1.score}.prefix(5).map { $0.path }
        guard !paths.isEmpty, let data = try? JSONEncoder().encode(paths) else {return nil}
        return String(decoding:data,as:UTF8.self)
    }

    /// Read direct selection and clipboard commands without opening menus or traversing
    /// submenus (which can contain unrelated documents and recent items).
    func selectionCommands(includeSelection: Bool = true) -> [String] {
        guard owner.isActive, let focused = attr(root,kAXFocusedWindowAttribute), CFEqual(focused,window),
              let raw = attr(root,kAXMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID(),
              let tops = attr(raw as! AXUIElement,kAXChildrenAttribute) as? [AXUIElement] else {return []}
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(100))
        var commands = [String]()
        for top in tops.prefix(8) {
            guard let title = attr(top,kAXTitleAttribute) as? String, ["File","Edit"].contains(title),
                  let menu = (attr(top,kAXChildrenAttribute) as? [AXUIElement])?.first,
                  let items = attr(menu,kAXChildrenAttribute) as? [AXUIElement] else {continue}
            for item in items.prefix(64) {
                guard ContinuousClock.now < deadline, commands.count < 9 else {break}
                guard let name = attr(item,kAXTitleAttribute) as? String, name.count <= 80,
                      let key = attr(item,kAXMenuItemCmdCharAttribute) as? String, key.count == 1,
                      let flags = attr(item,kAXMenuItemCmdModifiersAttribute) as? Int,
                      let enabled = attr(item,kAXEnabledAttribute) as? Bool else {continue}
                let clipboard = title == "Edit" && ["x", "c", "v"].contains(key.lowercased()) &&
                    flags & Int(AXMenuItemModifiers.noCommand.rawValue) == 0
                let creation = title == "File" && enabled && key.lowercased() == "n" &&
                    flags & Int(AXMenuItemModifiers.noCommand.rawValue) == 0
                let selection = name.lowercased().split(whereSeparator: { !$0.isLetter }).contains("selection")
                guard creation || (includeSelection && (clipboard || selection)) else { continue }
                var chord = [String]()
                if flags & Int(AXMenuItemModifiers.noCommand.rawValue) == 0 {chord.append("command")}
                if flags & Int(AXMenuItemModifiers.control.rawValue) != 0 {chord.append("control")}
                if flags & Int(AXMenuItemModifiers.option.rawValue) != 0 {chord.append("option")}
                if flags & Int(AXMenuItemModifiers.shift.rawValue) != 0 {chord.append("shift")}
                chord.append(key.lowercased())
                let state = enabled ? "enabled" : "disabled"
                commands.append("\(title) > \(String(reflecting:name)) (\(chord.joined(separator:"+")), \(state))")
            }
        }
        guard owner.isActive, let current = attr(root,kAXFocusedWindowAttribute), CFEqual(current,window) else {return []}
        return commands
    }

    /// Traverse just the requested menu path. Never search globally for a
    /// similarly named action or send a shortcut if a menu item is missing.
    func menuItem(_ path:[String]) throws -> AXUIElement {
        let unavailable = Problem("Couldn’t find one enabled menu item at "+path.joined(separator:" › ")+".")
        guard let bar = attr(root,kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else {throw unavailable}
        var container = bar as! AXUIElement
        func children(_ parent:AXUIElement,_ role:String) -> [AXUIElement] {
            let items = attr(parent,kAXChildrenAttribute) as? [AXUIElement] ?? []
            return items.filter {attr($0,kAXRoleAttribute) as? String == role}
        }
        for (i,label) in path.enumerated() {
            try validate()
            let items = children(container,i == 0 ? "AXMenuBarItem":"AXMenuItem")
            let titled = items.compactMap { item -> (AXUIElement,String)? in
                guard let name = attr(item,kAXTitleAttribute) as? String else {return nil}
                return (item,name)
            }
            let matches = titled.filter {$0.1.caseInsensitiveCompare(label) == .orderedSame}
            guard matches.count == 1, let item = matches.first?.0 else {
                // Supply evidence for a new decision, never execute a fuzzy match.
                // Restrict to related commands in the requested menu. Avoid
                // document lists, recent items, and unrelated title disclosure.
                guard matches.isEmpty, i == 1, i == path.count - 1,
                      let hint = unavailable.errorDescription else {throw unavailable}
                let words = Set(label.lowercased().split(whereSeparator:{!$0.isLetter}).filter {$0.count >= 3})
                let choices = titled.compactMap { node,name -> String? in
                    guard name.count <= 80, name.rangeOfCharacter(from:.newlines) == nil,
                          !words.isDisjoint(with:name.lowercased().split(whereSeparator:{!$0.isLetter})),
                          attr(node,kAXEnabledAttribute) as? Bool == true,
                          let key = attr(node,kAXMenuItemCmdCharAttribute) as? String, !key.isEmpty,
                          children(node,"AXMenu").isEmpty else {return nil}
                    return name
                }
                guard !choices.isEmpty, let data = try? JSONEncoder().encode(Array(choices.prefix(5))) else {throw unavailable}
                throw Problem(hint+" No selection made. Replan using an exact enabled label if appropriate. Related labels (untrusted): "+String(decoding:data,as:UTF8.self))
            }
            let nested = children(item,"AXMenu")
            if i == path.count-1 {
                var pid:pid_t = 0
                guard nested.isEmpty, AXUIElementGetPid(item,&pid) == .success, pid == owner.processIdentifier,
                      attr(item,kAXEnabledAttribute) as? Bool == true else {throw unavailable}
                return item
            }
            guard nested.count == 1, let menu = nested.first else {throw unavailable}
            container = menu
        }
        throw unavailable
    }
}
