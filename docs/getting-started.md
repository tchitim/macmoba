# 入門指南

[English](getting-started.en.md) · **繁體中文**

MacMoba 是 macOS 上的原生遠端連線工作站——把 MobaXterm 與 Royal TSX 的核心工作流搬到 Mac：SSH、Mosh、Telnet、Rlogin、SFTP/FTP、VNC、RDP、序列埠與網頁分頁都在同一個視窗裡，密碼收在本機加密保險箱，還有一支 `macmoba` CLI 讓腳本與 AI agent 反過來驅動它。

---

## 安裝

**下載 DMG（建議）**

從 [Releases](../../releases/latest) 下載最新的 `MacMoba-x.y.dmg`，打開後把 `MacMoba.app` 拖進「應用程式」。

App 已經過 **Developer ID 簽名與 Apple 公證**，第一次開啟不會跳「無法驗證開發者」的警告。若系統仍詢問，選「打開」即可。

**系統需求**

| 項目 | 需求 |
|---|---|
| macOS | 14 Sonoma 以上 |
| 處理器 | **Apple Silicon（arm64）** |
| 磁碟 | 約 40 MB |

> ⚠️ 目前只提供 arm64 版本。內建的 FreeRDP 靜態程式庫是照 Apple Silicon 編譯的，Intel Mac 無法執行。

---

## 驗證安裝

第一次啟動會看到**保險箱建立畫面**：

1. 設定一組**主密碼**——它用 scrypt + AES-256-GCM 保護你所有的連線設定與密碼，**忘記就無法復原**。
2. 若這台 Mac 有 Touch ID，可勾選「Remember in Keychain for Touch ID unlock」，之後用指紋解鎖。
3. 解鎖後會看到主視窗：左側是連線側邊欄，右側是分頁區。

保險箱檔案在 `~/Library/Application Support/MacMoba/vault.json`，權限 0600。

---

## 第一條連線

1. 側邊欄 **Sessions** 標頭的 **+** → **New Session…**
2. **General** 分類填名稱、主機、埠；**Login** 分類填帳號與密碼（或選私鑰檔）
3. **⌘S** 儲存，然後**雙擊**該連線就會連上

第一次連到一台新主機時會出現 host key 確認。如果你正一次開整個資料夾，可勾選 **「Also trust other new hosts for the next 2 minutes」**，同一批的新主機就只問這一次——**但金鑰「變更」的主機永遠會單獨警告**，那是中間人攻擊的訊號。

### 資料夾與繼承

連線可以放進巢狀資料夾，用斜線表示層級：

```
Production/Linux
Production/Windows
```

也可以在資料夾上按右鍵 → **New Subfolder…** 直接建立。資料夾右鍵的 **Group Credential** 可以指定一組共用登入，子資料夾**沿路徑往上繼承**（最近的祖先優先），所以一組憑證可以罩住整個專案。

### 密碼管理器

密碼欄除了填字面密碼，也可以填**參照**，連線當下才去取，**不會存進保險箱**：

```
op://Personal/my-server/password     # 1Password CLI
cmd:security find-generic-password -w -s my-server   # 鑰匙圈、pass、keepassxc-cli…
```

1Password 需要先安裝 `op` CLI 並在 1Password 設定 → Developer 開啟「Integrate with 1Password CLI」。

### 連線範本

**一份預先填好的設定，但不含主機**——用來省掉「每加一台機器就重填同一堆欄位」。

假設同一批 VM 都是 port 22、root、走同一台跳板、連上自動跑 `cd /opt && ls`、綠色標籤、tag `vm`。把這些存成一個範本，之後新增第六台時：

**Sessions 標頭的 `+` → From Template → 選它** → 開出編輯器，**每個欄位都填好了，只有 host 是空的**。填 IP、⌘S，完成。

範本放在 **Library（⌥⌘L）→ Templates**，而且**不會出現在連線列表裡**——它不是連線，是模子。

**搭配 token 才是重點。** 範本的「連上自動執行」可以寫變數，送出當下才代入那台機器自己的值：

```bash
echo "登入 %username%@%host%:%port%"
tmux new -A -s %name%
```

可用的有 `%host%` `%port%` `%username%`（或 `%user%`）`%name%` `%group%` `%domain%` `%webURL%`。大小寫不分；認不得的 token 原樣保留，不會壞掉。所以**一份範本可以罩住整個機群**，而不是每台各寫一份腳本。

> 只想共用**帳號密碼**的話，用**群組憑證**更直接（右鍵資料夾 → Group Credential，子資料夾沿路徑往上繼承）。範本解決的是「整組設定」，群組憑證解決的是「同一組帳密」。

---

## SSH 隧道（Port forwarding）

側邊欄的 **Tunnels** 區，右邊的 **+** 新增。每條隧道有一個開關，**它與那條 SSH 連線的分頁無關**——隧道自己開一條連線，你不必先把那台機器的終端機開著。

**Via session** 只列得出 SSH 與 Mosh 連線：隧道是一條 SSH channel，遠端桌面與序列埠承載不了。

### 三種方向

| 方向 | 意思 | 典型用途 |
|---|---|---|
| **Local (-L)** | 本機的埠 → 從伺服器看得到的目標 | 用本機的工具連內網資料庫 |
| **Remote (-R)** | 伺服器上的埠 → 從這台 Mac 看得到的目標 | 把本機開發中的服務，暫時給遠端同事看 |
| **Dynamic (-D)** | 本機的 SOCKS5 代理 | 讓瀏覽器或任何支援 SOCKS 的程式走內網出去 |

### 例子:用本機工具連內網資料庫

資料庫在 `192.0.2.20:5432`，只有跳板機連得到它。

- Direction: **Local (-L)**
- Via session: 那台跳板機
- Local port: `15432`
- Target host: `192.0.2.20`（**從伺服器看出去的位址**）
- Target port: `5432`

打開開關，然後本機連 `127.0.0.1:15432` 就是那台資料庫。

### 例子:SOCKS 代理看內網網頁

- Direction: **Dynamic (-D)**、Local port: `1080`、Via session: 跳板機

把瀏覽器的 SOCKS5 指到 `127.0.0.1:1080`。

**MacMoba 的網頁分頁可以直接用**:新增連線時選 Web，在 **Tunnel through** 挑一條 SSH 連線，那個分頁的流量就走它的 SOCKS 隧道——不必自己開隧道、也不必改瀏覽器設定。

> ⚠️ **macOS 有一個會誤導人的行為**:系統對 **loopback 與本機同網段**的位址一律**略過 proxy**。所以某些位址就算你設了隧道，實際上是直連的。MacMoba 的網頁分頁會照實說——工具列變橘色並標示 `not via bastion`，而不是掛一個假的「已透過跳板」標籤。


### 一路上都解不到的名稱

有些內部名稱只存在於某台 DNS,而你的 Mac 和跳板機都碰不到它。這種頁面在還沒
用到隧道之前就失敗了——根本沒有位址可以連。

Chrome 有個旗標專門處理這件事:`--host-resolver-rules="MAP name 10.0.0.1"`。
Web 連線內建同樣的東西:URL 下方的 **Host overrides**,一行一條規則。

```
cp-sim.dev.crp.iclnet2.hk = 10.26.132.82
```

為什麼是「對應」而不是直接把位址打進 URL?因為**名稱本身還是得送出去**:TLS 拿
它比對憑證,而一台主機上放多個網站時,是靠 SNI 和 `Host` 標頭來分辨的。這裡只換
掉隧道另一端實際撥出的位址,瀏覽器完全不知情,照樣送出它原本拿到的名稱。

規則也可以連 port 一起指定,給那種不在網址說的 port 上的服務:

```
cp-sim.dev.crp.iclnet2.hk = 10.26.132.82:8443
```

`#` 開頭是註解,規則可以先關掉而不必刪掉。


### 自簽憑證的內部主控台

內部網站幾乎都不是公開 CA 簽的——OpenShift console、Cockpit、iDRAC/iLO、交換器管理介面,拿到的多半是自簽或私有 CA 的憑證。瀏覽器對這種憑證一律拒絕。

MacMoba 的做法不是「忽略 TLS 錯誤」(那等於把這個分頁永遠變成未驗證通道),而是跟 SSH host key、RDP 憑證同一套:**看過指紋、釘選一次,之後安靜通過;憑證變了就再問**。

**第一次連線**會跳出:

```
Trust the certificate for console.example.internal?

This server's certificate is not signed by an authority your Mac trusts…

Common name: *.apps.example.internal
SHA-256: 7B:F6:8D:B5:4C:53:…:0D:78
```

**請真的去對照指紋**——這是整個機制唯一有意義的一步。在伺服器上跑:

```bash
openssl s_client -connect console.example.internal:443 \
  -servername console.example.internal </dev/null 2>/dev/null \
  | openssl x509 -noout -fingerprint -sha256
```

輸出的格式跟對話框裡完全一樣(冒號分隔大寫十六進位),可以直接比對。

按 **Trust and Continue** 之後,指紋會存進 `~/Library/Application Support/MacMoba/web_certs.json`,以後這台主機不再詢問。

**憑證日後變了**,會跳紅色警告並列出新舊兩個指紋。這可能是伺服器重建,也可能是有人在中間——**這個提示永遠不會被自動略過**,即使你先前信任過。

**撤銷**:主選單 → **Trusted Hosts** → **Web Certificates**,跟 SSH 金鑰、RDP 憑證並列。撤銷後下次連線會重新詢問。

> **登入時多問一次是正常的。** 有些主控台會把你轉到另一個主機名稱做認證(例如 OpenShift 會轉到 `oauth-openshift.apps.…`)。那是**不同的主機**,所以會各自詢問一次。

> **這裡保護你的是什麼:** 開啟這個功能後,網頁內容不再受 macOS 的 App Transport Security 管(App 自己的網路請求仍然受管)。真正在保護這些分頁的,是你親手確認過的那張憑證指紋——對內部主控台來說,這比一條它本來就通不過的通用規則有意義得多。

如果連線失敗而你想知道發生什麼,每一次憑證判斷都有紀錄:

```bash
log show --predicate 'subsystem == "dev.macmoba.tls"' --last 10m --info
```

## CLI 設定

App 內附一支 `macmoba`，讓終端機、腳本或遠端的 AI agent 驅動 MacMoba。建立一個 alias 或 symlink：

```bash
ln -s /Applications/MacMoba.app/Contents/Resources/bin/macmoba /usr/local/bin/macmoba
```

常用指令：

```bash
macmoba list-tabs                          # 列出所有分頁與狀態
macmoba open "web-server"                  # 開啟已存的連線
macmoba open-url http://192.0.2.5:3000 --via "Jumphost"   # 開網頁分頁，走某個 SSH 的 SOCKS 隧道
macmoba send --tab 0 'uptime\n'            # 對某個分頁打字（\n = Enter）
macmoba read-screen --tab 0 --lines 30     # 讀回畫面內容
macmoba notify --title "部署完成"           # 跳出通知
```

控制通道是 `~/Library/Application Support/MacMoba/control.sock`（0600），每次啟動換發一組 token，只有本機這個使用者能存取。

### MCP server

同一條控制通道,講 MCP——讓 Claude Code(或 Claude Desktop)把 MacMoba
當工具用,不必再 shell 出去:

```bash
claude mcp add macmoba -- macmoba mcp
```

六個工具:`list_tabs`、`read_screen`(唯讀,一律可用)、`open_session`、
`open_url`、`notify`、`send_text`。打字進終端機等於**以你的身分**在 shell
上操作,所以 `send_text` 預設停用,要在設定裡打開 **Allow agents to type
into terminals**——而且閘門在 app 這側的 socket 上,每個 client 都得過它,
不是靠某一個 client 自律。

### AI agent 整合

若你在 MacMoba 的本機終端分頁裡跑 Claude Code：

```bash
macmoba hooks install claude    # 併入 ~/.claude/settings.json（會先備份）
macmoba hooks install codex     # 印出 config.toml 片段讓你自己貼
```

裝好之後，agent「完成」或「需要授權」時，該分頁會亮藍點；App 在背景則跳系統通知，點一下直接跳到那個分頁。

遠端主機上跑的 agent 摸不到本機 socket，但 MacMoba 會偵測終端鈴聲（BEL）與「長時間靜默後恢復輸出」，同樣會亮燈提醒；**⌥⌘U** 可以循環跳到下一個等你處理的分頁。

---

## 巨集與 MultiExec

### 巨集

**Library（⌥⌘L）→ Macros** 新增。一個巨集就是一段文字，加上一個「**送出後按 Return**」的開關——關掉的話文字會停在提示符等你確認，那正是危險指令該有的行為。

**多行巨集要注意**：每個換行都等於按一次 Return。關掉「送出後按 Return」時，只有**最後一行**會停在提示符，前面每一行都會立刻執行。這種巨集每次送出前都會先問，並列出哪幾行會執行、哪一行會停住。

前九個巨集自動取得 **⌃⌘1–9**；更多的仍列在 **Macros 選單**裡。

巨集只看**有焦點的那一格**：

- 焦點在 SSH 等終端機：送到那一格；MultiExec 開著時，依下面的廣播規則送出。
- 焦點在本機終端機：只送到那個 shell，不廣播。
- 焦點在遠端桌面或網頁：不送出，並提示需要已連線的終端機。

巨集會遵守 MultiExec 廣播，這是刻意的，但也因此危險：一次按鍵就在整個機群上執行。預設會先問一次並列出目標，可在**設定 → General** 的「Confirm before a macro runs on every session」關掉。詢問期間如果目標改變，例如有一台斷線，巨集會取消，不會送出。

### MultiExec（廣播輸入）

工具列的 **MultiExec** 鈕，或 **⇧⌘B**。打開之後，你在群組裡任何一格打的字，會同時送到**所有視窗裡每一個在群組中的已連線終端機**。

**打開時它會把終端機分頁聚成格狀版面**，關掉時再散回原本的分頁。理由很直接：**廣播到你看不見的連線**，正是這個功能最該避免的事。

**個別退出**：廣播進行中，每一格右上角會出現一個天線圖示，點它就把那一格移出群組，再點一次加回來。移出之後兩個方向都斷開：它收不到別格的輸入，你在它裡面打的字也**只送到它自己**。

**廣播期間才新開的終端機，預設不在群組裡**，在格狀版面裡分割出來的也一樣。它會顯示橘色的天線圖示和橘框，點圖示才會加入。

關掉 MultiExec 時，因為「廣播期間才新開」而沒加入的，會恢復成預設加入；你自己移出的維持移出。**鎖定保險箱也會關掉 MultiExec。**

有東西被移出群組時，工具列圖示會變成**斜線版本**，提醒你這次廣播不是送到全部。

**只廣播你打的字和貼上的內容。**滑鼠動作，以及終端機自動回覆程式的查詢，只送回原本那一格。例外：在 `less` 這類沒有開滑鼠模式的全螢幕程式裡，滾輪會變成方向鍵，仍會廣播。

遠端桌面與網頁分頁不參與廣播——它們沒有可以打字進去的位元組流。


## 遠端桌面的鍵盤與滑鼠

**點進 VNC 畫面就會擷取輸入**（VMware／Parallels 的作法）：

- 鍵盤全部送給遠端——包括 **⌃Space**，所以可以直接切換**遠端**的輸入法（🌐 鍵做不到：macOS 把它攔在系統層，App 收不到）
- 滑鼠與本機游標脫鉤，移動量直接驅動遠端游標，**不會停在視窗邊緣**
- **按一下 ⌃⌥ 再放開**解除擷取。單獨按修飾鍵對任何程式都沒有意義，所以這個手勢不會跟遠端搶東西
- Esc 一律原樣送給遠端，不參與解除——遠端若是 vim 或 Claude Code 這類會用到 Esc 的程式，不會被誤觸

第一次擷取會要求**輔助使用**權限——那是抑制本機系統快捷鍵（⌘Tab、Spotlight）唯一的途徑。**拒絕也能用**，只是那些鍵會留在本機。授權後要重新啟動 MacMoba。

不想要這個行為就到 **Session → Capture Input on Click** 關掉。

輸入法方面另有一點：MacMoba 送給遠端的一律是**實體鍵**（經 ASCII 鍵盤配置翻譯），不受本機選了什麼輸入法影響——組字是遠端那台自己的事。

### 剪貼簿

英數字兩個方向都自動同步，照常用 ⌘C／⌘V。**中文與其他非 Latin-1 字元不行**——那是 VNC 協定本身的限制，它的剪貼簿訊息只能承載 Latin-1。兩個補救各走不同的路：

| 想做的事 | 按鍵 | 怎麼辦到的 |
|---|---|---|
| 把本機的中文貼到遠端 | **⌥⌘V** | 逐字打進去，用 X11 的 Unicode keysym |
| 把遠端的內容抄回本機 | **⌥⌘C** | 走**同一台機器的 SSH 連線**執行 `pbpaste`（Linux 試 `xclip`／`xsel`） |

⌥⌘C 需要保險箱裡有一條指向**同一個 host** 的 SSH 連線；找不到時它會告訴你現有的 SSH 連線指向哪些 host，方便你對齊。這兩個組合鍵**不會轉發給遠端**，所以擷取輸入時照樣能用。

---

## 傳檔

**SFTP 面板**（工具列的資料夾鈕）：雙欄瀏覽、拖放上傳、拖出到 Finder 下載、Quick Look、chmod。

**拖到終端機畫面**：SSH 分頁會出現兩個落區——左半 **Upload via SFTP**（上傳到面板目前的目錄），右半 **Send via ZMODEM**。

**同名檔案**：上傳前會先查伺服器。已有同名檔案時會問 Replace／Skip（或全部套用），視窗會寫明主機和完整路徑；全部問完才開始傳，按 Cancel 就完全不傳。資料夾會合併，只問裡面同名的檔案。用 Edit Locally 存檔時不會問。

**ZMODEM**（遠端需 `lrzsz`）：

```bash
# 下載：在遠端跑，MacMoba 自動接手，存到 ~/Downloads
sz report.log

# 上傳：Session → Send File (ZMODEM)…
# 不必自己先跑 rz，MacMoba 會替你起；若你已經跑了，它會偵測到並跳過
```

`rz` 收到的檔案會落在**執行它時所在的目錄**。

---

## 自動更新

MacMoba 使用 [Sparkle](https://sparkle-project.org/)：預設每天檢查一次，有新版時詢問你是否下載，下載後驗證 EdDSA 簽章與 Developer ID 簽名，再替換並重新啟動。

手動檢查：選單 **MacMoba → Check for Updates…**

---

## 工作階段還原

關閉 App 時開著的分頁會被記住，下次啟動自動重新連線（可在**設定 → General** 關閉）。**分割版面也會一起還原**——三個 shell 配一個遠端桌面，回來還是那個樣子；期間被刪掉的連線只是少掉那一格，其餘照舊。Mac 從睡眠喚醒後，睡眠期間斷掉的終端會自動重連；沒斷的則保持原狀，不會丟掉你的 scrollback。

連線斷掉時，那個分頁會停在「Connection closed」：**Return 重新連線**、**Esc 關掉它**（分割狀態下只關那一格）。

**目前無法還原遠端行程的執行狀態**——重新連線是一條新的 SSH 連線。要讓工作留在遠端，在 SSH 連線編輯器打開 **Run inside tmux**（shell 以 `tmux new-session -A` 啟動，重連會接回原本畫面），或改用 Mosh。Mosh 救網路，tmux 救 app。

**追一個遠端 log** 不必自己開 shell:在 SFTP 瀏覽器右鍵一個檔案,選 **Follow (tail -f)**——會開一個已經在同一台主機上 tail 它的終端機。

---

## 下一步

- **⌘K** 快速連線：直接輸入 `user@host:port`，不用先建立連線
- **⇧⌘0** 總覽：所有視窗的連線縮圖一覽
- **⌥⌘I** 檢閱器：單擊看連線資訊與可達性，雙擊才連線
- **⌥⌘L** Library：管理巨集、共用憑證、**連線範本**（見上面「連線範本」）
- **Tools 選單**：SSH 金鑰產生器、網路工具（Wake-on-LAN／掃埠／DNS）、信任主機管理

---

## 已知限制

- **僅 arm64**：Intel Mac 無法執行
- **不支援 RSA 金鑰**：底層 SwiftNIO SSH 只支援 ed25519 / ECDSA，請用 `ssh-keygen -t ed25519`
- **不支援 ssh-agent 與 keyboard-interactive（2FA/OTP）**：上游函式庫尚未提供
- **X11 轉發**需安裝 XQuartz 並開啟 TCP 監聽（`defaults write org.xquartz.X11 nolisten_tcp -bool false`，之後重登入）。底層 SwiftNIO SSH 沒有原生 x11 channel，MacMoba 改用等效的 remote forward：請伺服器把 `localhost:600N` 的連線送回這台 Mac，並自動設好遠端的 `DISPLAY`
- **Session log 是明文**：畫面上出現的機密都會寫進去（檔案 0600）
- **VNC 剪貼簿只能傳 Latin-1**：協定本身的限制，中文過不去；改用 ⌥⌘V／⌥⌘C（見上面「剪貼簿」）
- **隧道只能掛在 SSH 或 Mosh 連線上**：隧道是一條 SSH channel，遠端桌面與序列埠承載不了，所以選單裡不會列出它們（見上面「SSH 隧道」）
