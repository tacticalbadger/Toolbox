# Toolbox

A native macOS client for the servers you touch every day: SSH sessions in
tabs and split panes (the part Termius gets right), plus RDP and VNC
with a credential vault, identities and 1Password sync (the part Royal TSX gets
right). Swift for the app, Rust for the connection engine.

## Download

The latest signed and notarized build is on the
[Releases page](https://github.com/tacticalbadger/Toolbox/releases/latest):
download the `.dmg`, open it and drag Toolbox to Applications. It needs a
Mac with Apple silicon running macOS 14 or newer.

## Layout

```
core/     Rust crate toolbox-core: SSH (russh), SFTP, FTP, RDP (IronRDP, with
          H.264 decoded by VideoToolbox), the vault, 1Password and Active
          Directory providers, the connection store. Exposed to Swift
          through UniFFI.
bridge/   Build scripts: compile the core and generate Swift bindings
          (build-core.sh), bundle the app (bundle-app.sh), local code-signing
          identity (signing-identity.sh), icon rendering.
App/      SwiftPM package (and an optional XcodeGen project.yml). AppKit
          shell, SwiftUI for forms, SwiftTerm for terminals, RoyalVNCKit for VNC.
tools/    e2e/: throwaway fixture, local test servers and screenshot helpers.
          make-h264-fixture.swift regenerates the H.264 test stream.
docs/     Security review and Royal TS reference material.
```

## Dependencies

Required on every Mac that builds the app:

| What | Version known to work | Install |
|---|---|---|
| macOS on Apple silicon | 14 or newer (built on 26.7) | |
| Xcode | 16 or newer (built with 27.2) | App Store; open it once so it finishes installing components |
| Command Line Tools | matching Xcode | `xcode-select --install` |
| Rust (rustup, stable) | 1.100 | `curl https://sh.rustup.rs -sSf \| sh` |
| git | any recent | ships with the Command Line Tools |

The Xcode license does not need to be accepted for `make app`: the build
uses the Command Line Tools' Swift and borrows only Xcode's SwiftUI macro
plugin, from `/Applications/Xcode.app`. Keep Xcode at that path.

Fetched automatically on first build (network needed once):

- Rust crates from crates.io, plus IronRDP from GitHub pinned to one
  revision in `core/toolbox-core/Cargo.toml`.
- Swift packages: SwiftTerm 1.99.3, RoyalVNCKit (pinned revision) and
  Sparkle 2.10.1 (the updater, a prebuilt framework), from
  `App/Package.swift` and `App/Package.resolved`.

Optional:

| What | For | Install |
|---|---|---|
| 1Password CLI (`op`) | 1Password providers and credentials | `brew install 1password-cli`, then enable CLI integration in the 1Password app |
| XcodeGen | `make project` / `make xcode` (also needs `sudo xcodebuild -license accept`) | `brew install xcodegen` |
| cargo-audit | dependency advisories | `cargo install cargo-audit` |
| GitHub CLI | pull requests and releases | `brew install gh` |

## Build on a fresh Mac

```sh
git clone https://github.com/tacticalbadger/Toolbox.git && cd Toolbox
make core      # first run downloads and compiles the Rust crates (several minutes)
make app       # first run resolves the Swift packages; produces build/Toolbox.app
make signing   # once per Mac; asks for your login password (see below)
make app       # rebuild so the bundle carries the stable signature
make run       # or: open build/Toolbox.app
make test      # Rust unit and integration tests
```

On a Mac that already has a clone: `git pull`, then `make core && make app`.
Always re-run `make core` after pulling, since the Swift bindings and the
static library are generated from the Rust code and are not in git.

Your connections, credentials and vault live in
`~/Library/Application Support/Toolbox/` on each Mac and are not synced by
git. The vault key is in that Mac's login Keychain.

## Build targets

```sh
make core      # Rust core → Swift bindings + static library (release)
make app       # SwiftPM build wrapped into build/Toolbox.app (no Xcode license needed)
make run       # build and launch
make test      # Rust unit + integration tests (in-process SSH, SFTP and RDP servers)
make signing   # one-time local code-signing identity
make release   # Developer ID signed, notarized DMG for colleagues (see below)
make publish   # put that DMG on the repo's Releases page
make icon      # re-render the app icon
make project   # App/project.yml → App/Toolbox.xcodeproj (XcodeGen)
make xcode     # build with xcodebuild (after sudo xcodebuild -license accept)
make clean     # remove all build output
```

### Code signing and the Keychain prompt

macOS remembers a Keychain "Always Allow" per code signature. Without a
signing identity `make app` signs ad hoc, and that signature changes with
every build, so the "Toolbox wants to use your confidential information"
dialog for the vault key comes back after each rebuild. `make signing`
fixes it once per Mac by creating and trusting a "Toolbox Local Signing"
certificate; the next launch asks once, then stays quiet.

`make app` prefers, in order: `TOOLBOX_SIGN_IDENTITY`, a Developer ID
Application identity, an Apple Development identity, Toolbox Local Signing,
then ad hoc (with a warning). To hand the app to coworkers, sign it with a
Developer ID and notarize it; a self-signed build makes them right-click →
Open the first time, and they answer the Keychain dialog once.

## Sharing builds with the team

`make release` produces `build/release/Toolbox-<version>.dmg` (and a .zip),
signed with your Developer ID, notarized by Apple and stapled, so
colleagues can open it with no Gatekeeper warning. The version comes from
the `VERSION` file; the build number is the commit count.

One-time setup on the Mac that makes releases:

1. **Developer ID Application certificate.** In Xcode ▸ Settings ▸
   Accounts, sign in with your developer account, select the team, then
   Manage Certificates ▸ + ▸ Developer ID Application. Only the team's
   Account Holder can create one (or an Admin the Account Holder has
   allowed). To use it on a second Mac, export it with its private key from
   Keychain Access as a .p12 and import it there.
2. **Notarization credentials.** Create an app-specific password at
   account.apple.com ▸ Sign-In and Security ▸ App-Specific Passwords, then:

   ```sh
   xcrun notarytool store-credentials toolbox-notary \
     --apple-id you@example.com --team-id ABCDE12345
   ```

   The Team ID is shown in the certificate's name and at
   developer.apple.com ▸ Membership.
3. **The update key.** Installed copies take an update only if it is
   signed with one particular key (see "Updates" below). Its private half
   has to be in the login keychain of the Mac that makes the release. On
   the Mac that already has it:

   ```sh
   App/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account toolbox-update-key -x update-key.txt
   ```

   and on the other one, after carrying the file over (a password manager
   is a good way; it is also the backup):

   ```sh
   App/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account toolbox-update-key -f update-key.txt
   ```

   Delete the file afterwards. The first `make release` on a Mac makes
   macOS ask whether `generate_appcast` may use the key: choose Always
   Allow. Never create a second key: copies in use trust the one whose
   public half is in `bridge/update-config.sh`, and `make release` refuses
   to go on with any other.

Then, for each release:

```sh
echo 0.5.0 > VERSION   # when the version should change
make release           # several minutes: release build, sign, notarize twice, staple, sign the update, write the feed
make publish           # GitHub Release v0.5.0 with the DMG, zip, checksums and the update feed
```

`make publish` refuses anything that is not notarized, tags the current
commit (push it first) and writes the release notes: the standard install
text plus the bullets in `docs/release-notes/<version>.md` if you add that
file. The same bullets are what the update window shows.
`REPLACE=1 make publish` re-uploads an existing release's files.

### Updates

From 0.5.0 on the app updates itself (with [Sparkle](https://sparkle-project.org)).
Publishing a release is what sends an update out: `make release` signs
the zip with the update key and writes `build/release/appcast.xml`, a
small signed feed that names the version, its release notes and where the
zip is; `make publish` attaches it to the GitHub Release. Installed copies
read `https://github.com/<owner>/Toolbox/releases/latest/download/appcast.xml`
once a day, so the newest release's feed is always the one they see, and
there is no server to run.

Two things follow from how it is secured. The feed and the zip are both
checked against the public key built into the app, so someone who gets
into the GitHub account can withhold an update but cannot supply one. And
the private key should not get lost. Copies in use refuse a feed signed
with any other key for 20 days, and after that take a new key only from a
disk image signed with the same Developer ID, asking the user first and
showing no notes. That is Sparkle's provision for a lost key; it has not
been tried here, and until it has run its course everyone downloads a
build by hand. Keep a copy of the key somewhere safe.
`docs/SECURITY-REVIEW.md` (the 0.5.0 addendum) has the whole rule, and
what it means that the Developer ID can stand in for the key.

Versions before 0.5.0 have no updater and are replaced by hand one last
time. A release that is published without its feed (an older checkout, a
script that skipped it) silently stops updates for everyone until the next
good one, which is why `make publish` refuses to go on without the file.

`tools/e2e/update-rehearsal.sh` rehearses a whole update with nothing real
in it (a throwaway key, two made-up versions of the current build, a feed
served from this Mac) and checks that the old copy becomes the new one,
that an archive or a feed altered after signing is refused, and that such
a feed still gets nothing downloaded once Sparkle's 20 days are over. A
run that passes leaves nothing behind.

Once the Developer ID is in the keychain, plain `make app` signs with it
as well (without the timestamp and hardened runtime that only releases
need), so every build has the same identity and `make signing` is not
needed on that Mac. If Xcode refuses to create the certificate, make it at
developer.apple.com ▸ Certificates ▸ + ▸ Developer ID Application from a
request file created in Keychain Access ▸ Certificate Assistant, and
install Apple's intermediate certificates (DeveloperIDG2CA from
apple.com/certificateauthority) if `security find-identity -v` does not
list it.

`NOTARIZE=0 make release` skips notarization, and `ALLOW_ADHOC=1
NOTARIZE=0 make release` rehearses the whole pipeline without a
certificate (not shareable). Builds are Apple silicon only.

Colleagues open the DMG and drag Toolbox to Applications. Their
connections, vault and Keychain item are their own; nothing of yours ships
in the app.

The remaining prompt, Touch ID (or the login password) before the vault
unlocks, is deliberate and can be turned off with Toolbox ▸ Require Touch ID
to Unlock Vault.

## What works

- A workspace window with the connections in a sidebar and the sessions
  beside it, every session a tab: SSH terminals (SwiftTerm on Metal) with
  themes and text-size shortcuts, remote desktops, file browsers and
  terminals on this Mac. The tab is all there is above a session, and the
  one handle it has. A session that you end (RDP sign-out, shell logout)
  closes its tab by itself. Any other end leaves the tab where it is, with
  the reason in the session: a connection that failed or was lost, and a
  remote desktop that its host ended (a time limit, another connection
  taking the session over, an administrator).
- Sessions side by side, for a wide screen: drag a tab onto the left,
  right, top or bottom of what is showing and the window splits there,
  with that session in the new pane. Every pane has tabs of its own, so
  three panes across a 32:9 screen can each hold several sessions. Drag a
  tab onto another pane's tabs or its middle to move it there, and along
  its own strip to put it elsewhere. A connection dragged out of the
  sidebar lands the same way: on an edge in a new pane, anywhere else as a
  tab of that pane. The part of the pane a drop would take is shown while
  you drag. A pane whose last tab is closed or dragged away closes, and
  the others take its room; panes that share the room evenly go on doing
  so when one is added (three across are thirds), and a divider you have
  dragged keeps its place. Without the mouse: Pane ▸ Move Tab to New Pane
  on the Right (⌘⇧M) and Below, also in a tab's menu, and Split Right
  (⌘D) and Split Down (⌘⇧D), which make an empty pane for the next
  session or a dragged tab. Sessions follow their pane: terminals reflow
  and RDP desktops are renegotiated at the new pixel size. On a laptop
  none of this is in the way: one pane, a row of tabs.
- Reconnect: right-click a session's tab and choose Reconnect, or
  Pane ▸ Reconnect (⌃⌘R). Once a session is over, a right-click anywhere in
  it brings up the same menu, and the session says so. It is
  connected again where it is, in the same tab, by the connection
  as it is saved now and with credentials found again as on a first
  connect. It also works on a session that is running: a remote desktop
  whose host has locked is back at the desktop without the password typed
  at its lock screen, since a new connection signs in. A terminal keeps
  what was on screen and its scrollback (a running shell is ended, after a
  question); a file browser comes back in the folder it was showing. Not
  for terminals on this Mac.
- A new session opens as a tab of the pane that has the focus, at the end
  of its strip, named after the session. Which pane that is shows in its
  strip: the tab showing there is underlined. The sidebar stays as it is
  whichever tab is showing. The dot on a tab is green while its session
  runs and orange when it is over and waits to be reconnected, which is
  how a session that dropped behind another tab shows. Click a tab to show
  it, or use Window ▸ Show Next Tab and Show Previous Tab (⌃Tab, ⌃⇧Tab)
  for the tabs of the pane in focus and ⌘] and ⌘[ to go from pane to
  pane; with more tabs than fit, the strip scrolls and a button at its end
  lists them all. Close a tab with its × or ⌘W, after a question when that
  interrupts something; File ▸ Close Pane (⌥⌘W) closes a pane with all its
  tabs. Double-click a tab (or press ⌘⇧R) to give it a name of your own;
  an empty name goes back to the automatic one.
- A second workspace is yours to ask for: File ▸ New Workspace (⌥⌘N) opens
  another window with a sidebar and panes of its own. A tab moves from one
  workspace to another when it is dragged onto a pane or a strip of the
  other, or with Move to Workspace in the tab's menu.
- A tab dragged out of the window altogether (or sent out with Move Tab to
  New Window, in the tab's menu and the Window menu) is a window of that
  session only: the title bar with its three buttons, the tab, and the
  session. No sidebar, no toolbar. The window it came from keeps
  everything. Drag the tab back onto a workspace, or use Window ▸ Move
  Window Back to Tabs (also in the tab's menu), and it is a tab there
  again; View ▸ Toggle Sidebar (⌃⌘S) gives it sidebar and toolbar where it
  is, as does a second tab dropped on it. A session opened while such a
  window is in front goes to the workspace window, not into this one, and
  the window closes when its session does. A tab let go anywhere inside a
  workspace window never becomes a window by accident.
- Local terminals: File ▸ New Local Terminal (⌘⇧T) or the toolbar button
  opens your login shell on this Mac, on the terminal engine, themes and
  text size of the SSH panes, with 10,000 lines of scrollback. The tab
  shows the folder you are in and the program that is running, read from
  the system, so no shell integration is needed; a program that sets a
  title of its own gets it, until you are back at the shell. A shell that
  exits closes its tab; closing an idle shell asks nothing, one with a
  program in the foreground names it first. Programs in the terminal can
  put text on the clipboard but cannot read it.
- ⌘F searches the text and scrollback of a terminal, SSH or local (⌘G and
  ⌘⇧G for the next and previous match, ⌘E to search for the selection).
- Updates over the air (from 0.5.0): the app looks for a new version once
  a day and from Toolbox ▸ Check for Updates…, shows what changed and
  installs it when you agree. The app restarts for that and asks first when
  sessions are open. Toolbox ▸ Check for Updates Automatically switches the
  daily look off. An update is taken only if it carries the developer's
  signature; see `docs/SECURITY-REVIEW.md`.
- A sidebar tree like Royal TS: folders you create (nest them with `/`),
  providers as folders in place with what they generate underneath (an
  Active Directory provider shows its OU hierarchy), drag and drop between
  folders, and context menus on every node. The filter field above it
  narrows the whole tree by name, host, user or folder, and so does the
  search field at the right end of the toolbar: the two are one filter and
  show the same text. View ▸ Search Connections (⌥⌘F) puts the keyboard in
  the toolbar's field; Return or the down arrow in either field goes on
  into the list with the first connection found selected, and Return there
  opens it. The folders that were open are open again at the
  next launch, and stay open when a folder or provider is renamed or moved.
- Credentials: username plus password or SSH key, kept encrypted in a local
  vault (key in the login Keychain, unlocked with Touch ID), fetched from
  1Password at connect time, or prompted for. A connection can pick an
  existing credential (the picker groups vault, 1Password and ask-each-time
  entries and has a search field: type part of a name, username or folder
  and everything else is hidden), carry its own username and password (stored in the vault just
  for that connection; the username lives under the method, not on the
  connection), or use its folder's credential: right-click a folder
  and choose Set Credential… and every connection underneath set to "Use the
  folder's credential" uses it, nearest folder first. Folders that hand one down show
  a key badge.
- A password you typed in can be looked at again. In the editors a stored
  password is a row of dots with an eye beside it: of a vault credential
  (and its key passphrase), of a connection with its own username and
  password, whatever its type, and of an account typed into an Active
  Directory provider. The eye shows it and asks for Touch ID first, every
  time, also when the vault is already open; hiding it puts it away
  again. A stored private key is not shown, and a credential kept in
  1Password has nothing here to show.
- Providers (dynamic folders): a 1Password provider turns vault items into
  credentials via the `op` CLI; an Active Directory provider turns computer
  objects into connections (Windows → RDP, macOS → VNC, Linux → SSH, OUs as
  folders, Domain Controllers get the admin credential). Each of the AD
  provider's accounts (bind, domain controllers, other computers) can use an
  existing credential or a username and password typed into the provider,
  which is kept in the vault as a credential inside the provider's folder.
  Providers refresh at launch and on a timer, or on demand with ⌘R.
  A provider's folder carries its name: renaming the provider renames the
  folder, and everything inside moves along (the name cannot contain `/`;
  Location says which folder the provider is in). A refresh that is
  running while its provider is renamed or moved puts its results where
  the provider is by then. Deleting a provider removes its folder too when
  nothing else is in it.
  A folder holds one provider: saving, moving or renaming a second one into
  it is refused with the name of the provider that owns it. A store from
  0.3.0 or earlier that has two in one folder (every computer then appeared
  twice, and only one of the two providers could be reached) is put right
  when it is opened: the second provider gets a folder of its own next to
  the first, named after it (with a 2 added to its name when that name is
  taken), with what it generated inside, and can be kept or deleted from
  there.

- RDP through IronRDP: NLA logon, full keyboard and mouse. Graphics come
  over the graphics pipeline when the host offers it (H.264 decoded by
  VideoToolbox, RemoteFX Progressive, ClearCodec), RemoteFX otherwise, and
  the core paints straight into the surface the pane displays. The desktop
  follows the pane size through Display Control (falling back to a
  reconnect at the new size): the picture is scaled while a window is
  dragged, the new size is asked for when the drag ends, and the old
  picture stays up until the new desktop has been painted. The requested
  size is the pane's pixel size with the width rounded down to a multiple
  of 4, which every server accepts.
- The Mac's cursor takes the shape the remote desktop gives its pointer:
  two arrows at the edge of a window, a bar over text, a hand over a link.
  A desktop is sent without a pointer drawn in it and says separately what
  the pointer looks like; up to 0.5.0 that was thrown away and the Mac's
  arrow was all there was.
- The clipboard is shared with remote desktops: text in both directions,
  and files and folders copied on the Mac can be pasted on the remote
  desktop (copy in Finder, paste in the remote Explorer). The Mac's
  clipboard is announced to a remote desktop only while its pane has the
  keyboard; see `docs/SECURITY-REVIEW.md` for exactly what a host can and
  cannot get at. A host that refuses the announcement (it may, when it
  cannot take one at that moment) is told again, for about half a minute;
  one that refuses the first of a session is told for as long as the
  session lasts, since until it takes one nothing can be copied either
  way.
- ⌘ is the remote desktop's Windows key, and ⌘C, ⌘X, ⌘V, ⌘A and ⌘Z arrive
  there as Ctrl+C, X, V, A and Z, so copy and paste are the keys they are
  on the Mac. The Windows key goes down only once ⌘ is pressed with
  something else or let go on its own (the Start menu): a shortcut the Mac
  keeps, like ⌘W, no longer opens the Start menu, and keys that are down
  when the keyboard goes elsewhere are let go on the remote.
- View ▸ Remote Desktop has four switches for every RDP connection:
  Retina Resolution (off asks for a desktop with a quarter of the pixels
  and scales it up: less sharp, less to encode, send and decode), Fast
  Graphics (off goes back to plain bitmap updates for a host
  that misbehaves with the newer codecs), Share Clipboard, and the ⌘
  shortcuts above (off sends all five with the Windows key). Show
  Clipboard Log, in the same menu, opens the record the app keeps of
  clipboard sharing: what was announced, asked for, handed over and
  refused, with times, in
  `~/Library/Logs/Toolbox/remote-desktop-clipboard.log`. It is for finding
  out why a paste did not arrive, and holds nothing of what was copied: no
  text, no file name, no size, no host name.
- VNC through RoyalVNCKit, the engine Royal TS itself ships.
- File Transfer connections (Type ▸ File Transfer) over SFTP, FTP over TLS
  (explicit FTPS) or plain FTP, opening a file browser: navigate, upload,
  download with progress, new folder, rename and delete. An FTPS server with
  a self-signed or private certificate asks before connecting; plain FTP is
  labelled as unencrypted. Any SSH connection can also open the same browser
  over SFTP (sidebar context menu, ⌘⇧F, or the toolbar).

## Trying it without real hosts

`tools/e2e/` packages the throwaway setup used for end-to-end checks:
`make-fixture.sh` (keys, known_hosts, fake `op` with a few dozen logins,
store), `servers.sh start` (echo SSH+SFTP on 2222, RDP on 3390 with the
graphics pipeline and a clipboard that pastes whatever the app announces,
FTP on 2121, FTPS on 2122), `launch.sh --connect echo` and `capture.sh`
for screenshots. `CLAUDE.md` holds the working notes, machine
setup and current state for whoever (or whatever) picks the project up.

```sh
cd core
cargo run --example echo_server --features test-support -- --key <openssh-private-key>   # SSH + SFTP on 127.0.0.1:2222, demo / secret
                                                       # add --exit-after <secs> to have shells log out on their own
cargo run --example rdp_server --features test-support -- [--graphics-pipeline] [--paste] [--copy-text <text>] [--pointers]   # RDP on 127.0.0.1:3390, demo / secret
                                                       # add --end-after <secs> to have the host end sessions (idle limit), --sign-out-after <secs> for a sign-out
cargo run --example ftp_server --features test-support -- --port 2121 [--tls]            # FTP or FTPS, demo / secret
```

Launch overrides for a throwaway setup: `TOOLBOX_STORE_PATH`,
`TOOLBOX_VAULT_PATH`, `TOOLBOX_KNOWN_HOSTS`, `--connect <id>` to open a
connection on start, `--files <id>` to open its SFTP browser and `--local-terminal` to open a terminal
on this Mac (all three may repeat, each opening another tab), `--demo-type <text>` to type a line into the
first local terminal (`--demo-type-after <secs>` says when; only in a run against a store named in the
environment),
`--demo-drop <tab number or connection id> <pane> <left|right|top|bottom|center|strip>` to let a tab or a sidebar
connection go on that part of a pane as a drag does (may repeat), `--demo-drag-out <n>` to let a tab go outside every
window,
`--demo-select-tab <n>` to show that tab for three seconds and then the last one again (`--demo-select-tab-stay`
to leave it showing), `--demo-next-tab` to do Show Next Tab, `--demo-control-tab` to press ⌃Tab twice and ⌃⇧Tab
once as the keyboard would (the app has to be frontmost), `--demo-close-tab <n>` to close that tab,
`--demo-new-workspace` to open a second workspace and `--demo-move-tab <n>` to move that tab into it,
`--demo-search <text>` to type into the toolbar's search field and press Return there (`--demo-search-open` to
go on and open what was found),
`--demo-key <letter>` to press ⌘ and that letter the way the keyboard would (a capital adds ⇧; may repeat),
`--updater-feed <url>` to have a run against a throwaway store look for updates in that feed (such a run looks
nowhere otherwise), `--demo-update` to look right away and `--demo-update-window` to do what Check for Updates… does,
`--demo-filter-paste <id>` to press ⌘V in the sidebar's filter before and after that connection is opened,
and in the toolbar's search field, and log where it went (the app has to be frontmost; the clipboard is put back),
`--expand-all` to expand the whole sidebar tree, `--demo-split` to do Split Right two seconds after launch,
`--demo-close` to close the pane in focus with all its tabs, `--demo-window-size <width> <height>` to resize the
window seven seconds after launch,
`--demo-provider-rename <id> <name>` and `--demo-folder-rename <path> <new path>` to rename a provider or a
folder after launch and log the outcome,
`--edit-connection <id|new>` and
`--set-folder-credential <path>` to open those sheets at launch, `-demoCredentialSearch <text>` to open their
credential pickers with a search typed, `--snapshot <dir>` (with `--snapshot-after <secs>`) to have the app save
pictures of its own windows and remote desktops plus a `snapshot.txt` report, which works without Screen Recording
permission and with the screen locked, `--assume-keyboard` to treat remote desktop panes as having the keyboard
when the app cannot be frontmost (clipboard checks on a locked screen; never for normal use),
`--demo-pointer` to bring a remote desktop under the mouse and log the cursor the system shows over it
(with the test server's `--pointers`),
`--demo-rdp-keys` to press ⌘ shortcuts in a remote desktop (the test server's log names every key it sees),
`--demo-reconnect <secs>` to log what a right-click in every pane comes to and then reconnect every session,
`--demo-files-open <name>` to open that folder in the first file browser,
`--demo-detach-tab <n>` to make that tab a window of its own as Move Tab to New Window does, `--demo-terminal-from <n>` to open a
local terminal from that workspace window, `--demo-toggle-sidebar <n>` to ask for its sidebar, `--demo-rejoin-tabs <n>`
to send it back to the tabs, `--demo-menus` to log the menu bar,
`--edit-credential <id|new>` to open that sheet at launch, `--demo-secrets <connection|credential|provider>` to
store a password of each kind and open that editor on it (only in a run against a store named in the environment),
with `-demoShowSecrets YES` to show what is stored as the eye would and `-demoHideSecrets YES` to hide it again,
`--unlock-vault` to unlock the vault at launch and
log the outcome, `TOOLBOX_KEYCHAIN_SERVICE` to use a separate Keychain item for the vault key, and
the standard defaults override `-vaultRequiresAuth NO` to skip the Touch ID step for that run.

`make icon` re-renders the app icon from `bridge/make-icon.swift`.
`docs/SECURITY-REVIEW.md` records the review findings and residual risks.

## Next

Files from a remote desktop back to the Mac and pictures on the shared
clipboard, audio for RDP, per-connection RDP
certificate verification, session restore, broadcast input, jump hosts and
port forwards.

`docs/royalts-reference/` holds the Royal TSX scripts the providers replace.

## License

Toolbox is proprietary software, not open source. Copyright (c) 2026
tacticalbadger. All rights reserved.

The source is public so that it can be read. You may download and run the
released app. Copying, changing or redistributing the code or the app needs
written permission. The terms are in [`LICENSE`](LICENSE).
