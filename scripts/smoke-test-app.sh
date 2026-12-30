#!/bin/zsh
# Clicks through the main actions in "Passwards Test" with the made-up account.
# Usage: scripts/smoke-test-app.sh <folder given to build-test-app.sh>
# Needs Accessibility permission for the terminal. It takes the keyboard and
# mouse focus for about a minute.
cd "${0:A:h}/.."
OUT="${1:-build/test}"; OUT="${OUT:A}"
APP="$OUT/Passwards Test.app"; D="$OUT/drive"
swiftc scripts/drive-test-app.swift -o "$D" || exit 1
PASSWORD="$(sed -n 's/.*static let password = "\(.*\)".*/\1/p' Passwards/App/TestDriver.swift)"
fails=0
stop() { for p in $(pgrep -f "^$APP/Contents/MacOS/Passwards"); do kill $p; while kill -0 $p 2>/dev/null; do sleep 0.1; done; done }
# Without the windows of an earlier run: "Watchtower" is also an article in Help.
# Always the same window size: in a smaller one the list has no row yet for its last item.
start() { stop; open -n "$APP" --args -ApplePersistenceIgnoreState YES "-NSWindow Frame main" "200 150 1278 857 0 0 1800 1130 " "$@" }
# see/gone <name> <regex>: waits up to 6 s for the window to (not) show something
see()  { for i in {1..20}; do "$D" tree 2>/dev/null | grep -qE "$2" && { echo "PASS $1"; return }; sleep 0.3; done; echo "FAIL $1"; fails=$((fails+1)); "$D" shot "$OUT/fail-$fails.png" }
gone() { for i in {1..20}; do "$D" tree 2>/dev/null | grep -qE "$2" || { echo "PASS $1"; return }; sleep 0.3; done; echo "FAIL $1"; fails=$((fails+1)); "$D" shot "$OUT/fail-$fails.png" }
d() { "$D" "$@" || { echo "FAIL step: $*"; fails=$((fails+1)) }; sleep 0.5 }

# check <name> <command…>: passes when the command does
check() { local n="$1"; shift; "$@" >/dev/null 2>&1 && echo "PASS $n" || { echo "FAIL $n"; fails=$((fails+1)) } }

start -testReset YES -testSeed YES -testPanelFile smoke.1pux -appTheme dark
see "made-up account opens with samples" "Button Sample Login"

d press "Sample Login"; see "open an item" "StaticText sample.user0"
d press Edit; see "editor opens" "Button Save"
d set "sample.user0" "changed.user"; d press Save
see "saved edit shows" "StaticText changed.user"; gone "editor closes" "Button Save"
d press "Last edited"; d press "View item history"; see "history lists the old version" "Restore This Version"; d press "Close"

d menu "Item" "Add to Favorites"; d press "Favorites"; see "favorite is listed" "Button Sample Login"
d press "All Items"

d set "Search" "passport"; d key return; see "search finds" "Button Sample Passport"; gone "search hides the rest" "Button Sample Server"
d key escape; d set "Search" ""; see "clearing search" "Button Sample Server"

d key cmd+n; see "new item picker" "Secure Note"
d key escape

d press "Work"; see "vault shows its items" "Button Sample Login"; gone "vault hides others" "Button Sample Password"
d press "Watchtower"; see "Watchtower finds the reused password" "Reused Passwords"
d press "All Items"; d press "Reused One"; d press Edit; d press "Reveal"; d set "password1" "A-Different-Lantern-Zebra-94!"; d press Save
gone "password change is saved" "Button Save"
d press "Watchtower"; gone "Watchtower notices the fix at once" "Reused Passwords"
d press "Developer"; see "Developer page" "SSH"
d press "All Items"

d menu "File" "Password Generator…"; see "generator" "Memorable|Random"; d key escape

# Leaving an edit, the Item menu, undo
d press "Sample Login"; d press Edit; d set "changed.user" "half.typed"; d press "Reused One"; see "asks before leaving an edit" "Keep Editing"
d press "Keep Editing"; see "keeps what was typed" "half.typed"; d press "Developer"; d press "Discard Changes"; d press "All Items"; d press "Sample Login"
gone "discarded edit is gone" "half.typed"
d menu "Item" "Copy Password"; see "copy says so" "[Cc]opied"
d key cmd+delete; gone "Cmd-Delete removes from the list" "Button Sample Login"; d press "Undo"; see "undo brings it back" "Button Sample Login"

# Export, then import the same file
d menu "File" "Export…"; d set "Enter your account password" "wrong"; d press "Export…"; see "export refuses a wrong password" "your account password. Try again"
d set "Enter your account password" "$PASSWORD"; d press "Export…"; see "export" "Export saved"; d press "Done"
d menu "File" "Import…"; d press "1Password"; d press "Choose File…"; d press "Import"; see "import" "24 items added"; d press "Done"; see "imported vault" "Button Personal 2"

# SSH agent and command line, for real
d press "Developer"; d press "SSH agent"; d press "SSH Agent"; see "SSH agent on" "SSH Agent \| 1"
export SSH_AUTH_SOCK="$HOME/Library/Containers/com.michael.passwards.uitest/Data/tmp/agent.sock"
check "ssh lists the key" ssh-add -l
ssh-add -L > "$OUT/key.pub"; (sleep 1.5; d press "Approve") & check "ssh signs after approval" ssh-add -T "$OUT/key.pub"; wait
d press "Developer"; d press "command line"; d press "Command Line"
CLI="$APP/Contents/MacOS/Passwards"
check "command line lists items" "$CLI" item list; check "command line reads a field" "$CLI" read "op://Work/Sample Login/username"
d press "Developer"; d press "All Items"

# Several items
d press "Sample Wireless Router"; d key shift+down; d key shift+down; see "three items selected" "3 items selected"
d menu "Item" "Move…"; d press "Personal#2"; d press "Move"; see "moved" "moved to Personal"; d press "Undo"

# Account
d key cmd+,; d press "Account"; d press "Show: Secret Key"; d set "Account password" "nope"; d press "Continue"; see "Secret Key needs the password" "t the account password"
d set "Account password" "$PASSWORD"; d press "Continue"; see "Secret Key shown" "Copy Secret Key"; d press "Done"
d key cmd+w; d press "All Items"

d press "Sample Login"; d key cmd+o; see "item window" "item-AppWindow"
d menu "Passwards Test" "Lock Passwards"
see "locks" "Enter your password"; gone "locked window shows no items" "Sample"; gone "lock closes the item window" "item-AppWindow"
d set "Enter your password" "wrong-password"; d key return
see "wrong password is refused" "[Ii]ncorrect|[Ww]rong|didn’t|doesn’t|not correct"
d set "Enter your password" "$PASSWORD"; d key return
see "right password unlocks" "Button Sample Login"

start -testUnlock YES -appTheme light
see "vault survives a restart, light theme" "Button Sample Login"; see "edit survives a restart" "changed.user"

# Deleted here, changed on another device
start -testUnlock YES -testCameBack 1; see "says that an item came back" "Item came back"; d press "View"; see "shows which one" "Button Edit"

# A quick Touch ID on the lock screen must not leave the item commands switched off
start -testUnlock YES -testTouchID YES; see "Touch ID turned on" "Button Sample Login"
start -testBiometrics success; see "Touch ID unlocks" "Button Sample Login"
d press "Sample Login"; d key cmd+c; see "Cmd-C works right after it" "Username copied"

# Another account in iCloud (made up): only after the password and the typed word
replace() {
  start -testUnlock YES -testCloud "$1"; see "opens with another account in iCloud" "Button Sample Login"
  d key cmd+,; d press "Account"; d press "Replace the account in iCloud"; d set "Account password" "$PASSWORD"; d press "Continue"
  see "shows the other account" "Deleted from iCloud"
  d set "Type REPLACE to confirm" "REPLACE"; d press "Replace Account"
}
replace conflictOffline; see "says when iCloud can’t be reached" "iCloud can’t be reached"; d press "Cancel"
replace conflict; see "account replaced" "gone from iCloud"; d press "Done"; see "sync is on again" "Up to date"
stop
echo; [[ $fails == 0 ]] && echo "All passed" || { echo "$fails failed, screenshots in $OUT/fail-*.png"; exit 1; }
