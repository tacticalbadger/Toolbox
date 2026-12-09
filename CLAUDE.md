# Toolbox — working notes for Claude

Read this first on any Mac. It is the handoff between the two machines this
app is developed on; memory files do not travel, this file does.
**Update the "Current state" section at the end in every commit** (write it
before committing, so the commit describes itself).

## What this is

Toolbox is a macOS native replacement for Termius + Royal TSX for the owner
(uses Termius, Royal TSX and 1Password daily; prefers Rust).
SSH terminals and local shells, RDP and VNC with dynamic resolution, file
transfer; a workspace window with the connections in a sidebar and,
beside it, panes with tabs of their own, every session a tab, and a tab
dragged onto the edge of a pane to put sessions side by side; connection
objects in a Royal-style folder tree, a
credential vault with Touch ID, SSH key identities, dynamic folders fed
by 1Password (`op` CLI) and Active Directory, and updates over the air
(Sparkle). Royal TS reference material
the owner provided is in `docs/royalts-reference/`. The owner's Royal layout to
mirror: document "Work" → folder "ACME" → dynamic folders "1Password" and the
AD provider (OU hierarchy), folder "Jump Boxes".

Repo: https://github.com/tacticalbadger/Toolbox.git (public). **One branch: `main`.**
The owner asked for a single branch on 2026-11-14; commit and push to `main`
directly and do not create feature branches unless they ask. The old
`toolbox-phases-1-3` branch was merged and deleted.

## Starting a session on either Mac

1. `git status` and `git pull` on `main`. If the working tree only shows
   `App/`, `core/` or `build/` as untracked and the source is missing, a GUI
   client (GitKraken did this once) switched to a stale branch: run
   `git checkout main && git pull` and never stage those folders. They hold
   build caches (`core/target` alone is ~14 GB) and `build/e2e` holds test
   private keys.
2. `make core && make app` (core first: bindings and the static library are
   generated, not in git). Then `make test`.
3. Read **Current state** at the end of this file, then carry on.
4. Before ending: update Current state, commit to `main`, push.

## Layout

- `core/toolbox-core/` — Rust core (edition 2021) exposed through UniFFI
  0.32: `ssh.rs` (russh), `sftp.rs` (russh-sftp), `rdp.rs` (IronRDP,
  git-pinned: session loop, one thread per session), `rdp_surface.rs` (the
  IOSurface a session paints into), `rdp_h264.rs` (H.264 through
  VideoToolbox for the graphics pipeline), `rdp_clipboard.rs` (CLIPRDR
  backend, file lists, file ranges), `rdp_keys.rs` (what the Mac's ⌘ key
  comes to on the remote), `vault.rs` (XChaCha20-Poly1305),
  `onepassword.rs` (`op` subprocess), `ad.rs` (ldap3), `ftp.rs` (FTP /
  explicit FTPS via suppaftp), `store.rs` (connections/credentials/
  providers/folders JSON document), `error.rs`. Test servers behind the
  `test-support` feature: `ssh_test_server.rs`, `rdp_test_server.rs`
  (optional graphics pipeline, scriptable clipboard and pointer),
  `ftp_test_server.rs`
  (libunftp); examples `echo_server` (SSH+SFTP :2222), `rdp_server` (:3390;
  `--graphics-pipeline`, `--paste`, `--copy-text`, `--pointers`) and `ftp_server`
  (`--port`, `--tls`), all demo/secret. `tests/data/quadrants.h264` is the
  H.264 test stream; `tools/make-h264-fixture.swift` regenerates it.
- `App/` — SwiftPM package. AppKit shell: `App/` (delegate, menu,
  `Updates.swift`: the Sparkle updater),
  `Workspace/` (`WorkspaceWindowController`: a window is a workspace;
  `PaneContainerViewController`: its layout of panes, and where a
  dropped tab goes; `PaneView`: a pane, which is a strip of tabs and the
  sessions under it; `SessionTabs.swift`: a tab and the strip;
  `PaneLayout`), `Terminal/` (SwiftTerm: `TerminalSessionView`
  for SSH, `LocalTerminalView` for a shell on this Mac), `Remote/` (RDP via
  IOSurface layer plus clipboard sharing, `ClipboardLog.swift`: the log of
  it; VNC via RoyalVNCKit), `Files/`
  (SFTP browser, SwiftUI), `Sidebar/` (NSOutlineView tree, SwiftUI editors,
  `CredentialPicker.swift` with the search popover, `SecretField.swift`:
  the password field with the eye), `Model/` (AppModel,
  VaultManager, CredentialResolver, ProviderSync), `Support/`
  (`Snapshot.swift`: the `--snapshot` aid; `FilterPasteCheck.swift`: the
  `--demo-filter-paste` aid; `PointerCheck.swift`: the `--demo-pointer`
  aid; `RdpKeysCheck.swift`: the `--demo-rdp-keys` aid;
  `ReconnectCheck.swift`: the `--demo-reconnect` aid;
  `DropCheck.swift`: the `--demo-drop` aid;
  `ShortcutPress.swift`: a ⌘ shortcut sent the way the keyboard sends
  it). `Sources/Generated/` and
  `Vendor/` are produced by `make core` and gitignored.
- `bridge/` — build scripts: `build-core.sh`, `bundle-app.sh`,
  `signing-identity.sh`, `release.sh` (`make release`), `publish.sh`
  (`make publish`: GitHub Release with the notarized DMG and the update
  feed), `update-config.sh` (where updates come from and the public half
  of the key they are checked against; the other scripts source it),
  `make-icon.swift`.
  `VERSION` holds the marketing version; the build number is the commit
  count.
- `tools/e2e/` — end-to-end harness (fixture, test servers, launch,
  capture, `update-rehearsal.sh`: a whole over-the-air update with nothing
  real in it). `docs/SECURITY-REVIEW.md` — review findings and addenda.

## First time on a Mac

The full dependency table is in README.md ("Dependencies"). In short:

1. Apple silicon Mac, macOS 14+. Xcode at `/Applications/Xcode.app`
   (built with 27.2; the SwiftUI macro plugin is borrowed from it, the
   license need not be accepted for `make app`) and the Command Line Tools
   (`xcode-select -p` should print `/Library/Developer/CommandLineTools`;
   the scripts unset `DEVELOPER_DIR`).
2. Rust via rustup, stable (built with 1.100). Network on first build:
   crates.io, IronRDP from GitHub, SwiftTerm, RoyalVNCKit and Sparkle (a
   prebuilt framework, with its command-line tools in
   `App/.build/artifacts/sparkle/Sparkle/bin`) via SwiftPM.
3. Optional: `brew install 1password-cli` (providers), `brew install
   xcodegen` (`make xcode`, needs `sudo xcodebuild -license accept`),
   `cargo install cargo-audit`, `brew install gh`.
4. `make core` then `make app` → `build/Toolbox.app`. `make test` → Rust
   tests (102 as of 2026-12-04). `make run` launches the bundle.
5. `make signing` once (asks for the login password): creates and trusts a
   self-signed "Toolbox Local Signing" certificate so the app's signature
   stays stable across builds and the Keychain's "Always Allow" for the
   vault key sticks. Without it `make app` signs ad hoc and warns; the
   Keychain then asks after every rebuild. A Developer ID identity, if one
   is in the keychain, is picked up automatically (`TOOLBOX_SIGN_IDENTITY`
   overrides).
6. `DEVELOPER_DIR` must be unset for cargo/swift builds; the scripts do it.

App data: `~/Library/Application Support/Toolbox/{connections.json,
vault.json}`; Keychain generic password service `com.dobbs.Toolbox.vault-key`
("Toolbox vault key"); UserDefaults domain `com.dobbs.Toolbox`
(`vaultRequiresAuth`, `vaultKeyOwnerCertificate`, sidebar expansion, and
the View ▸ Remote Desktop switches `rdpRetinaResolution`, `rdpFastGraphics`,
`rdpShareClipboard`, `rdpMacShortcuts`, all on by default);
`~/Library/Logs/Toolbox/remote-desktop-clipboard.log` (the clipboard's
log, see the invariants; a run with `TOOLBOX_STORE_PATH` writes it beside
that store instead, so `build/e2e/remote-desktop-clipboard.log` for the
fixture).
The owner's real setup: `op` at `/opt/homebrew/bin/op`, account `work`, vault
`work`; AD binds with their regular domain account.

## Everyday commands

```sh
make core          # Rust → bindings + static lib (run after ANY Rust API change)
make app           # SwiftPM build + bundle (relaunch the app afterwards and say so)
make test          # cargo test --features test-support
make icon          # re-render the icon
cd core && cargo clippy --features test-support && cargo audit
```

Relaunch the app after every `make app` and tell the owner which build is
running; they once tested a stale instance and reported a missing feature.

## End-to-end checks (no real hosts needed)

```sh
tools/e2e/make-fixture.sh            # keys, known_hosts, fake op, store → build/e2e
tools/e2e/servers.sh start           # SSH+SFTP :2222, RDP :3390, FTP :2121, FTPS :2122 (add --exit-after 6 for auto-close)
tools/e2e/launch.sh --connect echo --connect echo-1p   # relaunch against the fixture, Touch ID skipped
tools/e2e/capture.sh                 # screenshot every Toolbox window into build/e2e/shots, report dialogs
tools/e2e/servers.sh stop
```

The RDP test server starts with `--graphics-pipeline --paste`: a client
that takes the pipeline gets an H.264 picture (four coloured quadrants,
top-left), and whatever the app announces on its clipboard is asked for,
with sizes (never contents) logged to `build/e2e/rdp_server.log`.
`RDP_SERVER_ARGS="--copy-text hello" tools/e2e/servers.sh start` gives a
server without the pipeline (so RemoteFX) that copies text on its side.
`RDP_SERVER_ARGS="--graphics-pipeline --paste --pointers"` adds a pointer
that changes as a desktop's does: two arrows when a session starts and
while the mouse is in the left third of the desktop, the standard arrow
in the middle, no pointer on the right. With it, `--demo-pointer` (below)
shows whether the shape makes it to the screen.
`RDP_SERVER_ARGS="--graphics-pipeline --paste --end-after 8"` gives a host
that ends every session eight seconds after it started, as a host does
over its idle limit (the pane stays, to be reconnected);
`--sign-out-after 8` does it as a sign-out (the pane closes). The server
logs `session: ended by the host (idle time limit)` or `session: signed
out on the remote side`. For an SSH connection that is lost, stop the echo
server (`pkill -f examples/echo_server`) and start it again with the
command line `servers.sh` uses; `servers.sh start` restarts all of them.

`launch.sh` quits any running Toolbox first. If the owner has the app open
with real sessions, do not use it: start a second instance with `open -n`
and the same `--env`/`--args`, and stop it by its own PID
(`pgrep -f "$PWD/build/Toolbox.app/Contents/MacOS/Toolbox"`; the owner's
runs from `/Applications`). For a before-and-after against the installed
release, copy `/Applications/Toolbox.app` to a scratch folder and start
the copy the same way, so its process is told apart by path too. Never
point any build at the owner's real store for a check: providers with
auto-refresh sync at launch (real `op`, real LDAP) and that writes the
store. Open a copy from a throwaway Rust example instead and print counts.
`open … --stderr <file>` is how to read such an instance's `NSLog` lines
(`log show` does not return them).

Every instance, whatever store it opens, shares the app's preferences
(`com.dobbs.Toolbox`). The sidebar's record of open folders is the one
thing in there that depends on the store, so an instance started with
`TOOLBOX_STORE_PATH` keeps it under another name (`NSOutlineView Items
sidebar.tree.other-store`; the real one ends in `sidebar.tree`). To check
what a relaunch reopens, write that list by hand, for example
`defaults write com.dobbs.Toolbox "NSOutlineView Items sidebar.tree.other-store" -array group:library folder:ACME prov:ad-fake`,
and delete the key when done. Never print the real list: it holds the
owner's folder names.

`capture.sh` cannot work without Screen Recording permission or with the
screen locked (`ioreg -n Root -d1 | grep IOConsoleLocked`). Use the app's
own `--snapshot <dir>` then: it saves `window-N.png` for every visible
window (sheets and popovers included), `desktop-N.png` for every RDP pane
straight from its surface, and `snapshot.txt` with each pane's state.
With the screen locked the app is never active, so nothing is announced on
the clipboard; `--assume-keyboard` lifts that for a clipboard check. Such
a check uses the real pasteboard: save it and put it back.

Fixture ids: `echo` (key file, folder Jump Boxes), `echo-1p` (1Password
credential through the fake `op`), `echo-folder` (folder credential →
prompts as `folderuser`), `rdp-local`, `vnc-local`, File Transfer
connections `sftp-local`, `ftp-local`, `ftps-local` (self-signed, so it
prompts), plus AD-style generated connections under `ACME/CORP-AD/…`. The
`ad-fake` provider binds with a provider-owned account (`ad-fake#bind`),
uses an existing credential for domain controllers and none for others. The fixture uses its own Keychain item
(`TOOLBOX_KEYCHAIN_SERVICE`); delete it afterwards with
`security delete-generic-password -s com.dobbs.Toolbox.vault-key.e2e`.

Launch args: `--connect <id>` / `--files <id>` / `--local-terminal`
(repeatable; each session a tab of the pane that has the focus),
`--demo-type <text>` with `--demo-type-after <secs>`
(default 2; types a line into the first local terminal, and only in a run
whose store is named in the environment),
`--demo-drop <what> <pane> <where>` and `--demo-drag-out <n>` (see
below), `--demo-select-tab <n>` (shows that tab after 3 s, as a click on
it does, and the last one of its pane again after 6 s;
`--demo-select-tab-stay` leaves it at the first of the two),
`--demo-next-tab`, `--demo-control-tab`, `--demo-close-tab <n>`,
`--demo-new-workspace`, `--demo-move-tab <n>`, `--demo-search <text>`
with `--demo-search-open` (all see below),
`--demo-key <letter>` (repeatable: presses ⌘ and that letter
with the keyboard wherever it is, the first after 3 s, each further one
2 s later; a capital adds ⇧, so `T` is New Local Terminal and `f` Find),
`--demo-filter-paste <id>` (see below), `--demo-pointer` (see below),
`--demo-rdp-keys` (see below), `--demo-reconnect <secs>` (see below),
`--demo-files-open <name>` (after 3 s, opens that entry in the first file
browser as a double-click does),
`--demo-detach-tab <n>`, `--demo-terminal-from <n>`,
`--demo-toggle-sidebar <n>`, `--demo-rejoin-tabs <n>` (see below),
`--demo-menus` (after 3 s, one
`menus:` line per menu of the menu bar, items and shortcuts; "(off)" on
nearly everything is a run in the background, where no window has the
keyboard), `--expand-all`,
`--demo-close` (close the pane in focus with all its tabs after 6 s, as
File ▸ Close Pane does, without the question),
`--demo-window-size <width> <height>` (the first workspace's window
gets that content size after 7 s), `--demo-split` (Split
Right after 2 s: an empty pane beside the one in focus, which resizes an
RDP desktop), `--edit-connection <id|new>`,
`--edit-provider <id|new>`, `--edit-credential <id|new>`,
`--set-folder-credential <path>`,
`--demo-secrets <connection|credential|provider>` (see below),
`--demo-provider-account <provider-id>` (saves a typed-in bind account,
then switches to an existing credential, logging each step),
`--demo-provider-rename <provider-id> <name>` (after 3 s, through the
editor's draft and `saveProvider`; logs where the folder went or why it
was refused; a fresh fixture has no password in the vault for `ad-fake`'s
bind account, so that save is refused unless `--demo-provider-account
ad-fake` runs alongside, and `op-fake` has no such account),
`--demo-folder-rename <path> <new path>` (after 3 s),
`--snapshot <dir>` with `--snapshot-after <secs>` (default 6),
`--assume-keyboard`, `--unlock-vault`; defaults overrides
`-vaultRequiresAuth NO`, `-demoCredentialSearch <text>` (credential pickers
open with that search typed), `-demoShowSecrets YES` and
`-demoHideSecrets YES` (see below), `-rdpFastGraphics NO`,
`-rdpRetinaResolution NO`, `-rdpShareClipboard NO`, `-rdpMacShortcuts NO`. Env: `TOOLBOX_STORE_PATH`, `TOOLBOX_VAULT_PATH`,
`TOOLBOX_KNOWN_HOSTS`, `TOOLBOX_KEYCHAIN_SERVICE`.

`--demo-filter-paste <id>` is the check for keyboard shortcuts and for
what opening a second session leaves alone. It presses ⌘V through
`NSApp.sendEvent` with the keyboard in the sidebar's filter (before that
connection is opened, and again with it open), then in the toolbar's
search field, then with the keyboard in the session, then opens a local
terminal, which has to become a second tab of the same pane with the
sidebar as it was (filter, open folders, selection, scroll position). One
log line per step, `filter-paste: …`, each with what both fields hold:
they are one filter and have to read the same. The paste steps need the
app frontmost (they log `active=` and `key=`); the clipboard is saved and
put back inside the same call. For `rdp-local` the server's `keys=` count
in `build/e2e/rdp_server.log` goes up in the step where the session has
the keyboard and in no other (by four: Control and V, each down and up).

`--demo-search <text>` is the check for the toolbar's search field, and
it runs in the background. After 3 s it puts the keyboard in the field of
the first workspace and types the text through the field's own editor, a
second later presses Return there, and with `--demo-search-open` a second
after that Return in the list. One `search:` line each, with what the
toolbar's field and the sidebar's filter hold, the rows of the list, what
is selected and whether the list has the keyboard: after the first Return
the first connection found is selected and the keyboard is in the list,
after the second the connection is open in a new tab (`snapshot.txt`).
Search for a connection that asks nothing: `ftps-local` asks about its
certificate, and that question keeps the app from writing its snapshot.

`--demo-drop <what> <pane> <where>` (repeatable) is the check for
dragging, in the background (`DropCheck.swift`). `<what>` is a tab's
number or a connection's id, `<pane>` a pane's number, `<where>` one of
`left`, `right`, `top`, `bottom`, `center` and `strip` (the end of the
pane's tabs). Tabs and panes are counted from 1 in the first workspace,
pane after pane in the order of the layout, as they are at that moment.
The first drop is made after 3 s, each further one 1.5 s later. A drag
cannot be made from a script, so the aid starts where the mouse would be
over the place: it finds the view AppKit would hand the drag to (the
deepest view under that point that is registered for what is dragged,
which is how a session's own view would get in the way if it could),
asks it what a drag asks (`draggingEntered`, then `performDragOperation`)
with a stand-in for the drag, and for a tab that was refused does what
the end of such a drag does (`tabLetGo` at that point of the screen). One
`drop:` line each: taken or refused and by which view, and the layout
before and after as `pane-1: a, b* | [pane-2: c*]` (a star on the tab
showing in each pane, brackets round the pane in focus). What has to
come out: an edge of a pane makes a new pane there with the tab in it;
the middle and the strip of another pane move the tab into that pane; a
pane's only tab on its own edge or middle is refused and stays where it
is (never a window); a pane emptied by a drop is gone a moment later; a
connection on an edge opens in a new pane, anywhere else as a tab of the
pane. `--demo-drag-out <n>` lets a tab go outside every window after 3 s
(`drag-out:` line: one workspace more, a window of that session only).
What these do not run: the press and the first movement that start a
drag, and the picture under the mouse.

The other tab checks, on the first workspace and in the background
unless said otherwise. `--demo-next-tab` does Window ▸ Show Next Tab
after 6 s, up the responder chain from whatever has the keyboard: the
next tab of the pane in focus. `--demo-control-tab` presses ⌃Tab after
9 s and 10.5 s and ⌃⇧Tab after 12 s as the keyboard would, and logs who
had the keyboard and which tab each press left showing; it needs the app
in front, and in a run whose last session is a remote desktop the first
press is made with the keyboard in the desktop. `--demo-close-tab <n>`
closes that tab after 6 s as its × does, without the question (the aids
at 6 s come after the drops, so a layout can be made first).
`--demo-new-workspace` opens a second workspace after 2 s as File ▸ New
Workspace does, and `--demo-move-tab <n>` moves that tab into the newest
workspace after 4 s, as Move to Workspace in the tab's menu does.

`--demo-reconnect <secs>` is the check for reconnecting. That long after
launch it goes through every tab of every pane, showing each tab in turn
(a right-click lands in the session that is showing) and putting back
the one that was, and logs one `reconnect:` line each:
whether the session is running, over, or not to be reconnected now; what
a right-click in the middle of the session comes to (`the tab's menu
[...]` with its items, or `left to the session`); and the items of the
tab's menu, with "(off)" on one that is greyed out. Then it reconnects every session that can be, as the menu's item
does, without the question a running shell gets. The right-click is made
up and handed to the code that decides about it
(`PaneContainerViewController.clicked`); no menu is put on screen, so
that a menu does come up is not what this shows. With a host that ends
sessions (`--end-after`, above) and an SSH server that was stopped and
started, the lines read "over" with the tab's menu, and the snapshot
afterwards shows the sessions live again, the SSH pane with its old text,
"[Disconnected. Right-click to reconnect.]", "[Reconnecting]" and a new
prompt (`snapshot.txt` has the last lines of every SSH pane too), a file
browser with `folder=` where it was (`--demo-files-open docs` on
`ftp-local` gives it a folder to be in).

The window checks. `--demo-detach-tab <n>` makes the nth tab a window of
its own after 3 s, by the call Move Tab to New Window makes
(`WorkspaceWindowController.detach`), which is also what `--demo-drag-out`
ends in. The window it becomes is the newest workspace: number 2 when
there was one. `--demo-terminal-from <n>` opens a local terminal after
5 s as File ▸ New Local Terminal does with the nth workspace window
(from 1, in the order opened) in front; `--demo-toggle-sidebar <n>`
sends View ▸ Toggle Sidebar up the responder chain of that workspace's
window after 5 s; `--demo-rejoin-tabs <n>` does Move Window Back to Tabs
for it after 6 s. Each workspace's line in `snapshot.txt` says what its
window shows: `window=session only toolbar=false sidebar=false` for a
tab taken out, `window=whole toolbar=true sidebar=true` for every other.

`--demo-pointer` is the check for the remote pointer on screen. After 4 s
it moves the window of the first remote desktop (not the mouse) so that
the mouse is over the pane a tenth of the way across, then half way, then
nine tenths, then a tenth again, tells the pane where the mouse now is,
and logs one `pointer-check:` line per place: what the pane was told
(`pointer=32x32@16,16`, `arrow`, `hidden`) and the size and hot spot of
the cursor the system is showing (`NSCursor.currentSystem`). Against a
server with `--pointers` the four lines read two arrows, arrow (28x40 hot
spot 5,5 on a display at 1x), hidden (16x16 hot spot 0,0) and two arrows
again, each with `the pane's cursor=true`. It needs the app in front
(`active=true key=true`), so it is started without `-g` and takes the
owner's screen for eight seconds. `--snapshot` also saves the cursor of a
remote desktop as `pointer-N.png` when it is not the arrow, and the pane's
line in `snapshot.txt` ends with the same `pointer=`.

`--demo-rdp-keys` is the check for the ⌘ key in a remote desktop. After
4 s it hands the first remote desktop pane the events the keyboard would
produce for five strokes, a second apart (⌘V; ⌘ alone; ⌘E; ⌘W; ⌘V with
the Control shortcuts switched off for that moment), and logs an
`rdp-keys:` line for each. The test server's log names every key it sees
(`key: down 1d`, with `e0` before an extended key's code), and has to
read: Control+V and no Windows key (`1d`, `2f`); the Windows key down and
up (`e0 5b`); the Windows key around E (`12`); nothing; the Windows key
around V. The events go to the pane itself, so the instance can stay in
the background (`open -g`). Because the server logs keys, nothing that
matters is typed into it.

`--demo-secrets <connection|credential|provider>` is the check for
showing stored passwords. In a run against a test store only, it stores a
connection with its own password (`stored-local`), a vault credential
with a password and a key passphrase (`vault-fixture`) and a password for
the fixture provider's bind account, then opens the editor named. As it
opens, the stored fields are dots with an eye. With `-demoShowSecrets
YES` the fields show what is stored, by the call the eye makes; adding
`-demoHideSecrets YES` hides them again two seconds later, and the
picture then has to show the eight grey dots again, not as many white
ones as the password has letters. `--snapshot` shows all of it (the sheet
is `window-2.png`). With `-vaultRequiresAuth NO`, as every unattended run
has it, nothing is asked: the Touch ID question needs somebody there.

A clipboard check now leaves a trace of its own: after a run with
`--connect rdp-local` the fixture's `remote-desktop-clipboard.log` reads,
for text on the Mac's clipboard and the server's `--paste`, from "channel:
open" through "mac clipboard: change N holds text; offering it" and
"remote: asks for the text; asking the app" to "app: handed the text
over". Do not empty a server's log file while the server runs (`: >`): it
goes on writing at its old place and the file fills with zero bytes.

The `snapshot.txt` report has one line per workspace window (its title,
how many panes and tabs, which pane has the focus, whether it is on
screen, what the window shows, the sidebar's filter and the toolbar's
search, and where the keyboard is: `pane-N, the tab showing`, `pane-N,
no session`, `sidebar`, `elsewhere`, `nowhere`, or `A TAB NOT SHOWING`,
which is a bug). Under it one line per pane (its size, its tabs, which is
showing, whether its strip is there) and under that one per tab (title,
`dot=` for what the tab's dot says, the session with "(not live)" and
"(to reconnect)" where that holds, whether it is showing) and, for a
terminal, the last lines of its screen (a local one also says what it
knows about itself). Window pictures show the tab that is showing in
each pane; `desktop-N.png` is saved for every remote desktop, behind
whichever tab. Terminal panes draw with Metal, so they are
black in `--snapshot` pictures; they are also black in a real screenshot
of a window that is not on screen, because nothing is drawn then. To see a
terminal, the instance has to be in front (`open` without `-g`) and the
screenshot a real one (`screencapture -l <window id>`, ids from
`tools/e2e/winpid.swift`). For everything else start the instance with
`open -g -n …`: it stays behind whatever the owner is working in. The app
used to come to the front at every run, in the middle of their typing.

Coming to the front is not guaranteed: macOS hands the keyboard to a
newly started app only when the app that started it is in front, so a run
launched from the editor's terminal stays behind as soon as the owner
works in something else. `--demo-filter-paste` says so (`active=false
key=false`), and its paste steps then mean nothing and are repeated later.
`--demo-key` falls back to the main window and says so: the menu still
finds its item and the action still travels that window's responder chain
(enough for ⌘⇧T or ⌘F), but the window's views are not offered the key
first. A made-up key event has to report ⇧ the way the keyboard does:
`charactersIgnoringModifiers` keeps the capital, and the menu tells ⌘⇧T
from ⌘T by it (`ShortcutPress`).

Two `--connect rdp-local` in one run: the test server serves one session
at a time and ends the earlier one when the next connects, saying that
another connection took it. Since 2026-12-04 that pane stays, with the
reason in it (up to 0.6.0 its tab closed). Reconnecting it takes the
session back from the other, and so on: that is the server, and what a
Windows host does with one account. The SSH server takes any
number at once (since 2026-11-24, see the invariants), and the
`snapshot.txt` line of a file pane says whether it connected and what its
status line reads.

Never rebuild (`make app` replaces the bundle) or edit a shell script
while a run that uses it is going on.

`tools/e2e/update-rehearsal.sh` is the check for over-the-air updates. It
makes a key for the run, two copies of `build/Toolbox.app` that claim to be
9.9.1 and 9.9.2 (own bundle identifier, so own preferences; they trust the
run's key and may read plain HTTP from 127.0.0.1), a feed written by
`generate_appcast` as in a release, and a web server on 127.0.0.1:8497 for
as long as it runs. It passes only if the old copy becomes the new one on
disk after it quits, the updated copy is then offered nothing, an
archive and a feed altered after signing are each refused for that reason
("improperly signed"; for the feed, with no download), and the same feed,
21 days on by a date moved back in the copies' preferences, is read the
way Sparkle's 20-day rule has it and still gets nothing downloaded.
Everything stays in the background and nothing real is touched: not the
update key, not GitHub, not the owner's preferences. A run that passes
removes its folder (`KEEP=1` keeps it; a failed run's stays for a look),
and every run removes what its copies kept in `~/Library` under their own
identifier. The app's part: `--updater-feed <url>`
(honoured only in a run against a store named in the environment; such a
run looks for updates nowhere otherwise), `--demo-update` (look two
seconds after launch, the way the daily check does) and
`--demo-update-window` (what Check for Updates… does; with `--snapshot` it
gives a picture of the update window). The app logs one `updates:` line
per step.

Screenshots need Screen Recording permission for the terminal; GUI
scripting (clicks) is not available without Accessibility permission, so
UI paths are exercised with launch aids or synthetic `NSEvent`s posted from
inside the app. Crash reports land in `~/Library/Logs/DiagnosticReports/`
as `Toolbox-*.ips` (JSON: header line, then body with `threads[].frames`).

## Conventions

- Commit only when the owner asks, on `main`. Commit messages end with the
  co-author line the session's Claude Code harness specifies (on
  2026-11-24: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`);
  PR bodies with
  `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.
- Before committing: scan the diff for keys/tokens, make sure no temporary
  probe code is left, run `make test`, and update **Current state** below.
  The owner's own configuration never goes in git: no real hostnames, domain
  names, usernames, account emails, Team IDs or anything from
  `~/Library/Application Support/Toolbox/`. Use `corp.example`, `CORP\jdoe`
  and placeholders in docs, tests and fixtures. The same goes for anything
  else personal: no names, no employer, and no personal email address in
  commit metadata. Write "the owner" in these notes.
  Never commit `build/`, `core/target/`, `App/.build/`, generated bindings
  or `App/Vendor/` (all gitignored); binaries are not shared through git.
- **The license is proprietary** (the owner, 2026-11-23, for every public
  repository on the account: "the most restricting license my code can
  have"). `LICENSE` is all rights reserved, with one permission: to run
  the builds the owner hands out. Its copyright line carries the account
  name `tacticalbadger`, which the owner chose over a real name so that
  the rule above holds. Do not add an open-source license or a `license`
  field to a manifest, and keep the README's License section in step with
  `LICENSE`. Third-party components keep their own licenses.
- Keep `README.md` "What works" and `docs/SECURITY-REVIEW.md` (an addendum
  per security-relevant change) current.
- Secrets never go in `connections.json`; they live in the vault,
  1Password, or are prompted for. New store fields need `#[serde(default)]`.
- Write shell scripts in bash (`#!/usr/bin/env bash`); zsh word-splitting
  bit earlier scripts.

## Invariants and gotchas (each cost real debugging time)

- `PaneSplitView` must not be its own `NSSplitViewDelegate` (AppKit's
  sidebar category recurses in `respondsToSelector:`); a separate
  `ResizeObserver` is the delegate.
- AppKit offers a key equivalent to every view in the key window, first
  responder or not, before the menu sees it. A view that overrides
  `performKeyEquivalent` must check `window?.firstResponder === self`
  before taking anything. `RdpSessionView` did not until 2026-11-24: with
  a live desktop in the window, ⌘V/⌘C/⌘X/⌘A/⌘Z never reached the
  sidebar's filter and the host got the letter instead (the owner's "I can
  only paste into the filter once"). SwiftTerm and RoyalVNCKit check.
- A workspace is a window: one sidebar, one toolbar, and beside the
  sidebar a layout of panes, **each pane with a strip of tabs of its own,
  every session a tab, and nothing but the tab above a session.** How it
  came to this, because each step undid part of the one before. Up to
  0.6.1 every session had a workspace of its own, a macOS window tab with
  its own sidebar (asked for on 2026-11-24: "open in tabs instead of new
  panes"). On 2026-12-09 the owner asked for all sessions in one
  workspace and chose tabs inside it over panes side by side; 0.6.2 gave
  the workspace one strip of tabs, each tab a layout of panes, and kept
  the bar above every session that panes had always had. The same day,
  with 0.6.2 in their hands: "there is a session bar and a tab, when all
  that is necessary is the tab. I should be able to drag that tab and
  split the window", "clicking the split button creates a new workspace
  that I cannot drag to", "this needs to be far more intuitive", and what
  it is all for: "workspaces are meant to give tiled terminals and rdp
  sessions … the main focus is having multiple rdp sessions split, or
  terminals split to take advantage of a 32:9 or 21:9 monitor, but being
  fully functional for a laptop user or a 16:9 screen". Asked where the
  tabs should be once the window is split, they chose tabs on every pane
  over one strip on top. The system's window tabs are not used
  (`tabbingMode = .disallowed`, `NSWindow.allowsAutomaticWindowTabbing =
  false`), and a second workspace is a second window (File ▸ New
  Workspace). Do not bring back a bar of any kind between a tab and its
  session, do not split by yourself when a session opens, and do not
  open a workspace the user did not ask for.
- Where a session goes is decided in one place,
  `WorkspaceWindowController.placeForNewSession()`: a new tab at the end
  of the strip of the pane that has the focus. `open`, `openFiles` and
  `openLocalTerminal` all go through it when no pane is named; a drop
  names its pane.
- A tab is a `SessionTab` (a session and the user's name for it) and
  lives in a `PaneView`, which has the strip, the tabs in order, and the
  one showing; `PaneView.content` is the session showing.
  `PaneContainerViewController` owns the tree of panes and is where a
  dropped tab gets to its place: `drop(_:on:_:)` is all that dragging a
  tab ends in, and what the menu's ways of moving a tab call too (Move
  Tab to New Pane, Move to Workspace, Move Window Back to Tabs).
  `canDrop` is the rule: a strip always takes a tab; the middle of a pane
  takes a tab of another pane; an edge takes any tab but the pane's only
  one, beside which nothing would be left. A tab's wiring to its pane
  (`add`) is undone when it leaves (`release`): a session that moved must
  not call back into the pane it left.
- The sessions of all tabs of a pane are in the pane at once, one over
  the other, and all but one are hidden. They are hidden and not taken
  out so that a session keeps its window, its screen's scale and its size
  while its tab is not showing; a remote desktop behind another tab is
  resized with its pane like the one showing. What follows from sessions
  sharing a place, each found the hard way or headed off:
  - Showing a tab gives the keyboard to its session when the tab was
    asked for, and also when the keyboard was in the session that stops
    showing (`PaneView.select`): AppKit leaves the keyboard in a view
    that is hidden, and keys would go on to a session nobody sees.
  - A session that goes away by itself must not move the keyboard when
    the user is typing elsewhere in the window (the sidebar's filter, the
    toolbar's search): `hadKeyboard` in `PaneView.release` and
    `keyboardIsOurs` in the layout. It may when the keyboard was in what
    went away, or is nowhere because that is gone already.
  - `PaneContainerViewController.rebuild` takes every pane out of the
    window and puts it back, and a view that leaves its window loses the
    keyboard: `rebuild` gives it back. Without that, a pane that went
    away anywhere in the layout (its last tab dragged off, a session
    that ended) left the session being typed into without the keyboard.
    This was so before 0.6.2 too, for a session ending in another pane.
  - The layout looks at every mouse click in its window to keep track of
    the pane in focus, and takes a right-click in a session that is over
    for its tab's menu (`clicked`). Only in the session, not on the
    strip (`sessionContains`): a right-click on a tab is that tab's.
  - `RdpSessionView.mouseIsOverPane` is false for a desktop that is
    hidden, or its pointer shape would show over another tab's session.
- How panes get their sizes, which cost the first build of 0.6.3 (found
  by its checks, before anything was published: three panes that were to
  be thirds came out 215, 490 and 352 points wide, four came out 526, 2,
  264 and 264). Three things, each needed:
  - A session's view is given its pane's size by its **frame**, not by
    constraints (`SessionStackView`). A constraint ties both ways: a view
    that has a width of its own in mind (the file browser's SwiftUI view
    asks for 208 points) pulls its pane towards that width through it,
    and a split view gives way whenever it works its panes out again. A
    pane's `fittingSize` has to stay next to nothing whatever is in it.
  - The words of an empty pane have no say either: a wrapping label made
    while its pane had no size came to want twenty thousand points. It
    is told how wide it may want to be, presses for nothing, and is in
    the pane only while the pane is empty.
  - `PaneContainerViewController.build` gives every pane and every
    nested split its size **before** it goes into its split view. A
    split view starts out from the sizes its views come with, and that
    is the one dependable way to say how its room is shared. Putting the
    dividers in place afterwards (`setPosition`, which is what
    `PaneSplitView.apply` did alone up to 0.6.2) is not: with a new pane
    that comes in without a size the split view scales the others, and
    setting one divider moves another. `apply` is still there for a
    layout that had no size to go by yet, and does nothing when the
    sizes are right.
  To look into something like this again: log each pane's `fittingSize`
  and walk its views for the one with a width in mind; `snapshot.txt`
  has every pane's size, and `--demo-window-size <width> <height>`
  resizes the window after 7 s to see how the room is shared then. Build
  rows by dropping on the **last** pane's edge as well as the first's:
  the first checks only ever added a pane in the middle, where nothing
  went wrong.
- A pane whose last tab is closed or dragged away is told through
  `PaneView.onEmptied` and is taken out on the next turn of the run loop
  (not from inside the drop that emptied it, and only if it is still
  empty by then), unless it is the only pane, which stays, empty, as the
  place the next session goes. An empty pane the user split off stays
  until it is used or closed: it never had a tab to lose. Everything that
  takes a pane out goes through `PaneContainerViewController.remove`
  (which keeps the focus rule below). Panes that share the room evenly go
  on doing so when one is added (`PaneTree.inserting`); where a divider
  was dragged, the new pane takes half of the one it was put beside.
- The strip (`SessionTabBar`) is the app's own, and the only handle a
  session has. It shows what its pane hands it and keeps the views of
  tabs that stay: a tab is shown by the press of the mouse that may go on
  to drag it, so the view under the mouse must not be replaced in
  between. A tab's title is the user's name for it (`customName`, set by
  Rename Tab, cleared by an empty name), else its session's `tabTitle`;
  `PaneContent.tabTitle` defaults to `title`, and the SSH session keeps
  to the connection's name because remote shells change the title with
  every prompt. The window's title is that of the tab showing in the
  pane in focus. The dot is `SessionTab.status`: green while the session
  runs, orange when it is over and can be reconnected, grey in between. A
  session has to say when either changes: `onStateChange` fires from
  `isLive` and from `ended` (`starting` in the file browser) too. A
  remote desktop sets "not live" first and "over" a moment later, and
  its dot stayed grey. The strip of the pane in focus underlines the tab
  showing there (`isActive`): that pane is where the next session opens
  and what ⌃Tab and ⌘W are about, and a line a point wide round the pane
  did not say so. A pane with no tab shows no strip, and says what can be
  dropped on it.
- Dragging a tab. The strip is the source; the destinations are every
  strip (a place among its tabs) and every pane (`PaneView`: an edge
  within a quarter of its size, else the middle; the part a drop would
  take is shown while the mouse is over it, and nothing is shown where a
  drop would be refused). Sidebar connections are dropped on the same
  places. AppKit hands a drag to the deepest view under the mouse that is
  registered for what is dragged, and no session's view is registered
  for tabs or connections, so the pane gets it; a session view that
  registers for drags of its own must not claim these types. A tab let
  go where nothing took it becomes a window of its own only outside
  every workspace window (`tabLetGo`). Inside one, a refused drop means
  nothing: in 0.6.2 it made a window, which is what dragging a tab onto
  a session did there.
- The tab actions are named apart from NSWindow's own for the system's
  window tabs (`showNextTab:`, not `selectNextTab:`; `detachTab:`, not
  `moveTabToNewWindow:`): every window has those, ahead of its controller
  in the responder chain. And Show Previous Tab's key is the back tab
  character (`\u{19}`) with ⌃⇧, not the tab character with ⇧: AppKit
  finds an item that names tab and ⇧ for a plain ⌃Tab as well, and with
  that item first in the menu ⌃Tab went backwards (seen with the trace of
  who called `showPreviousTab`, 2026-12-09). They act on the pane in
  focus; ⌘] and ⌘[ go from pane to pane.
- One sidebar per workspace, the same whichever tab is showing, and one
  filter with two fields: the sidebar's own and the search field at the
  right end of the toolbar (`NSSearchToolbarItem`; the owner asked for it
  on 2026-12-09 with a picture of Royal TSX's). The sidebar holds the
  filter; the toolbar's field calls `setFilter`, and `onFilterChange`
  carries what is typed in the sidebar's field (or taken over by `adopt`)
  the other way. Typing in the toolbar's field opens a sidebar that is
  collapsed. Return or the down arrow in either field is
  `takeKeyboardInList()`: with a filter set, the first connection found
  is selected and the list has the keyboard, so a second Return opens it;
  a first Return never connects by itself. A new workspace takes over the
  look of the sidebar it was asked for from (`matchSidebar(of:)`,
  `SidebarOutlineController.ViewState`: width, filter, open folders,
  selection, scroll position). While a filter is set every folder is open
  and `adopt` copies none; the outline must be tiled before it is
  scrolled or the scroll is cut short. Sidebars rebuild once per burst of
  model changes (10 ms debounce): `@Published` fires before the value
  changes, so the wait is also what lets the rebuild see the new lists.
  `folderMoved` still rebuilds at once.
- Local terminals are SwiftTerm's `LocalProcessTerminalView` (pseudo-
  terminal, output parsed on its I/O thread). Four things about it:
  it is its own terminal delegate and answers OSC 52 clipboard queries
  with the clipboard, so `LocalTerminalPolicy` sits in front as
  `terminalDelegate`, refuses that and forwards the rest (the property is
  weak; the pane holds the policy; do not remove it). Its `terminate()`
  sends SIGTERM, which an interactive shell ignores, so the pane sends
  SIGHUP first. The shell starts at the first layout (or after 0.5 s), so
  it knows its size before the first prompt. And the folder and the
  foreground program in the title come from the system, not from the
  shell: `tcgetpgrp` on the pseudo-terminal's descriptor, then
  `proc_pidinfo`, asked again after output (at most every 0.3 s). OSC 7 is
  ignored on purpose: a host reached with `ssh` sends its own paths.
  A title a program sets (OSC 0/2) replaces the composed one; if the shell
  was not in the foreground when it was set, it is dropped once the shell
  is back, so a tab does not keep the name of a host that was left.
  The shell is a login shell (`argv[0]` with a dash) from the account
  record; the environment is the app's without `TOOLBOX_*`.
- Updates are Sparkle 2 (`Updates.swift`, `bridge/update-config.sh`).
  What has to stay true:
  - The app takes an update only if the feed and the archive are both
    signed with the update key (`SURequireSignedFeed`,
    `SUVerifyUpdateBeforeExtraction`, `SUPublicEDKey` in the Info.plist
    that `bundle-app.sh` writes), with two exceptions that are Sparkle's
    own, there for a developer who lost the key. A copy that has seen no
    good feed for 20 days reads a badly signed one after all, with
    restrictions (no notes, no links, nothing downloaded before the user
    agrees). And an archive that fails the key is taken if the file
    itself is signed with the app's Developer ID team, which a disk image
    can be and a zip cannot. So the Developer ID's private key is a second
    key to updates, and a lost update key stops them for 20 days, not for
    good. The whole rule and the way back from a lost key (not tried) are
    in the 0.5.0 addendum of `docs/SECURITY-REVIEW.md`. Do not restate it
    from memory: the first write-up had it wrong.
  - The private half of the update key is in the login keychain of the
    release Mac, account `toolbox-update-key`; it is never in the
    repository or in a file a script writes. There is one key, and a
    second is made for nothing short of a lost one. `make release`
    compares the keychain's public half with the one in `update-config.sh`
    and stops on a difference.
  - The feed is `appcast.xml`, a file on every GitHub Release; copies read
    `releases/latest/download/appcast.xml`. A release published without it
    stops updates for everyone until the next one, silently, so `make
    publish` refuses to go on without a feed written for exactly that
    archive. The address is built into every copy: no renaming of the
    repository or the account without a build that knows the new address
    first.
  - In the bundle the framework is signed from the inside out (Autoupdate,
    Updater.app, then the framework), never with `--deep`, and its two XPC
    services are removed (they are for sandboxed apps; the app has none
    and no entitlements). SwiftPM leaves a search path into `App/.build`
    in the executable once a binary framework is linked;
    `bundle-app.sh` deletes it, or the release's check for paths from the
    build Mac fails.
  - A run against a test store does not start the updater (it would offer
    the real release to a test copy).
  - Things that cost time: Sparkle does not fetch `file://` feeds (hence
    the web server in the rehearsal), and plain HTTP needs the transport
    exception that only the rehearsal's copies get. Its "did extract"
    callback arrives before the signature is checked, so nothing may be
    logged or concluded there; "will install on quit" is the first point
    at which the update is verified. `generate_appcast` reads the key from
    the keychain and macOS asks about it once per Mac and per Sparkle
    version (Always Allow), which blocks an unattended `make release`
    until someone answers. `SwiftUI` has a `KeyPress` type too: do not
    name anything in the app that. What Sparkle does with a signature
    that fails is in its source and not all on its documentation page
    (`App/.build/checkouts/Sparkle`: `Sparkle/SUAppcastDriver.m`,
    `Autoupdate/AppInstaller.m`, `Sparkle/SUUpdateValidator.m`). A copy
    keeps the date of the first feed it refused in its preferences
    (`SUInitialFailedFeedSigningValidationDate`), which is why the
    rehearsal clears its copies' preferences before it starts; and
    `defaults delete` empties a domain but leaves an empty file in
    `~/Library/Preferences`.
- iTerm2 as the terminal engine was asked for (2026-11-24, "if that is
  open source and possible") and is not possible here. It is GPL (its
  README says version 3, its LICENSE file is version 2), which the
  proprietary license cannot take in, and it has no library form: Royal
  TSX's plugin is a modified copy of iTerm2's source built as a framework
  (`royalapplications/royaltsx-v6-oss`). The owner was told; do not start
  on it unless they come back to it knowing that.
- Anything that removes a pane must fix `focusedID` first:
  `rebuild()` synchronously calls `onLayoutChange` → toolbar validation →
  `focusedPane`. `closePane` does this; `focusedPane` repairs stale focus.
- `make core` after any Rust signature change; the Swift bindings are
  generated, not hand-edited.
- All IronRDP crates must be pinned to the same git revision or `picky`
  versions conflict. The RDP test server is not `Send`: it runs on its own
  thread with a current-thread runtime.
- RoyalVNCKit is a dylib dependency (by revision); `bundle-app.sh` copies
  it into `Contents/Frameworks` and adds the rpath.
- The echo test server must skip SFTP channels or it echoes SFTP INIT bytes.
  Its channel tables belong to one connection each (`new_client`): channel
  ids start over in every connection, and shared tables let sessions that
  opened together take each other's channel.
- Session end: `SshListener.on_closed(clean)` /
  `RdpListener.on_closed(reason, clean)`; a session's tab closes by itself
  0.7 s after a clean end only. Clean means the end was meant: closed here, a shell
  that ended (the host closed the channel, or reported the shell's exit
  status or the end of its output before hanging up, as some network gear
  does), a remote desktop whose user signed out (`ended_by_host` in
  `rdp.rs`: the code for it, or an older host's "the user asked").
  Everything else keeps the pane with the reason: a failure (`on_error`
  came first), an SSH connection that went away under a running shell
  ("The connection to the host was lost."), and a remote desktop its host
  ended for a reason of its own (no `on_error`; `reason` is the sentence
  to show, "The host ended the session." plus IronRDP's words for the
  host's code). Up to 0.6.0 the last two counted as clean and the tab
  closed without a trace: the owner's "reconnect to a session that is
  disconnected" (2026-12-04) had nothing to click on. IronRDP hands a
  host's code on only as its description, so the sign-out is recognised
  by comparing descriptions; a wording change there cannot break it
  unnoticed (`a_sign_out_is_the_one_end_by_the_host_that_was_meant`).
  A host's reason reaches the app only if the client gets to read it. A
  write of the client's that arrives after the host has closed is met
  with a reset, and the session then ends as "connection lost" (a write
  that failed, or a stream that was closed), with the reason unread; a
  probe with plain sockets showed that macOS keeps it readable after the
  reset, so it is the stream above the socket or the session loop that
  gives up, and which of the two was not found out. IronRDP's server
  closes at once after naming its reason (its own code waits for the
  client in the one case of a redirect, for this reason), and a client is
  still answering it about the dynamic channels for a moment after
  "connected". A test that has the server end a session starts from
  `live_session` in `tests/rdp_session.rs`, which waits a second for
  that; without it about one run in three failed on the laptop.
- Reconnecting (`WorkspaceWindowController.reconnect`) keeps the tab and
  the session's view and starts the session again in it: `prepareToReconnect(as:)`
  on the view drops the old session (its bridge detached first, so
  nothing of it arrives late), then the same `connect(_:)` that opened
  it finds the credentials again and calls `start`. `open` and
  `reconnect` share those `connect` functions; do not give reconnect a
  credential path of its own, and do not keep credentials in a view for
  it (a view lets go of them when its session ends). The connection is
  the saved one of that moment (`saved(_:)`), so an edit applies.
  `PaneContent.canReconnect` is false while a session is on its way up:
  that is what keeps two credential lookups for one session from running
  at once. It is true for a running session too (a locked host, a file
  session that died without a word: the file browser has no "closed"
  callback and learns of it at the next folder).
  The right-click: `PaneContainerViewController`'s event monitor shows
  the tab's menu for a right-click anywhere in a session that is showing
  and over (`awaitsReconnect`), before the view under the mouse sees it. It
  has to be there and not in the views: SwiftTerm sends a right-click to
  the program when one asked for mouse reports, and a session cut off in
  such a program left that on. For the same reason the terminal is sent
  `TerminalSessionView.tidy` before a reconnect (leaves the other screen
  with `?1047l`, not `?1049l`, which would also put the cursor back where
  some program saved it; resets a scroll region between a saved and a
  restored cursor, because that reset moves the cursor home; no soft
  reset, which in SwiftTerm resets the colours to its own and not the
  theme's). The menu is popped up on the next turn of the run loop, not
  inside the monitor. A remote desktop that is over keeps its last
  picture at a quarter strength (`surfaceLayer.opacity`), and the status
  text of RDP and VNC panes has a fixed light colour: the pane is black
  whatever the Mac's appearance, and the label colour was dark grey on it
  in light mode.
- A window of its own (`standsAlone`). A tab dragged out of every
  workspace window, or sent out with Move Tab to New Window, becomes a
  workspace window that shows that session only: the title bar, the tab,
  the session; no sidebar, no toolbar. `detach` takes the tab out with
  its session running and `AppDelegate.newWorkspaceWindow(adopting:
  standsAlone:)` builds the window around it, sized so the session keeps
  the size its pane had. The tab stays in such a window: it is the only
  handle the session has, and what is dragged back. The window is whole
  again when a second session joins it (the owner, 2026-12-04: "if
  multiple tabs are combined, those should have the full app UI"), when
  the sidebar is asked for (View ▸ Toggle Sidebar, which
  `WorkspaceSplitViewController` hands to the workspace), and when its
  session is gone and it is the last window. It takes no new sessions by
  the app's doing (`placeForNewSession`), unless the user made an empty
  pane in it: they go to the whole workspace window in front, or a new
  one. Move Window Back to Tabs (`rejoinTabs`: Window menu and the tab's
  menu) moves its tab to the pane in focus of that window and closes it.
  One thing from 0.6.1 that still holds: `toolbar.isVisible = false` is
  shared by every toolbar with the same identifier, and hiding one hid
  the toolbar of every workspace opened afterwards, so the toolbar is
  taken off the window (`window.toolbar = nil`) and put back.
- Releases (`make release`) need a "Developer ID Application" identity and
  a notarytool keychain profile `toolbox-notary`; README "Sharing builds
  with the team" has the setup. The Team ID is the code in parentheses in
  `security find-identity -v -p codesigning`; keep it, names and account
  emails out of the repo. On the desktop Mac both exist since 2026-11-18. The
  laptop has a Developer ID certificate of its own since 2026-11-19 (a
  second one for the same team) and, since 2026-11-24, the profile and
  `gh` (`brew install gh`, `gh auth login`); 0.4.0 was released from it.
  Lessons from the first real run: Xcode refused to
  create the certificate for the account holder, so it was made on
  developer.apple.com from a Keychain Access CSR; Apple's intermediates
  (DeveloperIDG2CA, AppleWWDRCAG3 from apple.com/certificateauthority) had
  to be imported before `security find-identity -v` listed the identity;
  notarization rejects signatures without a secure timestamp
  (`--timestamp`, only added when `TOOLBOX_HARDENED=1`); and never pipe
  into `grep -q` under `set -o pipefail` in these scripts, capture first.
  `make app` signs with the Developer ID too (no timestamp, no hardened
  runtime), which gives every build the same Keychain identity, so
  `make signing` is unnecessary on a Mac that has the Developer ID. Hardened runtime library validation needs
  the app and `libRoyalVNCKit.dylib` to share a Team ID, which Developer ID
  signing gives; ad-hoc rehearsals (`ALLOW_ADHOC=1 NOTARIZE=0`) add
  `App/Signing/rehearsal.entitlements` (disable-library-validation) to get
  past that, and real releases must never use it. No other entitlements are
  needed (not sandboxed).
- RDP desktop sizes go through `rdp_desktop_size` in the core (edges
  200...8192, height even, width a multiple of 4). `RdpSession` applies it
  on connect and resize, and `RdpSessionView.pixelSize()` calls the same
  function so the size it wants equals the size it gets. A width that is
  not a multiple of 4 makes the IronRDP test server (and some real
  servers) fail to encode the bitmap and drop the connection; that was the
  "connection lost" on Retina panes. Large frames arrive as several tiles,
  not one full-screen region. To see server-side errors in a test, add
  `tracing-subscriber` as a temporary dev-dependency and init it at DEBUG.
- RDP graphics. With `fast_graphics` the session offers the graphics
  pipeline (IronRDP's `GraphicsPipelineClient` on DRDYNVC, drained into the
  framebuffer by `ActiveStage::process`) and RemoteFX; without it the
  server is left with plain bitmap updates, which is what every version
  before 0.3.0 did and the fallback for a host that misbehaves. A pipeline
  resize arrives as a graphics reset that changes the image's size inside
  `process`, with no reactivation: the loop notices by comparing sizes
  after every PDU (`Presenter::present`). Advertise only codecs the build
  decodes: `client_codecs_capabilities(&[])` grows with cargo features that
  other crates switch on (the test server enables QOI), and a server sends
  what it is told the client takes; `remotefx_only()` cuts the list back.
  RemoteFX is lossy, so tests compare colours with a tolerance.
- The RDP pointer. A host does not draw its pointer into the picture: it
  says what the pointer looks like, and names a shape it has sent before
  by its place in a cache the client keeps (so on a real host nearly every
  change is "cached pointer N"). `enable_server_pointer: true` with
  `pointer_software_rendering: false` makes IronRDP decode that and hand
  it out as session outputs; with the first off (as it was up to 0.5.0)
  every pointer message is dropped and the Mac's arrow is all there is,
  which the owner reported as "the cursor does not change to a double
  arrow and I have to guess where the border is". A cached shape arrives
  as "hidden" followed by the shape, so `pointer_change` takes only the
  last pointer output of a batch and `RdpBridge` passes on only the latest
  change. `pointer_shape` refuses what a server may not send (more than
  384 pixels a side, pixels that do not match the size). In the app the
  cursor is set three ways and all three are needed: a cursor rect (the
  mouse comes into the pane), `cursorUpdate` from the tracking area, and
  `set()` at the moment of a change when the mouse is already over the
  pane (the usual case: the mouse crosses a window's edge inside the
  desktop). A shape is in desktop pixels, so the cursor's size in points
  is its size divided by `desktopScale`. The cache is the session's:
  after a reactivation or a reconnect it is empty, a real host sends its
  shapes again, and a test server has to (`Observed::activations`; the
  example server once kept "already sent" across sessions, and the second
  session's cached pointer was not found and stayed hidden). In `NSLog`,
  a line that holds a percent sign goes in as an argument (`"%@"`).
- RDP frames. The session thread copies changed regions into an IOSurface
  it creates (`FrameSurface`) and passes only the surface's ID to Swift,
  which finds it with `IOSurfaceLookup` (works inside the process; the
  surfaces are not global). A new desktop size means a new surface;
  `RdpSessionView` keeps the old one on screen until the first frame of
  the new one. `RdpBridge` counts surfaces so a refresh queued for the old
  one cannot run ahead of the news of the next, which would leave the new
  desktop unshown on an idle host. A layer only looks at a surface again
  when `contents` is set anew. Set the layer's frame inside a
  `CATransaction` with actions disabled, or it animates behind the window
  edge on every resize step. `copy_region` remains for tests only. A
  released surface's ID goes to the very next surface created, so a test
  cannot ask "is the old one gone" by looking its ID up (another test's
  surface answers); `surface_mark` in `tests/rdp_session.rs` puts a value
  on the surface first and looks for that.
- H.264 is decoded by `VideoToolboxDecoder` (hand-written FFI to
  VideoToolbox, CoreMedia, CoreVideo), synchronously, with no output
  format requested so the planes hold the stream's own samples; IronRDP
  applies the colour transform. No OpenH264 is linked, on purpose (built
  from source it has no patent cover, and it is C++ parsing server data).
  The frameworks are linked from `Package.swift` and `project.yml`.
- RDP clipboard. The CLIPRDR backend only forwards events; `ClipboardSync`
  in `rdp.rs` decides. Swift announces the pasteboard (`clipboard_offer`)
  only while the pane has the keyboard and remembers the pasteboard's
  change count; text is handed over only while that count is unchanged.
  Remote text is fetched only while the pane has the keyboard. Files:
  `initiate_file_copy` drops descriptors it dislikes, which would shift
  every index after them, so `build_file_offer` only produces names it
  accepts (see `windows_file_name`, the 259-unit limit). The remote names a
  file by its position in the list it was sent, never by path. Types that
  carry clipboard text are not `Debug`; keep it that way. A failed
  clipboard operation is logged and never ends the session.
  `ClipboardSync`'s methods take the channel (`CliprdrClient`), not the
  whole session, and return the messages to send; the session loop
  encodes them (`on_clipboard_channel`). That is what lets the unit tests
  in `rdp.rs` play the remote's side message by message (`Channel`):
  IronRDP's server always takes a list, so a refusal cannot be had from
  the test server.
- A remote may refuse the Mac's announcement (Format List Response
  "fail"; IronRDP documents the hook, `on_format_list_response`, as there
  to retry on it). Three things follow, all in `ClipboardSync`. A refused
  offer is announced again after 1, 2, 4, 8 and 16 s, then given up with a
  notice in the pane; nothing else would repeat it, because the app only
  offers when the Mac's change count moves. A refused first list keeps
  IronRDP's channel in its initial state, where nothing can be copied
  either way and offers are parked, so that one is repeated for as long
  as the session lasts (every 30 s in the end); `initiate_copy` in that
  state sends the capabilities again too, which is right. And a remote
  that says "ready" a second time gets what stands (`Announced`), not the
  empty list of a fresh channel, which took the Mac's offer back. A copy
  on the remote ends any repeating. None of this has been seen from a
  real host; it came out of looking for why Mac to remote text fails for
  the owner (below, Current state).
- The clipboard's log (`ClipboardLog.swift`, `on_clipboard_trace`): what
  was announced, asked for, handed over and refused, a line each, from
  the core and from the pane, in one file. Rules for a line, which the
  security review states as promises: fixed words and counts only; never
  text, a length, a file's name or size, a host's name, a format's name
  (the remote chooses those). A session is `sN`, counted from 1 at every
  launch; the pane's `snapshot.txt` line has `log=sN`. The core's wording
  is pinned by `the_log_says_what_happened_and_nothing_of_what_was_copied`:
  change both together. This log is the first thing to read when the
  owner reports a paste that did not arrive: it says whether the channel
  opened, whether the pane had the keyboard, whether the remote took the
  list, whether it ever asked, and what it was told.
- The ⌘ key in a remote desktop (`rdp_keys.rs`, `RdpSession.command_key`
  and friends). The Windows key is not sent when ⌘ goes down, because
  what ⌘ means is only known afterwards: with another key or a click it
  is the Windows key held (sent just before that key), alone it is a tap
  (sent when ⌘ comes up), for ⌘C/X/V/A/Z it is Control with that key
  (`control_shortcut`, the whole stroke at once; switch `rdpMacShortcuts`)
  and for a shortcut the Mac keeps it is nothing (`command_key_used`).
  Sending it at once, as up to 0.5.1, made ⌘V Windows+V (no paste on a
  server) and opened the Start menu after every ⌘W or ⌘T, since Windows
  takes "Windows key down, up, nothing between" for a tap. Which letter a
  shortcut is goes by the character (`charactersIgnoringModifiers`), what
  is sent is the scancode of the key pressed: the remote's layout places
  the letter, as for every key. AppKit sends no key-up for a key pressed
  with ⌘, so `performKeyEquivalent` sends it. With both ⌘ keys down the
  event's flags say "command" until the second comes up; which key an
  event is about comes from the driver's bits (0x08 left, 0x10 right),
  and "no command at all" lets go of both. When the pane loses the
  keyboard it calls `release_keys`: IronRDP's `release_all` plus a reset
  of the ⌘ state, or a key whose release went elsewhere stays down on
  the remote and a ⌘ believed held turns the next key into a Windows
  shortcut.
- Showing a stored secret goes through `VaultManager.secretToShow` and
  nothing else: it authenticates every time, also with the vault open
  (once, not twice, when it has to open the vault first), unless the
  vault's own requirement is switched off. `SecretField` keeps a fetched
  secret in its text only while it is on show; hiding it empties the
  field again, which is also what keeps "blank keeps what is stored"
  true. The dots of a stored secret are a placeholder of eight, not the
  secret. Private keys are not shown. A new editor field for a secret
  uses `SecretField`; do not hand a stored secret to a view any other
  way.
- Each RDP session runs on its own thread with a current-thread runtime
  (`toolbox-rdp`), so decoding does not stall SSH sessions on the shared
  two-thread runtime.
- Release builds rewrite source paths (`--remap-path-prefix` in
  `build-core.sh`, `-file-prefix-map` in `bundle-app.sh`) and
  `release.sh` fails if the app still contains a path under the home
  folder. Debug builds are left alone so `make test` and `make core` do
  not rebuild each other's artifacts.
- Keychain access is keyed on the code signature; ad-hoc signatures change
  per build (see `make signing`). `VaultManager` re-owns the vault-key item
  when the signing certificate changes.
- SwiftUI `Picker` popups are lazy: the `NSPopUpButton` has no item titles
  until opened; `performClick` on it opens the menu for a screenshot.
- `AuthKind` variants: `Password`, `KeyFile`, `Agent`, `Credential`,
  `StoredPassword` (secret in the vault under the connection id),
  `FolderCredential` (nearest folder's assignment; store keeps a path →
  credential map). Credential-based methods take the credential's username.
- `ConnectionKind`: `Ssh`, `Rdp`, `Vnc`, and File Transfer kinds `Sftp`,
  `Ftp`, `Ftps` (explicit `AUTH TLS`). File Transfer connections open the
  file browser (`SftpPaneView`/`SftpModel`), which talks to either
  `SftpSession` or `FtpSession` through the Swift `FileTransferSession`
  protocol; the two core objects must keep identical method signatures.
  `usesSsh` (ssh, sftp) decides key/agent auth; FTP uses username +
  password unsplit (`CredentialResolver.ftpAuth`).
- AD provider accounts typed into the provider are vault credentials with
  id `<providerId>#bind|admin|user`, folder = the provider's folder, tag
  `provider-account`. `AppModel.saveProvider(draft)` writes them before
  the provider, into the folder the provider is in at that moment (its
  save then moves them with the rest), and deletes ones no longer used;
  deleting the provider deletes them.
- One folder, one provider. The sidebar turns a folder path into a
  provider node with `providers.first { $0.folder == path }`, so a second
  provider in the same folder has no node (cannot be edited or deleted),
  keeps syncing, and everything it generates is listed beside the first
  one's: every AD computer twice. The store refuses that on every route
  (`checked_provider` for saves, `check_provider_folders` for
  `rename_folder` and `move_provider`), and the app calls
  `validate_provider` before writing typed-in accounts so a refusal leaves
  nothing in the vault. `separate_provider_folders` repairs older
  documents in `open` (the folder stays with the provider named after it,
  else with the first; any other gets `<location>/<its name>`, and is
  renamed `<name> 2` when that is taken or a neighbour has the name): in
  memory, the same way every time, saved by the next write. Do not write
  in `open`; a failed open makes the app move the store aside as broken.
- A provider's folder is its location plus its name (since 0.3.1).
  `checked_provider` sets the last component from the name on every save,
  so the `folder` a caller passes only says where the provider sits; a new
  name or location is `move_folder_contents`. `rename_folder` on a
  provider's own folder renames the provider (no menu does that today: a
  provider's node has Edit…, not Rename…). A name cannot hold `/`. The
  editor has Name and Location and nothing else (`ProviderDraft.parent`).
  Up to 0.3.0 the folder kept the name the provider was created with, so
  an older store can hold a folder named differently from its provider:
  nothing changes that at open, the next save or move of that provider
  does (`a_folder_from_an_older_version_takes_the_name_at_the_next_save`).
  A rename into a folder that exists merges the two. `sync_provider` looks
  the provider up again when the answer arrives: renamed or moved, the
  results go to its folder of then; deleted, they are dropped.
  `delete_provider` removes the folder when nothing else is in it, and a
  credential assigned to it.
- Sidebar expansion is AppKit's `autosaveExpandedItems`: an array of our
  node ids under `NSOutlineView Items <autosaveName>` in the preferences.
  Two things about it are in no documentation. AppKit looks the saved ids
  up the moment autosave is switched on, so that has to happen after the
  first `rebuild()` (end of `viewDidLoad`); switched on in `loadView` it
  finds nothing, and the first expand then overwrites the list, which is
  why 0.3.0 and earlier never reopened a folder. And it writes the list
  only when something is expanded or collapsed, whole. A folder node's id
  holds its path, so everything that renames or moves a folder or a
  provider must send `AppModel.folderMoved`:
  `SidebarOutlineController.folderMoved` hands the cached nodes on to the
  new path (they keep their expansion and selection) and rewrites the
  saved list.
- Every DC in the AD domain used for testing presents a 1024-bit RSA LDAPS
  certificate (checked 2026-11-16); macOS refuses those, so verified LDAPS
  cannot work there until they are reissued. The working provider
  uses "Accept untrusted certificates".

## Not verified against real infrastructure

A real Windows RDP host for anything new in 0.3.0: the graphics pipeline
(which codecs Windows picks, whether a resize comes as a graphics reset or
a reactivation, colours of real H.264), clipboard text, and pasting files
into Explorer. All of it is tested against IronRDP's server only. The
same goes for the remote pointer (2026-12-02): which shapes Windows sends
and at which sizes, and how its inverting text pointer looks as the
black-and-white pattern IronRDP makes of inverted pixels. And for
everything of 2026-12-03: whether a Windows host ever refuses an
announcement and takes the repeat, what its log looks like for a paste,
and the ⌘ shortcuts on a real keyboard (the Start menu staying shut after
⌘W, ⌘V pasting). And for 2026-12-04: which reason a Windows host
gives for which end of a session (a lock, where the host disconnects on
lock; its idle limit; another logon taking the session; Disconnect from
the Start menu; a sign-out), and so which ends leave the pane to be
reconnected and which close it; that a reconnect to a locked host lands
on the desktop; what network gear sends on `exit`. Also a
real VNC server and Touch ID on a certificate-signed build (which now
includes the question before a password is shown).

## Ideas not started

RDP: files from the remote desktop to the Mac, pictures on the clipboard,
audio, a host's reason for ending a session kept when the client is
writing at that moment (today it is lost and the pane says "connection
lost"; see the invariant on session ends), following a host that moves the pointer itself (the message is
ignored), more ⌘ shortcuts as Control ones (⌘F, ⌘S, ⌘N are Windows
shortcuts today, as before), ⌘-Space and other shortcuts macOS takes
before the app sees them (⌘ then comes up alone and the Start menu
opens, as it always did), per-connection
certificate verification. Local terminals: entries in the tree with a name,
a folder to start in and a command (needs a security review first, see the
2026-11-24 addendum), entitlements so programs in a release build's
terminal can script other apps. Tabs: moving a whole pane with all its
tabs in one drag, ⌘1 to ⌘9 for a tab, an Even Out Panes command, the
session's longer title somewhere now that the bar that showed it is gone
(an SSH tab keeps to the connection's name; the shell's own title, with
user and folder, is in the window's title only for a local terminal),
reconnecting by itself after a drop, a VNC
session that ends without an error still closes its pane (not looked at:
no VNC server to try it on). Elsewhere: session restore
(workspaces + layouts), broadcast input, jump hosts, port forwards, a
Tasks concept like Royal's, terminal theme picker. The sidebar keeps every
folder open after a filter was used and loses which ones were open before
(as it always did). Offered to the owner and not asked for:
LDAP hardening (plain-LDAP fallback off by default, a key-size hint in the
error, pinning an internal root CA); letting sidebar titles use the room
kept for the key badge and the spinner when neither shows (names are cut
38 points early in a narrow sidebar).

## Current state (update in every commit)

As of 2026-12-09, afternoon, on `main`. **Toolbox 0.6.3 (build 37) is
published** as GitHub Release `v0.6.3` (from the laptop); the tag is on
`32f31d6`, the commit it was built from. It is 0.6.2 plus tabs on every
pane, the tab as all there is above a session, and a tab dragged to
split the window (`1f4f302`), and the fix for pane sizes (`32f31d6`); the
version was set in `d019b0e`, between the two. The owner read the report
on the change, which named what is not verified, and asked for the commit
and the release ("commit and release as 0.6.3"). Whether they tried the
build first they did not say. **Nothing in 0.6.3 has been tried against
a real host, no drag has been started with a real mouse, and it is what
installed copies are now offered.** 0.6.2 itself is as recorded below
this entry.

- Before the version changed, on the laptop: `make core && make app &&
  make test` (102), clippy clean, and the debug build as a second
  instance against the local servers, as listed further down in this
  entry.
- **A first build, 0.6.3 (36), was made from the version commit,
  notarized, passed the 24 checks on its disk image, and was not
  published.** Run against the local servers it showed three panes that
  were to be thirds at 215, 490 and 352 points when the third was added
  at the right end of the row, which is how a row is built. The checks
  before the commit had only ever added a pane in the middle. Cause and
  fix are in the invariant on how panes get their sizes; it took three
  changes, each found by logging what the split view was given
  (`fittingSize` of every pane, and a walk for the view that had a width
  in mind) before the next was tried. Nobody outside got build 36.
- `make release` again, from the fix: signed, notarized (app and disk
  image both accepted), stapled, the zip signed with the update key, the
  feed written and its signature checked against the key in the app.
- Before publishing, on a quarantined copy of the disk image: 24 checks,
  all passed, version 0.6.3 (37), 56 files, 5 links, 55 folders. The app
  copied out of that image, against the fixture and the local servers:
  rows of three and four built by dropping on the last pane's edge, on
  the first's and at the left end, a stack of three, a nested layout,
  and three across in a window resized afterwards, every pane at its
  share to the point; the sequence that failed in build 36; Split and a
  tab into the empty pane; a pane's only tab on its own edge and middle,
  refused and left where it is; a tab let go outside every window and
  sent back; a remote desktop its host ended in a pane of its own and an
  SSH connection lost behind another tab, each "over" with the tab's
  menu in `--demo-reconnect`'s lines and live again afterwards; sign-outs
  taking a tab and then its pane; and a picture of three panes in light
  mode, where the strips and the pane in focus read as they should. The
  rehearsal passed against the notarized build, all five checks.
- After publishing: the four files downloaded back from the release match
  `SHA256SUMS` and the local files byte for byte; the release is the
  latest and neither a draft nor a pre-release; the tag is on the commit
  the release was built from; the feed served at
  `releases/latest/download/appcast.xml` is the file that was built and
  offers 0.6.3 from this release.
- A real update, in the way the 0.5.1 record describes: the app from the
  published `Toolbox-0.6.2.zip` (put aside before `make release` and
  checked against its release's `SHA256SUMS`), under a bundle identifier
  of its own, read the real feed, found 0.6.3 (37), downloaded and
  verified the published zip, and after quitting it was the published
  app: the same 56 files byte for byte, the same 5 links and 55 folders,
  the app's own identifier again, signature valid, ticket stapled,
  "Notarized Developer ID".

Still not verified, beyond the list further down in this entry: an
update taken by an installed copy, by clicks. The copy in
`/Applications` on the laptop is still 0.6.1 (30) and was not running:
the owner's picture of 0.6.2 came from a copy somewhere else (another
Mac, or one run from a download), which was not asked. It is offered
0.6.3 from now on.

Afterwards, on the laptop: `build/Toolbox.app` was removed, by the rule
the owner wrote for this Mac, once the release was on GitHub and with no
Toolbox running. `build/release/` (the 0.6.3 files) and the fixture are
still there. The scratch copies of the app, what the relabelled copy
kept in `~/Library` under its identifier and the fixture's record of
open folders are gone; no Keychain item was made; the test servers are
stopped and the remote desktop server's log is emptied.

Two things from this run for the next one. The checks that matter for a
layout are the ones a user's hands would make: a row is built by
dropping on the edge of the last pane, and a check that always dropped
on the first passed with the fault in. And a release build is run
against the servers before it is published for exactly this: the fault
was there in the debug build too and was seen only because the release
run used other sequences.

**The change itself (2026-12-09, afternoon), which 0.6.3 carries.**

What the owner said with 0.6.2 in their hands, an hour after it was
published, with a picture of a remote desktop on a Windows host under a
tab and the bar: "this is much better, but dragging the sessions to
split is broken. currently there is a session bar and a tab, when all
that is necessary is the tab", "I should be able to drag that tab and
split the window, but that does not work. clicking the split button
creates a new workspace that I cannot drag to. this needs to be far more
intuitive for a user", and what it is for: tiled remote desktops and
terminals on a 32:9 or 21:9 screen, "but being fully functional for a
laptop user or a 16:9 screen". (That picture is also the first sight of
any version on a real Windows host: 0.6.2 connects and shows the
desktop. Nothing else about real hosts follows from it.) One question
was put back with two sketches, where the tabs should be once the window
is split, and they chose tabs on every pane over one strip on top, where
a split would have been one tab with a bar on each tile again.

What was built (the invariants have how it works and what must stay
true):

- **A pane is a strip of tabs and the session of the one showing.**
  0.6.2's order is turned round: there a workspace had tabs and each tab
  a layout of panes, here a workspace has a layout of panes and each
  pane has tabs. A new session is a tab of the pane in focus.
- **The bar above a session is gone**, from every pane, with its title,
  its drag handle and its ×. The tab does all of it.
- **A tab dragged onto an edge of a pane splits there; onto the middle
  or the tabs of another pane it moves there; into the empty pane that
  Split makes it goes in.** The part a drop would take is shown. Sidebar
  connections land the same way, on a strip too.
- **A tab let go inside a workspace window never becomes a window.** Only
  outside every window does it.

The session's calls, for the owner to overturn:

- ⌘T and the strip's "+" are gone with the blank tab they made (a tab is
  a session now); Split Right and Down make the empty pane to open into
  or drag to. ⌘W closes the tab showing in the pane in focus, which is
  the session, as it always did; ⌥⌘W closes a pane with all its tabs.
- A pane goes when its last tab does. Panes that share the room evenly
  stay even when one is added (three across are thirds); 0.6.2 and
  before halved the pane next to the new one.
- The pane in focus underlines its showing tab. ⌃Tab and ⌃⇧Tab go
  through the tabs of that pane, ⌘] and ⌘[ from pane to pane.
- Pane ▸ Move Tab to New Pane on the Right (⌘⇧M) and Below, and the same
  in a tab's menu, for doing without the mouse. Move Pane to New Tab and
  Move Pane to Tab are gone: a pane is moved by its tabs.
- A window of its own keeps its tab (0.6.2 hid the strip there and kept
  the bar): it is the handle that is dragged back.
- A session's longer title (a remote shell's own, with user and folder)
  is shown nowhere now for SSH; the bar had it. Listed under ideas.

Found by the checks and fixed: a pane that went away anywhere in the
layout took the keyboard from the session being typed into, because the
layout takes every pane out of the window and puts it back. That was so
before 0.6.2 as well, for a session that ended in another pane.

`make test`: 102, clippy clean (nothing in `core/` changed). In the app,
as a second instance against the fixture and the local servers, in the
background unless said, read from the log, `snapshot.txt` and pictures:

- four kinds of session as four tabs of one pane, nothing between tab
  and session (picture);
- `--demo-drop`, each drop handed to the view AppKit would hand it to,
  over live sessions: a tab on the right, left and bottom edge (new pane
  there; three across come out 352, 353 and 352 points wide); Split and
  a tab into the empty pane, which is the case the owner reported; a tab
  onto another pane's strip and onto its middle (the emptied pane goes);
  a pane's only tab on its own edge and middle (refused, "it stays where
  it is", no window); sidebar connections on an edge, a middle and a
  strip; the keyboard in the tab showing in the pane in focus after each;
- `--demo-drag-out` (a window of that session only: title bar, tab,
  session; picture), Toggle Sidebar there, Move Tab to New Window, a
  terminal opened from such a window (a tab of the workspace window),
  Move Window Back to Tabs;
- a tab closed among others, a pane's last tab closed (the pane goes),
  Close Pane on a pane with two tabs, a second workspace and a tab moved
  into it, Show Next Tab within the pane in focus, the search field
  through to a connection opened as a tab of the pane in focus;
- a remote desktop its host ended in a pane of its own and an SSH
  connection lost behind another tab: orange dots, the reason in the
  session (picture), and `--demo-reconnect` gets the tab's menu for a
  right-click in each and brings both back, while a running terminal
  keeps its right-click;
- sessions that end as meant: the tab goes, a pane with nothing else
  goes, a window of its own closes, the only session leaves one empty
  pane, and with the keyboard in the sidebar's list at that moment it
  stays there;
- `--demo-menus`: File, View, Pane and Window as described above.

With the test copy in front, three runs of 9 to 17 seconds on the owner's
screen: `--demo-control-tab` (⌃Tab one tab on within the pane, from a
remote desktop and from a terminal; ⌃⇧Tab one back),
`--demo-filter-paste rdp-local` (all five steps as in 0.6.2's record,
the second session a tab of the same pane), and a real screenshot of a
terminal pane with two tabs beside a remote desktop pane, both drawn,
only tabs above them.

**Not verified, and the owner was told:**

- **A drag made with a real mouse.** Everything from "the mouse is over
  this place" on is run by `--demo-drop`; the press and the first
  movement that start a drag (`TabItemView.mouseDragged`,
  `beginDraggingSession`) and the picture that follows the mouse are
  not. The owner did drag tabs in 0.6.2, where this part is the same
  code, and reported what the drop did, not that a drag would not start.
- A real click on a tab, its ×, the double-click to rename, the button
  that lists all tabs, a tab's menu, a divider dragged between panes.
- ⌃Tab, ⌃⇧Tab, ⌥⌘W, ⌘⇧M and ⌥⌘F as real key presses (⌃Tab and ⌃⇧Tab
  as made-up events through `NSApp.sendEvent`).
- Light mode for this layout (0.6.2's strip was looked at in light mode;
  the underline and the pane in focus were not), full screen, VoiceOver.
- Anything against a real host beyond the owner's picture, above all
  several remote desktops side by side, each asked for a new size when
  its pane changes size: what a real host makes of three such requests
  in a row is not known.

Left behind by these checks: nothing in front of the owner beyond the
three runs named above; the remote desktop server's log emptied; no
Keychain item; the fixture's record of open folders taken out of the
preferences again. No Toolbox of the owner's was running during this
work.

For the next run. `DropCheck` is how to check a drop without a mouse:
find the view by registered types from the hit view upward, hand it a
stand-in `NSDraggingInfo`. A class that adopts `NSDraggingInfo` needs
`override` on `namesOfPromisedFilesDropped(atDestination:)`. Aids that
are to come after others are given a later second (`--demo-split` at 2,
drops from 3, close and next tab at 6): two aids at the same second run
in the order the code registers them, which is not the order on the
command line.

As of 2026-12-09, midday, on `main`. **Toolbox 0.6.2 (build 33) is
published** as GitHub Release `v0.6.2` (from the laptop); the tag is on
`6125ec4`. It is 0.6.1 plus sessions as tabs of one workspace and the
search field in the toolbar (`ab77a80`). The owner read the report on
that change, which named what is not verified, and asked for the commit
and the release in one message ("commit the changes, build the app and
publish as release 0.6.2"; the number is theirs, the session had
suggested 0.7.0). Whether they tried the build first they did not say.
**Nothing in 0.6.2 has been tried against a real host, no tab has been
dragged with a real mouse, and it is what installed copies are now
offered.** 0.6.1 itself is as recorded further down.

- Before the version changed, on the laptop: `make core && make app &&
  make test` (102), clippy clean, and the debug build as a second
  instance against the local servers, as listed further down in this
  entry.
- `make release`: signed, notarized (app and disk image both accepted),
  stapled, the zip signed with the update key, the feed written and its
  signature checked against the key in the app. The warnings about
  precompiled modules under `/toolbox/App/.build` were there again (154
  lines of the log name them); the build completes and the app runs.
- Before publishing, on a quarantined copy of the disk image: 24 checks,
  all passed (Gatekeeper on the image and on the app in it, both tickets,
  the signature with nested code, hardened runtime on five executables of
  one team and no entitlement on any, nothing naming the build Mac, no
  XPC services, the feed address and the update key every copy has, a
  signed feed required and checked before unpacking, Sparkle's license
  text), version 0.6.2 (33), 56 files, 5 links, 55 folders. The app
  copied out of that image, against the fixture and the local servers:
  remote desktop, SSH, FTP and SFTP browsers and a local terminal as
  five tabs of one workspace; `--demo-search` through to a connection
  opened in a new tab; a tab taken out ("sessions only") and sent back;
  Show Next Tab; a remote desktop its host ended and an SSH connection
  that was lost, both in tabs that were not showing, each "over" with the
  pane's menu in `--demo-reconnect`'s lines and live again afterwards;
  and one picture in light mode (`-NSRequiresAquaSystemAppearance YES`
  on the command line gives a run that look), where the strip, the tab
  showing and the dots read as they should. The rehearsal passed against
  the notarized build, all five checks.
- After publishing: the four files downloaded back from the release match
  `SHA256SUMS` and the local files byte for byte; the release is the
  latest and neither a draft nor a pre-release; the tag is on the commit
  that set the version; the feed served at
  `releases/latest/download/appcast.xml` is the file that was built and
  offers 0.6.2 from this release.
- A real update, in the way the 0.5.1 record describes: the app from the
  published `Toolbox-0.6.1.zip` (put aside before `make release` and
  checked against its release's `SHA256SUMS`), under a bundle identifier
  of its own, read the real feed, found 0.6.2 (33), downloaded and
  verified the published zip, and after quitting it was the published
  app: the same 56 files byte for byte, the same 5 links and 55 folders,
  the app's own identifier again, signature valid, ticket stapled,
  "Notarized Developer ID".

Still not verified, beyond the list further down in this entry: an
update taken by an installed copy, by clicks. The owner's copy in
`/Applications` on the laptop is 0.6.1 (30) and was not running when the
release was done (it ran earlier that day; the session did not stop it).
It was 0.6.0 on 2026-12-04, so it has been updated once since, and
whether by the updater or by a download is still not known. It is
offered 0.6.2 from now on.

Afterwards, on the laptop: `build/Toolbox.app` was removed, by the rule
the owner wrote for this Mac, once the release was on GitHub and with no
Toolbox running (a plain `rm -rf` with the path written out, as the
0.6.1 record asks, went through). `build/release/` (the 0.6.2 files) and
the fixture are still there. The scratch copies of the app, what the
relabelled copy kept in `~/Library` under its identifier and the
fixture's record of open folders are gone; no Keychain item was made;
the test servers are stopped.

Three things from this run for the next one. A check that expects a
copy taken out of the quarantined image to be quarantined too fails when
the image is attached with `hdiutil` from a script: the app in it then
carries no flag to hand on (0.4.0's record saw the flag on such a copy;
how that image was opened is not written down). Gatekeeper's verdict
comes from `spctl` on the quarantined image and on the app in it, which
is what the 24 checks have. `--demo-search ftps --demo-search-open`
opens the connection that asks about its certificate, and that question
keeps the app from writing its snapshot: search for a connection that
asks nothing. And the check scripts (the disk image as a download, a run
of a given bundle against the fixture, what GitHub serves, the real
update) were written in the session's scratch folder a fourth time and
are not in the repository.

**The change itself (2026-12-09, the morning), which 0.6.2 carries.**

What the owner asked for (2026-12-09, with a picture of Royal TSX): "a
searchfield needs to be on the right side of the application window as
well as the left to filter names for remoting. royalTS and royalTSX
handle this nicely", and "rdp sessions open in new workspaces. for
example my jumpbox will open in workspace 1 and someserver will open in
workspace 2. all sessions for ftp, ssh, terminals and rdp should open in
the same workspace and the user will choose to open a new one if
desired". The second undoes part of what they asked for on 2026-11-24
(every session in a tab of its own, where a tab was a workspace), and it
did not say how sessions are to share a workspace. That was put to them
as one question with two sketches, tabs inside the workspace or panes
side by side, and they chose tabs. Everything else was the session's
call and is listed for them to overturn.

What was built (the invariants have how it works and what must stay
true):

- **A workspace is a window with one sidebar and a strip of tabs above
  the sessions**, beside the sidebar. Every new session is a tab of the
  workspace it was asked for in. The macOS window tabs are gone.
- **The search field** at the right end of the toolbar is the sidebar's
  filter a second time: one filter, two fields, the same text in both.
- A tab taken out is still a window of its sessions only, as in 0.6.1,
  now by the app's own code.

The session's calls:

- ⌘T is New Tab (a blank one) where it was New Workspace; New Workspace
  is ⌥⌘N and opens a second window. Close Tab is ⌥⌘W; ⌘W still closes
  the pane, and with its last pane the tab.
- Return or the down arrow in a search field goes into the list with the
  first connection found selected; a second Return opens it. The first
  never connects by itself. The filter stays set after a connection was
  opened, as the sidebar's always did. ⌥⌘F puts the keyboard in the
  toolbar's field. Typing there opens a sidebar that was collapsed.
- A dot on every tab: green while its sessions run, orange when one is
  over and waits to be reconnected, grey in between. Without it a session
  that dropped in a tab nobody is looking at would show nowhere.
- A tab's × asks before it interrupts something, as closing a window tab
  did. The × of the strip above a session still does not, as before.
- The strip above each session stays, so a tab with one session shows
  its name and a × twice. It is where the longer title, the drag handle
  and the right-click of 0.6.1's notes are. The owner was told it can go.
- Menus: Move Pane to New Tab and Move Pane to Tab (were "Workspace"),
  Rename Tab, Show Next and Previous Tab (⌃Tab, ⌃⇧Tab), Move Tab to New
  Window, and in a tab's own menu Reconnect, Rename, Move Tab to New
  Window, Move Tab to Workspace (with a second one open) and Close Tab.
- Tabs are between 120 and 220 points wide; more than fit scroll, and a
  button at the end of the strip lists them all.

Three faults found by the checks and fixed before anyone saw them:

- A tab that closed left the keyboard nowhere, and a session that ended
  by itself would have taken it out of the search field into the next
  session. It now goes to the tab that takes the place of the one that
  went, and stays where the user is typing.
- The dot of a remote desktop its host had ended stayed grey.
- ⌃Tab went one tab back. A line with the callers of the action showed
  the Show Previous Tab item taking the plain ⌃Tab. The first guess (two
  actions for one press) was wrong.

`make test`: 102, as before (nothing in `core/` changed; clippy not run
for the same reason). In the app, as a second instance against the
fixture and the local servers, in the background unless said, read from
the log, `snapshot.txt` and the app's own pictures:

- remote desktop, SSH, SFTP and FTP browsers and a local terminal, each a
  tab of the one workspace, in the order opened; fourteen tabs, the strip
  scrolled to the one showing;
- `--demo-search`: text typed into the toolbar's field is in the
  sidebar's filter and narrows the list; Return selects the first
  connection and puts the keyboard in the list; Return there opens it in
  a new tab;
- tabs shown by `--demo-select-tab` and `--demo-next-tab`, the keyboard in
  the tab showing each time and never in one that is not;
- a tab closed (`--demo-close-tab`), the only tab closed (a blank one is
  left), ⌘T's menu item (a blank tab), a pane moved out of a shared tab
  into a tab of its own, every tab's sessions merged into one tab;
- a second workspace opened and a tab moved into it;
- a tab taken out ("sessions only" beside a whole workspace; picture), a
  terminal opened from that window (a tab of the workspace window), Move
  Window Back to Tabs, Toggle Sidebar in it;
- a remote desktop its host ended and an SSH connection that was lost,
  both in tabs that were not showing: the tabs stay, dots orange
  (picture), and `--demo-reconnect` gets the pane's menu for a right-click
  in each, with no tab that is not showing taking the click, and brings
  both back; running sessions (FTP browser, local terminal) leave the
  right-click to the session;
- sessions that end as meant (`--exit-after`, `--sign-out-after`): the tab
  closes whether it is showing or not, a window of its own closes, the
  only tab turns blank; and with the keyboard in the sidebar's list at
  that moment, it stays there.

With the test copy in front, four runs of 14 to 18 seconds on the owner's
screen: `--demo-filter-paste rdp-local` (⌘V lands in the sidebar's filter
before and with a live desktop and in the toolbar's field, both fields
the same each time; with the keyboard in the desktop neither changes and
the server gets the key; the second session is a tab of the same
workspace and the sidebar is as it was), `--demo-control-tab` (⌃Tab one
tab on from a terminal and from inside a remote desktop, ⌃⇧Tab one back),
and real screenshots: a terminal's text is there after its tab was not
showing for three seconds, and the desktop in its tab.

**Not verified, and the owner was told:**

- Anything a real mouse does to the strip: a click on a tab, its ×, the
  double-click to rename, "+", the button that lists all tabs, a tab's
  menu. And above all **dragging a tab**: along the strip, into another
  workspace, out into a window of its own. That code is new and the
  app's own, and no check has run it; 0.6.1's drag was AppKit's. What a
  drag ends in (`reorder`, `move`, `detach`) is what the aids call.
- A real keyboard: typing in the search field (the aid types through the
  field's editor), ⌃Tab and ⌃⇧Tab (made-up events; that a keyboard
  reports ⌃⇧Tab as a back tab is from the documentation), ⌥⌘F, ⌥⌘N,
  ⌥⌘W and ⌘T as key presses.
- The questions before a tab or a window with sessions is closed, and
  before quitting.
- Light mode (every picture is from dark mode; the strip's colours are
  the system's), a window too narrow for the search field (the system
  turns it into a button), full screen, VoiceOver.
- Anything against a real host, as before. New here: several remote
  desktops in tabs of one window, all of which are asked for a new size
  when the window changes size, as tabs of one window always were.

Left behind by these checks: nothing in front of the owner beyond the
four runs named above; the remote desktop server's log emptied (it lists
keys, and the test copy had the keyboard for a minute in all); no
Keychain item. Local terminals in these runs were the owner's login
shell, idle, and ended with each run; none was typed into. The paste
check used the clipboard for moments and put it back inside the same
call. The owner's copy from `/Applications` ran throughout and was not
touched.

For the next run. `pkill -f <text>` also ends the shell whose own command
line holds that text, which a command that writes a script with a
here-document does: write the script in one command, run it in the
next. zsh does not split `$VAR` into words; a list of arguments is a
bash array in a script. Runs in front were made without a local
terminal where one was not the point (two SSH sessions to the echo
server serve as terminals): what the owner types into a test copy that
came up under their hands goes to whatever has its keyboard. And the
check scripts were once more written in the session's scratch folder (a
background run that ends in a snapshot, a run in front with real
screenshots, the SSH server stopped and started on a schedule); the
offer to put them into `tools/e2e/` stands.

As of 2026-12-04, afternoon, on `main`. **Toolbox 0.6.1 (build 30) is
published** as GitHub Release `v0.6.1` (from the laptop); the tag is on
`318bd34`. It is 0.6.0 plus reconnecting a session, the change in which
ends keep a pane, and a window of its own for a tab dragged out, which
were committed from the desktop Mac that day without a version. The owner
pulled them on the laptop and asked for the release ("build and publish
release 0.6.01", which the session read as 0.6.1 and said so; the number
is the owner's). They had asked once before that day, when GitHub held
nothing newer than the record of 0.6.0, and nothing was built then: when
`git log v<last>..origin/main` shows a notes commit and no more, there is
nothing to release. **Nothing in 0.6.1 has been tried against a real
host, and it is what installed copies are now offered.**

- Before the version changed, on the laptop: `make core && make app &&
  make test` (102, once the three tests of the next paragraph were
  steadied), clippy clean, and the debug build as a second instance in
  the background against the local servers, with the results the
  release build gave afterwards (below).
- `make release`: signed, notarized (app and disk image both accepted),
  stapled, the zip signed with the update key, the feed written and its
  signature checked against the key in the app. Its log has 74 warnings
  about precompiled modules not found under `/toolbox/App/.build` (the
  path a release build's sources are rewritten to); the build completes
  and the app runs. Whether earlier releases printed them was not
  written down.
- Before publishing, on a quarantined copy of the disk image: 21 checks,
  all passed (Gatekeeper on the image and on the app in it, both tickets,
  hardened runtime on five executables of one team and no entitlement on
  any, nothing naming the build Mac, no XPC services, the feed address
  and the update key of 0.5.0, a signed feed required), version 0.6.1
  (30), 56 files. The app copied out of that image, against the fixture
  and the local servers: RDP, SSH, a file browser over SFTP and a local
  terminal, each in a tab; the second of three tabs taken out with
  `--demo-detach-tab`, "sessions only" beside two whole ones, and all
  three whole after `--demo-rejoin-tabs`; a remote desktop its host ended
  (`--end-after 8`) and an SSH connection whose server was stopped, each
  "(not live) (to reconnect)" in the snapshot, the desktop's last picture
  darkened under "The host ended the session. The idle session limit
  timer on the server has elapsed." and "Right-click to reconnect."
  (seen in the window's picture); and with `--demo-reconnect` both "over"
  with the pane's menu in the log, then live again, the desktop as
  `log=s2`, the terminal with its old text above the new prompt. The
  rehearsal passed against the notarized build, all five checks.
- After publishing: the four files downloaded back from the release match
  `SHA256SUMS` and the local files byte for byte; the release is the
  latest and not a draft; the tag is on the commit that set the version;
  the feed served at `releases/latest/download/appcast.xml` is the file
  that was built.
- A real update, in the way the 0.5.1 record describes: the app from the
  published `Toolbox-0.6.0.zip` (put aside before `make release` and
  checked against its `SHA256SUMS`), under a bundle identifier of its
  own, read the real feed, found 0.6.1 (30), downloaded and verified the
  published zip, and after quitting it was the published app: the same
  56 files byte for byte, the same 5 links and 55 folders, signature
  valid, ticket stapled, "Notarized Developer ID".

Still not verified, beyond what the commit of the two features lists
(further down): an update taken by an installed copy, by clicks. The
owner's copy in `/Applications` on the laptop was 0.6.0 (27) that day
and ran throughout; the afternoon before it was 0.5.0. Whether it got
there through the updater or by a download was asked and is not known
yet. It is offered 0.6.1 from now on.

Afterwards, on the laptop: **`build/Toolbox.app` is still there**, the
notarized 0.6.1 build, against the owner's rule for this Mac. The session
had put its removal into a clean-up script with others; Claude Code's
safety check refused the script as a whole and forbids sending a refused
removal again in another form, so the owner was asked to remove the
bundle, and the scratch copies of the app with it. `build/release/` (the
0.6.1 files) and the fixture are there as after every release from the
laptop. The relabelled copies left nothing in `~/Library`, no Keychain
item was made for the fixture, the test servers are stopped, the
clipboard was not used, and nothing came to the front: every instance
ran in the background and was stopped by its own PID, and the owner's
copy was not touched.

Three things from this run for the next one. A removal goes out as a
command of its own with the path written out, never inside `bash -c` or
with a variable for the target. `diff -r` on two app bundles follows the
linked folders in Sparkle's framework and prints six "Directory loop
detected" lines, which a check that counts lines takes for differences:
compare lists of hashes, links and folders instead. And the check scripts
(the disk image as a quarantined download, a run of a given bundle
against the fixture, what GitHub serves, the real update) were once more
written in the session's scratch folder and are not in the repository.

**Three of the new tests failed on the laptop in about one run of
`make test` in three. They pass now, and the app did not change.**
`signing_out_is_a_clean_end`,
`a_session_the_host_ends_is_left_to_be_reconnected` and
`a_session_taken_over_by_another_connection_says_so` had the server end
the session the moment the client said "connected", and were told
"connection lost" where they expected the host's reason. What was seen:
each passes alone (12 of 12); the whole file failed 11 runs of 25; in the
failing runs the last thing the client did was answer the server about
the dynamic channels, and the error was "the server closed the connection
unexpectedly" (11 of 14) or a write that failed (broken pipe, reset; 3 of
14); with a wait before the session is ended, 40 runs of 40 and then 60
of 60. So: the client was still writing when the server, which closes as
soon as it has named its reason, had already closed, and the reason was
never read. `live_session` gives a session a second to finish starting;
the invariant on session ends has the rest. The same can happen with a
real host, and could before this version: one that ends a session while
the client is writing (the mouse moving, pictures being acknowledged) may
come out as a lost connection without the host's reason, and a sign-out
as a failure whose pane stays. Such a pane can be reconnected like any
other. Nothing was changed in the app for it on the day of a release;
Ideas not started has the item, and the owner was told.

How the two features came about, from the desktop Mac that morning. The
owner read the report and asked for the commit ("commit and push the
changes"). They had not
yet said how the build did in their hands. The owner asked for "2 quality of
life improvements": "the windows need a way to right-click and reconnect
to a session that is disconnected or if the remote computer locks", and
"when dragging a tab out, they just need the regular title bar and
controls, not the entire app window. if multiple tabs are combined, those
should have the full app UI". Both are built, without a design round
first: after 0.5.1 the owner had made plain that waiting for a yes while
they are away is not what they want. The calls that were the session's
to make are listed for them to overturn.

- **Reconnect.** In the menu of the strip above every session opened
  from a connection, in Pane ▸ Reconnect (⌃⌘R), and by a right-click
  anywhere in a pane whose session is over, which the pane says
  ("Right-click to reconnect."). How it works and what must stay true is
  in the invariants (session end, reconnecting).
- **What had to change for it: which ends keep the pane.** Up to 0.6.0 a
  remote desktop that its host ended for any reason, and an SSH
  connection that was lost, closed their tab like a sign-out or a logout:
  nothing was left to reconnect. Now only an end that was meant closes
  the pane. This is a change in what the owner sees every day and was
  not asked for in so many words; they were told first thing.
- **"If the remote computer locks"** was read as: the session is still
  up and shows the host's lock screen, where nothing can be pasted, and a
  new connection signs in past it. So Reconnect is there for a running
  session too. If a lock on the owner's hosts ends the session instead
  (newer Windows can be set to), that pane now stays and says why. Which
  of the two happens there is not known.
- **A window of its own** for a tab dragged out of the bar: title bar and
  sessions, nothing else; whole again among tabs. See the invariants.
  The session's calls: the window a tab is dragged out of keeps
  everything, so does a tab left alone when the others close; the strip
  above the session stays (the right-click lives there); new sessions
  opened from such a window go to the workspace window; Move Window Back
  to Tabs and Toggle Sidebar are the ways back.
- On the way: the text in a remote desktop or VNC pane ("Connecting…", a
  failure) was dark grey on black with the Mac in light mode, and is
  light now; a remote desktop that is over shows its last picture
  darkened under the text; a pane lets go of its password or key when
  its session ends.

`make test`: 102 (eight new: three unit and three end-to-end for how a
remote desktop ended, two for SSH), clippy clean. The sign-out rule was
broken on purpose once and two tests failed. In the app, as a second
instance in the background against the fixture and the local servers,
read from the log and `--snapshot`:

- a remote desktop the host ended (`--end-after 8`): the pane stays, "not
  live, to reconnect", with "The host ended the session. The idle session
  limit timer on the server has elapsed. Right-click to reconnect." over
  the darkened picture (seen in the window's picture); with
  `--sign-out-after` the pane closes as before;
- the SSH server stopped: the pane stays with "The connection to the host
  was lost." and the hint (0.6.0's code closed it); a shell that logs out
  (`--exit-after`) still closes its tab;
- `--demo-reconnect` on sessions that are over (SSH and remote desktop,
  in tabs and side by side in one workspace): a right-click in each gives
  the pane's menu with Reconnect, and afterwards both are live, the
  terminal with its old text above the new prompt; on running sessions
  (remote desktop, SSH, an FTP browser inside `docs`, an SFTP browser
  whose server had gone without its noticing): the right-click is left
  to the session, the strip's menu has Reconnect, all come back, the
  browser in `/docs`; one with a credential from the 1Password stand-in
  among them;
- `--demo-detach-tab`: the tab taken out is "sessions only" (picture: a
  title bar, the strip, the desktop), the window it left is whole,
  whichever of two or three tabs it was; Merge All Windows, Move Window
  Back to Tabs and Toggle Sidebar each make it whole again; a terminal
  opened from it becomes a tab of the workspace window, toolbar and all;
  a tab left alone when its neighbour closes stays whole, tab bar
  included; a window taken out closes when its shell logs out.

**Not verified, and the owner was told:** a tab dragged with the mouse
(the checks use AppKit's Move Tab to New Window; that a drag leaves the
windows in the same state is taken from AppKit, not seen); a menu coming
up on a real right-click (the decision behind it is what was run); ⌃⌘R as
a key press; the question before a running shell is reconnected; anything
against a real host, above all which ends a Windows host reports how
(see Not verified against real infrastructure). The first thing to hear
from the owner: after a lock, an idle timeout and a sign-out on a real
host, does the tab stay or close, and does Reconnect land on the desktop.

Left behind by the checks: nothing in front of the owner (every instance
ran in the background and was stopped by its own PID; the owner's copy
from `/Applications` ran throughout and was not touched), the test
servers stopped, no Keychain item made (no run opened the fixture's
vault), the clipboard not used. On the desktop Mac `build/Toolbox.app`
is the build of this commit and the fixture is still in `build/e2e`.

As of 2026-12-03, afternoon, on `main`. **Toolbox 0.6.0 (build 27) is
published** as GitHub Release `v0.6.0` (from the laptop); the tag is on
`62246ac`. It is 0.5.1 plus the clipboard changes, the ⌘ key and showing
stored passwords, which were committed from the desktop Mac that day
without a version. The owner pulled them on the laptop and asked for the
release ("I pulled more changes, so a new release needs to be built"),
which the session took to mean published, as with 0.5.1 that morning,
and said so before building. The version is 0.6.0 and not 0.5.2 by the
session's choice: there are new things to see (the eye, two menu items)
and ⌘ behaves differently in every remote desktop. The owner was told
both. **Nothing in 0.6.0 has been tried against a Windows host, and it
is what installed copies are now offered**; the owner's test, further
down, is the next thing to hear about.

- Before the version changed, on the laptop: `make core && make app &&
  make test` (94), clippy clean, and the debug build as a second instance
  in the background against the local servers: `--demo-rdp-keys` with
  the server's key log reading as these notes say for all five strokes,
  and `--demo-secrets` for the three editors as opened, shown, and (the
  connection's) hidden again.
- `make release`: signed, notarized (app and disk image both accepted),
  stapled, the zip signed with the update key, the feed written and its
  signature checked against the key in the app.
- Before publishing, on a quarantined copy of the disk image: the same
  eighteen checks as for 0.5.1, all passed (Gatekeeper, tickets, hardened
  runtime on five executables and no entitlement, nothing naming the
  build Mac, no XPC services, the feed address and key of 0.5.0), version
  0.6.0 (27), 56 files. The app copied out of that image, against the
  fixture and the local servers: RDP with the pointer, SSH, a file
  browser and a local terminal, each in a tab; the five ⌘ strokes as the
  server sees them (Control+V and no Windows key; the Windows key down
  and up; the Windows key around E; nothing for ⌘W; the Windows key
  around V with the switch off); the credential and the provider editors
  with what is stored on show and the connection editor hidden again
  (pictures); and one text from the Mac's clipboard to the server with
  `--assume-keyboard`: the fixture's log reads from "channel: open"
  through "mac clipboard: change N holds text; offering it" and "remote:
  asks for the text; asking the app" to "app: handed the text over", mode
  0600, without the text or its length, and the server logs 23
  characters. The rehearsal passed against the notarized build, all five
  checks.
- After publishing: the four files downloaded back from the release match
  `SHA256SUMS` and the local files byte for byte; the release is the
  latest and not a draft; the tag points at the commit it was built from;
  the feed served at `releases/latest/download/appcast.xml` is the file
  that was built.
- Two real updates, in the way the 0.5.1 record describes: the apps from
  the published `Toolbox-0.5.1.zip` and `Toolbox-0.5.0.zip` (each checked
  against its release's `SHA256SUMS`), each under a bundle identifier of
  its own, read the real feed, found 0.6.0 (27), downloaded and verified
  the published zip, and after quitting each was the published app: the
  same 56 files byte for byte, signature valid, ticket stapled,
  "Notarized Developer ID". So a copy that skipped a release is taken
  straight to the newest (the feed lists only that one), which is the
  case of the owner's own copy on the laptop: it was still 0.5.0 (21)
  that afternoon.

Still not verified, beyond what the list further down says about the
changes themselves: an update taken by an installed copy, by clicks (the
owner's copy in `/Applications` on the laptop is the first that can show
it; Check for Updates… there now offers 0.6.0).

Afterwards, on the laptop: the app bundle was removed from `build/` (the
release was on GitHub and no Toolbox was running); `build/release/` (the
0.6.0 files) and the fixture are still there; the scratch copies, what
the relabelled copies kept in `~/Library` and the fixture's Keychain item
are gone. The Mac's clipboard held the test text for about fifteen
seconds; it was empty before and is empty again. That was done by a small
Swift helper that keeps what is on the clipboard in memory (never printed,
never in a file), sets the text, and puts everything back unless the
change count shows that somebody copied something meanwhile. Nothing came
to the front.

Two things from this run for the next one. The session's shell is zsh,
also for a loop typed straight into a command: one with `read -a` lost
the `-demoShowSecrets` switches without a word, and three runs showed the
editors as opened, which only the pictures gave away. Put such loops in
`bash -c` or a script, and look at the pictures. And the check scripts
(the disk image as a quarantined download, a `--snapshot` run of a given
bundle against the fixture, the clipboard exchange with its helper, the
real update) were again written in the session's scratch folder and are
not in the repository; the owner was offered twice to have them put into
`tools/e2e/` and has not answered.

**What 0.6.0 carries (2026-12-03, from the desktop Mac), and what is and
is not known about it.** 0.5.1 itself is as recorded further down.

How this came about, because it explains what is and is not known. On
2026-12-02 the owner reported three things. The pointer was fixed and
went out as 0.5.1. For the other two the session asked first: a
walk-through of one failing paste, and a yes to the design for showing
passwords. The owner, away at the time, took "written and tested" to
cover all three, released, and then answered both with "go ahead". So
the passwords were built as proposed, and the clipboard work was done
without the walk-through: **why text copied on the Mac does not paste on
the owner's Windows hosts is still not known.** It does not fail against
the test server, on 0.5.0's code or now.

- **Clipboard, Mac to remote.** Three faults were found by reading and
  fixed, each of which gives exactly that symptom on a host that behaves
  a certain way; none was seen on a real host. ⌘V was Windows+V (now
  Ctrl+V, with ⌘C/X/A/Z). An announcement the host refuses was never
  repeated, and a refused first one left the channel shut for the whole
  session (now repeated). A host restarting its side was told the Mac's
  clipboard was empty (now told what stands). And there is now a log of
  every step, so the next report can be read instead of guessed at. All
  of it is in the invariants. `ClipboardSync` was restructured to make
  the refusals testable.
- **Showing stored passwords.** Dots and an eye in the credential editor
  (password, key passphrase), the connection editor ("Specify username
  and password", every type) and the Active Directory provider's
  typed-in accounts; Touch ID before each showing. In the invariants
  and the security review.
- **The ⌘ key** beyond the five shortcuts: the Windows key is held back
  until it is known what ⌘ was pressed for, so shortcuts the Mac keeps
  no longer open the host's Start menu, and keys are let go on the host
  when the pane loses the keyboard. This changes how ⌘ feels in every
  RDP session and the owner has not tried it: say so in the release
  notes, with the switch that turns the five shortcuts off.

Verified: `make test` 94 (17 new: eight for the ⌘ key's states, eight
that play the remote's side of the clipboard channel including its
refusals, one end to end for the keys as the server sees them; the
end-to-end clipboard test also reads the log), clippy clean. In the app,
as a second instance in the background against the fixture and the local
servers: `--demo-rdp-keys` with the server's key log reading as the notes
say for all five strokes; a text exchange with `--assume-keyboard`, its
log complete and without the text, file mode 0600; `--demo-secrets` for
all three editors, hidden, shown, and hidden again (pictures).

Not verified: anything against a Windows host. The Touch ID question
before a password is shown (runs were unattended, with the requirement
off): that it is asked each time with the vault open rests on reading
`secretToShow`. Anything by click or by a real keyboard: the eye, the
menu items, ⌘ with a second ⌘ key, the keyboard leaving the pane. The
repeat after a refusal as the session loop times it (the unit tests call
`announce_again` themselves; the timer is one `select!` arm).

**For the owner's test, in this order:** connect to a Windows host, copy
text on the Mac, click into the session, paste with ⌘V and with Ctrl+V.
If either fails, View ▸ Remote Desktop ▸ Show Clipboard Log has the
answer and the next session reads it first (on the Mac the test ran on).
Then the eye on a stored password: it should ask for Touch ID, also right
after a connection was opened. Then ⌘W or ⌘T in a session: the Start menu
should stay shut.

While checking on 2026-12-03, test text was on the Mac's clipboard for
thirteen seconds (it was empty before and is empty again), and nothing
came to the front.

**Toolbox 0.5.1 (build 24) is published** as
GitHub Release `v0.5.1` (from the laptop); the tag is on `a0b39f5`. It is
0.5.0 plus the remote desktop's pointer and nothing else, and it is the
first version that reaches installed copies through the updater. The
owner asked for it that day ("a new release needs to be built and
pushed"), the day after the pointer work was pushed from the desktop Mac.
The laptop was ready as it stood: Developer ID identity, the
`toolbox-notary` profile (still valid; no new app password was needed),
the update key (its public half the one in `update-config.sh`) and `gh`.
The version is 0.5.1 and not 0.6.0 by the session's choice, on the
pattern of 0.3.1 (one fix to something the owner reported); the owner was
told.

- Before the version changed, on the laptop: `make core && make app &&
  make test` (77), clippy clean, and the debug build as a second instance
  in the background against the local servers started with `--pointers`.
- `make release`: signed, notarized (app and disk image both accepted),
  stapled, the zip signed with the update key, the feed written and its
  signature checked against the key in the app.
- Before publishing, on a quarantined copy of the disk image: Gatekeeper
  accepts the image and the app in it ("Notarized Developer ID"), both
  tickets stapled, hardened runtime on five executables and no
  entitlement on any, no string and no text file naming the build Mac, no
  XPC services, the feed address and the update key of 0.5.0, version
  0.5.1 (24), 56 files. The app copied out of that image ran against the
  fixture and the local servers: RDP with the H.264 picture, SSH, a file
  browser and a local terminal, each in a tab. The RDP pane's line in
  `snapshot.txt` ends `pointer=32x32@16,16 cursor=16x16pt` and
  `pointer-1.png` shows the two arrows (the server sends that shape when
  a session starts; the desktop is at 200%, so 32 pixels are 16 points).
  This needs no app in front, unlike `--demo-pointer`, and is enough to
  say that a host's shape reaches the pane in a given build. The
  rehearsal passed against the notarized build, all five checks.
- After publishing: the four files downloaded back from the release match
  `SHA256SUMS` and the local files byte for byte; the release is the
  latest and not a draft; the tag points at the commit it was built from;
  the feed served at `releases/latest/download/appcast.xml` (two
  redirects) is the file that was built.
- **An update between two published releases has now been seen**, which
  0.5.0's record below lists as not verified. The app from the published
  `Toolbox-0.5.0.zip` (checked against that release's `SHA256SUMS`),
  given a bundle identifier of its own and signed again so that its
  preferences are not the owner's, was started in the background against
  the fixture with `--updater-feed` naming the real feed, `--demo-update`
  and the rehearsal's two `-SU…` switches. Its code, its version, its
  Sparkle and the key it trusts were 0.5.0's. It found 0.5.1 (24),
  downloaded the published zip, verified it, and once it had quit the
  copy on disk was the published app: the same 56 files as in the zip
  byte for byte, the real bundle identifier again, signature valid,
  ticket stapled, "Notarized Developer ID". The updated copy was not
  started: it is the real app under the real identifier, and a look for
  updates from it would write to the owner's preferences. To repeat this
  at the next release, put the previous release's zip aside before `make
  release` (which empties `build/release`) or download it from the
  release page, and remove afterwards what the relabelled copy kept in
  `~/Library` under its identifier. `docs/SECURITY-REVIEW.md` has an
  addendum for it.

Still not verified: the update as a real installed copy takes it, by
clicks (the update window, Install Update, the restart). The copy in
`/Applications` on the laptop was 0.5.0 on 2026-12-03, so it was offered
0.5.1 from then on (0.6.0 since that afternoon) at its next daily look or
from Check for Updates…, and the owner was asked to say how that went. Also an update of a copy in a folder the
user cannot write to, what follows Install Update for a feed read under
the 20-day rule, and the way back from a lost key. And the pointer
against a Windows host with a mouse that moves, which the owner can now
try from 0.5.1 itself.

Afterwards, on the laptop: the app bundle was removed from `build/` (the
release was on GitHub and no Toolbox was running), by the rule the owner
wrote for this Mac; `build/release/` (the 0.5.1 files) and the fixture
are still there, and the scratch copies are gone. The checks above were
run from three small scripts written for the session and not kept (the
disk image as a quarantined download, a `--snapshot` run of a given
bundle against the fixture, the real update); the owner was offered to
have them put into `tools/e2e/`. One of them repeated a mistake these
notes warn about: a `grep` that finds nothing ends a pipeline under
`pipefail`, and the script stopped after its fifteenth check without
saying so. Count the lines a check script prints.

**The pointer work (2026-12-02, from the desktop Mac), which 0.5.1
carries.** Of the three things it started from, one was done then; the
other two were taken up on 2026-12-03 (top of this section), and what
follows about them is how they stood on the 2nd.

The owner reported three things in one message (2026-12-02): in a remote
desktop the cursor never turns into the double arrow at a window's edge
("I have to guess where the border is"); "local to remote clipboard is
still not working on the mac"; and passwords the user typed in
(credentials, and connections with their own username and password)
should be shown as dots with an eye to reveal them.

- **The cursor: done, in this commit.** Cause and what was built are
  in the invariants (the RDP pointer); `--demo-pointer` and the test
  server's `--pointers` are the check. `make test`: 77 (one end-to-end
  test and four unit tests are new), clippy clean. Seen in the app
  against the local server, as a second instance in front, over the
  graphics pipeline: the four `pointer-check:` lines as described under
  the end-to-end checks, in two sessions against one server, and the
  cursor's picture from `--snapshot` (two arrows, white with a black
  outline, the right way up). Not seen: a mouse that moves, and a
  Windows host. The owner was asked to try it against a real host from
  `build/Toolbox.app`; since 2026-12-03 that is 0.5.1.
- **The clipboard, as of 2026-12-02: not reproduced, cause not known**
  (still so). What was ruled
  out, on 0.5.0's code against the local server and with no
  `--assume-keyboard` (the first time the real focus rule was exercised;
  0.3.0's check ran on a locked screen): text copied while the session
  has the keyboard is announced within the half second and handed over;
  text copied while another app is in front is not announced until
  Toolbox is back in front, then announced and handed over. So the pane
  and the core do what they were written to do against a server that
  follows the specification, and what is left is what only a Windows
  host or the owner's own steps show. Suspects, most likely first:
  (1) the paste key: ⌘V in a session goes out as Win+V, not Ctrl+V
  (Microsoft's client and Royal TSX turn ⌘C/⌘V/⌘X/⌘A/⌘Z into Ctrl); on
  a Windows server Win+V does nothing; (2) pasting at a logon or UAC
  prompt, where no client's clipboard reaches; (3) an offer that Windows
  cancels without the user copying anything: any format list from the
  host voids the Mac's offer (`RemoteCopied`, asserted in
  `clipboard_text_goes_both_ways`: "an offer made before it no longer
  stands"), a second Monitor Ready makes the client announce an empty
  list, and in both cases the app offers again only when the Mac's
  clipboard changes; (4) a handshake that never reaches Ready on a real
  host (then the other direction is dead too). There was nothing to read
  after the fact then: the core's `log::` lines go nowhere in the app (no
  logger is installed; the clipboard's own log came on the 3rd). The
  owner was asked to walk through one failing
  attempt (what was copied, where it was pasted, with which keys, and
  whether Windows to Mac works) and did not; that question is still worth
  an answer. Of the suspects, (1) and the second half of (3) are fixed,
  (4) is covered where the cause is a refused first list, (2) cannot be
  fixed, and the first half of (3) stands as it was on purpose: a copy on
  the host does end the Mac's offer.
- **Showing passwords, as of 2026-12-02: proposed.** Built on the 3rd as
  proposed here. In the
  credential editor (password, key passphrase), the connection editor
  ("Specify username and password", every type) and the Active Directory
  provider's typed-in accounts: a stored password shows as dots, an eye
  beside the field shows it, and showing a stored one asks for Touch ID
  each time even when the vault is open (it stays open for the whole
  launch). Typing replaces it as today. Credentials kept in 1Password
  have nothing here to show.

While checking, test text was put on the Mac's clipboard twice
(`pbcopy`); it was empty before and was emptied again.

**Toolbox 0.5.0 (build 21) is published** as GitHub Release `v0.5.0`
(2026-11-24, from the laptop); the tag is on `f6a3e81`. It is the first
release with the updater in it, and so the last one anybody downloads by
hand: 0.4.0 and earlier cannot be told that it exists. The owner asked
what it would take for "the few users that have it, if any, to download
this version then get updates over the air", was given the answer
(Sparkle; one more download by hand; one key to keep safe), said to
proceed, and chose to release in the same session. Download counts on
GitHub that day: four per release for the disk images of 0.2.0 to 0.3.1,
the release checks and the owner's own installs included.

- The app: `Updates.swift` starts Sparkle's standard updater; Toolbox ▸
  Check for Updates… and Check for Updates Automatically (on by default:
  the owner's choice was "check daily but ask before installing"). The
  rules are in the invariants.
- The build: `bundle-app.sh` puts Sparkle.framework into the bundle, signs
  its helpers, writes the feed address and the public key into the
  Info.plist and removes SwiftPM's search path from the executable.
- Releases: `make release` signs the zip and writes
  `build/release/appcast.xml` with `generate_appcast`, then checks the
  archive's signature against the key in the built app with a few lines
  of CryptoKit; `make publish` uploads the feed and refuses to publish
  without one. `publish.sh` names the repository itself (`GH_REPO`), so
  the laptop clone's old remote address does not matter to it.
- The update key was made on the laptop that day with `generate_keys
  --account toolbox-update-key` and is in that Mac's login keychain only.
  **The desktop Mac cannot make a release until the key is brought over**
  (README, "Sharing builds with the team", step 3), and the owner was
  asked to keep a copy in their password manager. macOS asked about the
  key on the laptop at the first `make release` that used it, and the
  owner answered.

Before the release, on a debug build and on the release build (Developer
ID, hardened runtime): the rehearsal's checks; the update window in a
`--snapshot` picture with the 0.4.0 notes in it (Markdown, bold and
bullets as written); what a check sends, recorded on a local server (the
feed's path, `Toolbox/<version> Sparkle/2.10.1` and the language
setting); and that a run against the fixture does not start the updater.

The release itself. `make release`: signed, notarized (app and disk image
both accepted), stapled, the zip signed with the update key, the feed
written and its signature checked against the key in the app. Before
publishing, on a quarantined copy of the disk image: Gatekeeper accepts
the image and the app in it ("Notarized Developer ID"), the ticket is
stapled, hardened runtime, five executables and no entitlement on any, no
string naming the build Mac, Sparkle's license text in the bundle,
version 0.5.0 (21). The feed names
`releases/download/v0.5.0/Toolbox-0.5.0.zip`, build 21 and the zip's
length. The app copied out of the image ran against the fixture and the
local servers (SSH, RDP, a file browser and a local terminal, each in a
tab). The rehearsal passed against the notarized build.

After publishing: the four files downloaded back from the release match
`SHA256SUMS` and the local files byte for byte; the release is the latest
and not a draft; the feed served at
`releases/latest/download/appcast.xml` (two redirects) is the file that
was built. Then the nearest thing to a real update that can be had before
a second release exists: a copy of the release build, relabelled 0.4.9 (1)
with a bundle identifier of its own and signed again, was started against
the real feed with the real public key in it. It found 0.5.0 (21),
downloaded the published zip, verified it, and once it had quit the copy
on disk was the published app: the same 56 files as in the zip, signature
valid, ticket stapled, "Notarized Developer ID". Only the old copy's
version was made up.

**Corrected after the release: what Sparkle does when a signature
fails.** `f6a3e81`, and what the owner had been told, said that only the
update key gets an update installed and that a lost key ends updates for
good. Both were wrong, in opposite directions. The invariants and the
0.5.0 addendum of `docs/SECURITY-REVIEW.md` have it right now: 20 days,
then a restricted reading of the feed; a disk image signed with the
Developer ID in place of the key. A preference that a test copy left
behind led to it, Sparkle's source settled it, and one run showed it: 21
days on, the altered feed is offered in a window without notes, and
nothing is downloaded until the user says so. That run is the rehearsal's
fifth check now, and the rehearsal clears up after itself (it used to
leave 150 MB of test copies in `build/` and its copies' preferences and
caches in `~/Library`); it passed against the notarized build in that
form. In the app only a comment in `Updates.swift` changed: the
published build does what it did, and the description was what was off.
The owner was told. Left at Sparkle's default on purpose:
`SUSignedFeedFailureExpirationInterval`, where 0 would mean a badly
signed feed is never read and a lost key is final.

Not verified: an update between two published releases (the first real
one will be 0.5.0 to whatever comes next); an update of a copy in a
folder the user cannot write to; Check for Updates… as a click; what
follows Install Update for a feed read under the 20-day rule; the way
back from a lost key. `make test`: 72.

Afterwards, on the laptop: the app bundle was removed from `build/`, and
so were the scratch copies and what the test copies had left in
`~/Library`. `build/release/` (the 0.5.0 files) and the fixture
(`build/e2e`) are still there, as after 0.4.0: the rule the owner wrote
for the laptop is to delete the app bundle and leave the rest of `build/`
unless asked, and removing the whole folder, as the release flow at the
end of this file says, was refused by the session's permission mode then.
The owner can say which they want there. The copy in `/Applications` on
the laptop was 0.2.0 that day, with no updater; the owner has installed
0.5.0 there since (seen 2026-12-03).

Found on the way and not done: the app ships Sparkle's license text and
no other third party's. SwiftTerm, RoyalVNCKit and the crates the core is
built from (its lock file lists 461, the test-only ones included) are MIT
or Apache-2.0 for the most part, with a few MPL-2.0 and Unicode-3.0, and
those licenses ask for their notice to travel with copies. Every release
so far is like that. A build step that collects the notices into
`Contents/Resources/Licenses` would settle it; the owner was told.

**Toolbox 0.4.0 (build 19)** was published earlier the same day as GitHub
Release `v0.4.0`; the tag is on `ae98388`. It was the first
release made on the laptop. Until that day the laptop had a Developer ID
certificate but neither a notarization profile nor the GitHub CLI. The
owner asked for the release from there: `gh` was installed and signed in
as the repository's owner (browser flow), and the `toolbox-notary` profile
was stored with `notarytool store-credentials` from the app-specific
password they supplied. Either Mac could release from then on; since
0.5.0 the desktop needs the update key first (above).

Built with `make release`: signed, notarized (app and disk image both
accepted), stapled. Checked before publishing, on a quarantined copy of
the disk image: Gatekeeper accepts the image and the app in it ("Notarized
Developer ID"), the ticket is stapled, hardened runtime, no entitlements,
no string naming the build Mac, version 0.4.0 (19). The app copied out of
that image then ran as a second instance against the fixture and the local
servers: SSH, RDP with the H.264 picture, a file browser and a local
terminal each in a tab, a typed command run by the shell, the merge into
one workspace, the new tab's sidebar. After publishing: the files
downloaded back from the release match `SHA256SUMS` and the local files
byte for byte, the release is the latest, and its tag points at the commit
it was built from. Afterwards the app bundle was removed from `build/` on
the laptop; what stayed there, and why, is in the 0.5.0 record above.

Two things learned on the way. A copy of the app taken out of a
quarantined disk image is quarantined too, and `open` starts such a copy
from a translocated path (`…/AppTranslocation/<id>/d/Toolbox.app`). It
did start, which is the nearest thing to a recipient's first launch that
was seen; but a script that looks for the path it launched neither reads
nor stops that instance, and three of them stayed on the owner's screen
until `pgrep -x Toolbox` showed them. For the run that is read from its
snapshot, clear the flag on the scratch copy first (`xattr -dr
com.apple.quarantine`); the Gatekeeper verdict comes from `spctl` on the
quarantined image and the app in it. And after any run `pgrep -x Toolbox`
has to come back empty, or with the owner's own copy only. `make publish`
was run as
`GH_REPO=tacticalbadger/Toolbox make publish`, because the laptop clone's
`origin` still names the old address and `gh` takes the repository from
the remote (`publish.sh` sets that itself since 0.5.0).

The 0.4.0 change set: the owner asked for three things in one message: a terminal
for local sessions "based on iTerm 2 if that is open source and possible",
a fix for "I can only paste into the filter from another source once",
and "new sessions for rdp, ssh, terminals, and ft should all open in tabs
instead of new panes; the user can then organize as they want or focus on
one session".

- **The paste bug.** Cause and fix are in the invariants (key
  equivalents): a live remote desktop took ⌘V from the whole window.
  Reproduced first with `--demo-filter-paste rdp-local` (first paste
  lands, second does not, the test server counts a key), isolated with the
  same run on an SSH connection (both land), fixed in
  `RdpSessionView.performKeyEquivalent`, run again (both land; the key
  count moves only when the pane has the keyboard). If the owner sees it
  again with no remote desktop in the window, it is something else.
- **Sessions in tabs.** See the invariants for where sessions go, tab
  titles, emptied tabs and sidebars. The Pane menu and the header's
  context menu are unchanged, except that Move to New Workspace is off for
  a session that already has its tab to itself. Rename takes an empty name
  to mean "automatic again".
- **Local terminals.** File ▸ New Local Terminal (⌘⇧T), a toolbar button,
  and a line in the empty pane's hint. Not iTerm2 (see the invariants):
  the SSH panes' engine in its local-process form. 10,000 lines of
  scrollback, title from the system, an idle shell closes without a
  question (`PaneContent.closeWarning`; the quit and close-window
  questions count `sessionsToWarnAbout`, not live sessions). Edit ▸ Find
  (⌘F, ⌘G, ⌘⇧G, ⌘E) drives SwiftTerm's find bar in SSH and local
  terminals. The folder purpose strings in `bundle-app.sh` and
  `project.yml` mention the terminal.
- `core/`: nothing that ships. The SSH test server (`ssh_test_server.rs`,
  `test-support` only) kept one channel table for all its connections,
  keyed by channel ids that start over in each one. With several sessions
  opened in one launch, which is now the normal way to check tabs, two
  SFTP sessions took each other's channel and one of them ended in "SFTP
  handshake failed: Timeout". Every client has tables of its own now.
  `make test`: 72 as before, clippy clean.

Verified on the finished build, as a second instance against the fixture
and the local servers, from logs and `--snapshot` reports: SSH, RDP, two
file browsers and a local terminal each in a tab named after it, in the
order opened; the sessions merged into one workspace by `--demo-merge`,
the emptied tabs closing; a tab closing when its shell exits; a line typed
into the local terminal run by a login shell; the title following `cd`
and a foreground program, a program's own title dropped when the shell is
back and the shell's kept; `--demo-filter-paste rdp-local` with the app in
front (both pastes land, one key at the server, the new tab's sidebar the
same on all five points); the menu items behind ⌘⇧T and ⌘F carried out by
`--demo-key` from the background (a terminal in a new tab; the find bar in
the snapshot picture); the local terminal in a copy signed ad hoc with the
hardened runtime, and no stray process after that copy is killed with a
program running in its terminal. `make test`: 72, clippy clean.

Seen in real screenshots on a build from earlier the same afternoon (the
last attempts could not get the app in front, and nothing that draws
changed in between): the tab bar with the sessions' names, the local
terminal's text and colours, three sessions side by side after a merge,
and output that arrived while a tab was hidden shown when the tab came
back, for an SSH and a local terminal.

Not verified: ⌘⇧T and ⌘F as key presses (the app could not be brought to
the front for that run; their items are set up like every other shortcut
in the menu), and anything that takes a click: the toolbar button, the
close question that names a program, Rename with an empty name, the find
bar's buttons. A notarized build. Real hosts: two sessions to one Windows
host with one account will behave like the test server, the earlier one
ends and its tab closes.

**This laptop's clone** was still on the history of the first rewrite of
2026-11-19 (11 commits with other IDs, differing from GitHub's in one
scrubbed hostname) and could not be pulled. `main` was moved to
`origin/main` with nothing merged and nothing lost. Left for the owner,
because it cannot be undone: the old commits are still in this clone's
reflog and under its local tag `v0.2.0` (GitHub's `v0.2.0` is a different
commit). `git fetch origin --tags --force`, `git reflog expire
--expire=now --all` and `git gc --prune=now` remove them; so does
deleting the clone and cloning again. Two more things about it. `origin`
still names the repository's old address. GitHub redirects fetches and
pushes, so the push went through it; `git remote set-url origin` with the
address at the top of this file puts it right (`make publish` does not
depend on it any more: `publish.sh` names the repository itself).
And its `user.email` is
still the old account's no-reply address, which has a name in it: the
commit was made with the identity of the newest commit on GitHub given on
the command line (`git -c user.name=… -c user.email=… commit`), and the
setting itself was left alone. Until the owner changes it, every commit
from this clone has to be made that way; compare with `git log -1
--format='%an <%ae>' origin/main` first.

**License, 2026-11-23, on the owner's word and pushed:** `LICENSE` added
(proprietary, see Conventions), a License section in `README.md`, and the
`license = "MIT"` line taken out of `core/toolbox-core/Cargo.toml`. No
code changed, so `make test` was not run for this commit; `cargo metadata`
still reads the manifest. It was made from a fresh clone, not from a
working copy: pull before other work.

As of 2026-11-23, on `main`. **Toolbox 0.3.1 (build 15) is published** as
GitHub Release `v0.3.1`; the tag is on `39fb7ea`. Built
with `make release` on the desktop Mac, notarized (app and disk image),
and checked from a quarantined copy of the DMG: accepted by Gatekeeper,
hardened runtime, no entitlements, no paths from the build Mac. The files
downloaded back from the release match `SHA256SUMS`. That copy of the app
then ran as a second instance against a fresh fixture and the local
servers: an RDP session showing the H.264 picture, an SSH pane, and the
provider-account, provider-rename and folder-rename aids, with the same
results as the debug build. The owner runs 0.3.0 from `/Applications`
until they install 0.3.1 from the Releases page. `build/` on the desktop
Mac was removed afterwards, as after every release from now on (see the
release flow at the end); the next session there starts with
`make core && make app`.

**0.3.1: providers and their folders.** The owner reported Active
Directory computers listed twice (screenshot, 2026-11-23, "trace and
resolve properly"), then asked for a provider's folder to follow its name,
for the version to be as close to perfect as it can be, and for a release.

- Cause of the duplicates: the owner's store holds two AD providers with
  the same name in the same folder. Nothing in the store stopped that, and
  the sidebar shows one provider per folder, so the second was invisible
  (no way to edit or delete it) while it kept syncing and its computers
  were listed beside the first one's. LDAP, the sync and the tree drawing
  were all fine. How the second one was created cannot be reconstructed;
  the likely route is a new provider whose name matched the first one's
  folder, which up to 0.3.0 could differ from the first one's name.
- One folder, one provider: enforced in `store.rs` on save, move and
  folder rename; `validate_provider` lets the app refuse before it writes
  typed-in accounts to the vault; `separate_provider_folders` puts
  existing stores right on open, nothing deleted.
- A provider's folder follows its name (see the invariants). The editor's
  hidden folder name is gone.
- Around it: deleting a provider tidies its empty folder and that folder's
  credential; a sync that ends after a rename, move or delete does the
  right thing, and its messages use the provider's name of then.
- Sidebar: checking renames showed that no version so far reopened the
  folders that were open (see the invariants). Fixed; open folders also
  survive a rename or a move, and a fixture run keeps its own record.
- Launch aids `--demo-provider-rename` and `--demo-folder-rename`.
- A test, not the app: `connects_renders_inputs_and_resizes` failed about
  one run in 25, and did so in the last `make test` before the release.
  It asked whether the old surface was gone after a resize by looking its
  ID up, and found another test's surface under that ID (see RDP frames).
  It marks the surface and looks for the mark now; the test binary passed
  80 times in a row afterwards.

Verified: 72 Rust tests (six new ones in the store, one of which replaces
an older one), clippy clean. In the app, as a second instance against
scratch fixtures, read from `--snapshot` pictures, the log and the store
file: a rename through the editor's draft of the 1Password provider (its
62 credentials move, the node and its subfolder stay open, the saved list
names the new path without anything being toggled, a relaunch reopens the
same tree) and of the AD provider with a typed-in bind account (the
account and the generated connections move); a name that leads to another
provider's folder refused before anything is written; a folder holding
both providers moved; a store with two providers in one folder opened
(two nodes, everything once, saved by the next sync); the tree reopened
from a list written by hand, a child listed before its parents included.
With the first fix: a copy of the installed 0.3.0 against such a fixture
shows one node with every computer twice, as in the owner's screenshot;
and against a copy of the owner's real store, counts only and nothing
written, nearly every generated computer twice before and none after.

Not verified: anything that takes a click (Save in the provider's sheet,
dragging a provider, the refusal as a dialog, the folder rename prompt);
those paths end in the same model calls the aids make. And nothing new
against real infrastructure.

**Left for the owner:** their store still has both providers. In 0.3.1
the stray one appears as a second node with ` 2` after its name;
right-click ▸ Delete removes it, its connections and its bind account.
Nothing was changed in their app data, with one exception: early fixture
runs on 2026-11-23, before fixture runs had a record of their own, wrote
fixture ids into the saved list of open folders in the app's preferences.
0.3.0 never read that list and replaces it at the next expand or
collapse; ids that match nothing are ignored. 0.3.1 will at worst start
with the folders closed once, as every version did until now.

The 0.3.0 change set (2026-11-20), asked for by the owner in one go:

- **RDP clipboard.** Text both ways; files and folders from the Mac to the
  remote desktop. `rdp_clipboard.rs`, `ClipboardSync` in `rdp.rs`, the
  clipboard part of `RdpSessionView`. Not done: files from the remote to
  the Mac, pictures.
- **RDP speed.** The owner found IronRDP slow next to Microsoft's client,
  resizing above all, and allowed replacing it. It stayed: the slowness
  was in how Toolbox used it. It offered the server no codec at all (plain
  bitmap updates), copied every changed region four times on the main
  thread, waited 300 ms after the last resize step, animated the layer
  behind the window edge, and blanked the pane at every new size. Now:
  graphics pipeline with H.264 through VideoToolbox, RemoteFX as fallback,
  the core painting straight into the displayed surface from the session's
  own thread, a resize request when the drag ends (80 ms after other
  layout changes), and the old picture kept until the new one is painted.
  View ▸ Remote Desktop has Retina Resolution, Fast Graphics and Share
  Clipboard switches.
- **Sidebar**: the "All Connections" and "All Credentials" groups are gone.
- **Credential picker**: a popover with a search field, in the connection
  editor, the folder credential sheet and the provider editor.
- **Releases no longer name the build Mac**: paths are rewritten and
  `make release` checks. The 0.2.0 download still contains them.
- README and CLAUDE.md pointed at the old repository address; fixed.

Verified for 0.3.0: 67 Rust tests (unit tests for the decoder against a stream from
the system encoder, the surface, file lists and ranges; 11 end-to-end RDP
tests covering plain updates, RemoteFX, the pipeline with H.264 and a
pipeline resize, clipboard text both ways, time-outs, files, refusals),
clippy clean, `cargo audit` as before. In the app against the local
servers, by `--snapshot` because the screen was locked: the pipeline
desktop with the decoded H.264 picture, a resize through `--demo-split`,
RemoteFX, plain updates, the picker filtering 62 credentials, the sidebar;
and with `--assume-keyboard`, clipboard text to and from the test server
and a file and a folder listed and read by it.

**Not verified: any of it against a real Windows host**, and not the
resize feel under a real drag (locked screen). First thing to check with
the owner: connect to a Windows host, drag-resize, copy text both ways,
paste a file into Explorer. If the picture is wrong or the session drops,
View ▸ Remote Desktop ▸ Fast Graphics off is the old behaviour; the pane
says so when a session fails. Retina Resolution off is the next lever for
speed (a quarter of the pixels).

Open questions left with the owner (from the 2026-11-19 clean-up): commit
author fields still carry a name and the old account's no-reply address;
the bundle identifier `com.dobbs.Toolbox`; whether to delete the 0.2.0
release, whose binary contains build paths. A Developer ID signature
names its holder by design.

Release flow: bump `VERSION`, add `docs/release-notes/<version>.md`
(shown on the release page and in the update window), commit and push,
`make release` (also signs the update and writes the feed; needs the
update key on that Mac), `make publish` (uploads the feed with the rest:
this is the moment installed copies start being offered the version), then
a commit that records the release here. **Then remove `build/`, every time, without
asking** (the owner's standing instruction since 2026-11-23: "always
remove builds after they're pushed to releases"; they install from the
Releases page). Do the checks that need the local files first: the
quarantined copy of the DMG, the download compared with the local file, a
run of the release build, the rehearsal against it, and after publishing
the previous release's app taking the update from the real feed (the
0.5.1 record above says how; its zip has to be put aside before `make
release`). The compile caches (`core/target`, `App/.build`) stay. On the
laptop the owner's own rule is narrower (the app bundle only), and that
is what has been done there since 0.4.0.
