# Security and bug review — 2026-11-13

Scope: the whole repository as of the phase 4 build (SSH, SFTP, RDP, VNC,
vault, credentials, 1Password and Active Directory providers). Method: a
read-through of every Rust and Swift source file, `cargo clippy` on all
targets, `cargo audit` on the dependency tree, and the end-to-end runs
against the in-process SSH and RDP servers.

## Fixed in this pass

| Area | Finding | Fix |
|---|---|---|
| Core | A panic while holding a mutex would poison it and turn every later lock into a crash | `lock_or_recover` recovers the guard everywhere the core locks |
| Core | Records holding passwords derived `Debug`, so a stray log line could print them | Redacting `Debug` impls for `SshAuth`, `RdpConfig`, `BindCredentials`, `Secret`, `ResolvedCredential` |
| Core | `connections.json` and `vault.json` were written with default permissions | Written as mode 0600 |
| SFTP | A hostile server could answer a listing with names like `../x` and steer a download outside the chosen folder | Core drops names containing `/`, NUL, `.` or `..`; the app only ever writes the last path component |
| SSH | No timeout on the authentication exchange, so a server that accepts TCP but never answers would hang the pane | 60 s auth timeout |
| Vault | If the owner check (Touch ID or password) was unavailable the vault unlocked anyway | Unlock now refuses with a reason |
| App | Closing a pane while its credentials were still being resolved left a connected "zombie" session with no UI | Terminal, RDP, VNC and SFTP panes ignore a late start after close |
| App | An unreadable store could crash the app at launch | Falls back to a temporary store with an alert |
| App | Passwords lingered in closed RDP/VNC views | Cleared on terminate |

## Reviewed and acceptable

- **Host keys.** Unknown keys prompt with the SHA-256 fingerprint and are
  recorded in `~/.ssh/known_hosts`; a changed key refuses to connect.
- **Secrets at rest.** Vault entries use XChaCha20-Poly1305 with a random
  nonce and the entry id as associated data; the key is random, lives in the
  login Keychain as this-device-only, and is held in memory behind
  `Zeroizing`. 1Password items are fetched at use time and never written.
- **Subprocess use.** The `op` CLI is run with an argument vector, never a
  shell, with user-configured vault and account names as separate arguments.
- **LDAP.** LDAPS first; the plain-LDAP fallback is a per-provider setting
  that defaults on to match the previous Royal TS script, and a sync that
  used it reports a warning. Certificate validation defaults on.
- **Remote content.** Terminal OSC 52 clipboard reads are denied; link
  opening is limited to http, https and mailto.
- **Logging.** No code path logs credentials; error messages carry host and
  user names only.

## Residual risks and known gaps

- **RDP server certificates are accepted without validation.** This matches
  the default of most RDP clients for self-signed hosts, and NLA (CredSSP)
  still binds the server's TLS key into the credential exchange, but a
  per-connection "verify certificate" setting is the right next step.
- **`rsa` crate advisory RUSTSEC-2023-0071 (medium).** Timing side channel in
  RSA private-key operations. It is reached only when authenticating with an
  RSA SSH key, the version is pinned by russh, and the fix ships with the
  crate's final release. Ed25519 keys are unaffected.
- **Unmaintained transitive crates** flagged by `cargo audit`:
  `atomic-polyfill`, `basic-toml`, `pin-utils`, `rustls-pemfile`. No known
  vulnerabilities; worth re-checking when upstreams move.
- **Secrets in Swift strings** (prompts, resolved passwords) cannot be
  zeroized; they are released as soon as the session starts.
- **VNC clipboard redirection is on by default**, as in Royal TS. Turn it off
  in `VncSessionView` if sharing the clipboard with a remote is unwanted.
- **No hardened runtime or sandbox yet.** The SwiftPM bundle is ad-hoc
  signed; enable the hardened runtime and a signing identity in the Xcode
  build before distributing.
- **Launch overrides** (`TOOLBOX_STORE_PATH`, `TOOLBOX_VAULT_PATH`,
  `TOOLBOX_KNOWN_HOSTS`, `--connect`, `--files`) exist for testing. They only
  affect the user's own process.

## Not covered

Live testing against a Windows RDP host, a real VNC server, an Active
Directory domain controller, and the Keychain/Touch ID unlock, none of which
are reachable from the development machine.

## Addendum — 2026-11-13, later the same day

Reviewed with the sidebar tree, pane arranging, workspace moves and
automatic pane close added.

- **Drag and drop** uses app-private pasteboard types carrying only node or
  pane ids; drops from other applications are ignored. Folder moves refuse a
  folder dropped into itself, and provider-generated items cannot be moved.
- **Folder paths** are normalized in the core (empty and whitespace-only
  components dropped), so the slash-separated paths in the store cannot
  contain empty segments; deleting a folder requires it to be empty.
- **Moving a pane between workspaces** re-parents the live view; the
  session's credentials are not touched or re-resolved, and the source pane
  is closed without terminating the session.
- **Automatic close** fires only on an end the core marks clean (remote
  logout or sign-out, or a close started here). Failures keep the pane with
  the error text, so a dropped connection cannot silently vanish.
- A crash was fixed where a split view acting as its own delegate recursed
  in AppKit; the delegate is now a separate object.

Verification: 33 core tests, clippy clean, `cargo audit` unchanged from the
morning (one advisory on the pinned `rsa` release candidate, four
unmaintained transitive crates), end-to-end runs for the three-pane layout,
the workspace move and the automatic close.

## Addendum — 2026-11-13, evening: Keychain prompts and code signing

The owner reported a second password dialog ("Toolbox wants to use your
confidential information stored in 'Toolbox vault key'") that came back even
after Always Allow. Cause: the SwiftPM bundle was signed ad hoc, so its
designated requirement was `cdhash H"…"`, which changes with every build, and
the Keychain stores Always Allow against exactly that requirement.

- **Stable signature.** `make app` now signs with a certificate when one
  exists (`TOOLBOX_SIGN_IDENTITY`, Developer ID Application, Apple
  Development, or the "Toolbox Local Signing" identity that `make signing`
  creates) and warns when it falls back to ad hoc. A certificate-based
  requirement (`identifier "com.dobbs.Toolbox" and certificate leaf = H"…"`)
  does not change between builds.
- **The local identity** is a self-signed certificate in the login keychain,
  trusted for code signing by the user in the one-time `make signing` step
  (macOS asks for the login password). It proves nothing to other Macs;
  Gatekeeper still treats the app as unidentified. It only gives the Keychain
  a stable name for the app. Distribution should use Developer ID plus
  notarization, which the script path already supports (hardened runtime
  and timestamp are added for Developer ID identities).
- **Re-owning the key.** When the signing certificate changes, VaultManager
  rewrites the vault-key item so the running build is its creator (staged
  copy, delete old, rename), so a single "Allow" is enough and the key is
  present in at least one item at every step. Ad-hoc builds skip this; they
  have nothing stable to bind to.
- **Rejected alternative.** An identifier-only designated requirement would
  have kept the prompt away for ad-hoc builds too, but any app claiming the
  bundle id could then read the key once the user had allowed it once.
- **Testing aids** added: `TOOLBOX_KEYCHAIN_SERVICE` (separate Keychain
  item, labelled with the service name), `--unlock-vault` (unlock at launch
  and log the outcome) and the standard `-vaultRequiresAuth NO` defaults
  override. They only affect the user's own process; the Touch ID gate is a
  user preference (menu toggle, UserDefaults) the user can change anyway.
- **Denied access** now reads "Access to the vault key in the Keychain was
  denied" instead of a raw status.

Verification: the ad-hoc build creates its own test item
(`TOOLBOX_KEYCHAIN_SERVICE`) and re-reads it on two further launches of the
same build without any SecurityAgent dialog ("vault unlocked" logged each
time). The certificate-signed path could not be exercised in this session
because `make signing` needs the user's login password for the trust step;
the first signed build will ask once for the existing item and must stay
quiet across rebuilds after that.

## Addendum — 2026-11-13, night: connection credentials and folder inheritance

- **Stored passwords.** A connection set to "Username and password" keeps the
  password in the vault under the connection's own id (same XChaCha20-Poly1305
  vault, same Touch ID gate); the store document still never holds a secret.
  Deleting the connection, or switching it to another method, removes the
  secret when the vault is unlocked; a locked vault leaves an orphaned entry
  that nothing references, as with deleted vault credentials.
- **Folder credentials** are a path → credential-id map in the store. The
  core validates the credential exists when assigning, drops assignments when
  the credential or folder is deleted, and carries them through renames.
  Resolution walks up from the connection's folder and ignores assignments
  whose credential no longer exists, so a stale mapping cannot resolve to
  the wrong account. Generated (AD) connections keep their explicit
  credentials; inheritance only applies to connections that opt in.
- **Testing aids** `--edit-connection` and `--set-folder-credential` open
  sheets in the user's own process and touch nothing else.
- Core tests: 35 pass (two new: folder inheritance across renames, deletes
  and reopen; auth-kind JSON round trip). End-to-end: a connection in a
  folder with a prompt-type credential asked for that credential's username;
  a stored-password connection with nothing in the vault reported it instead
  of connecting.

## Addendum — 2026-11-16: File Transfer connections and provider accounts

- **FTP** sends the password and file contents unencrypted. The editor
  labels it "FTP (not encrypted)" with a warning, and the browser's status
  line says so while connecting. SFTP and FTPS are offered first.
- **FTPS** verifies the server certificate with the system trust store.
  When verification fails the user sees the reason and decides; "Connect
  Anyway" keeps encryption but not server authentication, for that one
  connection only (nothing is remembered). Tests cover refuse, accept and
  pre-approved paths.
- **Listing names** from FTP servers get the same guard as SFTP: names
  containing `/`, NUL, `.` or `..` are dropped, so a hostile server cannot
  steer a download outside the chosen folder.
- **Provider-owned accounts** for AD are ordinary vault credentials (same
  encryption and Touch ID gate), removed with their secret when the
  provider stops using them or is deleted.
- **Active Directory finding**: every domain controller behind
  the AD domain used for testing presents a 1024-bit RSA certificate, which macOS
  refuses. Verified LDAPS is impossible until those are reissued; the
  "Accept untrusted certificates" option keeps the bind encrypted but
  unauthenticated, which is still far better than the plain-LDAP fallback
  (that sends the bind password in clear and defaults to on — flagged to
  the owner, not changed).
- `cargo audit` unchanged by the new crates (suppaftp, async-native-tls;
  libunftp only under `test-support`).

## Addendum — 2026-11-18: Developer ID releases

- Releases are signed with the Developer ID Application certificate,
  hardened runtime on, secure timestamp, notarized and stapled; the release
  script refuses to finish if the hardened runtime flag is missing and
  runs `spctl --assess` on the result.
- No entitlements are granted to release builds. In particular library
  validation stays on: only code signed by the same team (the bundled
  RoyalVNCKit) can load into the process. The
  `disable-library-validation` entitlement exists only for ad-hoc
  rehearsals and is applied only when the identity is ad hoc.
- Notarization credentials live in the login keychain (notarytool
  profile), never in the repository or scripts.
- Each colleague's data (store, vault, Keychain key) is created on their
  own Mac; the app bundle carries no connections or secrets.
- First release (0.2.0, 2026-11-18): signed with the owner's Developer ID,
  notarized and stapled; a quarantined copy of the DMG is
  accepted by Gatekeeper as "Notarized Developer ID" and carries no
  entitlements. The Developer ID private key exists only in the release
  Mac's login keychain and is not exportable from the repository's point
  of view: nothing about it is stored in git.


## Addendum — 2026-11-20: RDP clipboard sharing and the graphics pipeline

Reviewed: everything new in 0.3.0. The clipboard channel (CLIPRDR), the
graphics pipeline with H.264 through VideoToolbox, the surface the core
paints into, the searchable credential picker, and the new testing aids.
The adversary in mind is a hostile or compromised RDP host. Method: a
read-through of the whole change set, tests for the properties claimed
below, `cargo clippy`, `cargo audit`.

Result: nothing was found that lets a host reach beyond what the feature
hands it. Three things were changed because of the review (marked
"review" below). What remains is the risk that comes with sharing a
clipboard at all; it is spelled out so it can be weighed.

**What a remote desktop can read from the Mac.** With View ▸ Remote
Desktop ▸ Share Clipboard on (the default), a session is told what the
Mac's clipboard holds only while its pane has the keyboard (key window of
the active app, first responder). Sessions in the background are told
nothing.

- *Text.* The announcement carries no content. The text is handed over
  when the host asks for it, and only while the clipboard still holds what
  was announced: something copied later in another app was never offered,
  and a request for it is refused. A host does not have to wait for the
  user to paste, though; it can ask the moment it is told. **Anything on
  the clipboard when you click into a remote desktop, and anything you
  copy while working in one, is readable by that host**, passwords copied
  from a password manager included. That is how every RDP client's
  clipboard works; Toolbox narrows it to the session in front.
- *Files.* When files or folders are on the clipboard the session
  announces a list of names and sizes. The host then asks for byte ranges
  by position in that list. It never supplies a path, so it cannot name a
  file that was not copied. Folders are walked without following links out
  of them; a copied link means its target. Names are rewritten to be
  plain Windows file names (no separators, no `..`, no device names), so a
  Mac file name cannot be read as a path on the other side, and no path on
  the Mac is sent. Limits: 5,000 entries and 32 levels per copy, 16 MiB
  per range, 8 ranges at a time. As with text, the host can read the
  offered files without anyone pasting.
- *Review:* a file is served only while its path still resolves to
  itself. If a link is put in the file's place, or in a folder above it,
  after the list was built, the request is refused. This matters for
  folders other people can write to, such as a network share.
- A host may lock a file list so a paste in progress survives the next
  copy. A locked list that is no longer on the clipboard is forgotten
  after 60 seconds without a read.
- macOS may ask once whether Toolbox may read Desktop, Documents or
  Downloads when a file from there is first offered. The purpose text
  says why.

**What a remote desktop can do to the Mac.** It can put text on the
Mac's clipboard while its pane has the keyboard, or the next time it has,
provided the Mac's clipboard did not change in between. Text only, at
most 32 MiB; nothing is written to disk or run. The residual risk is
paste-jacking: a compromised host can swap the clipboard just before you
paste somewhere else. Files and pictures from the host are not accepted.

**Protocol input.**
- *Review:* one message on the clipboard channel is limited to 64 MiB.
  IronRDP's default has no limit, and a host could have made the session
  buffer gigabytes.
- Graphics pipeline data is decoded by IronRDP in Rust (ClearCodec,
  RemoteFX Progressive, planar). H.264 goes to the system's VideoToolbox;
  no decoder library is bundled. The wrapper checks the geometry of every
  decoded picture before reading it, and tests feed it truncated and
  corrupted streams. A picture that fails to decode is dropped and the
  session carries on.
- *Review (found by a test):* the session advertised every bitmap codec
  IronRDP knew, including ones it was not built to decode. It now
  advertises RemoteFX only.
- The desktop lives in an IOSurface found by ID inside the app. Such
  surfaces are not global, so another process cannot look one up.
- Clipboard text is never logged, and the types that carry it are not
  printable.

**Unchanged, and worth knowing now that more flows over a session.** RDP
still accepts any server certificate. Network Level Authentication is
always required and ties the logon to the server's TLS key, so someone in
the middle who does not know the account's password cannot complete the
logon. Certificate checking per connection stays on the list.

**Testing aids.** `--assume-keyboard` drops the keyboard condition for
clipboard announcements and `--snapshot <dir>` writes pictures of the
app's windows. Both exist only as launch arguments, for checks that have
to run with the screen locked.

**Releases.** The binary of 0.2.0 contained about 1,100 source paths
under the build Mac's home folder. Release builds now rewrite them, and
`make release` stops if any are left in the app or its bundled library.

**Dependencies.** No new third-party crate ships: `ironrdp-cliprdr` and
`ironrdp-egfx` come from the IronRDP revision already pinned, and nothing
in C or C++ was added. `cargo audit` reports what it did before this
change set: the `rsa` advisory, the unmaintained crates, and a group of
"unsound" advisories for `heapless` published on 2026-11-18, reached
through the smart-card support of IronRDP's `sspi`, which Toolbox does
not use.

**Not verified.** None of this has run against a real Windows host yet.
The properties above are tested against the in-process IronRDP server
(67 Rust tests) and in the app against the local test server. If a host
misbehaves with the newer graphics, View ▸ Remote Desktop ▸ Fast Graphics
switches them off.


## Addendum — 2026-11-23: providers and their folders (0.3.1)

- **Finding.** The store accepted a provider whose folder already belonged
  to another provider. The sidebar shows a provider as its folder, one per
  folder, so the second had no node of its own: it could not be edited or
  deleted, while it kept refreshing on its timer, binding to the directory
  with the account stored for it, and listing every computer next to the
  first provider's copy. Nothing left the Mac that would not have anyway,
  but a stored account was in use with no place in the app to see or
  remove it.
- **Fixed.** The core refuses any save, move or folder rename that would
  put a provider in a folder another provider owns, and says which
  provider that is. The app asks the store before it writes the accounts
  typed into a provider, so a refused provider leaves no credential and no
  secret behind in the vault.
- **Existing stores.** A document that already has two providers in one
  folder is separated when opened. The folder stays with the provider it
  is named after, or else with the first; any other gets a folder of its
  own next to it, named after that provider (its name gains a 2, or the
  next free number, when the name leads to a folder in use or is a
  neighbouring provider's too), with what it generated and the accounts
  typed into it. A credential assigned to the shared folder is assigned to
  the new one as well, so a connection that inherited it resolves the same
  credential as before and none gains one it did not have. Records only
  change folder; nothing is deleted, vault ids stay the same and no secret
  is read. Deleting the provider from there removes its connections, its
  accounts and their secrets, as for any provider.
- **A provider's folder follows its name** (new in 0.3.1). The folder is
  the provider's location plus its name, set by the core on every save, so
  the tree cannot show one thing and the store hold another. A rename
  moves the folder with everything inside, credential assignments of the
  folder and its subfolders included: what a connection inherits does not
  change. Renaming into a folder that exists merges the two, as renaming a
  plain folder always did; an assignment on the moved folder then replaces
  the other folder's. A name cannot contain “/”.
- **Leftovers.** Deleting a provider now removes its folder when nothing
  else is in it, together with a credential assigned to that folder; until
  now the assignment stayed behind, invisible, and would have applied to
  the next folder created under that name. A refresh that ends after its
  provider was deleted adds nothing (it used to leave what it fetched in
  the store with no provider to remove it), and one that ends after a
  rename or move files its results where the provider is by then.
- **Sidebar state.** Which folders are open is kept in the app's
  preferences as a list of node ids: folder paths and provider ids, no
  hostnames from connections, no usernames, no secrets. A run against
  another store (`TOOLBOX_STORE_PATH`) keeps its own list.
- Tests: 72 Rust tests. The store's cover the refusals (new provider,
  new location, move, folder rename), the separation on open, the folder
  following the name, a store from an older version,
  the folder credential on delete, and refreshes that end after a rename
  or a delete.

## Addendum — 2026-11-24: shortcuts beside a remote desktop, sessions in tabs, local terminals (0.4.0)

Reviewed: the fix for keyboard shortcuts in a window that holds a live
remote desktop, the change that gives every session a tab of its own, and
the new local terminal pane. Nothing in the core that ships changed: no
protocol, vault or store code. (The SSH test server, built only with the
`test-support` feature, was mixing up connections that opened at the same
moment and no longer does.) Method: a read-through of the change set and of the
parts of SwiftTerm the local terminal relies on (its local-process view,
its clipboard hooks, its check of links), and runs against the local test
servers with the launch aids named below.

**Shortcuts pressed elsewhere in the window went to the remote desktop
(found, fixed).**

- Up to 0.3.1 a live RDP pane took every ⌘ shortcut pressed anywhere in
  its window, except the ones that manage panes and workspaces. AppKit
  offers a key equivalent to every view in the key window before the menu
  sees it, and the pane did not check that it had the keyboard.
- On the Mac: ⌘V, ⌘C, ⌘X, ⌘A and ⌘Z did nothing in the sidebar's filter
  while a remote desktop was live in the same window. This is what the
  owner reported as "I can only paste into the filter once": once, before
  the session.
- On the host: each of those shortcuts arrived as a press of its letter,
  with no modifier (the ⌘ key itself had gone to the field on the Mac) and
  no release, typed into whatever had the keyboard there. No clipboard
  content went with it. The clipboard is announced only while the pane has
  the keyboard, and that rule was not affected.
- Fixed: the pane takes a shortcut only while it is the first responder.
  SwiftTerm's and RoyalVNCKit's views already checked.
- `--demo-filter-paste <connection>` presses ⌘V the way the keyboard
  would, with the keyboard in the filter before and after the session
  opens and then in the session's pane, and logs where it went; the RDP
  test server counts the keys it receives. Before the fix the second paste
  never reached the field and the server counted a key. After it both
  pastes land, the server counts nothing until the pane has the keyboard,
  and then counts the one key that is the session's. With an SSH session
  the pastes landed before and after.

**Local terminals.** File ▸ New Local Terminal runs a shell on the Mac,
which the app could not do before.

- *What runs.* The login shell named in the user's account record
  (`/bin/zsh` when that is not an executable file), as a login shell, in
  the home folder, as the user. Nothing is elevated. The app is not
  sandboxed, so the shell can do what a shell in Terminal can.
- *What cannot start one.* Only the menu item, its shortcut and the
  toolbar button. There is no connection kind for it, so nothing in a
  store document names a program to run and a provider cannot generate
  one. Keep it that way unless stored commands get a review of their own:
  they would turn the store, and whatever a provider syncs into it, into
  something that executes. The testing aid that types into a terminal
  (`--demo-type`) is ignored unless the run names its own store in the
  environment.
- *Environment.* The app's own, without the `TOOLBOX_*` overrides of a
  test run, plus `TERM`, `COLORTERM`, `TERM_PROGRAM` and a UTF-8 `LANG`
  when no locale is set. The app never puts a secret into its environment
  (the vault key stays in the Keychain; secrets from the vault or
  1Password are handed to the core in memory at connect time), so the
  shell inherits none.
- *Reading the clipboard is refused.* SwiftTerm's local-process view
  answers a clipboard query (OSC 52 with `?`) with the clipboard's text.
  Left as it comes, anything that can print to the terminal could ask: a
  file shown with `cat`, a host at the other end of `ssh`. Toolbox puts a
  delegate in front of the view that refuses the query, as the SSH panes
  always have. Writing to the clipboard (OSC 52 with data) stays allowed,
  as in SSH panes; the residual risk is the same one, that output can
  replace what you are about to paste somewhere else. The newer clipboard
  protocol (OSC 5522) is answered as unsupported.
- *Links.* A click on a link in terminal output goes through SwiftTerm's
  check: web and mail links open; a local file or folder opens only if it
  exists and cannot run code; any other scheme asks first and shows the
  target; text with invisible characters is refused.
- *Closing.* Closing the pane hangs up the shell (SIGHUP, which a shell
  passes on to its jobs), then SIGTERM; SwiftTerm kills what is left when
  the pane is released. A program in the foreground is named in a question
  first. An idle shell closes without one, and background jobs end with it
  unasked, as they do when a Terminal window closes.
- *What stays behind.* Scrollback (10,000 lines) lives in memory and goes
  with the pane. Nothing is written to disk; SwiftTerm's host logging is
  not switched on.
- *Privacy prompts.* A program started in the terminal is Toolbox as far
  as macOS privacy is concerned. The first `ls ~/Documents` asks whether
  Toolbox may read Documents, and the purpose text now says that a local
  terminal is one of the reasons. The answer covers the whole app, which
  could already read those folders when asked to (file transfer, files
  pasted into a remote desktop).
- *Find.* ⌘F searches inside the process. ⌘E (Use Selection for Find)
  puts the selection on the system's find pasteboard, which other apps
  read, as it does in every Mac app.

**Sessions in tabs.**

- More windows, each with a sidebar; no new data flows. A new tab's
  sidebar starts with the filter, open folders, selection and scroll
  position of the one the session was opened from: the same information,
  in the same process.
- A tab is named after its sessions: connection names, and for a local
  terminal the folder it is in and the program in the foreground. Window
  titles show in the Window menu, in Mission Control and to anything
  allowed to list windows. Tabs used to be called "Workspace 1" unless
  renamed, with the names only in pane headers. Worth knowing when sharing
  a screen; renaming a tab replaces the automatic name.
- The clipboard rule for remote desktops is unchanged. With one session
  per tab, a desktop in another tab is in a window that is not the key
  window and is told nothing.
- A tab closes by itself only when no session is left in it. A session
  that failed keeps its pane, its message and its tab.

Not verified: a notarized release build of this change set (the checks ran
on debug builds, and on a copy signed ad hoc with the hardened runtime for
the local terminal alone). In a release build programs in the terminal
should be unable to script other apps or use the camera or microphone,
because the hardened runtime wants entitlements for those and the release
has none; that is what other terminal apps ran into, and it was not tried
here.

Tests: 72 Rust tests as before, none new, clippy clean. The app paths
above were run against the local test servers and read from logs,
`--snapshot` reports and screenshots.

## Addendum — 2026-11-24, later: updates over the air (0.5.0)

Reviewed: the updater. Sparkle 2.10.1 (MIT), how it is put into the bundle
and signed, what the app asks GitHub for and when, what has to hold before
an update is installed, where the update key lives, and the scripts that
sign and publish an update. The adversaries in mind are someone who
controls the GitHub repository or account the releases are on, or the
network between a user and GitHub; and the plain accident of a lost key.
Method: Sparkle's documentation and headers, and its source for what
happens when a signature fails; a read-through of the change set;
`tools/e2e/update-rehearsal.sh` (a whole update with a throwaway key and a
feed served from the same Mac); a local server that wrote down what a
check sends; and, once 0.5.0 was out, a relabelled copy of the release
build updating itself from the published feed (at the end).

**What goes out.** At first launch, then once a day while the app runs,
and on Toolbox ▸ Check for Updates…, the app sends one request for the
feed, `https://github.com/<owner>/Toolbox/releases/latest/download/appcast.xml`.
As recorded: the path, `User-Agent: Toolbox/<version> Sparkle/2.10.1`, and
the Mac's language setting in `Accept-Language`. No query, no identifier,
no cookie, no system profile (`SUEnableSystemProfiling` is left off).
GitHub also sees the IP address, as it does for any download. If there is
a newer version and the user agrees, a second request fetches the zip.
Toolbox ▸ Check for Updates Automatically stops the daily request.

**What has to hold before anything is installed.** Two signatures, both
made with the update key, an EdDSA (ed25519) key whose public half is in
the app's Info.plist (`SUPublicEDKey`) and so under the app's own code
signature. For each of the two, Sparkle keeps one exception, so that a
developer who loses the key is not cut off from the copies in use. The
exceptions are in its source (`SUAppcastDriver.m`, `AppInstaller.m`,
`SUUpdateValidator.m`, `SUCodeSigningVerifier.m`). The first version of
this addendum, written from the documentation, did not know them; see the
correction at the end.

- *The feed* (`SURequireSignedFeed`). A feed changed after it was signed
  is refused whole ("The update feed is improperly signed"): no version in
  it is offered, its notes and links are not shown, and the archive it
  names is not downloaded. *The exception:* a copy that has seen no good
  feed for 20 days, counted from the first one it refused (the date is in
  its preferences as `SUInitialFailedFeedSigningValidationDate`, and one
  feed that verifies clears it), reads the feed from then on, with
  restrictions. Release notes and links in it are dropped, a version
  string is cut off a few characters after its first letter (so that no
  message rides in one), nothing in it can be marked critical or
  information-only, only an app archive counts, and nothing is downloaded
  before the user has agreed in the update window, also in a copy that is
  set to install updates by itself. The rule for the archive is not
  relaxed by any of this.
- *The archive*, checked before it is unpacked
  (`SUVerifyUpdateBeforeExtraction`). An archive with four bytes changed,
  same name and length, is found and downloaded and then refused ("The
  update is improperly signed"); nothing is installed. *The exception:* an
  archive that fails this check is still taken if the file itself carries
  an Apple code signature from a Developer ID Application certificate of
  the team that signed the installed app. A zip cannot carry one. A signed
  disk image does, and every release's disk image is signed that way. The
  app inside must then hold a public key that the archive's EdDSA
  signature does verify against, and its own code signature must be valid.
- A version older than the running one is never installed, whoever signed
  it (the installer refuses "updates that downgrade").

So two keys can get an update installed: the update key, and the Developer
ID's private key by way of the two exceptions together.

The rehearsal checks a good update (the old copy replaced itself, and the
result's code signature verifies), an up-to-date copy being offered
nothing, both refusals, each for its reason, and the 20-day exception:
with the date moved back by hand the altered feed is read, and nothing is
downloaded or installed although the copy is set to install without
asking. In a picture of that state the update window names the version,
shows no notes and asks. Not tried, and taken from the source: what
follows Install Update there, and the archive exception.

**What someone who controls the GitHub account can do.** Withhold: delete
the feed or the release, or put an old feed back (a version that is not
newer than the running one is not installed). That keeps users on what
they have; nothing tells them. Replace the disk image on the Releases
page: that reaches people who download by hand, who are protected by
Gatekeeper and notarization as before, not by this. Put a feed of their
own there: for 20 days every check ends in the error above; after that,
copies offer whatever version it names, without notes, and a user who
agrees downloads what it points at. That request tells the server it
points at the user's IP address, and the download is then refused unless
the owner signed it, which makes it a real release and never an older
one. What they cannot do without one of the two private keys is make an
installed copy install anything else, or show notes and links of their
choosing.

**The update key.**

- The private half is in the login keychain of the Mac that makes
  releases: a generic password for "https://sparkle-project.org", account
  `toolbox-update-key`, made by Sparkle's `generate_keys`. It is not in the
  repository and no script writes it anywhere. The scripts do not read it
  either: `generate_appcast` does (macOS asks once per Mac whether that
  tool may), and `make release` only asks `generate_keys` for the public
  half.
- `make release` refuses to go on when the key in the keychain is not the
  one the app trusts, and afterwards checks the signature it got against
  the key inside the built app, independently of Sparkle's tools. `make
  publish` refuses a release without a feed, or with a feed written for
  another archive: a release like that would stop updates for everyone
  without a sign.
- *Stolen:* it is of use only together with a way to put files where
  copies look, which is the GitHub account. With both, code can be sent to
  every installed copy. It deserves the care the Developer ID key gets.
  That key is the other one that can do it: with the GitHub account and
  the Developer ID's private key, a feed of the attacker's own is read
  after 20 days, and a disk image signed with the Developer ID passes.
  The difference is the wait, and that the user is asked first and shown
  no notes. Both private keys are in the same login keychain.
- *Lost:* updates stop, and there is a way back, slow and not tried here.
  A new key pair; then a release whose update archive is the signed disk
  image and not the zip (`release.sh` would have to hand
  `generate_appcast` the image), with the new public key in the app, and
  the feed and the image signed with the new key. Copies in use refuse
  that feed for 20 days, then offer the version without notes, and take
  the image on its Developer ID signature. Whoever does not want to wait
  downloads by hand. A copy of the key avoids all of it; the owner was
  asked to keep one.
- The 20 days are `SUSignedFeedFailureExpirationInterval` in the
  Info.plist, in seconds; 0 means a badly signed feed is never read. It
  is not set, so Sparkle's default holds: with 0 a lost key would be
  final, and what the default lets through still needs one of the two
  keys.
- `TOOLBOX_UPDATE_KEY_FILE` lets a release take the key from a file; such
  a file is exactly as safe as wherever it is kept.

**In the bundle.** Sparkle.framework and its two helper programs
(Autoupdate, Updater.app), signed like everything else in the app, each by
itself and from the inside out as Sparkle's documentation asks. `make
release` now checks every executable in the bundle for the hardened
runtime and a secure timestamp. Sparkle's two XPC services exist for
sandboxed apps; this app is not one, so they are left out, and with them
the only entitlement Sparkle ships.

- The installer runs as the user and swaps the bundle once the app has
  quit. Where the user cannot write to the folder the app is in, Sparkle
  asks macOS for an administrator's authorization; that is its documented
  behaviour and was not tried here.
- Release notes come from the signed feed as Markdown. JavaScript in
  release notes is off, which is Sparkle's default and was left alone.

**Test runs.** An instance started against a store named in the
environment does not look for updates, so a test copy is never offered the
real release, and only such an instance honours `--updater-feed`. The
rehearsal's copies have a bundle identifier of their own (their own
preferences), trust a key made for that run and, unlike the real app, may
load plain HTTP from 127.0.0.1. The rehearsal removes those preferences
before and after a run: the date the 20 days are counted from is kept in
them, and an earlier run must not decide a later one.

**The feed's address is in every copy.** If the repository or the account
is renamed, old copies keep updating only through GitHub's redirect, for
as long as the old name stays unused. Someone who took the old name could
not send updates (no key) but could stop them. Ship a build with the new
address before a rename.

Not verified: an update between two published releases (it needs the
release after 0.5.0; how near the day of the release came is below), an
update of a copy in a folder the user cannot write to, what follows
Install Update for a feed read under the 20-day exception, and the way
back from a lost key.

**After the release, the same day.** 0.5.0 was published, and two things
were added to this addendum.

*Seen:* the files on the release are the ones that were built and
notarized, byte for byte, and the feed served at
`releases/latest/download/appcast.xml` is the signed one. A copy of the
release build, relabelled 0.4.9 with a bundle identifier of its own and
signed again, was then pointed at that feed with the real public key in
it. It found 0.5.0, downloaded the published zip, verified it, and after
it quit the copy on disk was the published app, file for file, its
signature valid and its notarization ticket in place. Only the old copy's
version was made up.

*Corrected:* as first written, and as the owner was first told, this
addendum said that only the update key can get an update installed, and
that a lost key ends updates for good, "because archives are verified
before unpacking, the app's Apple signature cannot stand in for a new
key". Sparkle 2.10 has it the other way round: verifying before unpacking
is what brings in the Developer ID check of the archive file, and the
20-day rule for feeds exists for the same case. A preference a test copy
left behind gave it away (`SUInitialFailedFeedSigningValidationDate`).
The text above is the corrected one. Nothing in the app changed for it:
the release always behaved this way, and the description did not match.

## Addendum — 2026-12-02: the remote desktop's pointer

Reviewed: the Mac's cursor taking the shape a remote desktop gives its
pointer (`RdpPointer` in `rdp.rs`, the pointer part of `RdpSessionView`).
The adversary in mind is a hostile or compromised RDP host, as before.
Method: a read-through of the change and of the IronRDP code it switches
on, tests for the bounds claimed below, `cargo clippy`.

**What is new for a host.** Until now every pointer message from a host
was dropped unread. Now IronRDP decodes them (colour, new and large
pointer updates, and the cache of shapes they name), and the result goes
to the app as a picture with a hot spot, or as "the standard arrow" or
"no pointer". The app makes an `NSCursor` of it and shows it while the
mouse is over that session's pane, in the key window of the active app.
Outside the pane the cursor is AppKit's again: a host has no say over
the cursor anywhere else, and no say over where the pointer is (a
message that moves the pointer is ignored).

**Bounds.** A picture is passed on only if it is at most 384 pixels a
side (the most this client tells a server it takes) and its pixel data
is exactly width × height × 4 bytes; anything else shows the standard
arrow, and the app checks the same before it builds the image. A hot
spot outside the picture is brought to its edge. A shape of no size
counts as "no pointer". Changes are passed to the main thread one at a
time, latest only, so a host that sends them faster than the app takes
them costs one cursor per turn of the main thread and no more.

**What a host can still do with it.** Hide the pointer over its own
pane, or show a misleading one there (an arrow drawn away from its hot
spot, a shape as large as 384 pixels that covers part of the desktop it
is itself drawing). Both end at the edge of the pane, and a host that is
hostile already controls everything inside it.

**Not bounded here.** IronRDP decodes a pointer before this code sees
its size, and does not limit the size itself: a large pointer update of
a few megabytes at one bit per pixel decodes to a hundred megabytes or
more before it is refused here. That is one short-lived allocation per
message, from a host the user chose to connect to, and it ends there
(nothing of it reaches the app). Written down so it can be weighed; the
limit belongs in the decoder, and this project does not patch IronRDP.

Not verified: any of it against a real Windows host (which shapes it
sends at which sizes, and how the inverting pointers Windows still uses
for text look once IronRDP has turned their inverted pixels into a
black-and-white pattern).

## Addendum — 2026-12-03: the first update between two published releases (0.5.1)

Nothing in the updater changed for 0.5.1; this records what the 0.5.0
addendum lists as not verified and could not be seen before a second
release existed.

*Seen, before publishing:* the rehearsal's five checks against the
notarized 0.5.1 build (an update installed; nothing offered to the
updated copy; an altered archive and an altered feed each refused as
improperly signed; the same feed 21 days on read with restrictions and
nothing downloaded). The 0.5.1 bundle carries the feed address and the
public key that 0.5.0 carries, asks for a signed feed and for
verification before extraction, has no entitlements and no XPC services.

*Seen, after publishing:* the app from the published 0.5.0 archive
(checked against that release's `SHA256SUMS`) read the real feed and took
0.5.1. One thing about that copy was not as published: its bundle
identifier, so that its preferences were not the user's own, which means
it was signed again. Its code, its version, its Sparkle and the key it
trusts were 0.5.0's. It ran in the background against the test fixture
with `--updater-feed` naming the real feed. It found 0.5.1, downloaded
the published zip, verified it, and after it quit the copy on disk was
the published app: the same files as in the zip byte for byte, its
signature valid, its notarization ticket in place, accepted by Gatekeeper
as "Notarized Developer ID".

Still not verified: the update taken by a copy installed in
`/Applications` and by clicks (the update window, Install Update, the
restart), an update of a copy in a folder the user cannot write to, what
follows Install Update for a feed read under the 20-day exception, and
the way back from a lost key.

## Addendum — 2026-12-03, later: showing stored passwords, the clipboard's log, the ⌘ key in a remote desktop

Three changes made together. Nothing here is released yet.

### Showing a stored password

A password the user typed into Toolbox can now be read back in the editor
it was typed into: a vault credential's password and key passphrase, the
password of a connection with its own username and password (any type),
and the password of an account typed into an Active Directory provider. A
stored private key is still never shown, and a credential kept in
1Password has no secret in Toolbox to show.

*Before:* the vault is opened once per launch (Touch ID or the login
password) and stays open. Someone at an unattended, unlocked Mac with
Toolbox running could connect to every host, and could not read a single
password: no path in the app led from the vault to the screen.

*Now there is one, behind its own question.* `VaultManager.secretToShow`
is the only way a stored secret reaches a field. It asks for the owner
(`deviceOwnerAuthentication`, the same check as for the vault) every time
it is called, also while the vault is open. When the vault is still
locked, opening it is that question, and it is not asked twice. The
system's dialog names what is about to be shown. Cancelling leaves the
field as it was.

- Until the question is answered the field holds nothing: the dots are a
  placeholder, always eight, and say nothing about the length.
- The secret is in the field only while it is on show. Hiding it takes it
  out again (the field goes back to "blank keeps what is stored"), so
  showing it once more asks once more. Closing the editor discards it.
  Like every secret the app handles, it is an ordinary string in memory
  until then and is not wiped.
- Saving while a stored password is on show writes the same password
  back. Nothing else about saving changed.
- With "Require Touch ID to Unlock Vault" switched off, showing a password
  asks nothing, as opening the vault asks nothing. That switch already
  meant "whoever is at this Mac may use the vault"; it now also means they
  may read it. Its menu title does not say so.
- What is on show is on the screen: a screen recording, a shared screen or
  someone looking on sees it, and it can be copied out of the field like
  any text.

The testing aids for this (`--demo-secrets`, `-demoShowSecrets`,
`-demoHideSecrets`) do nothing in a run against the user's own store, and
show a secret by the same call the eye makes.

Not verified: the question itself. The reveal was seen, in all three
editors, with the requirement switched off for the run (as every
unattended check is run); nobody was at the Mac to answer Touch ID, so
that a password stays hidden until it is answered, and that it is asked
again with the vault open, rest on reading `secretToShow`, not on a run.

### The clipboard's log

`~/Library/Logs/Toolbox/remote-desktop-clipboard.log` records what
happens between the Mac's clipboard and remote desktops, with the time of
each step, so that a paste that did not arrive can be explained
afterwards. It is always on. The file is readable by the user only
(0600), is replaced by a fresh one past half a megabyte (one previous file
is kept), and is shown by View ▸ Remote Desktop ▸ Show Clipboard Log.

*What a line can hold:* fixed words; the number of a session (a counter
that starts over at every launch, not a host); the numbers of clipboard
formats a host announced (the first sixteen); how many files or folders
were offered; the Mac's clipboard change counter; how often a host
refused; which of the five ⌘ shortcuts was turned into a Control shortcut;
and, where an operation failed, the protocol library's description of the
failure.

*What it never holds:* text from either clipboard, the length of any text,
the name or size of a file, the name or address of a host, a username.
Format names are left out on purpose: a host chooses them, and they would
be its way to write into this file. The core's lines are written in one
place (`ClipboardSync` in `rdp.rs`); one test compares them word for word
for a whole exchange, and another checks at the end of a real session
that nothing that was copied appears in them.

*What is new on disk:* a record of when the clipboard was used in remote
desktop sessions and in which direction. There was none before.

### Announcements a host refuses

A host may answer the announcement of the Mac's clipboard with a refusal
when it cannot take one at that moment. That used to end there: the host
had not taken the offer, the Mac's clipboard had not changed, so nothing
announced it again, and a paste on the host produced whatever was there
before. And a refusal of the first announcement of a session left the
channel closed for the whole session, in both directions.

Now the same announcement is repeated: after 1, 2, 4, 8 and 16 seconds
for an offer, after which the user is told; for the first one of a
session at most every 30 seconds for as long as the session lasts. A
host that restarts its side of the channel is told what stands, where it
used to be told that the Mac's clipboard was empty.

This repeats what was already said and says nothing new: the same
formats, and for files the same list. What a host can ask for and gets is
unchanged (the 2026-11-20 addendum): text only while the Mac's clipboard
still holds what was announced, files only by their position in the list.
A host can make the client repeat itself, a few small messages at a time,
and that is all it gains.

### The ⌘ key

⌘C, ⌘X, ⌘V, ⌘A and ⌘Z in a remote desktop are sent as Control with the
same key (View ▸ Remote Desktop has the switch). Until now ⌘ was the
Windows key in every combination, so ⌘V was Windows+V and did not paste.
This changes what the user's keystroke does on the host, not what the
host can reach: a paste hands over only what was announced while the pane
had the keyboard, as before.

The Windows key is no longer sent the moment ⌘ goes down. It goes down
when ⌘ is pressed with another key or a click, is tapped when ⌘ comes up
alone, and is not sent at all for the five shortcuts or for one the Mac
keeps (⌘W, ⌘T and the like, which used to open the host's Start menu as
a side effect). When the pane loses the keyboard, every key the host
holds down is released. Before, a key whose release went to another
window stayed down on the host, and a Windows or Control key left down
there turns whatever is typed next into shortcuts.

Not verified: any of the three against a real Windows host. The clipboard
fault that started this (text copied on the Mac does not paste on the
host) was not reproduced against the test server, and its cause on the
host is not known. The changes above mend faults found while looking for
it, each of which would produce it on a host that behaves a certain way,
and the log is there to show which it is, or that it is none of them.

## Addendum — 2026-12-04: reconnecting a session

A session can be connected again in its pane (the menu of the strip above
it, Pane ▸ Reconnect, and a right-click anywhere in a pane whose session
is over). Three things about it concern this review.

*Credentials are found again, not kept.* A reconnect goes through the
resolver a first connect goes through, for the connection as it is saved
at that moment: a vault credential is read from the vault (open for the
launch, so nothing is asked), a 1Password item is fetched with `op`, and
a connection that asks every time asks again. No pane holds a credential
for the purpose. The change goes the other way: a pane whose session has
ended used to keep the password or key it had connected with until it was
closed, and now lets go of it when the session ends.

*What Reconnect can reach.* On a host that has locked, a new connection
signs in and lands on the desktop, where the lock screen would have asked
for the password. That is the point of it, and it is what opening the
connection from the sidebar already did: whoever is at the Mac with the
vault open can do either. The host's lock guards the host's own console
and connections that come without credentials; it never guarded against
the holder of the stored ones.

*What a host can say.* A remote desktop that its host ends now stays on
screen with the host's reason, where its tab used to close. The reason is
never the host's own text: the host sends a number, and what is shown is
the protocol library's sentence for it; a number the library does not
know is a failed session, with the library's error. The clipboard's log
gets "session: ended by the host" with no reason at all. Whether a pane
closes by itself is the host's to decide as it always was (it closes on
the code for a sign-out, on an older host's "the user asked", and for an
SSH shell that the host reports as ended); a host that keeps a pane open
gains nothing by it.

An SSH connection that goes away with the shell still running is now
reported as lost and its pane kept, where it used to be taken for a
logout. Before a reconnect the terminal is sent a fixed sequence that
switches off what a program in the old session may have left on (the
other screen, mouse reports, bracketed paste); nothing of the old session
decides what is sent.

A tab dragged out of the bar becomes a window of its sessions only. That
changes what is drawn around a session and nothing about the session.

Not verified: any of it against a real host. Which reason Windows gives
for which end, and so which ends leave the pane and which close it, is
tested against IronRDP's server only.
