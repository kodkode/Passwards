import SwiftUI
import PasswardsCore

/// How to get a file out of each app, and how the app is shown in the list.
extension ImportSource {
    var steps: [String] {
        switch self {
        case .onePassword: [
            "In 1Password, choose File > Export, then your account.",
            "Enter your account password and pick the 1PUX format. It keeps every kind of item and your attached files; CSV only holds logins.",
        ]
        case .applePasswords: [
            "In the Passwords app, open the File menu and export all passwords. In older versions of Safari, use File > Export instead.",
            "Confirm, then save the CSV file.",
        ]
        case .chrome: [
            "In Chrome, go to chrome://password-manager/settings.",
            "Next to “Export passwords”, click Download file and save the CSV file.",
        ]
        case .edge: [
            "In Edge, open Settings and find your saved passwords.",
            "Open the ••• menu above the list, choose the export command and save the CSV file.",
        ]
        case .brave: [
            "In Brave, go to brave://password-manager/settings.",
            "Next to “Export passwords”, click Download file and save the CSV file.",
        ]
        case .firefox: [
            "In Firefox, go to about:logins.",
            "Open the ••• menu at the top right, choose the export command and save the CSV file.",
        ]
        case .bitwarden: [
            "In Bitwarden, find Export vault: in the File menu of the desktop app, or under Tools on the web.",
            "Pick the .json format, not the encrypted one. CSV works too, but leaves out cards and identities.",
        ]
        case .lastPass: [
            "In LastPass, open Advanced Options and choose Export. You may have to confirm by email first.",
            "Save the CSV file.",
        ]
        case .dashlane: [
            "In the Dashlane web app, open Settings and export your data. You get a ZIP file; double-click it to unpack it.",
            "Use credentials.csv for logins. Import securenotes.csv the same way afterwards.",
        ]
        case .keePass: [
            "In KeePassXC, choose Database > Export > CSV File. In KeePass, choose File > Export and pick KeePass CSV.",
            "Save the CSV file.",
        ]
        case .passwards: [
            "In Passwards on the other Mac, choose File > Export.",
            "Pick 1PUX to bring everything, including attached files.",
        ]
        case .otherCSV: [
            "Export your passwords from the other app as a CSV file.",
            "If its columns aren’t recognized, you can say what each one holds in the next step.",
        ]
        }
    }

    /// Neutral lettering; we don't use other companies' logos.
    fileprivate var tile: (text: String?, symbol: String, color: String) {
        switch self {
        case .onePassword: ("1", "", "navy")
        case .applePasswords: (nil, "key.fill", "slate")
        case .chrome: ("C", "", "green")
        case .edge: ("E", "", "aqua")
        case .brave: ("B", "", "orange")
        case .firefox: ("F", "", "purple")
        case .bitwarden: ("B", "", "blue")
        case .lastPass: ("L", "", "red")
        case .dashlane: ("D", "", "forest")
        case .keePass: ("K", "", "steel")
        case .passwards: (nil, "lock.fill", "blue")
        case .otherCSV: (nil, "tablecells", "gray")
        }
    }

    var fileKinds: String {
        fileExtensions.map { "." + $0 }.formatted(.list(type: .or))
    }
}

struct ImportSourceTile: View {
    let source: ImportSource
    var size: CGFloat = 32

    var body: some View {
        let tile = source.tile
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
            .fill(Theme.color(token: tile.color))
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if let text = tile.text {
                        Text(text).font(.system(size: size * 0.52, weight: .bold, design: .rounded))
                    } else {
                        Image(systemName: tile.symbol).font(.system(size: size * 0.44, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
