# Stemma

[English](README.md) · **简体中文** · [繁體中文](README.zh-TW.md)

Stemma 是一款 macOS 原生 Git 客户端。它把 GitHub Desktop 的日常工作流和 Sourcetree 的提交图谱、侧边栏结合在一起。

![Stemma 在演示仓库上的图谱视图：侧边栏中的分支、远程和标签，以及提交图谱](docs/screenshot-graph.zh-CN.png)

当前版本：1.4.0 (34)。请在 [Releases 页面](https://github.com/jetlye2804/stemma/releases/latest)下载。这个构建没有经过 Apple 公证，所以 macOS 会拦截第一次打开。打开方法见[安装](#安装)一节。

## 为什么做 Stemma

我平时同时用 GitHub Desktop 和 Sourcetree，一直想要一款兼具两者优点的原生 Mac 应用。下面的数字都是实测结果，测量方法见[测量数据](#测量数据)一节。

### GitHub Desktop

GitHub Desktop 的工作流很清晰，但它是用 TypeScript 和 React 写的 [Electron 应用](https://github.blog/engineering/architecture-optimization/how-four-native-developers-wrote-an-electron-app/)。Electron 应用会自带一份 Chromium 浏览器和 Node.js，这带来三个代价：

- **内存**：GitHub Desktop 4.0.1 启动后有 4 个进程，共占用约 168 MB。Stemma 只有 1 个进程，占用约 33 MB。
- **启动时间**：GitHub Desktop 的第一个窗口大约 0.79 秒后出现在屏幕上。Stemma 的第一个窗口大约 0.26 秒后出现。
- **体积**：GitHub Desktop 的下载包是 556 MB，应用在磁盘上占 1.2 GB。Stemma 的下载包是 8.0 MB，应用在磁盘上占 15 MB。

### Sourcetree

Sourcetree 是原生 AppKit 应用，Atlassian 也仍在为它发布更新。下面这些事实让我想要一个更新的选择：

- **只有维护性更新**：从[发行说明](https://product-downloads.atlassian.com/software/sourcetree/ReleaseNotes/Sourcetree_4.2.21.html)可以看到，2026 年的每个版本都是“Minor Release”，内容是错误修复和安全修复。
- **没有 Liquid Glass**：发行说明里没有适配 Liquid Glass 的记录。2026 年唯一的视觉改动是换了新的应用图标。
- **基线很旧**：Sourcetree 4.2.21 仍然支持 Apple 在 2019 年发布的 macOS 10.15。
- **体积**：下载包是 72 MB，应用在磁盘上占 180 MB，大约是 Stemma 的 12 倍。

Sourcetree 并不占内存：启动后它使用 34 MB，和 Stemma 差不多。它的第一个窗口大约 0.45 秒后出现在屏幕上。

有一点是我的个人看法，不是测量结果：在现在的 macOS 上，Sourcetree 的界面显得过时。

### 测量数据

| | Stemma 1.3.6 | GitHub Desktop 4.0.1 | Sourcetree 4.2.21 |
|---|---|---|---|
| 技术 | Swift、AppKit | Electron、TypeScript、React | AppKit |
| 下载大小 | 8.0 MB | 556 MB | 72 MB |
| 应用占用磁盘 | 15 MB | 1.2 GB | 180 MB |
| 启动后的进程数 | 1 | 4 | 1 |
| 启动后的内存 | 33 MB | 168 MB | 34 MB |
| 第一个窗口出现的时间 | 0.26 秒 | 0.79 秒 | 0.45 秒 |
| 最低 macOS 版本 | 27 | 13 | 10.15 |

测量方法（2026-12-22）：

- 测试用的 Mac 搭载 Apple M4 Pro 芯片，24 GB 内存，系统是 macOS 27.3。
- 每个应用都用空白配置启动三次，不打开任何仓库。表中取三次结果的中间值。
- “第一个窗口出现的时间”指从进程启动到第一个窗口出现在屏幕上的时间。
- “内存”指启动 15 秒后，macOS 的 `footprint` 工具报告的物理内存占用。GitHub Desktop 的数值是它 4 个进程的总和。
- GitHub Desktop 的第一次启动最慢（3.4 秒），占用内存也最多（300 MB）。
- Stemma 的体积数据来自 1.3.6 发布版。Stemma 的内存和时间数据来自 1.3.5，两者的代码只差一处工具栏改动。
- GitHub Desktop 有指定空白配置文件夹的选项。Sourcetree 没有，所以我用一个临时的个人文件夹作为它的空白配置。
- GitHub Desktop 自带 Git（683 MB）和 Copilot CLI（194 MB），Electron 框架占 301 MB。Stemma 使用你 Mac 上已有的 Git。

Stemma 与 GitHub、Atlassian 没有任何关联。

## 功能

- **更改**：可以按文件、代码块或单行选择要提交的内容。支持提交、修订、撤销、放弃更改（移到废纸篓）、忽略、贮藏和恢复贮藏。
- **历史与图谱**：GitHub Desktop 风格的历史列表，以及 Sourcetree 风格的提交图谱。提交菜单里有检出、新建分支、打标签、拣选、还原和重置。图谱顶部有“未提交的更改”一行，分支分组可以同时显示你选定的一组分支。
- **分支与同步**：获取、拉取、推送、发布分支，以及带 lease 保护的强制推送。支持带冲突预览的合并、变基和交互式变基（调整顺序、改写说明、squash、fixup、丢弃）。
- **冲突**：三方合并编辑器，同时显示当前、基础和传入三份内容，结果可以直接编辑。
- **侧边栏**：分支、远程、标签、贮藏、工作树、子模块和子树，每一项都有右键菜单。
- **GitHub**：议题和拉取请求，包含评论、检查和审查状态。每条评论都可以折叠，创建拉取请求之前还可以先预览。
- **差异**：支持 33 种语言的语法高亮，图片差异可以对比修改前后，超大差异有保护机制。
- **多仓库**：每个仓库占用一个原生窗口标签页。Stemma 启动时会恢复上次打开的标签页。
- **添加仓库**：从 GitHub 或 URL 克隆，新建仓库，或者添加现有文件夹。Stemma 会识别项目类型并显示对应的图标。
- **语言**：English（英文）、简体中文和繁體中文（繁体中文）。
- **外观**：浅色、深色，或者跟随系统设置。

## 系统要求

- macOS 15 Sequoia 或更高版本，并且需要搭载 Apple 芯片的 Mac。Stemma 只构建 arm64 版本，所以 Intel Mac 无法运行。
- **只在 macOS 27 上测试并验证过。** 源代码可以面向 macOS 26 Tahoe 和 macOS 15 Sequoia 构建，但我没有在这两个系统上测试或验证过 Stemma。
- Liquid Glass 在 macOS 26 及更高版本上显示。在 macOS 15 上，Stemma 显示该系统的标准控件。
- 1.3.7 和更早的版本需要 macOS 27。
- Git，来自 Apple 的 Command Line Tools 或 Homebrew 都可以。如果没有安装 Git，Stemma 会在启动时提示。
- [GitHub CLI](https://cli.github.com)（`gh`），用于 GitHub 相关功能：登录、议题、拉取请求和发布。它是可选的。Stemma 使用 `gh` 保存的登录状态，自己不保存任何令牌。
- Xcode 27，只有从源代码构建时才需要。

## 安装

发布的构建没有经过 Apple 公证。它用的是 ad hoc 签名，不是 Developer ID 签名。第一次打开这样的应用时，macOS 的 Gatekeeper 会拦截，所以你需要手动放行一次。

1. 在 [Releases 页面](https://github.com/jetlye2804/stemma/releases/latest)下载 `Stemma-<版本号>.zip`。
2. 打开 zip 文件，把 `Stemma.app` 移到“应用程序”文件夹。
3. 打开 Stemma。macOS 会提示 Apple 无法验证这个应用。点按**完成**。
4. 打开**系统设置 › 隐私与安全性**，滚动到**安全性**部分。
5. 在关于 Stemma 的提示旁边点按**仍要打开**。这个按钮在第 3 步之后大约保留一小时。
6. 在弹出的对话框里再点按一次**仍要打开**，然后输入密码或使用触控 ID。

之后 Stemma 就可以正常打开了。只有下载新版本时才需要重复这些步骤。

你也可以不做第 3 到第 6 步，改为在终端里移除隔离属性：

```sh
xattr -dr com.apple.quarantine /Applications/Stemma.app
```

请只对从本仓库 Releases 页面下载的副本这样做。如果你不想放行一个未经 Apple 验证的构建，可以从源代码构建。

## 从源代码构建

```sh
git clone https://github.com/jetlye2804/stemma.git
cd stemma
xcodebuild -project Stemma.xcodeproj -scheme Stemma -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet build
open build/Build/Products/Release/Stemma.app
```

项目默认用我的开发团队做手动签名。命令里的两个覆盖参数会改用 ad hoc 签名，所以你不需要我的证书。你也可以在 Xcode 里打开 `Stemma.xcodeproj`，然后选择自己的团队。

## 技术

- **Swift 6 和 AppKit。** Stemma 自己的源文件都不使用 SwiftUI，应用也不使用 Mac Catalyst 或 UIKit。
- **整个界面都采用 Liquid Glass**（macOS 26 及更高版本），全部通过标准 AppKit 组件实现：工具栏、侧边栏、玻璃按钮和玻璃效果视图。图标使用 SF Symbols。
- **通过 `git` 命令行使用 Git**，通过 `gh` 使用 GitHub。Stemma 没有自带 Git 库。
- **一个 Swift 软件包**，通过 Swift Package Manager 引入：[SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) 1.0.0（MIT，锁定到确切版本），用于差异里的语法高亮。这个软件包会链接 SwiftUI。
- **一个内置脚本**：[mermaid.js](https://github.com/mermaid-js/mermaid) 12.4.0（MIT），用来绘制议题和拉取请求正文里的 Mermaid 图表。Stemma 不会从网络加载它。
- 大约 19,000 行 Swift 代码，分布在 104 个文件里。

## 用 Claude Code 构建

这个仓库里的所有代码都由 [Claude Code](https://claude.com/claude-code) 编写。每一轮开发中，多个代理并行工作，各自负责一个模块，再由另一个代理审查结果，然后才合并到 `main`。

- [CLAUDE.md](CLAUDE.md) 记录了代理要遵守的规则：模块归属、核心 API，以及界面、安全和本地化规则。
- [ROADMAP.md](ROADMAP.md) 列出了每一轮开发及其状态。

## 测试

- **自检程序**放在 [Tests/](Tests/) 里，都是小型命令行程序。它们只在 `/tmp` 下的临时仓库上执行 Git 操作。每个 `main.swift` 的开头几行写着运行它的命令。例如：

  ```sh
  swiftc -o /tmp/corecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Tests/CoreCheck/main.swift && /tmp/corecheck
  ```

- **界面测试**放在 [UITests/](UITests/) 里。
- **后台标签页检查**：`scripts/qa-bgerror.sh` 用来确认，后台标签页里的仓库出问题时不会弹出错误提示。
- **手动 QA**：`scripts/qa-run.sh` 会在 `/tmp/stemma-qa` 下创建测试仓库，并用它启动 Debug 版应用。你自己的仓库列表不会受影响。具体步骤见 [QA_CHECKLIST.md](QA_CHECKLIST.md)。

## 路线图

下一步是 Developer ID 签名和公证，这样发布的构建就不会再被 Gatekeeper 拦截。完整计划见 [ROADMAP.md](ROADMAP.md)。

## 许可证

Stemma 以 [MIT 许可证](LICENSE)发布。

Stemma 的 MIT 许可证不适用于第三方部分：

- mermaid.js 使用其作者的 MIT 许可证，全文见 [mermaid-LICENSE.txt](Stemma/Vendor/mermaid-LICENSE.txt)。
- SwiftHighlight 使用其作者的 MIT 许可证，全文见 [SwiftHighlight-LICENSE.txt](Stemma/Vendor/SwiftHighlight-LICENSE.txt)。
- 项目类型图标是各自所有者的商标。每组图标的来源和许可证见 [logos-LICENSE.txt](Stemma/Vendor/logos-LICENSE.txt)。
- `Stemma/AppIcons` 里的编辑器和终端图标归各自所有者所有。Stemma 只用它们来标识对应的应用。
