# Stemma

[English](README.md) · [简体中文](README.zh-CN.md) · **繁體中文**

Stemma 是一款 macOS 原生 Git 用戶端。它把 GitHub Desktop 的日常工作流程，和 Sourcetree 的提交圖譜、側邊欄結合在一起。

![Stemma 在示範儲存庫上的圖譜畫面：側邊欄裡的分支、遠端和標籤，以及提交圖譜](docs/screenshot-graph.zh-TW.png)

目前版本：1.3.9 (33)。請到 [Releases 頁面](https://github.com/jetlye2804/stemma/releases/latest)下載。這個版本沒有經過 Apple 公證，所以 macOS 會擋下第一次開啟。開啟方式請看[安裝](#安裝)一節。

## 為什麼做 Stemma

我平常同時使用 GitHub Desktop 和 Sourcetree，一直想要一款兼具兩者優點的原生 Mac App。以下的數字都是實測結果，測量方式請看[測量數據](#測量數據)一節。

### GitHub Desktop

GitHub Desktop 的工作流程很清楚，但它是用 TypeScript 和 React 寫的 [Electron App](https://github.blog/engineering/architecture-optimization/how-four-native-developers-wrote-an-electron-app/)。Electron App 會內建一份 Chromium 瀏覽器和 Node.js，這帶來三個代價：

- **記憶體**：GitHub Desktop 4.0.1 啟動後有 4 個程序，總共使用約 168 MB。Stemma 只有 1 個程序，使用約 33 MB。
- **啟動時間**：GitHub Desktop 的第一個視窗大約 0.79 秒後出現在螢幕上。Stemma 的第一個視窗大約 0.26 秒後出現。
- **大小**：GitHub Desktop 的下載檔是 556 MB，App 在磁碟上佔 1.2 GB。Stemma 的下載檔是 8.0 MB，App 在磁碟上佔 15 MB。

### Sourcetree

Sourcetree 是原生的 AppKit App，Atlassian 也還在為它發佈更新。以下這些事實讓我想要一個更新的選擇：

- **只有維護性更新**：從[版本說明](https://product-downloads.atlassian.com/software/sourcetree/ReleaseNotes/Sourcetree_4.2.21.html)可以看到，2026 年的每個版本都是「Minor Release」，內容是錯誤修正和安全性修正。
- **沒有 Liquid Glass**：版本說明裡沒有支援 Liquid Glass 的紀錄。2026 年唯一的視覺變動是換了新的 App 圖像。
- **基準很舊**：Sourcetree 4.2.21 仍然支援 Apple 在 2019 年推出的 macOS 10.15。
- **大小**：下載檔是 72 MB，App 在磁碟上佔 180 MB，大約是 Stemma 的 12 倍。

Sourcetree 並不吃記憶體：啟動後它使用 34 MB，和 Stemma 差不多。它的第一個視窗大約 0.45 秒後出現在螢幕上。

有一點是我個人的看法，不是測量結果：在現在的 macOS 上，Sourcetree 的介面看起來過時了。

### 測量數據

| | Stemma 1.3.6 | GitHub Desktop 4.0.1 | Sourcetree 4.2.21 |
|---|---|---|---|
| 技術 | Swift、AppKit | Electron、TypeScript、React | AppKit |
| 下載大小 | 8.0 MB | 556 MB | 72 MB |
| App 佔用磁碟空間 | 15 MB | 1.2 GB | 180 MB |
| 啟動後的程序數 | 1 | 4 | 1 |
| 啟動後的記憶體 | 33 MB | 168 MB | 34 MB |
| 第一個視窗出現的時間 | 0.26 秒 | 0.79 秒 | 0.45 秒 |
| 最低 macOS 版本 | 27 | 13 | 10.15 |

測量方式（2026-12-22）：

- 測試用的 Mac 搭載 Apple M4 Pro 晶片、24 GB 記憶體，系統是 macOS 27.3。
- 每個 App 都用空白的設定檔啟動三次，不打開任何儲存庫。表格取三次結果的中間值。
- 「第一個視窗出現的時間」是指從程序啟動，到第一個視窗出現在螢幕上的時間。
- 「記憶體」是指啟動 15 秒後，macOS 的 `footprint` 工具回報的實體記憶體用量。GitHub Desktop 的數值是它 4 個程序的總和。
- GitHub Desktop 三次啟動中，第一次最慢（3.4 秒），使用的記憶體也最多（300 MB）。
- Stemma 的大小數據來自 1.3.6 發佈版。Stemma 的記憶體和時間數據來自 1.3.5，兩者的程式碼只差一處工具列的改動。
- GitHub Desktop 有指定空白設定檔檔案夾的選項。Sourcetree 沒有，所以我用一個暫時的個人專屬檔案夾當作它的空白設定檔。
- GitHub Desktop 內建 Git（683 MB）和 Copilot CLI（194 MB），Electron 框架佔 301 MB。Stemma 使用你 Mac 上已有的 Git。

Stemma 與 GitHub、Atlassian 沒有任何關係。

## 功能

- **更動**：可以依檔案、區塊或單行，選擇要提交的內容。支援提交、修訂、復原、捨棄更動（移到垃圾桶）、忽略、貯存和取回貯存。
- **歷史與圖譜**：GitHub Desktop 風格的歷史列表，以及 Sourcetree 風格的提交圖譜。提交選單裡有簽出、建立分支、加上標籤、揀選、還原和重設。圖譜頂端有「未提交的更動」一列，分支群組可以同時顯示你選定的一組分支。
- **分支與同步**：擷取、拉取、推送、發佈分支，以及有 lease 保護的強制推送。支援可預覽衝突的合併、重定基底和互動式重定基底（調整順序、改寫訊息、squash、fixup、丟棄）。
- **衝突**：三方合併編輯器，同時顯示目前、基底和傳入三份內容，結果可以直接編輯。
- **側邊欄**：分支、遠端、標籤、貯存、工作樹、子模組和子樹，每一項都有右鍵選單。
- **GitHub**：議題和拉取請求，包含留言、檢查和審查狀態。每則留言都可以收合，建立拉取請求之前也可以先預覽。
- **差異**：支援 33 種語言的語法上色，圖片差異可以比較修改前後，超大的差異有保護機制。
- **多個儲存庫**：每個儲存庫使用一個原生的視窗標籤頁。Stemma 啟動時會回復上次打開的標籤頁。
- **加入儲存庫**：從 GitHub 或 URL 複製，建立新的儲存庫，或是加入現有的檔案夾。Stemma 會辨識專案類型，並顯示對應的標誌。
- **語言**：English（英文）、简体中文（簡體中文）和繁體中文。
- **外觀**：淺色、深色，或是跟隨系統設定。

## 系統需求

- macOS 15 Sequoia 或以上版本，並且需要搭載 Apple 晶片的 Mac。Stemma 只建置 arm64 版本，所以 Intel Mac 無法執行。
- **只在 macOS 27 上測試並驗證過。** 原始碼可以針對 macOS 26 Tahoe 和 macOS 15 Sequoia 建置，但我沒有在這兩個系統上測試或驗證過 Stemma。
- Liquid Glass 會在 macOS 26 和以上版本顯示。在 macOS 15 上，Stemma 顯示該系統的標準控制項。
- 1.3.7 和更早的版本需要 macOS 27。
- Git，來自 Apple 的 Command Line Tools 或 Homebrew 都可以。如果沒有安裝 Git，Stemma 會在啟動時提醒你。
- [GitHub CLI](https://cli.github.com)（`gh`），用於 GitHub 相關功能：登入、議題、拉取請求和發佈。這是選用的。Stemma 使用 `gh` 保存的登入狀態，本身不儲存任何權杖。
- Xcode 27，只有從原始碼建置時才需要。

## 安裝

發佈的版本沒有經過 Apple 公證。它使用 ad hoc 簽章，不是 Developer ID 簽章。第一次開啟這樣的 App 時，macOS 的 Gatekeeper 會擋下來，所以你需要手動允許一次。

1. 到 [Releases 頁面](https://github.com/jetlye2804/stemma/releases/latest)下載 `Stemma-<版本>.zip`。
2. 打開 zip 檔，把 `Stemma.app` 移到「應用程式」檔案夾。
3. 打開 Stemma。macOS 會顯示 Apple 無法驗證這個 App 的訊息。按一下**完成**。
4. 打開**系統設定 › 隱私權與安全性**，捲動到**安全性**的部分。
5. 在關於 Stemma 的訊息旁邊，按一下**強制打開**。這個按鈕在步驟 3 之後大約會保留一小時。
6. 在跳出的對話框裡再按一次**強制打開**，然後輸入密碼或使用 Touch ID。

之後 Stemma 就可以正常打開了。只有下載新版本時，才需要重複這些步驟。

你也可以不做步驟 3 到 6，改在終端機裡移除隔離屬性：

```sh
xattr -dr com.apple.quarantine /Applications/Stemma.app
```

請只對從這個儲存庫的 Releases 頁面下載的副本這樣做。如果你不想允許一個未經 Apple 驗證的版本，可以從原始碼建置。

## 從原始碼建置

```sh
git clone https://github.com/jetlye2804/stemma.git
cd stemma
xcodebuild -project Stemma.xcodeproj -scheme Stemma -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet build
open build/Build/Products/Release/Stemma.app
```

專案預設用我的開發團隊做手動簽署。指令裡的兩個覆寫參數會改用 ad hoc 簽章，所以你不需要我的憑證。你也可以在 Xcode 裡打開 `Stemma.xcodeproj`，再選擇自己的團隊。

## 技術

- **Swift 6 和 AppKit。** Stemma 自己的原始檔都不使用 SwiftUI，App 也不使用 Mac Catalyst 或 UIKit。
- **整個介面都採用 Liquid Glass**（macOS 26 和以上版本），全部透過標準的 AppKit 元件實作：工具列、側邊欄、玻璃按鈕和玻璃效果顯示區。圖像使用 SF Symbols。
- **透過 `git` 指令列使用 Git**，透過 `gh` 使用 GitHub。Stemma 沒有內建 Git 函式庫。
- **一個 Swift 套件**，透過 Swift Package Manager 加入：[SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) 1.0.0（MIT，鎖定在確切版本），用於差異裡的語法上色。這個套件會連結 SwiftUI。
- **一個內建的指令碼**：[mermaid.js](https://github.com/mermaid-js/mermaid) 12.4.0（MIT），用來繪製議題和拉取請求內文裡的 Mermaid 圖表。Stemma 不會從網路載入它。
- 大約 19,000 行 Swift 程式碼，分佈在 104 個檔案裡。

## 用 Claude Code 打造

這個儲存庫裡的所有程式碼，都是 [Claude Code](https://claude.com/claude-code) 寫的。每一輪開發中，多個代理程式平行工作，各自負責一個模組，再由另一個代理程式審查結果，然後才合併到 `main`。

- [CLAUDE.md](CLAUDE.md) 記錄了代理程式要遵守的規則：模組的歸屬、核心 API，以及介面、安全和本地化規則。
- [ROADMAP.md](ROADMAP.md) 列出了每一輪開發和它的狀態。

## 測試

- **自我檢查程式**放在 [Tests/](Tests/) 裡，都是小型的指令列程式。它們只在 `/tmp` 底下的暫時儲存庫上執行 Git 操作。每個 `main.swift` 開頭的幾行寫著執行它的指令。例如：

  ```sh
  swiftc -o /tmp/corecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Tests/CoreCheck/main.swift && /tmp/corecheck
  ```

- **介面測試**放在 [UITests/](UITests/) 裡。
- **背景標籤頁檢查**：`scripts/qa-bgerror.sh` 用來確認，背景標籤頁裡的儲存庫出問題時，不會跳出錯誤提示。
- **手動 QA**：`scripts/qa-run.sh` 會在 `/tmp/stemma-qa` 底下建立測試用的儲存庫，並用它啟動 Debug 版的 App。你自己的儲存庫列表不會受到影響。詳細步驟請看 [QA_CHECKLIST.md](QA_CHECKLIST.md)。

## 開發藍圖

下一步是 Developer ID 簽署和公證，這樣發佈的版本就不會再被 Gatekeeper 擋下。完整的計畫請看 [ROADMAP.md](ROADMAP.md)。

## 授權條款

Stemma 以 [MIT 授權條款](LICENSE)發佈。

Stemma 的 MIT 授權條款不適用於第三方的部分：

- mermaid.js 使用其作者的 MIT 授權條款，全文請看 [mermaid-LICENSE.txt](Stemma/Vendor/mermaid-LICENSE.txt)。
- SwiftHighlight 使用其作者的 MIT 授權條款，全文請看 [SwiftHighlight-LICENSE.txt](Stemma/Vendor/SwiftHighlight-LICENSE.txt)。
- 專案類型的標誌是各自擁有者的商標。每組標誌的來源和授權條款請看 [logos-LICENSE.txt](Stemma/Vendor/logos-LICENSE.txt)。
- `Stemma/AppIcons` 裡的編輯器和終端機圖像，屬於各自的擁有者。Stemma 只用它們來標示對應的 App。
