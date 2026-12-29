<!-- GROUP: Getting Started -->
# Welcome to Passwards

Passwards keeps your passwords, cards, notes and other private information in one place on your Mac. Everything is encrypted, which means it is scrambled so that only you can read it.

You remember one password: your **account password**. Passwards remembers the rest.

## Your first steps

1. [Create your account](#setting-up-your-account) and save your Emergency Kit.
2. [Bring your passwords over](#bringing-your-passwords-over) from your old app or browser.
3. [Set up your browser](#setting-up-your-browser), so Passwards can fill in your logins.
4. [Make a recovery code](#recovery-codes), in case you forget your account password.

The **Getting started** card in the main window helps you with these steps too.

## Words you will see

| Word | What it means |
|------|---------------|
| Item | One thing you save, such as a login, a card or a note |
| Vault | A named place that holds items, such as Personal or Work |
| Account password | The one password you type to open Passwards |
| Secret Key | A long code, made on your Mac, that protects your account together with your password |
| Emergency Kit | A page with your email address and Secret Key, to print and keep safe |
| Recovery code | A code that lets you set a new account password if you forget the old one |

# Setting Up Your Account

When you open Passwards for the first time, click **Create Your Account**.

1. Type your email address and choose an account password. It needs at least 10 characters. Four words that have nothing to do with each other make a good one.
2. Click **Save Emergency Kit…** and keep the file somewhere safe. Then tick **I’ve kept my Secret Key somewhere safe** and click **Open Passwards**.
3. If your Mac has Touch ID, Passwards offers to turn it on. Then you can unlock with your finger.

> Nobody can look up your account password for you. Write it on your printed Emergency Kit, or make a [recovery code](#recovery-codes).

## The other choices on the first screen

- **Sign In to an Existing Account**: you already use Passwards on another device. See [Adding Another Device](#adding-another-device).
- **Restore from a Backup File…**: you have an [encrypted backup](#encrypted-backups).
- **Use a Recovery Code**: you forgot your account password, but you have a recovery code.

# Your Secret Key and Emergency Kit

Your account has two keys: the account password that you remember, and the Secret Key that Passwards makes for you. A new device needs both. Someone who guesses your password still can't open your vault without the Secret Key.

On your own Mac you don't type the Secret Key. Passwards keeps it in the Mac's Keychain.

## The Emergency Kit

The Emergency Kit is one page with your email address and your Secret Key. It has an empty box for your account password. It also has a square code that another device can read, so you don't have to type the Secret Key. Your account password is never in the code. Print the page, write the password in the box by hand, and keep the paper somewhere safe, for example with your passport.

## See them again

Open **Settings > Account**.

- **Secret Key**: click **Show…** and type your account password.
- **Emergency Kit**: click **Open…** and use Touch ID or your account password. You can then save it as a PDF or print it.

> Do this while Passwards works on at least one of your devices. If you lose every device and also the Secret Key, only a recovery code can help you.

# Bringing Your Passwords Over

You can move your passwords from another app or browser in a few minutes.

1. Choose **File > Import…**.
2. Pick the app or browser you use now. Passwards shows you how to save a file from it.
3. Drop that file into the window, or click **Choose File…**.
4. Pick where the items go: into a new vault or into one you have. Some files also let you keep the same vaults as before.
5. Start the import. At the end you see how many items were added.

Passwards has steps for 1Password, Apple Passwords or Safari, Google Chrome, Microsoft Edge, Brave, Firefox, Bitwarden, LastPass, Dashlane, and KeePass or KeePassXC. For any other app, save a CSV file there and choose **Another app (CSV)**. A CSV file is a simple table. Passwards may ask you what each column holds.

The window starts with the vault you have open, or else with your usual one.

If something couldn't be added, you see a list with the reasons. If you stop before the end, nothing is added. Items you had already deleted in the other app go to **Recently Deleted**.

> Delete the file afterwards. It isn't encrypted, so anyone who opens it can read your passwords.

# Adding Another Device

Your devices share one vault through iCloud. Use the same Apple Account on all of them, and leave [iCloud sync](#icloud-sync) on.

## On the device you use now

Open **Settings > Account**. Beside **Another Mac or iPhone**, click **Set Up…**. After you show that it's you, your email address and Secret Key appear for one minute. Make sure nobody else can see your screen.

## On your iPhone

1. Open Passwards and choose to sign in to an existing account.
2. Tap **Scan Code from Your Mac** and point the camera at the code on your Mac. If you don't see the button, type the Secret Key.
3. Type your account password.

## On the new Mac

1. Open Passwards and click **Sign In to an Existing Account**. Passwards finds your account in iCloud.
2. Type your account password.
3. Type your Secret Key. You can also click **Read from Emergency Kit…** and choose the saved PDF, or a photo or scan of the page. The file is read on your Mac and isn't sent anywhere.

If you forgot the password, use your recovery code on this screen instead.

If you don't use iCloud, make an [encrypted backup](#encrypted-backups) on the old Mac and restore it on the new one. The two Macs then don't stay the same.

<!-- GROUP: Everyday Use -->
# The Main Window

The window has three parts: the sidebar on the left, the list of items in the middle, and the item you chose on the right.

## At the top

- The arrows take you back and forward, as in a browser.
- The search field finds items in your vaults.
- **New Item** adds something new.

## The sidebar

- Your name at the top opens the account menu. It has your profile, your collections, the iCloud status, the password generator, Settings, this Help and **Lock**.
- **All Items** and **Favorites** show your items. **Watchtower** shows what to fix. **Developer** has tools for programmers.
- Below are your vaults and tags, then **Archive** and **Recently Deleted**.

You can hide the parts you don't use. Choose **View > Show in Sidebar**, or open **Settings > Appearance**. There you can also show your item types in the sidebar, under **Categories**.

## The list

Use the menu above the list to show only one type of item. The sort button changes the order. **Recently Used** and **Frequently Used** are counted on this Mac only.

Double-click an item to open it in its own window. That window stays on top of others. You can turn this off in **Settings > General**. Click a vault's or tag's name in the sidebar to change what the list shows.

## Size

Press `⌘+` or `⌘−` to make everything larger or smaller, and `⌘0` to go back. **View > Density > Compact** fits more items on the screen.

## With the keyboard

Use the left and right arrows to go between the sidebar, the list and the item. In each of them, `⌘C` copies the item's main field and Delete archives the item. Up and down scroll the open item.

## Your profile

Choose **Profile…** in the account menu to pick the identity and the payment card you use most. Click **Show** to open one. Your choice stays on this Mac.

# Adding and Editing Items

## Add an item

1. Click **New Item**, or press `⌘N`.
2. Pick a type. You can also type the name of a website, such as GitHub, and choose it from the list. The login then already has its name and address. These names come from a list inside Passwards. Nothing you type is sent anywhere.
3. Fill in what you know and click **Save**.

A new item goes into the vault you are looking at, or into your usual vault. You can choose another one at the top while you add the item.

## Change an item

Click **Edit**, or press `⌘E`. Click **Save** (`⌘S`) to keep your changes, or **Cancel** (`esc`) to leave. If you go somewhere else first, Passwards asks what to do with your changes.

If Passwards locks while you are editing, your changes come back after you unlock. New files and a new icon picture must be chosen again.

## What you can do while editing

- **Add more** adds a field: text, an address, a date, a one-time password, a security question, a location, a file, a link to another item, or a new section. You can link other items only after the item was saved once.
- Click a field's name to change it. The minus button removes the field.
- Drag the three lines beside a field to move it.
- Click the icon to choose a symbol and a color, or a picture of your own.
- In a password field, click **Create a New Password** to open the [generator](#the-password-generator).
- **Add a tag** gives the item a [tag](#tags).
- A date can have a reminder. Each item has one reminder.

Files can be up to 25 MB each. To keep a whole folder, compress it in Finder first.

## Where a login is offered

In a login, click the sliders button beside a website to choose where your browser offers the login:

- **Anywhere on this website**: on every page of the site. This is the normal choice.
- **Only on this exact host**: only on this exact address, for example `mail.example.com` but not `shop.example.com`.
- **Never on this website**.

Update Passwards on all your devices before you use this. Older versions remove your choice when they save the item.

# The Item Page

Click a row to copy its value. Click a website to open it.

Point at a row and click its small arrow to see more. There you can show or hide a password, show the value in large letters, or see earlier passwords. Some rows have more there, such as sending an email, calling a number or seeing an address in Maps.

The three-dot button at the top has everything else: add to Favorites, move, duplicate, archive and delete. The **Item** menu in the menu bar has the same commands.

Click the account and vault at the top of an item to see where it is. There you can move it or show everything in that vault.

## Copied passwords

A copied password or code is removed from the clipboard after 90 seconds, and always when Passwards locks. You can change the time in **Settings > General**.

## Show in Large Type

This shows a value in big letters, each with a number below it. It helps when you type a password on another device or read it to someone. You can make the window larger. It closes when Passwards locks.

## Files

Click a file to look at it, or choose **Download…** from its arrow menu. The copy made for looking is deleted when you close it.

## Wi-Fi code

A Wireless Router item with a network name and password has **Show Wi-Fi QR Code**. Point a phone's camera at the code to join the network. Anyone who scans the code can read the password. To see the code at once, turn on **Always show Wi-Fi QR codes** in **Settings > Security**.

## Notes

You can format notes with simple signs:

| You type | You get |
|----------|---------|
| `# Heading` | A heading |
| `**bold**` | Bold text |
| `*italic*` | Italic text |
| `~~crossed out~~` | Crossed out text |
| `- one` | A list |
| `> quote` | A quote |

Web addresses that start with https become links. To see your notes exactly as you typed them, turn off **Format notes with Markdown** in **Settings > General**.

# Types of Items

Passwards has 22 types of items. Each one starts with the fields it usually needs, and you can add your own.

| Type | For example |
|------|-------------|
| Login | A website or app with a username and password |
| Password | Only a password, for example for a computer |
| Secure Note | Private text |
| Credit Card | Number, expiry date and PIN |
| Bank Account | Account number and IBAN |
| Identity | Your name, address and phone numbers |
| Passport, Driver License, Social Security Number | Official papers and numbers |
| Document | A file, such as a scan or a contract |
| Medical Record | Visits and medication |
| Membership, Reward Program, Outdoor License | Member numbers and cards |
| Email Account | The settings of your mail server |
| Wireless Router | Your Wi-Fi name and password |
| Software License | A license key |
| Crypto Wallet | A recovery phrase and wallet address |
| Server, Database, API Credential, SSH Key | Sign-in details for programmers |

A Password item becomes a Login when you add a username.

# Finding Items

Press `⌘F` and start typing. Passwards looks at titles, usernames, websites, tags, notes and other fields that aren't hidden. It never searches inside passwords. Archived and deleted items aren't searched. In the item you open, the words you searched for are marked.

Press Return to open the marked result, or `⌘` and Return to see all results as a list. Clear the search field to go back to where you were. An empty search field shows your recent searches. **Clear Recents** removes them.

To search only the list you are looking at, press `⌥⌘F`.

## Search more exactly

Type one of these in the search field. You can add other words after it.

| Type this | To find |
|-----------|---------|
| `=favorite` | Your favorites |
| `=untagged` | Items without a tag |
| `=tag:Travel` | Items with this tag |
| `=location` | Items with a location |
| `=category:Login` | Items of this type |
| `=vault:Work` | Items in this vault |
| `"my bank"` | These exact words together |

If a name has a space in it, use quotes: `=vault:"My Family"`.

# Vaults

Vaults keep different things apart, for example Personal and Work. Your items are always in one vault each.

- **New vault**: click the plus sign beside **Vaults** in the sidebar.
- **Change or delete**: point at the vault, click the three dots, and choose **Edit Vault…** or **Delete Vault…**.
- **Move an item**: drag it onto a vault, or choose **Item > Move…**. Items can only link to items in the same vault. Links to items that stay behind are removed.
- **Your usual vault**: choose it in **Settings > General**, beside **Save new items in**. **Automatic** means the first vault.

> Deleting a vault deletes everything in it for good, on all your synced devices. You have to type the vault's name first. Your first vault can't be deleted.

If another device had added or changed an item in the vault and this Mac hadn't received that yet, the vault comes back with only those items in it. Move what you want to keep, and delete the vault again.

# Collections

A collection is a group of vaults with a name. Choose one to see only its items, for example only your work vaults.

- **Create one**: click your name at the top of the sidebar, then **Create a Collection…**. Give it a name and tick its vaults. Turn on **Include future vaults** if new vaults should be added by themselves.
- **Switch**: choose the collection in the same menu, or press `⌘2` to `⌘9`. Press `⌘1` to see all vaults again.
- **Change or delete**: choose **Manage Collections…** in the same menu. Deleting a collection never deletes vaults or items.

The chosen collection also limits search, tags, Watchtower and Quick Access. Your browser still finds the logins from every vault. Collections stay on this Mac.

# Keeping Items in Order

## Favorites

Drag an item onto **Favorites** in the sidebar, or choose **Item > Add to Favorites**.

## Tags

Tags are labels you make up yourself. One item can have many. Add them while you edit an item. Use a slash to put one tag inside another, for example `Travel/Japan`.

In the sidebar, point at a tag and click the three dots to rename or delete it. This changes the tag on every item that has it. The items themselves stay.

## Archive

Archive an item to keep it but not see it every day. It leaves your lists, search and browser suggestions. You find it under **Archive** in the sidebar. **Unarchive** brings it back.

## Several items at once

Hold `⌘` and click to choose several items, or press `⌘A` for all of them. Then move, duplicate, archive or delete them together. You can also drag them onto a vault, a tag, Favorites, Archive or Recently Deleted.

Most changes show a short message with **Undo**.

# Deleted Items and Earlier Versions

## Get back a deleted item

Deleted items stay in **Recently Deleted** in the sidebar for 30 days. Open the item and click **Restore**. After 30 days it is deleted for good, on all your synced devices.

To delete it sooner, click **Delete Permanently…**. This can't be undone.

> If another device had changed the item and this Mac hadn't received that change yet, the item comes back, so that the change isn't lost. Passwards tells you when that happens. You can then delete it again.

## Get back an earlier version

Every time you save a change, Passwards keeps the version before it.

1. Open the item and click **Last edited** at the bottom.
2. Click **View item history**.
3. Choose a date to see the item as it was.
4. Click **Restore This Version**.

Your present version isn't lost. It joins the history. To see only old passwords, click **View password history**.

Item history stays on the Mac where you made the change. It doesn't sync.

# Quick Access

Quick Access is a small search window that you can open from any app.

Press `⌥⌘\` on macOS 27, or `⇧⌘Space` on earlier versions. If you already had another shortcut, it stays the same. You can choose your own in **Settings > Keyboard Shortcuts**.

Before you type, you see items that fit the app you are using, and items you use often. Type to find others.

| Press | To |
|-------|----|
| Return | Open the website and fill in the login, or show the item |
| `⌘C` | Copy the username |
| `⇧⌘C` | Copy the password |
| `⌥⌘C` | Copy the one-time password |
| `⇧⌘O` | Show the item in Passwards |
| Right Arrow | See everything you can do with the item |
| `⌘1` | Search all vaults |
| `⌘2` to `⌘9` | Search one collection |
| `esc` | Go one step back, and then close |

Quick Access copies for you, but it doesn't type into other apps. Paste with `⌘V`.

You can drag the window to another place, and it stays there. If Passwards is locked, unlock it right there.

# The Menu Bar Icon

The Passwards icon at the top right of your screen shows if Passwards is locked. Click it for a short menu. In **Settings > General** you can choose that a click opens Quick Access instead. A right-click always opens the menu.

While the icon is on, Passwards keeps running after you press `⌘Q` or close the window. That way Quick Access and your browser keep working. To stop Passwards completely, choose **Quit Passwards** from the icon's menu, or press `⌥⌘Q`.

To start Passwards when you log in to your Mac, turn on **Start Passwards when I log in** in **Settings > General**. Then only the icon appears.

# Keyboard Shortcuts

Press `⌘/` to see all shortcuts in the app.

| Press | To |
|-------|----|
| `⌘N` | Add an item |
| `⌘E` | Edit the item |
| `⌘S` | Save |
| `⌘F` | Search |
| `⌥⌘F` | Search in this list |
| `⌘C` | Copy the username, or the main field of other items |
| `⇧⌘C` | Copy the password |
| `⌥⌘C` | Copy the one-time password |
| `⌘R` | Show or hide passwords |
| `⇧⌘F` | Open the website and fill in the login |
| `⌘O` | Open the item in its own window |
| `⌘D` | Duplicate the item |
| `⌘⌫` | Delete the item |
| `⌘1` | Show all vaults |
| `⌘2` to `⌘9` | Show a collection |
| `⌘[` and `⌘]` | Go back and forward |
| `⇧⌘D` | Hide or show the sidebar |
| `⌘,` | Open Settings |
| `⇧⌘L` | Lock Passwards |

In **Settings > Keyboard Shortcuts** you can change the ones for Quick Access and Lock. You can also choose one for **Show Passwards**, which works in any app.

<!-- GROUP: Passwords and Security -->
# The Password Generator

The generator makes passwords that are hard to guess. Open it in a password field with **Create a New Password**, or with **File > Password Generator…**.

| Type | What you get |
|------|--------------|
| Smart Password | A strong password that nearly every website accepts |
| Random Password | 8 to 100 characters, with or without numbers and symbols |
| Memorable Password | 3 to 15 words, easier to read and type |
| PIN | 3 to 12 digits. PINs that many people use are left out |

Click the round arrow for a new one. Then click **Use** to put it in your item, or **Copy**.

**Recently used** shows the last 20 passwords you used or copied here. This helps if you closed a page too early. The list is encrypted and stays on this Mac. **Clear** empties it.

## How strong is it?

Passwards rates passwords as Terrible, Weak, Fair, Good or Fantastic. Long passwords are stronger than short ones with many symbols.

# One-Time Passwords

Many websites can ask for a second code when you sign in. The code changes every 30 seconds or so. Then a stolen password alone isn't enough. Websites call this two-factor authentication, 2FA or an authenticator app.

Passwards can make these codes for you.

1. On the website, turn on two-factor authentication and choose an authenticator app. The website shows a QR code and often a setup key.
2. In Passwards, edit the login and go to the **one-time password** field.
3. Paste the setup key. Or take a screenshot of the QR code, click the QR button, and choose the picture from a file or the clipboard.
4. Check that the field says it works, and click **Save**.
5. Type the code from Passwards on the website to finish.

The code is then on the item page. Click it to copy it.

For Steam, paste a key that starts with `steam://`. The codes then have five letters and digits, as Steam needs them.

> Save the backup codes the website gives you too. You can keep them in the notes of the same item.

# Watchtower

Watchtower checks your items and shows what to fix first. Click **Watchtower** in the sidebar.

**Your score** goes from 0 to 1000. It goes up when you replace weak passwords and passwords you use more than once.

**Overall password strength** shows how many of your passwords are strong or weak. Click a color to see those items.

## What it finds

| Card | What it means |
|------|---------------|
| Compromised Websites | Data was stolen from the website after you last changed your password there |
| Vulnerable Passwords | The password is in a list of stolen passwords |
| Reused Passwords | You use the same password in several items |
| Weak Passwords | The password is easy to guess |
| Unsecured Websites | The saved address starts with http, which isn't safe |
| Two-Factor Authentication | The website offers one-time passwords, but your item has none |
| Expiring Items | A card, passport or similar item has expired or will soon |
| Duplicate Items | Exact copies in the same vault |

Click a card to see its items. An item with a problem also shows a message with a button that helps, such as **Change Password** or **Use HTTPS**.

For duplicates, **Remove Extra Copies…** keeps one of each and moves the others to Recently Deleted.

## Messages you don't need

- **Ignore**: you don't see this message for this item again. To bring it back, click the ignored alerts at the bottom of the Watchtower page, then **Restore**.
- **Hide Until Tomorrow**: the message on the item comes back the next day.

You can turn off each check in **Settings > Privacy**.

## What is sent over the internet

Your passwords never leave your Mac, and nobody learns which websites you use. Two checks use lists from [Have I Been Pwned](https://haveibeenpwned.com), a well-known website about stolen data:

- For stolen passwords, Passwards sends the first 5 characters of a scrambled form of each password. It compares the answer on your Mac.
- For websites, Passwards downloads the whole list and compares it on your Mac.

If you are offline, Watchtower tells you which checks it couldn't finish. Click **Try Again** later.

<!-- GROUP: Your Browser -->
# Setting Up Your Browser

With the Passwards extension, your browser can fill in and save your logins. It works in Google Chrome (also Beta, Dev and Canary), Brave, Microsoft Edge, Arc, Vivaldi, Chromium and Safari.

## Chrome, Brave, Edge, Arc, Vivaldi and Chromium

1. Open **Settings > Browser** in Passwards. Click **Install…** beside your browser.
2. In the browser, open the page `chrome://extensions`. Turn on **Developer mode**, click **Load unpacked**, and choose the `BrowserExtension` folder from the Passwards project.
3. Click the Passwards button in the browser's toolbar and connect. Passwards and the browser both show a 6-digit code.
4. If the two codes are the same, click **Connect** in Passwards. If not, click **Cancel**.

## Safari

You need Safari 18.4 or later. Open Safari's settings, choose **Extensions** and turn on Passwards. Then do steps 3 and 4 above.

## See or stop a connection

**Settings > Browser** shows which browsers are connected. **Disconnect…** stops one at once. Disconnect any browser you don't know. If a browser stopped working after you moved the app, click **Repair…**.

# Filling and Saving Logins

Passwards must be open and unlocked.

## Fill in a login

1. Click the username or password field on the website. A small blue lock appears in it, with your logins for this site.
2. Choose one with the mouse, or with the arrow keys and Return.
3. Approve with Touch ID or your Mac password. Passwards asks every time before a password leaves the app.

Some pages ask for the username first. Passwards fills it in without asking. Choose the login again when the page asks for the password.

You can also press `⇧⌘.` to fill in the page. If you have several logins for it, the list opens instead.

## Fill in a one-time password

Click the field for the code and choose the login. This also needs your approval.

To have the code copied each time a login is filled, turn on **Copy the one-time password after filling** in **Settings > Browser**. You can then paste it on the next page.

## Make a new password

On a sign-up page, click the password field and choose **Use a strong password**. **Suggest another** gives you a different one.

## Save a login

After you sign in with a new or changed password, a card appears at the top right of the page.

- **New login** makes a new item. Check the title, username and vault, then click **Save**.
- **Update existing** changes the password of a login you have. If you have several with the same username, choose the right one from the list. The old password stays in its history.
- **Not now** saves nothing.

## The toolbar button

Click the Passwards button in the toolbar, or press `⇧⌘X`. You see all your logins, with the ones for this page first. You can fill, copy, make a password, add a favorite, or open a login in the app. **Open and Fill** opens the website in a new tab and fills in the login after you approve it.

## Start from Passwards

In Passwards or in Quick Access, choose **Open and Fill**. The website opens in your browser and Passwards fills in the login. It doesn't ask for Touch ID, because you started it yourself.

## Turn it off for one website

Choose **Hide on this site** in the list. To turn it on again, go to the site, open the toolbar button, click the Passwards icon at its top left, and choose to show it again. Then reload the page. **Hidden Websites** in the same menu lists all of them.

## If nothing appears

- Check that Passwards is open and unlocked.
- Reload the page.
- Check that you didn't hide Passwards on this site.
- Check the website address in your item. Passwards fills in a login only on the website it was saved for. If the saved address starts with https, it isn't filled in on an http page.
- Some sign-in forms are inside a separate frame on the page. Passwards can't fill those. Copy the password instead.

<!-- GROUP: Security and Privacy -->
# How Your Data Is Protected

Your vault is encrypted on your Mac before it is saved or sent to iCloud. The key is made from two things: your account password and your Secret Key.

- **Your account password** is never saved anywhere.
- **Your Secret Key** stays in your Mac's Keychain. If you make a recovery code, a locked copy of the Secret Key is also in iCloud, and only the code opens it.
- **iCloud** gets your items only in encrypted form. Apple can't read them, and neither can we.
- **When Passwards locks**, it forgets the key. Your items can't be read until you unlock again.

What isn't encrypted: your email address, how many items you have, and when they were changed.

## What Passwards sends to the internet

- Your encrypted vault, to your own iCloud. You can turn this off.
- The two Watchtower checks described in [Watchtower](#what-is-sent-over-the-internet).
- Website icons. Each icon comes from the website itself. You can turn this off in **Settings > Privacy**.

## What you should do

- Choose an account password that you use nowhere else.
- Never give your account password, Secret Key or recovery code to anyone, not even to someone who says they are from support.
- Keep your Mac and your apps up to date. Passwards can't protect you from harmful programs that already control your Mac.

# Locking and Unlocking

## Lock

Press `⇧⌘L`, or choose **Lock** in the account menu. Passwards also locks by itself, for example when you haven't used your Mac for 10 minutes, when it sleeps, or when you lock the screen. Locking also removes passwords you copied from the clipboard.

## Choose when it locks

Open **Settings > Security**. Click **Choose Preset…** for a quick choice:

- **Convenient** locks rarely. For a Mac only you use.
- **Balanced** locks when you step away. Right for most people.
- **Strict** locks after a minute and asks for the password often. For shared places.

You can still change each setting afterwards.

## Touch ID

Turn on **Unlock with Touch ID** in **Settings > Security**. Touch ID works only on this Mac. Turn it on again on each new Mac.

Now and then Passwards asks for your account password, even with Touch ID on. This helps you remember it. Usually it's every 3 days. You can change this beside **Ask for the account password every**.

The line under the password field says why Passwards locked, or why Touch ID doesn't work right now.

## Messages after unlocking

- **Touch ID is off**: read the message. If it says that the fingerprints on your Mac have changed and that wasn't you, check who can use your Mac. Otherwise Passwards just couldn't set it up again. You can turn it on in **Settings > Security**.
- **Security settings were put back**: another program changed your security settings. Passwards changed them back. To change them yourself, unlock first and use Settings.

# iCloud Sync

Passwards keeps your vault the same on all your devices that use the same Apple Account. It uses your own iCloud. There is no Passwards server.

Your vaults, items, files and account details sync. Your Secret Key, collections, item history and settings don't.

## Is it working?

Click your name at the top of the sidebar to see the iCloud status. To sync at once, open **Settings > Account** and click **Sync Now**.

If iCloud has a problem and some changes are still waiting, **Offline Items** appears in the sidebar. You can keep working. The changes are sent later.

## If it doesn't work

- Check your internet connection.
- In System Settings, check that you are signed in to iCloud, with the same Apple Account as on your other devices.
- **Off: iCloud has a different Passwards account** means that a second Passwards account was made with the same Apple Account. Passwards then stops syncing, so nothing is mixed up. See below.

## Replace another account in iCloud

Do this if you no longer need the other account, for example because you forgot its password.

1. Save an [encrypted backup](#encrypted-backups) of the vault on this Mac.
2. Open **Settings > Account**. Beside the iCloud status, click **Replace…**.
3. Show that it's you, check which account will be deleted (both can have the same email address, so look at the number of items and the last change), and type **REPLACE**.
4. Click **Replace Account**.

Passwards deletes the other account and all its items from iCloud, and then uploads the vault on this Mac.

> This can't be undone. Items of the other account that are only in iCloud are lost.

Other devices that still use the old account stop syncing. On a Mac, sign out there. On an iPhone, delete the app and install it again. Then sign in with the account of this Mac.

## Turn it off

Open **Settings > Advanced** and turn off **Sync with iCloud**. Your vault stays on this Mac. Make a backup now and then.

# Recovery Codes

A recovery code lets you set a new account password if you forget the old one. It's a long code that starts with `RC`.

## Make one

1. Open **Settings > Security** and click **Set Up Recovery Code…**. Type your account password.
2. Write the code on paper.
3. Type it back, to be sure that you copied it right. Then click **Turn On**.

The code counts only after the last step. Keep the paper somewhere safe, away from your Mac.

> Someone who has the code and can get into your iCloud, or has one of your backups, can open your vault. Guard it like your passport.

## Later

Click **Manage Recovery Code…** in the same place to see the code, replace it or turn it off. The code keeps working when you change your account password. If you replace it, the old code no longer opens your account. It still opens backup files that were allowed to use it.

# If You Forget Your Password

## You have a recovery code

On the lock screen, click **Forgot password?**, type the code and choose a new account password. Your items and your Secret Key stay the same.

## You don't have a code, but Touch ID still works

Unlock with Touch ID right away, before Passwards asks for the password again. Then open your items and copy what you need to a safe place. You can't set a new password or make a recovery code without the old password.

## You have neither

Try again calmly. Check Caps Lock and your keyboard language, and look at your printed Emergency Kit. If nothing helps, nobody can open the vault, and we can't either. You can [start over](#start-over).

## You lost your Secret Key

If Passwards still works on one of your devices, open **Settings > Account** there and look it up. If not, use your recovery code.

# If Your Vault Can't Be Opened

You may see the message **Your vault couldn’t be opened**. Your vault is still on your Mac. Do these in order:

1. Click **Try Again**. Often the disk is full or a second copy of Passwards is open.
2. Restart your Mac and try again.
3. If you have a backup file, click **Restore from Backup…**. If that button is gray, click **Erase and Start Over…** first, then **Restore from a Backup File…** on the next screen.

## Some items couldn't be read

If one item is damaged, Passwards shows all the others and tells you above the list how many it couldn't read. Nothing is deleted. A backup may still have the item.

## Start again

**Erase and Start Over…** deletes everything Passwards has on this Mac. Use it only if you have a backup, or your account is in iCloud and you know your password and Secret Key.

# Changing Your Password or Leaving

## Change your account password

Open **Settings > Account** and click **Change…** beside **Account password**. Use the new password on all your devices. If the old one is written on your Emergency Kit, cross it out. Backups you made before still open with the old password.

## Sign out on this Mac

Open **Settings > Account** and click **Sign Out…**. This removes your vault and Secret Key from this Mac only. What is in iCloud stays.

To come back you need your account password and your Secret Key. Passwards warns you if something isn't in iCloud yet.

## Start over

Open **Settings > Advanced** and click **Reset Passwards on This Mac…**. This deletes everything Passwards has on this Mac. It also works when Passwards is locked. What is in iCloud stays.

<!-- GROUP: Backups and Export -->
# Encrypted Backups

A backup is one encrypted file with all your vaults, items and files. It helps if you lose your Mac or if iCloud can't help.

## Save a backup

Choose **File > Save Encrypted Backup…**. Keep the file on another disk or in another place.

If you have a recovery code, you can also allow it to open the backup. The code then always opens this file, even if you replace the code later.

If an attached file isn't on this Mac, it can't go into the backup. Passwards then tells you which items it belongs to.

## Restore a backup

1. Open **Settings > Advanced** and click **Restore from Backup…**. On a new Mac, click **Restore from a Backup File…** on the first screen.
2. Choose the file. Its name ends in `.pwbackup`.
3. Type the account password you had when you made the backup, and your Secret Key. Or use your recovery code and choose a new password.

Restoring turns Touch ID off. Passwards offers to turn it on again.

> Restoring replaces everything in Passwards on this Mac. Items that are neither in the backup nor in iCloud are lost.

# Exporting Your Items

Use an export to move to another app. To keep a safe copy, make an [encrypted backup](#encrypted-backups) instead.

Choose **File > Export…**, type your account password, and choose all vaults or one of them.

| Format | What it holds |
|--------|---------------|
| 1PUX | Everything, with files. Best for another Mac or for 1Password |
| CSV | Only logins and passwords. Most apps can read it |
| JSON | Every item with all fields, but no files |

Archived items are included. Items in Recently Deleted are not.

> An exported file isn't encrypted. Anyone who opens it can read your passwords. Don't send it by email, and delete it when you are done.

If Passwards warns you about it, don't open the CSV file in Numbers or Excel. Those apps could treat a password as a formula.

<!-- GROUP: Developer Tools -->
# SSH Agent

SSH keys let programmers sign in to servers and to services such as GitHub. Passwards can keep these keys in your vault. The `ssh` and `git` commands then use them, and you need no key files on your disk. A private key never leaves Passwards this way.

## Turn it on

1. Click **Developer** in the sidebar, then **SSH Agent**.
2. Turn on the switch at the top.
3. Open **Set Up** and follow the steps. For **ssh and Git** you copy some lines into the file `~/.ssh/config`. For **Every tool in Terminal** you add one line to `~/.zshrc`.
4. Open **Keys**, copy your public key and add it where you sign in, such as GitHub or your server.

The keys work only while Passwards is open and unlocked.

## Add a key

Click **New SSH Key**. In the item, choose **Add Private Key** to make a new key, open a key file or paste a key. Passwards fills in the public key and the fingerprint. Ed25519, RSA and ECDSA keys work. If a key has a passphrase, Passwards asks for it when you add the key.

## Approve a request

When a program wants to use a key, a window shows which program and which key. Choose how long your answer counts, click **Approve** and use Touch ID.

| Choice | What happens |
|--------|--------------|
| Just this once | The next request asks again |
| In this terminal window | Other windows still ask |
| From the app that asked | All windows of this app can use the key |
| From any app | Every program on your Mac can use the key |

Under **Approval** you choose which answer is suggested and how long an approval lasts. Each key is approved separately. Locking Passwards ends every approval.

If the program that asks isn't in front, its request waits, and the menu bar icon shows a dot. Click the icon and choose the request, or go to that program. If the menu bar icon is off, Passwards asks at once.

> If you didn't start anything that needs a key, click **Deny**.

## Take a key out

Open the arrow menu of the private key and choose **Export Private Key…**. Type a passphrase twice to protect the copy. Without one, anyone who gets the file can use the key. Passwards doesn't save this passphrase.

## Bookmarks

Add an address such as `ssh://me@example.com` to an SSH Key item. The server then appears under **Bookmarks**. Click **Connect** to open it in Terminal. To take one out, choose **Remove Bookmark** in its menu.

# The passwards Command

With the `passwards` command you can read your items in Terminal and in scripts. Passwards must be open and unlocked. Each time a program reads an item, you approve it with Touch ID or your Mac password. Lists of vaults and items don't ask.

## Turn it on

1. Click **Developer** in the sidebar, then **Command Line**.
2. Turn on the switch at the top.
3. Copy the line under **Set up the passwards command** and use it as described there. Choose **In Terminal and scripts** if your scripts need the command too.

## Examples

```bash
passwards vault list
passwards item list --vault Work --tag dev
passwards item get GitHub --fields username,password
passwards item get GitHub --otp
passwards item get GitHub --format json
passwards read "op://Personal/GitHub/password"
passwards generate --length 24
passwards help
```

If two items have the same name, add `--vault`, or use the item's ID from `passwards item list`.

If a field you name is empty, the command prints nothing and ends with exit code 5, even if you named others too. So a script never goes on with an empty password. With `--format json`, an empty field is shown as empty, as long as another one has a value.

An address that starts with `op://` names one field: the vault, the item and the field. While the switch is on, you can copy it from a row's arrow menu with **Copy Secret Reference**.

A one-time password field gives you the code of this moment. Add `?attribute=otp-secret` to the address to read the setup key. Add `?ssh-format=openssh` to read a private SSH key in OpenSSH format.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | It worked |
| 1 | Something went wrong |
| 2 | The command was typed wrong |
| 3 | Passwards isn't open, or the switch is off |
| 4 | Passwards is locked |
| 5 | Not found |
| 6 | More than one item fits |
| 7 | Not approved |

# Developer Activity

Click **Developer** in the sidebar, then **Activity**. You see which programs used your SSH keys or read your items, and what you answered. Passwords and keys are never in this list. It stays on this Mac.

**Clear All** empties the list. Turn off **Record** to stop it.

<!-- GROUP: Reference -->
# Settings

Press `⌘,` to open Settings. While Passwards is locked you can look around, but you can't change how it is protected.

| Page | What you find there |
|------|---------------------|
| Account | Sync, account password, Secret Key, Emergency Kit, recovery code, other devices, signing out |
| General | Menu bar icon, starting at login, your usual vault, item windows, clearing the clipboard |
| Appearance | Light or dark, size, what the sidebar shows |
| Security | Touch ID, when Passwards locks, showing passwords, recovery code |
| Privacy | Watchtower checks and website icons |
| Browser | Setting up and disconnecting browsers |
| Keyboard Shortcuts | Shortcuts you can change, and a list of the others |
| Developer | SSH agent, command line, activity |
| Advanced | iCloud sync, backups, debugging, resetting this Mac |
| About | The version you have |

Two settings that are easy to miss:

- **Show passwords while I hold down Option**, on the Security page, shows hidden values for as long as you hold the Option key. It doesn't work while you type in a text field.
- **Fill in my email address as the username of new logins**, on the General page, saves you typing.

# Questions and Answers

## Does Passwards work without the internet?

Yes. Your vault is on your Mac. Sync, website icons and two Watchtower checks wait until you are online.

## Can Apple or the makers of Passwards read my passwords?

No. They are encrypted before they leave your Mac, and only you have the keys.

## Why does Passwards ask for Touch ID each time my browser fills in a password?

So that no other program can take a password without you.

## Why was a password I copied gone when I tried to paste it?

Passwards clears copied passwords after a while, and when it locks. Copy it again, or choose a longer time in **Settings > General**.

## I pressed Command-Q, but the icon is still there. Why?

Passwards keeps running for Quick Access and your browser. See [The Menu Bar Icon](#the-menu-bar-icon).

## Why don't I see all my items?

Maybe a collection is chosen. Press `⌘1` to see all vaults. Also look at the type menu above the list, and in **Archive** and **Recently Deleted**.

## An icon is missing or wrong. What can I do?

Edit the item and click its icon to choose another one. Website icons can be turned on in **Settings > Privacy**.
