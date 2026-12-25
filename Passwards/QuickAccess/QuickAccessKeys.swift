import AppKit

/// The keys of Quick Access. They work whatever has the focus in the panel.
enum QuickAccessKeys {
    /// False leaves the key to the text field.
    static func handle(_ event: NSEvent, in panel: NSWindow?, model: QuickAccessModel) -> Bool {
        let editor = panel?.firstResponder as? NSTextView
        // An unfinished accent or Asian character needs these keys itself.
        if editor?.hasMarkedText() == true { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = Int(event.keyCode)

        if key == 53, modifiers.isEmpty { // Esc
            model.escape()
            return true
        }
        // The letter as it is with ⌘ alone: Hebrew and Cyrillic layouts have no "c"
        // otherwise, and Option changes it on most.
        let letter = event.characters(byApplyingModifiers: .command)?.lowercased()
        if letter == "w", modifiers == .command {
            model.hide()
            return true
        }
        guard model.store != nil else { return false } // the password field has the rest
        // By position too: French layouts have the digits only with Shift. Always taken,
        // or the app's menu would act on it and bring up the main window.
        if modifiers == .command, let digit = digitKeys.firstIndex(of: key).map({ $0 + 1 }) ?? letter.flatMap(Int.init), digit > 0 {
            model.selectScope(digit - 1)
            return true
        }
        switch (key, modifiers) {
        case (126, []): model.move(by: -1) // ↑
        case (125, []): model.move(by: 1) // ↓
        case (124, []): // → at the end of the text
            guard model.page == .results, model.selected != nil, editor.map(isAtEnd) ?? true else { return false }
            model.showActions()
        case (123, []): // ←
            guard model.isShowingItem else { return false }
            model.back()
        case (36, []), (76, []): model.submit() // Return, Enter
        case (36, .option), (76, .option): model.perform(.openAndFill)
        default: return shortcut(letter, modifiers, editor: editor, model: model)
        }
        return true
    }

    private static func shortcut(_ character: String?, _ modifiers: NSEvent.ModifierFlags, editor: NSTextView?, model: QuickAccessModel) -> Bool {
        switch (character, modifiers) {
        case ("c", .command):
            // Text selected in the search field is copied as anywhere else.
            if let editor, editor.selectedRange().length > 0, !model.isShowingItem { return false }
            model.perform(.copyPrimary)
        case ("c", [.command, .shift]): model.perform(.copyPassword)
        case ("c", [.command, .option]): model.perform(.copyCode)
        case ("o", .command): model.perform(.openWindow)
        case ("o", [.command, .shift]): model.perform(.showInApp)
        default: return false
        }
        return true
    }

    /// The keys 1 to 9 above the letters.
    private static let digitKeys = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private static func isAtEnd(_ editor: NSTextView) -> Bool {
        editor.selectedRange() == NSRange(location: (editor.string as NSString).length, length: 0)
    }
}
