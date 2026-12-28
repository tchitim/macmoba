# Changelog

## 3.24

**⚠️ Macros with "Press Return after sending" now run immediately.**

Pressing ⌃⌘1 to ⌃⌘9, or choosing the macro from the menu, runs the
command at once. Until now it could stop at the prompt and wait for you
to press Return yourself. Check your macros before you use them, and
untick the option on any command you want to look at first. The question
before a macro runs on several sessions is still there.

**Macros go where you expect.**

- **A macro goes to the pane you are in.** With a local shell anywhere
  in the tab, it used to go to that shell instead. A remote desktop or
  web pane is never typed into; MacMoba says it needs a terminal.
- **A macro of several lines without "Press Return" always asks first.**
  Every line but the last runs as soon as it is sent. The question lists
  which lines run and which one waits.
- If the sessions change while MacMoba is asking, for example because
  one disconnects, the macro is cancelled instead of sent.

**MultiExec only reaches the sessions you chose.**

- **A terminal opened while MultiExec is on starts outside the group.**
  It shows an orange antenna; click it to include that terminal.
- **Typing in a pane you took out of the group stays in that pane.** It
  used to go to the whole group as well.
- **Mouse movements and automatic replies are no longer broadcast.**
  They showed up in the other panes as text like `35;41;24M`, for
  example after reconnecting to tmux.
- **⇧⌘B and the menu now arrange the panes in a grid**, as the toolbar
  button does.
- **Panes no longer disappear when MultiExec is turned on.** Local
  shells, remote desktops and web pages sharing a tab with a terminal
  vanished from the window while still connected.
- Locking the vault turns MultiExec off.

**Notes and tags in the Inspector are no longer lost.**

- Text typed just before switching to another session, locking the
  vault, closing the window or quitting is now saved.
- An old draft no longer overwrites changes made with Edit….

## 3.23

- **The app no longer freezes while a terminal is scrolling.** Drawing
  a terminal and updating its contents could end up waiting for each
  other, and MacMoba then stopped responding until it was force quit.
  Dragging a selection past the edge of a pane while output was still
  arriving could set it off.

## 3.22

- **Pasting a file from an RDP session no longer waits forever.** If the
  server stops answering part-way through a file, the paste now fails
  after 30 seconds instead of hanging, and the next one can start.

## 3.21

- **Port forwards no longer fill memory on a slow link.** A forward read
  data as fast as it arrived and held whatever the other side had not
  taken yet, a whole large file if need be. It now waits for room, which
  slows the sender instead. Local, remote and dynamic forwards alike.
- **Pasting files from an RDP session keeps working after failed
  requests.** A request that could not be sent kept its place in a list
  of 32, and after 32 of them no file could be pasted from that
  connection.

## 3.20

**Three ways to lose data are closed.**

- **SFTP downloads from servers that send small pieces are complete.**
  Some NAS and appliance servers return less than was asked for in one
  read. MacMoba skipped the part left out, so the file had the right
  size and the wrong contents, and the transfer still showed as done.
  OpenSSH servers were not affected.
- **FTP transfers no longer mix with each other.** Dropping several
  files at once, or opening a folder during a transfer, could give one
  operation another's answer, or write a file under the wrong name.
  Operations now run one at a time. Cancelling a transfer reconnects.
- **Saving the vault can no longer lose it.** The old file was deleted
  before the new one was put in place. A crash between the two left no
  vault, and creating a new one erased the saved copy. The new file now
  replaces the old one in a single step.

## 3.19

**A crash after days of use is fixed.**

- **MacMoba no longer quits when a file panel has been open a long
  time.** The file panel kept everything the server had ever sent it.
  Memory grew for as long as the connection stayed open, and once one
  connection had received 4 GB the app crashed. Data is now released as
  soon as it has been read.

## 3.18

**tmux stays at the size of its pane.**

- **The cause of tmux drawing into a corner is fixed.** MacMoba told the
  remote how many rows and columns the terminal had, but not its size in
  pixels. tmux treats that as a terminal it has to question, and asked
  for the size again after every resize. An answer that arrived after a
  newer resize left tmux at the old size. The pixel size is now sent, as
  Terminal and iTerm do, and tmux no longer asks.
- The terminal no longer answers a remote program's "how big are you?"
  with rows and columns. The remote reads those from the connection,
  which is the copy MacMoba keeps correct. Serial sessions still answer.
- The size is sent again every ten seconds, so one that failed to arrive
  is corrected without resizing the window.
- 3.15 and 3.17 tried to correct the answer instead. That did not work
  and is removed.

## 3.17

**tmux no longer gets stuck small when a background tab is first shown.**

- A tab that connected in the background answered tmux's size question
  while it was still being laid out, then sent its real size a moment
  later. tmux could read the old answer last and stay at the small size,
  drawing in the top-left corner. After a resize that follows an answer
  closely, the terminal now sends its size again, so the right one is
  what tmux reads last.

## 3.16

**Sorting by date shows the newest item first, folder or file.**

- Date sorts used to list every folder above every file, so a file saved
  a minute ago could sit below year-old folders. Folders and files are now
  mixed by date. Name, size and kind sorts still put folders first.

## 3.15

**tmux no longer draws into a corner after a resize.**

- **The terminal's answer to "how big are you?" now matches the size it
  gave the remote.** tmux asks the terminal for its size as well as reading
  it from the connection, and trusts the answer. An answer sent during a
  resize could carry the old size. tmux then drew into the top-left corner
  of the pane until the window was resized by hand. This is the bug that
  3.10 to 3.13 went after in the wrong place.

## 3.14

**Paste goes to the pane you are typing in.**

- **⌘V and ⌘C follow the keyboard in a split window.** A paste used to land
  in the top pane even while the bottom one was active, and a copy could
  take the top pane's selection.

## 3.13

**More information for the terminal that stays too small.**

- **Terminal sizes are written to the system log.** Each layer's size, from
  the window down to the terminal's grid, is logged whenever one changes.
  This should show where the size gets stuck when a restored tab keeps
  drawing in a corner. It doesn't fix that problem yet.
- **The terminal is refitted in one more case:** when the view holding it
  has fallen out of step with its pane.

## 3.12

**A terminal stuck smaller than its pane now grows back.**

- **The terminal is checked against its pane, not only the remote against
  the terminal.** A tab restored at launch could keep the grid of a view
  that had not been laid out yet, about 99×35, with the rest of the pane
  left black. 3.11 made sure the remote agreed with the terminal, and the
  two did agree. Now, when the terminal and its pane disagree for a couple
  of seconds, the terminal is laid out again and refitted, and the remote
  follows.

## 3.11

**A terminal left at the wrong size now corrects itself.**

- **The size is watched for as long as a session is connected.** 3.10 only
  checked it right after a connect or a resize. A pane that reconnected
  before it had been laid out could still be left believing it was 80×24 or
  some other old size, and tmux drew into a corner of it until the window
  was resized by hand. The pane now compares the two every couple of
  seconds and fixes a difference that has stayed put, leaving a resize in
  progress alone.

## 3.10

**A reconnected terminal no longer draws into a corner of its pane.**

- **The remote is kept at the terminal's real size.** After the Mac woke, a
  session could come back believing the pane was the size it had on the
  laptop's own display, while the window was already back on the external
  one. A full-screen program — tmux, most visibly — then drew into the top
  left corner until the window was resized by hand. The size is now checked
  against the terminal shortly after every connect and every resize, and
  corrected when the two disagree.
- **A size change during a reconnect is not lost.** It used to be sent to the
  connection that was being replaced.

## 3.9

**Faster uploads, and file panels that repair themselves.**

- **Uploads over SFTP are pipelined.** Downloads already sent a window of
  requests at a time; uploads still waited for the server after every 32 KB.
  On a link with any latency — a VPN, a jump host — that made an upload
  several times slower than the download of the same file.
- **A lost connection is replaced in the background.** 3.8 reconnected on the
  click that found the connection gone. Both file panels now reconnect as
  soon as it goes, trying a few times because a Mac that has just woken has
  no network for the first moments, and come back to the folder you were in.
- **The single-pane browser recovers fully.** Rename, delete, upload,
  download and edit-and-save all work again after a drop, not only the
  listing.
- **FTP notices a dropped connection.** FTP servers close an idle control
  connection after a few minutes. The panel now reconnects and asks again
  instead of showing the failure.
- **A server that drops every new connection gets a message, not a loop.**
  A connection lost within ten seconds of being made is not retried
  automatically; there is a Reconnect button instead.

Also: swift-nio 2.105, swift-nio-ssh 0.15.2 and Sparkle 2.10.1.

## 3.8

**A file panel that has been open a while no longer goes dead.**

- **Lost connections are noticed.** The SFTP connection behind a file panel
  could die quietly — sleep, a Wi-Fi change, an idle timeout somewhere in
  between — and the panel then stopped answering, with nothing to say why,
  while the terminal beside it carried on. It now pings while idle and treats
  30 seconds of silence as a lost connection.
- **The panel reconnects by itself.** Listing, renaming, deleting, uploading,
  downloading and syncing all reconnect first if the connection has gone, and
  stay in the folder you were in.
- **Errors in the two-pane transfer view are shown.** A listing that failed
  used to leave an empty table, indistinguishable from an empty folder. There
  is now a message under the pane, and a Reconnect button when reconnecting
  did not work.

## 3.7

A security release. Nothing new to learn, but a few things behave differently
— those come first.

**What you may notice.**

- **`macmoba send` needs the typing setting.** "Allow agents and scripts to
  type into terminals" (Settings ▸ General) used to gate only the MCP
  `send_text` tool, keyed on a marker the caller chose to send. It now covers
  every client of the control socket, so a script that calls `macmoba send`
  stops working until you turn the setting on. A second switch, on by default,
  turns off reading screens and opening tabs from outside the app.
- **Downloads are quarantined.** Files that arrive over SFTP, FTP, ZMODEM or
  the RDP clipboard carry the macOS quarantine mark, so Gatekeeper checks an
  app or script the first time you open it from Finder.
- **New vaults need a master password of 8 characters or more.** Existing
  vaults are untouched.
- **Text a remote program put on the clipboard is confirmed before a
  multi-line paste**, even with the paste warning off. "Let remote programs
  set the clipboard" (Settings ▸ Terminal ▸ Copy & paste) turns OSC 52 writes
  off altogether.
- **A changed RDP certificate defaults to Cancel.** Connecting takes a
  deliberate click on Connect Anyway.
- **`macmoba open-url` opens only http and https addresses.**
- **Touch ID unlock starts off** on a new setup, since it keeps the master
  password in the login keychain. If you already use it, it stays on.

**Links and listings from the far end are no longer trusted.**

- A password inside a clicked `ssh://`-style link is only ever a literal. A
  `cmd:` or `op://` reference there used to be honoured, which let a link run
  a command on your Mac; it is now dropped.
- A session opened from a link does not share the clipboard.
- A server can no longer steer where a download lands: SFTP and FTP listing
  entries that are not a single file name (`../../.zshenv`, `/etc/x`) are dropped.
- "Follow (tail -f)" refuses a file whose name holds control characters, and
  a `%token%` in a file name is no longer expanded into the command.
- A ZMODEM sender announcing a negative size no longer stops the app.
- FTP commands containing a line break are refused, and folder upload skips
  symlinks, as SFTP already did.
- SFTP packets over 4 MiB close the channel instead of being buffered, and an
  oversized RDP clipboard image is rejected instead of trusted.

**Remote desktops.**

- **Share clipboard**, per RDP and VNC session, on by default. Turn it off for
  a computer you do not trust: it then neither reads this Mac's clipboard nor
  replaces it.
- RDP with security set to Negotiate no longer falls back to the legacy RDP
  security layer.

**X11 forwarding hides your real cookie.** The remote side is given a stand-in
cookie, swapped for the real one only on connections that present it — as
`ssh -X` does.

**Vault and secrets.**

- **Lock the vault when the screen locks or the Mac sleeps** (Settings ▸
  General ▸ Vault). Off by default, because locking disconnects every session.
- An expect step that waits longer than 60 seconds disarms the sequence, so a
  password is not sent to a prompt that turns up much later.
- "Export Without Passwords" now also leaves out expect-sequence answers, and
  says which free text (on-connect commands, macros) still goes into the
  readable file before writing it.

**Housekeeping.**

- Temporary copies made by Quick Look, Edit Locally and RDP file paste are
  removed when you are done or at quit, and leftovers older than a day are
  swept at launch.
- The `ghosttyDebugLog` trace switches itself off after 24 hours, masks typed
  ASCII and clipboard text, and writes its files readable only by you.
- `macmoba hooks install` writes the command as a quoted absolute path.
- The build scripts check what they download: CMake, protobuf and mosh
  against pinned SHA-256 values, FreeRDP against the commit behind its tag.

## 3.6

**Batch Run.** Tools ▸ Batch Run picks any number of saved SSH sessions —
whole folders at once, and it remembers your last selection — takes a command,
and runs it on all of them, up to four hosts in parallel. Each host shows a
live status (queued, running, ok, failed) with its output a click away, and you
can cancel a run in progress. Each host is reached over its own jump chain,
credentials, and host-key checks, exactly as a normal connect would.

Every run is written to `~/Documents/MacMoba Logs/batch/<timestamp>.md` —
append-only, one file per run, so the folder is a history you can go back
through. The report records each host by **name**, not id, so a report still
reads correctly after the session it named has been deleted. A run owns the
command and the selection, never the machines themselves.

## 3.5.2

**tmux is found even when it is not on the default PATH.** Turning on "Run
inside tmux" did nothing on many servers: SSH runs the launch command in a
non-login shell whose PATH is the bare system default, so a tmux installed by
Homebrew (`/opt/homebrew/bin`, `/usr/local/bin`) was invisible to the probe and
the session quietly fell back to a plain shell — tmux looked broken though it
was installed, and a chosen session name never attached. The probe now runs
through a login shell, so your profile has set PATH before "is tmux installed?"
is asked.

The session name matches **exactly**. To join a session you started by hand,
the name in the field must equal the session's name in `tmux ls` — so a session
made with `tmux new -s work` (named `work`) is joined by typing `work`, but one
made with `tmux new -t work` (grouped, which tmux names `work-2`) is not: it
needs `work-2`, or rename it with `tmux rename-session`. A name that matches
nothing opens a new, separate session rather than attaching.

## 3.5.1

**Choose which tmux session to attach to.** "Run inside tmux" now has a
session-name field. Leave it blank and MacMoba picks a stable name of its own,
as before; type a name to join a session you started by hand on the server
(`tmux new -s work` → type `work`). Two MacMoba sessions pointed at the same
name share one tmux session.

## 3.5

**tmux, as a per-session option.** Turn on "Run inside tmux" in an SSH
session's editor and the shell launches with `tmux new-session -A -s …`, so a
dropped connection reattaches to the same session instead of starting over —
your editor still open, your build still scrolling. If the remote has no tmux
it falls back to a normal shell, so nothing breaks by turning it on. Mosh
survives losing the network; tmux survives losing the app.

**Follow a remote log from the file browser.** Right-click a file in an SFTP
browser and choose "Follow (tail -f)": a new terminal opens on the same host,
already tailing it. The thing an infrastructure user does by hand every day,
as one menu item.

## 3.4

**MacMoba is an MCP server now.** `claude mcp add macmoba -- macmoba mcp` and
Claude Code can list your tabs, read a terminal's screen, open saved sessions
and web tabs, and raise notifications — as tools, not shell-outs. It is the
same control socket the CLI has always spoken, with an MCP front on it.

Typing is different from reading: `send_text` acts as you at a shell, so it
stays disabled until you enable **Allow agents to type into terminals** in
Settings. The gate lives in the app at the socket — every client crosses it
there, so it cannot be skipped by talking to the socket directly.

**Performance now has budgets, not adjectives.** `./measure.sh` times a
release build from launch to control-ready, round-trips the control channel,
and reads idle memory; the numbers and their budgets live in STATUS.md, so a
regression is an event rather than a drift.

## 3.3

**A file panel shown again now re-lists, instead of showing what it saw last
time.** Reverting a VM snapshot underneath one left the old files on screen,
looking current, with nothing to say they were not. Both the two-pane transfer
panel and the file browser connected once and then kept that listing for as
long as the connection lasted.

**A listing that fails to load now clears.** It used to leave the previous rows
in place, so a panel that had lost its connection went on looking live. Stale
rows are worse than none: they name files that may be gone, and acting on one
fails in a way that reads as MacMoba being broken rather than the listing being
old.

## 3.2

**Switching away from a terminal tab and back no longer empties it.** In a
libghostty pane the screen and its scrollback were lost — the connection stayed
up, the title stayed right, and everything that had scrolled past was gone.

The pane's view was being rebuilt from scratch every time SwiftUI remounted it,
and switching tabs is a remount. A new view means a new terminal surface, and a
new surface starts empty. The view is now created once and kept for the life of
the pane, which is where the screen actually lives.

## 3.1

**A terminal that had lost keyboard focus now takes it back when you type.**
Reported as a third-party input method (OpenVanilla) producing only Latin
letters in a libghostty pane. The shape of that is telling: the keys arrive, so
the pane is reachable — but an input method talks only to the window's first
responder, and if that is something else, it is never given the chance to
compose. A key reaching the terminal down the responder chain while something
else holds focus is a broken state on its own, and it now corrects itself.

The keystroke in hand is not rescued — it has already been dispatched, and
re-sending it risks entering it twice — so the first character stays Latin and
composition works from the second.

Honest about what this is: the failure was intermittent and had already stopped
reproducing before this was written, so this fixes the cause that fits the
report rather than one seen in the act. It also adds a trace — off unless
`defaults write dev.macmoba.MacMoba ghosttyDebugLog -bool YES` — that records
the first responder and input context on every keystroke, so a recurrence can
be read rather than guessed at.

## 3.0

**libghostty draws the terminals now.** The engine behind Ghostty replaces
SwiftTerm as the default. It parses faster — 2.3x into a local shell — though
it is worth being plain about where that shows up: over a real SSH link the
difference was not measurable at all, because the network runs out long before
either parser does. The win is local shells, serial consoles, and anything that
dumps a lot of output at once.

**SwiftTerm is still here**, in Settings ▸ Appearance ▸ Engine, and is not
deprecated. If something misbehaves, switch back; your choice then outranks the
default permanently, and no update will move you again. The change applies to
terminals opened from now on — an open terminal keeps the engine it was built
with, because swapping it would take the scrollback with it.

What this fixes, compared with 2.30's opt-in version: ⌘F and screen-reading now
cover the whole scrollback rather than just the visible screen, themes apply,
Select All works, ⌘V pastes text and images, ⌘T opens a tab instead of being
eaten by the terminal, and mouse tracking no longer sticks on after a program
that enabled it exits.

**Host overrides for a web tab.** An internal name that neither your Mac nor
the jump host can resolve now has an answer: `name = address`, one per line,
under the URL in a Web session. A port may be included — `name = 10.0.0.1:8443`.

This is Chrome's `--host-resolver-rules`, and it works the same way for the same
reason: only the address dialled at the far end of the tunnel changes, so the
**name still travels**, and TLS certificates and name-based virtual hosts go on
working. Typing the address into the URL instead breaks both.

Newest first. Each release published to GitHub takes its notes from the section
matching its version, and `make-app.sh` refuses to publish a version that has no
entry here — release notes that can be forgotten are release notes nobody writes.

## 2.30

**An alternative terminal engine, off by default.** Terminals can now be drawn
by libghostty — the engine behind Ghostty — instead of SwiftTerm. It parses
faster, though only where nothing slower is in the way: measurably on a local
shell, and not at all over a typical SSH link, where the network is the limit
long before the terminal is. Nothing changes unless you ask for it:

    defaults write dev.macmoba.MacMoba terminalEngine -bool true

New tabs use it; existing ones keep the engine they were built with, and
`macmoba list-tabs` reports which is which. Two things are missing on it so
far — Select All, and the GPU-rendering toggle, which it does not need because
it always draws on the GPU.

Everything else in this release is the groundwork: the app now talks to its
terminal through one seam instead of to SwiftTerm directly, which is what let
a second engine exist at all.

多了一個可選的終端機引擎,預設不啟用。終端機現在可以改由 libghostty(Ghostty 背後的引擎)繪製,
而不是 SwiftTerm。它的解析速度較快,但只有在沒有更慢的東西擋路時才看得出來:本機 shell 上量得到,
一般 SSH 連線上完全沒有差別——網路遠在終端機之前就成為瓶頸。不主動開啟的話,什麼都不會變:

    defaults write dev.macmoba.MacMoba terminalEngine -bool true

新開的分頁會使用它,既有分頁維持原本的引擎;`macmoba list-tabs` 會顯示各分頁用的是哪一個。
目前它還少兩樣:全選,以及 GPU 算繪開關——後者它不需要,因為它一律使用 GPU。

這一版其餘的部分都是為此鋪路:App 現在透過單一接縫和終端機溝通,而不是直接對著 SwiftTerm,
那正是第二個引擎得以存在的原因。

## 2.29

**Large SFTP downloads are much faster, and no longer look frozen.** A download
asked for 32 KB and waited for it before asking again — nearly seven thousand
round trips for a 214 MB file, which on a 20 ms link is over two minutes spent
purely waiting. Sixteen reads now travel at once.

**Transfers show a percentage and a real progress bar.** The two-pane transfer
panel showed a spinner and "(1 of 1)" for as long as a file took; folder
transfers had a bar that moved without meaning anything, because their size was
never measured. Both now report where they actually are.

**Pasted screenshots go to a folder per session.** Two tabs onto one host shared
`~/.macmoba`, so a screenshot pasted in one sat among screenshots from every
other with nothing to say which was which. The upload notice also says a file
was created and that it expires after seven days.

大型 SFTP 下載快得多,也不再像卡住。原本每次只要 32 KB 並等它回來才要下一段——
214 MB 的檔案要將近七千次往返,在 20 ms 的連線上光是等待就超過兩分鐘。現在同時有十六個讀取在傳輸中。

傳輸會顯示百分比和真正的進度條。雙面板傳輸畫面原本只有一個轉圈和「(1 of 1)」,
一直持續到檔案傳完;資料夾傳輸的進度條會動但不代表任何進度,因為從來沒有量過大小。現在兩者都會回報真實進度。

貼上的截圖會依 session 分資料夾。兩個分頁連到同一台主機時共用 `~/.macmoba`,
於是在一個 session 貼的截圖和其他 session 的混在一起,無從分辨。上傳提示現在也會說明產生了檔案,以及七天後會清除。

## 2.28

**Fix: a right-click in a terminal could upload a screenshot to the remote
machine.** Right-click and middle-click paste, and pasting an image into an SSH
session uploads it as a file and types its path — so a screenshot still sitting
on the clipboard from earlier, plus one right-click where a menu was expected,
quietly wrote a file on the far machine. Mouse paste now handles text only;
images still upload from ⌘V and the Paste menu item, where they were asked for.

**Pasted images on the remote are now kept for seven days.** Nothing had ever
removed them, so `~/.macmoba` on a machine you paste into grew without limit.
Only files this app wrote are touched, and only past the seventh day.

修正:在終端機裡按右鍵有可能把一張截圖上傳到遠端主機。右鍵和中鍵是貼上,而在 SSH
分頁貼圖片會把它上傳成檔案並把路徑打進提示字元——所以只要剪貼簿裡還留著稍早的截圖,
在你以為是開選單的地方按一下右鍵,就會在遠端悄悄寫下一個檔案。現在滑鼠貼上只處理文字;
圖片仍然可以用 ⌘V 或選單的 Paste 上傳,那才是你真的要求它做的時候。

貼到遠端的圖片現在保留七天。先前沒有任何清理,所以你貼進去的那台機器上的 `~/.macmoba`
會無限成長。只會刪掉這個 App 自己寫的檔案,而且只刪超過七天的。

## 2.27

**Fix: copying on the Mac and pasting into a Windows RDP session did nothing.**
Every copy told the session two contradictory things a millisecond apart —
first that the clipboard had been emptied, then that it held text — because
files and text were announced separately and the first announcement was built
from the previous contents. Windows kept the wrong one. One copy now makes one
announcement, covering text, images and files together.

修正:在 Mac 複製、到 Windows RDP 分頁貼上沒有反應。每一次複製都會在一毫秒內
對遠端說兩件互相矛盾的事——先說「剪貼簿已清空」,再說「裡面有文字」——因為檔案和
文字是分開宣告的,而第一次宣告是用**上一次**的內容算出來的。Windows 留下了錯的那一份。
現在一次複製只送一次宣告,文字、圖片、檔案一起。

## 2.26

**Fix: a web tab could not pick a file to upload.** Clicking a page's file
field did nothing at all — no picker, no error, the field simply stayed empty.
The tab had never been given the object WebKit asks for anything it cannot draw
itself, so the request had nowhere to go and was dropped in silence. The same
absence made JavaScript alerts, confirmations and prompts do nothing (a page
waiting on a confirmation never continued), and made links that open in a new
window dead on click. All three now work. The file picker opens in
`~/.macmoba`, where pasted screenshots are kept, and shows hidden files.

修正:Web 分頁沒辦法選檔案上傳。點頁面上的檔案欄位完全沒有反應——不跳選取視窗、
也不報錯,欄位就一直是空的。這個分頁從來沒有被交付 WebKit 用來詢問「自己畫不出來的東西」
的那個物件,所以請求沒有地方可去,無聲地被丟掉。同一個缺席也讓 JavaScript 的
alert、confirm、prompt 全都沒有作用(頁面等在 confirm 就再也不會繼續),
並且讓「在新視窗開啟」的連結點了沒反應。三者現在都正常。檔案選取視窗會開在
`~/.macmoba`——貼上的截圖就放在那裡——並且會顯示隱藏檔案。

## 2.25

**Fix: after releasing a captured remote desktop, every click became a right
click.** Only on a Mac remote, because there ctrl-click *is* a right click —
the remote was left holding Control down. RoyalVNC turns modifier changes into
key events by diffing against its own remembered flags, and 2.24 started handing
the keyboard back the moment ⌃⌥ was released, before that event reached the
desktop. So the desktop never saw the modifiers clear, went on believing they
were held, and never sent the key release. It is now told first, and the
keyboard handed back after.

修正:從已擷取的遠端桌面放開後,每一次點擊都變成右鍵。只有 Mac 遠端看得出來,
因為在 macOS 上 ctrl-click 就是右鍵——遠端被留在「Control 還按著」的狀態。
RoyalVNC 是拿事件的修飾鍵和自己記住的狀態做比對來產生按鍵事件,而 2.24 開始在
⌃⌥ 一放開就交還鍵盤,比那個事件送到桌面還早;桌面因此從來沒看到修飾鍵歸零,
一直以為還按著,也就從來沒送出放開。現在改成先通知桌面,再交還鍵盤。

**East Asian text parses about three times faster.** CJK output went through a
slower path than ASCII for every single character — an extra allocation, a
grapheme-cluster construction, and a block of combining-character work that
plain text skips entirely. Characters that cannot combine with anything now take
a direct route: 11.8 to 31.9 MB/s, with ASCII unchanged. Most visible in a local
shell, where nothing on the network is holding the output back.

東亞文字的解析大約快了三倍。中日韓輸出過去在**每一個字元**上都比 ASCII 多走一段路——
多一次配置、多建一個 grapheme cluster,還有一整段純文字根本不會碰到的組合字處理。
現在不可能與鄰居組合的字元直接走捷徑:11.8 提升到 31.9 MB/s,ASCII 維持不變。
在本機 shell 最明顯,因為那裡沒有網路速度擋著。

## 2.24

**Fix: after leaving a captured remote desktop, the shell beside it would not type.**
Two causes, both only reachable now that a desktop and a shell can share one tab.
Capturing input made the desktop the first responder and releasing it never gave
that back, so keystrokes kept matching the forward-to-remote rule. And clicking a
terminal did not take the keyboard either — AppKit does not move first responder
on a click, and neither SwiftTerm nor this app was asking it to; panes got the
keyboard only when first built. Releasing now hands it back, clicking a terminal
claims it, and the focus ring follows the click.

修正:從已擷取的遠端桌面離開後,旁邊的 shell 打不了字。兩個原因,都只有在桌面和 shell 共用同一個分頁時才會踩到。
擷取輸入時會把桌面設為 first responder,而放開擷取從來沒有把它交還,所以按鍵仍然符合「轉送到遠端」的條件;
而點擊終端機也拿不回鍵盤——AppKit 不會因為點擊就移動 first responder,SwiftTerm 和這個 App 都沒有主動要求,
pane 只有在第一次建立時才拿到鍵盤。現在放開擷取會交還鍵盤,點擊終端機會取得鍵盤,焦點框也會跟著點擊走。

## 2.23

**Fix: Esc did nothing after a local shell exited.**
"Return to reconnect, Esc to close" was implemented on the SSH pane's input
path. A local shell writes straight to its own process, so once that process
was gone the keystrokes landed nowhere. It now consults the same policy — Return
starts a fresh shell in the same pane, keeping the scrollback above the
`[shell exited]` line — and an exited shell finally shows the overlay saying so,
which the SSH pane has always had.

修正:本機 shell 結束後按 Esc 沒有反應。「Return 重連、Esc 關閉」原本只做在 SSH pane 的輸入路徑上;
本機 shell 是直接寫入自己的程序,程序沒了之後按鍵就落在空處。現在改用同一套判斷——Return 會在同一格
開一個新的 shell,`[shell exited]` 以上的 scrollback 都還在——而且結束後終於會顯示提示視窗,
那是 SSH pane 一直都有的。

## 2.22

**Fix: a local shell went blank after Break Apart into Tabs.**
It was handed to SwiftUI as the terminal view itself, which was safe only while
a local shell was always a whole tab and never moved. As a pane it gets
re-parented, and a bare view lives wherever the *last* host put it — so if an
earlier host stays on screen, the pane draws nothing. It now uses the same
self-healing container an SSH pane has used all along.

修正:解散分割之後本機終端機一片空白。它原本是直接把 terminal view 本身交給 SwiftUI,
那在「本機 shell 永遠是一整個分頁、不會被搬動」的前提下才安全。變成 pane 之後它會被重新掛載,
而一個裸的 view 只會待在**最後**一個掛載它的地方——如果 SwiftUI 留在畫面上的是更早的那一個,
這一格就什麼都不畫。現在改用 SSH pane 一直在用的那個會自我修復的容器。

## 2.21

**Local terminals can be split, and can share a tab with anything else.**
The local shell was the one tab kind left out of the heterogeneous-split work:
it parked a never-connected SSH pane in the tree and drew itself around it, so
`canSplit` had to claim the tab had no tree at all. It is now an ordinary leaf,
which means Split Right/Down works on it, it can sit beside an SSH pane or a
remote desktop, it survives Break Apart into Tabs, and the arrangement is
restored on the next launch. The split menu gained **New Local Terminal**.

本機終端機現在可以分割,也可以跟其他任何連線共用同一個分頁。它原本是唯一沒有納入異質分割的分頁類型——
在樹裡塞一個永遠不會連線的 SSH pane,再繞過它自己畫,所以 `canSplit` 只能宣稱這個分頁根本沒有樹。
現在它就是一個普通的葉節點:可以分割、可以跟 SSH 或遠端桌面並排、解散分割後仍然正常,版面也會在下次啟動還原。
分割選單新增 **New Local Terminal**。

## 2.20

**Web tabs can finally load a self-signed internal console.**
The certificate pin was working all along — the fingerprint matched, the
credential was accepted immediately, and the load still failed with -1202. The
cause was App Transport Security, and the part that is not obvious is that an
ATS refusal **cannot be overridden from the authentication challenge**: the
prompt appears, trusting works, the pin is stored, and the page fails anyway.
Web-view content is now exempt from ATS (`NSAllowsArbitraryLoadsInWebContent`),
which leaves the app's own network calls under ATS and leaves the per-host
certificate pin — the thing actually protecting these tabs — fully in force.

網頁分頁終於能開自簽憑證的內部主控台。憑證釘選一直都是正常的——指紋相符、當場接受、卻還是 -1202。
真正的原因是 App Transport Security,而不明顯的地方在於:**ATS 的拒絕無法從憑證詢問那裡覆蓋**——
對話框會跳、按信任有效、指紋也存了,頁面照樣失敗。現在只讓網頁內容豁免 ATS,
App 自己的網路請求仍受 ATS 保護,而真正在保護這些分頁的每主機憑證釘選完全不受影響。

## 2.19

**Web tab: keep digging at the self-signed certificate refusal.**
A pinned certificate is now handed back with its faults formally excused
(`SecTrustSetExceptions`), because returning a credential built on a trust that
still evaluates as bad is the documented way to have it refused twice. The
diagnostics also record *which* URL failed — a refusal for a host that never
produced a challenge is a different problem from one for the host just accepted.

網頁分頁:繼續追自簽憑證被拒的問題。已釘選的憑證現在會正式標記「使用者已接受這些瑕疵」再交回去;
診斷也會記下**是哪一個網址**失敗——沒出現過憑證詢問的主機失敗,跟剛剛才接受的主機失敗,是兩回事。

## 2.18

**Log what the certificate challenge actually contains.**
Two releases guessed wrong, so every decision is now recorded: host, whether the
system trusted it, the offered and stored fingerprints, the action taken and the
answer given. The alert also brings the app forward first — a prompt nobody sees
is indistinguishable from a broken feature.

    log show --predicate 'subsystem == "dev.macmoba.tls"' --last 10m --info

## 2.17

**Answer the certificate challenge before asking, not after.**
Trusting a certificate did nothing in 2.16. A WKWebView trust challenge has to be
answered on the spot: measured against a real self-signed server, answering even
0.2s late leaves the navigation dead. So the attempt is declined immediately, the
user is asked afterwards, and on acceptance the fingerprint is pinned and the page
reloaded.

## 2.16

**Web tabs can reach servers whose certificate the Mac won't verify.**
Internal consoles are almost always self-signed or behind a private CA, and WebKit
refused them outright. Rather than ignoring TLS errors, the certificate is now
pinned per host the way SSH host keys and RDP certificates already are: a good
certificate never prompts, an unknown one shows its fingerprint once, and a pinned
one that later changes always asks again. Revocable from Trusted Hosts.

## 2.15

**Repaint only the dirty rows while dragging a selection.**
Copying was never the slow part — extracting a selection takes about 4ms whether
it covers a thousand lines or ten thousand. The stutter was SwiftTerm repainting
the whole view on every mouse-move of a drag: 7.2ms at 1200×800, 22.4ms at
2560×1440. SwiftTerm's Metal renderer marks only the changed rows, so it is now
available as **Settings → Terminal → GPU rendering** (off by default, applies live).

## 2.14

**Ten thousand lines of scrollback, not five hundred.**
SwiftTerm's 500-line default had never been changed. That is a terminal-widget
default, not a session-manager one — a few seconds of a build log. Now 10,000 by
default and adjustable from 500 to 100,000. The buffer grows with output rather
than being allocated up front, so idle panes cost nothing extra.
