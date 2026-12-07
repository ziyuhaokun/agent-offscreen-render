<p align="center">
  <img src="docs/images/logo.png" alt="Agent Render" width="104">
</p>

# Agent Render

**给 AI 一双看 WPF / Avalonia / WinForms / Rust GPUI 的眼睛**<br>
*Give your agent eyes on WPF, Avalonia, WinForms and Rust GPUI.*

[![CI](https://github.com/ayueryi/wpf-offscreen-render/actions/workflows/ci.yml/badge.svg)](https://github.com/ayueryi/wpf-offscreen-render/actions/workflows/ci.yml)
![version](https://img.shields.io/badge/version-2.6.0-blue)
![WPF](https://img.shields.io/badge/WPF-.NET%20Framework%204.7.2%20%E2%80%93%20.NET%2010-512BD4)
![Avalonia](https://img.shields.io/badge/Avalonia-11.x%20%2F%2012.x%20%2F%20.NET%208%2B-8B44AC)
![WinForms](https://img.shields.io/badge/WinForms-.NET%20Framework%204.7.2%20%E2%80%93%20.NET%2010-0E7A9F)
![GPUI](https://img.shields.io/badge/GPUI-Rust%20%2F%200.2.x-DEA584)

让 AI 编码代理（Antigravity、Codex、Claude Code 等）**改完就能看见**自己写出来的界面：在独立的临时进程里把真实的 WPF `UserControl` / `Page` / `Window`、Avalonia `Control` / 松散 AXAML、WinForms `UserControl` / `Form`，或 Rust `GPUI` 视图离屏渲染成 PNG，给出解析好的绑定错误与布局问题，并支持离屏驱动交互动作、动画按时刻抽帧与一键导出循环 GIF。

*Render real WPF / Avalonia / WinForms / Rust GPUI views offscreen to PNG — with parsed binding errors, layout checks, deterministic interaction steps, and animated GIF export — packaged as an Antigravity / Claude Code / Codex plugin with an MCP server.*

| light | dark |
| --- | --- |
| ![light](docs/images/sample-light.png) | ![dark](docs/images/sample-dark.png) |

> 以上是仓库自带样例视图的真实渲染结果。

## 特点

- **真实界面离屏渲染**：用业务程序集或业务 Rust crate 里的真实控件、样式和资源渲染，不是手绘 mock；不启动业务程序，不抢焦点，不弹窗口。
- **结论可直接使用**：绑定错误解析成一行结论（如 `TextBlock.Text <- Path=CustomerNmae（数据源 OrderVm）`）；自动检查文本截断、被裁切、文本重叠、尺寸为 0、超出视口。
- **为代理设计**：内置 MCP 服务器，作为 Antigravity / Claude Code / Codex 插件一条命令安装；代理调用一次即可拿到截图和 JSON 摘要。
- **覆盖常见验证场景**：多主题 × 尺寸 × DPI 一次渲染并拼成总览图，修改前后像素对比，截取单个元素。
- **离屏交互与动画抽帧**：按顺序执行展开、输入、点击提交、切换 VisualState、执行命令等动作，每步截图并检查绑定与布局；动画支持按固定时刻（如 `[0, 150, 300]`）或采样区间（`{ fromMs, toMs, fps }`）精确取帧，结果可复现。
- **一键导出循环 GIF**：内置 MCP 工具 `export_gif` 与脚本 `export-gif.ps1`，把已取好的动画帧、步骤截图或有序 PNG 编成循环预览；支持按控件 `x:Name` 自动裁剪、等比缩放、`diff` 局部调色板优化与静止帧合并。
- **多技术栈覆盖**：WPF（.NET Framework 4.7.2 – 4.8.1 / .NET 5 – 10）、Avalonia（11.x / 12.x / .NET 8+）、WinForms（.NET Framework 4.7.2 – 4.8.1 / .NET 5 – 10）与 Rust GPUI（0.2.x），按程序集引用或 `Cargo.toml` 自动识别技术栈、宿主框架与位数（含 x86）。
- **可以强制执行**：业务项目登记视图后，代理结束本轮回答前会自动渲染改动涉及的页面，有绑定错误或失败时让代理继续修复。

### 技术栈支持矩阵与适用范围

| 技术栈 | 渲染方式 | 主题 | 绑定与布局检查 | 交互步骤 / GIF 抽帧 | 限制与备注 |
| --- | --- | --- | --- | --- | --- |
| **WPF** | `RenderTargetBitmap`（支持 `layout-only` 与屏外 `windowHost`） | `light` / `dark` | 完整支持 | 完整支持 | 含松散 XAML、资源字典、元素裁剪；`windowHost` 需交互式桌面 |
| **Avalonia** | Headless + Skia `RenderTargetBitmap` | `light` / `dark` | 完整支持 | 暂不支持 | 含松散 AXAML、`avares://` 资源字典、元素裁剪；不支持 `windowHost` |
| **WinForms** | 隐藏容器 `Form` + `DrawToBitmap` | 仅 `light` | 完整支持 | 暂不支持 | 支持元素裁剪；画不出 `RichTextBox` / `WebBrowser` / ActiveX 等原生内容 |
| **Rust GPUI** | 屏外无焦点 `PopUp` + `PrintWindow`（DComp） | `light` / `dark` | 布局骨架（Rust 编译期强类型，无运行时绑定错误） | 支持实时录帧（`animate.atMs`）、`custom`（`run_step`）与延时截图 | 源码链接业务 crate 并复用业务 `target/`；支持 `noDefaultFeatures` 跳过 CUDA 等重型依赖；需交互式桌面 |

> 仅支持 **Windows**（云端 Linux 容器中的代理会话不可用）；不适用于 WinUI、UWP、MAUI。快照不包含 `Popup` / `ToolTip`、`HwndHost`、WebView 等原生内容，也不能证明性能；交互仅覆盖可由代码确定性驱动的动作（默认主题悬停/按下触发器、拖拽手势不在范围内，详见 [references/steps.md](references/steps.md#限制)）。

## 目录

- [安装到代理](#安装到代理)
- [代理能做什么](#代理能做什么)
- [离屏交互与 GIF 动图导出](#离屏交互与-gif-动图导出)
- [接入业务项目](#接入业务项目)
- [命令行使用](#命令行使用)
- [工作原理](#工作原理)
- [文档](#文档)
- [开发与测试](#开发与测试)
- [安全约定](#安全约定)

## 安装到代理

**前提**：Windows 本机，已安装 PowerShell 7（`pwsh`）与 .NET 8 或更高版本的 SDK（只装了 .NET 9 / 10 也可以，MCP 服务器与内置样例会前滚到已安装的版本）。MCP 服务器首次启动时会编译到 `%LOCALAPPDATA%\agent-render\mcp`，之后直接启动。冷启动的首次编译（含 NuGet 还原）可能超过客户端的 MCP 启动超时，建议安装后先预热一次：`pwsh -ExecutionPolicy Bypass -File <插件目录>\mcp\start.ps1 -BuildOnly`（Claude Code 用环境变量 `MCP_TIMEOUT` 调大超时；Codex 插件已把启动与工具调用超时设为 180 秒 / 1800 秒；Antigravity 的 `mcp_config.json` 本身不带超时字段，客户端若允许配置请把工具超时设到 30 分钟以上，否则先预热再在空闲时渲染 —— 客户端超时短于服务端时，服务端写好的结论送不回代理）。首次编译需要访问 NuGet；离线或内网环境的做法见 [verification.md](references/verification.md#离线与内网环境)。

### 让代理帮你安装 / 更新

把下面的提示词原样发给对应的代理即可：它会检查环境、安装或更新插件、预编译 MCP 服务器并自检。安装或更新后需要**重启会话**插件才生效。命令需要联网（GitHub、NuGet），并会写入用户目录（插件缓存、`%LOCALAPPDATA%\agent-render`）：Codex 的沙箱默认禁止这些操作，出现授权请求时批准即可。

<details open>
<summary><b>Claude Code：安装</b></summary>

```text
请帮我安装 agent-render 插件（WPF / Avalonia / WinForms 离屏渲染，仓库 ayueryi/wpf-offscreen-render）：
1. 确认本机是 Windows，`pwsh -v` 为 7.x，`dotnet --list-sdks` 中有 8.0 或更高版本的 SDK；不满足时停下来告诉我缺什么，不要自行安装。
2. 运行 `claude plugin marketplace add ayueryi/wpf-offscreen-render`（提示已存在时跳过），再运行 `claude plugin install agent-render@agent-render`。
3. 从 `claude plugin list --json` 中取该插件的 installPath，运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<installPath>\mcp\start.ps1" -BuildOnly` 预编译 MCP 服务器（首次需要访问 NuGet，可能要一分钟左右）。
4. 运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<installPath>\tests\run-tests.ps1" -Quick`，确认输出 `2 通过，0 失败`。
5. 告诉我安装的版本、installPath 和自检结果，并提醒我重启 Claude Code 会话。
```

</details>

<details>
<summary><b>Claude Code：更新</b></summary>

```text
请把 agent-render 插件更新到最新版本：
1. 先用 `claude plugin list --json` 记下当前版本，然后运行 `claude plugin marketplace update agent-render` 和 `claude plugin update agent-render@agent-render`。
2. 版本有变化时，从 `claude plugin list --json` 取新的 installPath，运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<installPath>\mcp\start.ps1" -BuildOnly` 预编译新版本的 MCP 服务器，再运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<installPath>\tests\run-tests.ps1" -Quick` 自检（应输出 `2 通过，0 失败`）。
3. 告诉我更新前后的版本号，根据 `<installPath>\CHANGELOG.md` 概括这之间的变化，并提醒我重启 Claude Code 会话。
```

</details>

<details>
<summary><b>Codex：安装</b></summary>

```text
请帮我安装 agent-render 插件（WPF / Avalonia / WinForms 离屏渲染，仓库 ayueryi/wpf-offscreen-render）：
1. 确认本机是 Windows，`pwsh -v` 为 7.x，`dotnet --list-sdks` 中有 8.0 或更高版本的 SDK；不满足时停下来告诉我缺什么，不要自行安装。
2. 运行 `codex plugin marketplace add ayueryi/wpf-offscreen-render`（提示已存在时跳过），再运行 `codex plugin add agent-render@agent-render`，输出中的 “Installed plugin root” 就是插件目录。这些命令需要联网，被沙箱拦截时请求我批准。
3. 运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<插件目录>\mcp\start.ps1" -BuildOnly` 预编译 MCP 服务器（首次需要访问 NuGet，可能要一分钟左右）。
4. 运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<插件目录>\tests\run-tests.ps1" -Quick`，确认输出 `2 通过，0 失败`。
5. 告诉我安装的版本、插件目录和自检结果，并提醒我重启 Codex 会话。
```

</details>

<details>
<summary><b>Codex：更新</b></summary>

```text
请把 agent-render 插件更新到最新版本：
1. 先用 `codex plugin list` 记下当前版本，然后运行 `codex plugin marketplace upgrade agent-render` 刷新插件市场，再运行 `codex plugin add agent-render@agent-render` 安装新版本（只刷新市场不会更新已安装的插件）。这些命令需要联网，被沙箱拦截时请求我批准。
2. 版本有变化时，对输出中新的 “Installed plugin root” 运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<插件目录>\mcp\start.ps1" -BuildOnly` 预编译 MCP 服务器，再运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<插件目录>\tests\run-tests.ps1" -Quick` 自检（应输出 `2 通过，0 失败`）。
3. 告诉我更新前后的版本号，根据 `<插件目录>\CHANGELOG.md` 概括这之间的变化，并提醒我重启 Codex 会话。
```

</details>

<details>
<summary><b>其他代理：克隆安装与更新</b></summary>

```text
请帮我接入 agent-render（WPF / Avalonia / WinForms 离屏渲染工具，仓库 https://github.com/ayueryi/wpf-offscreen-render）：
1. 确认本机是 Windows，`pwsh -v` 为 7.x，`dotnet --list-sdks` 中有 8.0 或更高版本的 SDK；不满足时停下来告诉我。
2. 若 `%USERPROFILE%\tools\agent-render` 不存在，把仓库克隆到那里；已存在时在该目录运行 `git pull --ff-only` 更新（有本地改动时停下来问我）。
3. 在你的 MCP 配置中登记服务器 agent-render：command 为 `pwsh`，args 为 `-NoProfile -NonInteractive -ExecutionPolicy Bypass -File <仓库目录>\mcp\start.ps1`；你支持 skills 时，优先把整个插件目录安装或链接到代理可访问的位置。若只能单独复制 `skills\agent-render`，在代理环境中设置 `AGENT_RENDER_ROOT=<仓库目录>`，不要按 SKILL.md 的目录层级猜路径。
4. 运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<仓库目录>\mcp\start.ps1" -BuildOnly` 预编译，再运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File "<仓库目录>\tests\run-tests.ps1" -Quick` 自检（应输出 `2 通过，0 失败`）。
5. 告诉我版本（`<仓库目录>\VERSION`）和自检结果，并说明需要重启会话。
```

</details>

### Claude Code

```text
/plugin marketplace add ayueryi/wpf-offscreen-render
/plugin install agent-render@agent-render
```

Claude Code 2.1.275 及以上也可以一步安装：`/plugin install agent-render --marketplace ayueryi/wpf-offscreen-render`。插件包含 skill、MCP 服务器和[结束前自动验证](#接入业务项目)的 Stop hook。在终端中可以用对应的 CLI：`claude plugin marketplace add …`、`claude plugin install …`；更新用 `claude plugin marketplace update agent-render` 加 `claude plugin update agent-render@agent-render`，重启会话后生效。

### Codex

```text
codex plugin marketplace add ayueryi/wpf-offscreen-render
codex plugin add agent-render@agent-render
```

也可以在 Codex 的插件列表中安装。更新：`codex plugin marketplace upgrade agent-render` 刷新市场后，再运行一次 `codex plugin add agent-render@agent-render`（只刷新市场不会更新已安装的插件），重启会话后生效。

### Antigravity

**一键安装（推荐）**：

在仓库根目录下运行自动化安装脚本，自动检测环境并配置全局 MCP 服务器与 Skill：

```powershell
pwsh -File .\scripts\install-antigravity.ps1 -Test
```

- 若仅为当前工作区安装：`pwsh -File .\scripts\install-antigravity.ps1 -Scope Workspace`
- 若需卸载：`pwsh -File .\scripts\install-antigravity.ps1 -Uninstall`

**作为 Antigravity Plugin 安装**：

本仓库根目录自带 Antigravity 标准的 `plugin.json` 与 `mcp_config.json`，可直接将仓库目录链接或放置于插件目录：
- 全局插件目录：`~/.gemini/config/plugins/agent-render`
- 工作区插件目录：`.agents/plugins/agent-render`

**手动配置 MCP**：

在 `~/.gemini/config/mcp_config.json` 中添加：

```json
{
  "mcpServers": {
    "agent-render": {
      "command": "pwsh",
      "args": ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "C:\\tools\\agent-render\\mcp\\start.ps1"]
    }
  }
}
```

并将 `skills/agent-render` 复制或联接（Junction）到 `~/.gemini/config/skills/agent-render` 或工作区的 `.agents/skills/agent-render`。

### 其他支持 MCP 的代理

把仓库克隆到固定位置（下例为 `C:\tools\agent-render`），在代理的 MCP 配置中添加：

```json
{
  "mcpServers": {
    "agent-render": {
      "command": "pwsh",
      "args": ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "C:\\tools\\agent-render\\mcp\\start.ps1"]
    }
  }
}
```

Codex 不装插件时也可以执行 `codex mcp add agent-render -- pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\tools\agent-render\mcp\start.ps1`。需要工作流说明时，优先把整个仓库作为插件目录使用；若只能把 `skills\agent-render` 复制到代理的 skills 目录（Claude Code：`.claude\skills\`；Codex / Antigravity：`.agents\skills\`），请在代理环境中设置 `AGENT_RENDER_ROOT=C:\tools\agent-render`。

### 验证安装

让代理调用 `self_test` 工具，或者直接运行 `.\tests\run-tests.ps1 -Quick`，通过时输出 `2 通过，0 失败`。

## 代理能做什么

| MCP 工具 | 用途 |
| --- | --- |
| `render_view` | 渲染一个视图（或预设），返回 JSON 摘要和截图；传 `element` 时另附该元素的截图；传 `steps` 时依次执行交互步骤，返回每步摘要和步骤总览图 |
| `render_matrix` | 一次渲染多个主题 × 尺寸 × DPI（默认 `light` + `dark`，`stack: winforms` 只渲染 `light`），返回汇总和总览图 |
| `export_gif` | 把渲染动画帧、步骤截图或有序 PNG 合成循环 GIF（支持按控件自动裁剪、缩放、调色板策略与静止帧合并；需要 FFmpeg 5.1+） |
| `compare_snapshots` | 对比两次渲染，返回变化区域和差异图（变化像素标红） |
| `get_layout` | 按元素名、文本或问题类型查询某次渲染的布局树；`issueCount` 是筛选后的条数，真实总数看 `totalIssueCount`，节点超上限时 `nodesTruncated` 为 true（此时查不到元素不代表它不存在） |
| `list_views` | 列出业务项目 `agent-render.json` 中登记的视图 |
| `self_test` | 环境自检 |

代理拿到的摘要示例（渲染一个绑定写错了的视图）：

```json
{
  "status": "binding-issues",
  "sourceViewType": "MyUi.Views.OrderView",
  "mode": "layout-only",
  "theme": "light",
  "pixelSize": "1280x800",
  "bindingIssueCount": 1,
  "bindingIssues": [
    "TextBlock.Text <- Path=CustomerNmae（数据源 OrderPreviewVm）：BindingExpression path error: 'CustomerNmae' property not found on 'object' ''OrderPreviewVm''"
  ],
  "layoutIssueCount": 1,
  "layoutIssues": [
    "[text-truncated] TextBlock#OrderTitle「订单 #1024 · Contoso 有限公司…」：文本需要宽度 237.5，可用 180"
  ],
  "outDir": "C:\\Users\\me\\AppData\\Local\\Temp\\agent-render-cache\\…\\render-…",
  "snapshot": "…\\snapshot.png"
}
```

`status` 为 `ok` / `binding-issues` / `failed:<阶段>`（多组合渲染的汇总为 `ok` / `binding-issues` / `failed`）。布局问题只是线索，不影响 `status`，由代理对照截图确认。完整字段见 [references/cli.md](references/cli.md)。

## 离屏交互与 GIF 动图导出

![离屏动画抽帧与 GIF 导出演示](docs/images/sample-animation.gif)

> 以上动图由本工具真实离屏渲染抽帧（`animate.atMs` 25 fps 区间采样）并经 `export-gif.ps1`（`paletteMode: diff` + `mergeStaticFrames`）自动合成。

除了静态页面截图，Agent Render 还可以在离屏进程里按步骤驱动控件状态与 Storyboard 动画，并把取出的帧直接合成循环 GIF，方便代理和开发者验收展开/折叠、状态切换与动效细节：

1. **离屏驱动交互与动画抽帧**（WPF 完整支持；Rust GPUI 支持 `animate` 实时录帧、`custom` 与延时截图）：
   - WPF 通过 `steps` 依次执行 `set`（改属性）、`setData`（改 ViewModel）、`invoke`（UI 自动化点击/切换）、`command`、`state`（VisualState）、`focus`、`animate`（Storyboard / EventTrigger 动画取帧）与 `custom`（自定义工厂步骤）。
   - Rust GPUI 支持 `animate: { atMs }` 实时按时刻/fps 录帧、`custom`（调用 `view_factory.rs` 中的 `pub fn run_step` 驱动状态或启动动效）以及无动作延时截图，产物直接兼容 `steps-overview.png` 与 `export-gif.ps1` / `export_gif`。
   - `animate.atMs` 支持离散时刻数组（如 `[0, 120, 240, 360]`）或连续采样区间（如 `{ "fromMs": 0, "toMs": 400, "fps": 25 }`，最多 300 帧），每帧带独立截图与 `changedBoundsDip` 变化区域，并自动拼成 `steps-overview.png`。
2. **一键合成循环 GIF**（需要 FFmpeg 5.1+）：
   - 代理可直接调用 MCP 工具 `export_gif`，或在命令行运行 `scripts/export-gif.ps1`。
   - 支持按控件 `x:Name` 自动裁剪（`element` + `padding`）、等比缩放（`maxWidth`）、调色板模式（`paletteMode: "diff"` 优化局部动效色彩）、抖动策略（`dither`）、自动合并相邻静止帧（`mergeStaticFrames: true`）以及首尾停顿时间。

示例：先对控件展开动画按 25 fps 抽帧，再按 `x:Name` 自动裁剪导出循环 GIF：

```powershell
# 1. 离屏执行交互步骤并按区间抽帧
$renderDir = .\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView -Steps .\steps.json

# 2. 按控件区域自动裁剪并合成循环 GIF（合并静止帧 + 局部 diff 调色板）
.\scripts\export-gif.ps1 -RenderDir $renderDir -Step expand `
    -Element OrderDrawer -Padding 12 -MaxWidth 640 `
    -PaletteMode diff -MergeStaticFrames -OutputPath .\drawer-expand.gif
```

更多步骤语法与 GIF 参数见 [references/steps.md](references/steps.md) 与 [references/cli.md](references/cli.md#scriptsexport-gifps1)。

## 接入业务项目

不接入也能用（代理传程序集路径和视图类型即可）。接入后代理可以按名称渲染页面，并在结束前自动验证：

1. **登记视图**：把 [templates/agent-render.json](templates/agent-render.json) 复制到业务仓库根目录，填写程序集、视图类型、主题 / 尺寸、构建命令，以及每个视图对应的源文件（`watch`）。
2. **约定规则**：把 [templates/agent-rules.md](templates/agent-rules.md) 的内容加入业务仓库的 `AGENTS.md`（Codex）或 `CLAUDE.md`（Claude Code），要求修改界面后渲染验证并在回复中给出结论。
3. **结束前自动验证**：`agent-render.json` 里设置 `"verifyOnStop": true`，然后在本机授权这个项目：

   ```powershell
   pwsh -ExecutionPolicy Bypass -File <插件或克隆目录>\scripts\trust-project.ps1 -Path C:\work\MyApp
   ```

   Claude Code 插件自带的 Stop hook 会在代理结束本轮前，渲染 `watch` 命中改动的视图；有渲染失败或绑定错误时阻止结束，让代理继续修复。同一份改动只验证一次。hook 会执行配置中的 `build` 命令并运行业务程序集，所以**只对授权过的项目生效**；授权记录保存在本机（不在仓库里），`agent-render.json` 被修改后需要重新授权，未授权时 hook 只提示一次如何授权。Codex 需要按 [templates/codex-hooks.json](templates/codex-hooks.json) 自行配置（尚未在真实 Codex 中验证）。

   装了插件后，每轮结束都会启动一次 hook 进程（约 1 秒），没有 `agent-render.json` 的项目会立即退出。

ViewModel 需要构造参数或 stub 服务时，在预设中用 `dataContextFactory` 指定一个无参静态工厂方法；还需要配置资源、等待异步加载完成时，用 `factoryFile` 指向业务仓库中的 `ViewFactory.cs`。字段说明见 [integration.md](references/integration.md#业务项目接入agent-renderjson兼容旧-wpf-renderjson)。

## 命令行使用

不通过代理时，也可以直接调用 `scripts/` 下的 PowerShell 脚本（MCP 工具内部调用的就是它们）：

```powershell
git clone https://github.com/ayueryi/wpf-offscreen-render.git
cd wpf-offscreen-render
$ui = 'C:\work\MyApp\bin\Debug\net8.0-windows\MyApp.dll'   # 换成你的业务程序集

# 渲染内置样例，确认环境可用
.\scripts\render.ps1

# 渲染业务视图：TFM 与位数自动推断；同一组程序集第二次起跳过构建
$out = .\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView -DataContextType MyUi.Preview.OrderPreviewVm -Theme dark
Invoke-Item (Join-Path $out 'snapshot.png')

# 按 animation-steps.json 取帧后导出 GIF（需要 FFmpeg）
$animationOut = .\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView -Steps .\animation-steps.json
.\scripts\export-gif.ps1 -RenderDir $animationOut -OutputPath .\interaction.gif

# 多主题 × 多尺寸，返回含 matrix.json 与 overview.png 的目录
.\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView -Theme light, dark -Size 1280x800, 800x600

# 只截某个 x:Name 元素（另存 element.png）
.\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView -Element OrderGrid

# 修改前后对比：先渲染一次作为基线，改完再渲染一次
$before = .\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView
# …修改并重新构建业务项目…
$after = .\scripts\render.ps1 -AssemblyPath $ui -ViewType MyUi.Views.OrderView
.\scripts\compare-snapshots.ps1 -Before $before -After $after

# 按业务项目的预设渲染（先执行预设中的构建命令）
.\scripts\render.ps1 -Config C:\work\MyApp -Preset OrderList -Build

# Avalonia：-Stack 可省略（按程序集引用自动识别），宿主按业务程序集选 net8.0+ TFM 与 Avalonia 12.x 包（11.x 程序集仍走 11.3.22）
$out = .\scripts\render.ps1 -AssemblyPath $avaUi -ViewType MyUi.Views.OrderView -Stack avalonia -Theme light

# Rust / GPUI：按预设渲染（推荐，Cargo 增量构建并复用业务 workspace 的 target/ 目录）
.\scripts\render.ps1 -Config C:\work\MyGpuiApp -Preset Dashboard

# Rust / GPUI：直传 Cargo.toml 与视图工厂函数（-NoDefaultFeatures 可跳过 CUDA / 训练等重型非 UI 特性）
.\scripts\render.ps1 -Stack gpui -CargoManifest C:\work\MyGpuiApp\Cargo.toml -Package my-workbench `
    -ViewFactory my_workbench::preview::dashboard -AssetsFactory my_workbench::AppAssets -NoDefaultFeatures `
    -Theme dark, light -Width 1440 -Height 900
```

需要一次性定制视图创建过程时，可以用两步脚本：`new-agent-harness.ps1` 生成临时工程，修改其中的 `ViewFactory.cs`（或 GPUI 的 `src/view_factory.rs`），再用 `invoke-agent-render.ps1` 渲染（旧的 `new-wpf-harness.ps1` / `invoke-wpf-render.ps1` 仍作为兼容入口保留）。全部参数、输出文件与退出码见 [references/cli.md](references/cli.md)。

**环境要求**：

| 项目 | 要求 |
| --- | --- |
| 系统与 Shell | Windows；PowerShell 7+。WPF `-WindowHost` 与 Rust GPUI 还需要交互式桌面会话 |
| .NET SDK | 能构建目标框架的 SDK，例如 .NET 8 / 9 / 10 SDK（MCP 服务器与 .NET 宿主必需；也能构建 .NET Framework 目标） |
| 运行时 | WPF / WinForms 的 .NET 宿主需要对应版本的 `Microsoft.WindowsDesktop.App`；.NET Framework 宿主需要对应版本的 .NET Framework（Windows 10 / 11 自带 4.8 / 4.8.1）；Avalonia 宿主需要 .NET 8+ 运行时（自带 Skia，无 WindowsDesktop 依赖） |
| .NET Framework 引用程序集 | 已安装 Developer Pack，或可以访问 NuGet（SDK 会自动还原） |
| Rust 工具链（可选） | 渲染 Rust GPUI 视图时需要本机安装 `cargo` / `rustc`（MSVC 工具链），目标 crate 需提供 `lib` 目标 |
| FFmpeg（可选） | 使用 `export_gif` / `export-gif.ps1` 导出动图时需要 FFmpeg 5.1+（含 `ffprobe`） |
| 目标程序 | WPF：.NET Framework 4.7.2 / 4.8 / 4.8.1 或 .NET 5 – 10；Avalonia：11.x / 12.x（.NET 8+）；WinForms：.NET Framework 4.7.2 – 4.8.1 或 .NET 5 – 10；Rust GPUI：0.2.x。不支持 .NET Core 3.x |

自查：`dotnet --list-sdks`、`dotnet --list-runtimes | Select-String WindowsDesktop`、`$PSVersionTable.PSVersion`。

## 工作原理

```mermaid
flowchart LR
    A["代理<br/>Antigravity / Codex / Claude Code"] -->|MCP 工具| B["MCP 服务器<br/>mcp/"]
    U["命令行"] --> C
    B --> C["scripts/render.ps1<br/>预设 · 缓存 · 多组合"]
    C -->|生成或复用| D["临时宿主工程<br/>%TEMP%"]
    D -->|独立进程| E[".NET：加载程序集 · 布局<br/>Rust GPUI：Cargo 源码链接"]
    E --> F["WPF / Avalonia：RenderTargetBitmap<br/>WinForms：DrawToBitmap<br/>GPUI：屏外 PopUp + PrintWindow"]
    E --> G["绑定检查 · 布局检查<br/>交互步骤 · 动画抽帧"]
    F --> H["summary.json<br/>PNG / GIF 产物 · 结论"]
    G --> H
    H --> A
```

每次渲染都在一个新的临时进程中完成：

1. 按业务程序集引用或 `Cargo.toml` 推断技术栈、目标框架与位数，在 `%TEMP%\agent-render-cache` 生成（或复用缓存的）独立宿主工程（Rust GPUI 自动复用业务 workspace 的 `target/` 目录）。
2. 启动渲染宿主：.NET 宿主在 STA 线程创建 `Application` 并挂上绑定检查与自检；GPUI 宿主安装 panic hook，创建无焦点屏外 `PopUp` 窗口并精确调整客户区尺寸。
3. 创建真实视图并完成布局：WPF 默认直接 Measure / Arrange，`-WindowHost` 时放进屏幕外窗口；Avalonia 挂到无头窗口；WinForms 放进**从不显示**的容器 `Form` 并强制创建句柄；GPUI 将业务工厂返回的 `Entity<V>` 直接作为窗口根视图（兼容 `gpui_component::Root`）并等待帧稳定。
4. 等待视图就绪后出图（WPF / Avalonia 用 `RenderTargetBitmap`，WinForms 用 `Control.DrawToBitmap`，GPUI 用 `PrintWindow(PW_CLIENTONLY | PW_RENDERFULLCONTENT)`），输出视觉树布局检查与 `summary.json`；配置了 `steps` 时继续按步交互/抽帧，并可交给 `export_gif` 合成循环动图。

<details>
<summary>宿主内部细节</summary>

- `Application` 使用 `ShutdownMode.OnExplicitShutdown`，所有工作在 Dispatcher 消息循环中异步执行，`await` 不阻塞 UI 线程。
- 绑定监听：`PresentationTraceSources.DataBindingSource` 级别设为 `Warning` 并挂自定义 `TraceListener`；自检探针绑定到唯一标记路径 `WpfRenderSelfCheck_<GUID>`，只过滤这一条，其余告警全部记录。
- `window-host` 模式：窗口位于 `(-20000, -20000)`，`ShowActivated=false`、`ShowInTaskbar=false`、`WindowStyle=None`、`ResizeMode=NoResize`，截取 `Window.Content`。
- `ViewFactory.WaitUntilReadyAsync` 返回后再执行一轮 `ContextIdle` + `UpdateLayout`，然后渲染 `ceil(W×DPI/96) × ceil(H×DPI/96)` 像素的位图。
- WinForms 宿主：视图 `Dock=Fill` 进隐藏容器，反射调用内部 `Control.CreateControl(true)` 创建全部句柄；布局仍按 96 DPI（进程 DPI 不感知），DPI 只决定位图缩放。绑定分两步：挂上之前逐个预检、摘掉成员写错的绑定并计为绑定问题；挂上之后重读每个绑定登记格式化 / 转换失败。
- 产物：`snapshot.png`、`manifest.json`、`layout.json`、`binding-errors.txt` / `.json`、`summary.json`，以及构建与渲染日志。
- 执行器只对自己启动的渲染子进程设置超时（默认 120 秒），只关闭自己创建的窗口。

</details>

## 文档

| 文档 | 内容 |
| --- | --- |
| [SKILL.md](skills/agent-render/SKILL.md) | 代理工作流：何时用、怎么调用、如何读结果与报告 |
| [references/cli.md](references/cli.md) | 全部脚本参数、渲染模式、输出文件与字段、退出码、尺寸与 DPI |
| [references/integration.md](references/integration.md) | 接入业务界面：`agent-render.json`、程序集与框架推断、DataContext 与 `ViewFactory.cs`、资源与主题、异步就绪 |
| [references/steps.md](references/steps.md) | 交互步骤与动画取帧：动作类型、元素定位、等待、结果与限制 |
| [references/verification.md](references/verification.md) | 产物验收、布局检查解读、视觉基线比较、故障定位、已知限制、性能验证边界 |
| [CHANGELOG.md](CHANGELOG.md) | 版本记录 |

## 开发与测试

```powershell
.\tests\run-tests.ps1                    # 全部端到端用例（需要 .NET 8 与 .NET 10 SDK）
.\tests\run-tests.ps1 -Quick             # 只跑内置样例与松散 XAML
.\tests\run-tests.ps1 -Filter 'net472*'  # 按名称筛选；-KeepArtifacts 保留产物
.\tests\test-export-gif.ps1              # 验证 GIF 选帧、裁剪和时长（需要 FFmpeg 和 ffprobe）
.\tests\validate-plugins.ps1             # 插件清单、版本号与 skill 链接一致性
dotnet run --project mcp/AgentRender.Tests -- --root .   # MCP 客户端测试（非 Windows 上只测协议）
```

CI 在 Windows 上运行全部端到端用例（含 MCP），在 Linux 上运行 MCP 协议测试、插件清单检查与 `claude plugin validate --strict`。

修改行为时同步更新 `SKILL.md`、`references/` 与本 README；`SKILL.md` 的 `description` 决定代理何时加载此 skill。发布新版本时同时修改 `VERSION`、三份插件清单（`.claude-plugin/plugin.json`、`.codex-plugin/plugin.json`、根目录 `plugin.json`）与 `mcp/AgentRender/AgentRender.csproj` 中的版本号，并更新 `CHANGELOG.md`。

<details>
<summary>测试覆盖</summary>

| 覆盖范围 | 用例 |
| --- | --- |
| 渲染模式、主题、DPI、衬底 | `sample-light`、`sample-dark-dpi144`、`sample-window-host`、`sample-transparent` |
| 免代码接入 | `xaml-ok`、`net8-view`、`net472-view` |
| 绑定错误检出与解析 | `xaml-binding-error`、`net8-broken-binding`、`net472-broken-binding` |
| 布局检查：五类问题全部检出、正常布局零误报 | `net8-layout-problems`、`net472-layout-problems`、`net8-scroll-no-false-positive` |
| 缓存、多组合、元素截图、前后对比 | `render-cache`、`render-matrix`、`net8-element`、`net8-element-offset`、`net8-element-missing`、`compare-snapshots` |
| 缓存键与过期清理 | `cache-key`、`cache-cleanup`、`lock-timeout` |
| 资源字典与 `{theme}` 占位符 | `resource-dictionary` |
| 交互步骤与动画取帧 | `steps-net8`、`steps-net472`、`steps-layout-only`、`steps-failure`、`steps-custom` |
| DataContext 工厂与预设 | `factory-method`、`factory-file`、`preset` |
| MCP 服务器与 Stop hook | `mcp-server`、`stop-hook` |
| 框架 / 位数推断与拒绝 | `net472-x86-view`、`sample-net10`、`reject-mixed-runtimes`、`reject-lower-tfm`、`reject-platform-conflict` |
| Avalonia 技术栈 | `avalonia`、`avalonia-layout` |
| WinForms 技术栈 | `winforms-sample`、`winforms-net8-view`、`winforms-net48-view`、`winforms-factory-method`、`winforms-broken-binding`、`winforms-text-fit`、`winforms-empty-source`、`winforms-small-viewport`、`winforms-layout-problems`、`winforms-scroll-no-false-positive`、`winforms-form-load`、`winforms-element`、`winforms-element-missing`、`winforms-dark-rejected`、`winforms-window-host-rejected`、`winforms-steps-rejected`、`winforms-xaml-rejected` |

</details>

<details>
<summary>仓库结构</summary>

```text
agent-render/
├── .claude-plugin/               # Claude Code 插件清单与市场清单
├── .codex-plugin/plugin.json     # Codex 插件清单
├── .agents/plugins/              # Codex 市场清单
├── codex.mcp.json                # Codex 插件的 MCP 服务器配置（不用 .mcp.json，避免打开本仓库时被当作项目 MCP 配置加载）
├── skills/agent-render/  # Agent Skill（两家共用）与 Codex 元数据
├── hooks/                        # Stop hook：结束前渲染受影响视图
├── mcp/                          # MCP 服务器、启动器、桥接脚本与客户端测试
├── scripts/                      # render / export-gif / compare / 生成器 / CargoHost / 执行器 / 图像工具 / 项目授权
├── assets/                       # 渲染宿主模板：wpf/、avalonia/、winforms/、gpui/（Rust 运行时 crate）与共享的 shared/
├── templates/                    # 业务项目接入模板
├── references/                   # 详细文档
├── tests/                        # 端到端测试、插件清单检查与样例程序集
├── docs/images/                  # README 截图
└── VERSION / CHANGELOG.md
```

`assets/` 是宿主模板，不要在仓库里改成某个业务页面；业务定制放在业务仓库（`factoryFile`）或生成出来的临时工程里。

</details>

## 安全约定

- 只在独立的临时进程中渲染；不启动业务程序，不连接设备，不访问现场数据。接入时用样例数据或 stub 隔离构造函数和 `Loaded` 中的副作用。
- 只对自己启动的渲染子进程施加超时与终止，只关闭自己创建的窗口，不会结束其他程序。
- 临时工程与渲染产物位于 `%TEMP%`，不写入业务仓库；缓存超过 7 天未使用会自动清理。
- 预设中的 `build` 是参数数组，不经过 shell；只在调用方显式要求构建时执行。
- Stop hook 会执行仓库配置的构建命令并运行业务程序集，只对用户用 `trust-project.ps1` 授权过的配置生效，配置修改后授权自动失效。
- 渲染类 MCP 工具（`render_view`、`render_matrix`、`compare_snapshots`、`export_gif`、`self_test`）不声明只读，代理客户端会按正常的工具审批流程处理。

## 参考

- [RenderTargetBitmap（WPF）](https://learn.microsoft.com/en-us/dotnet/api/system.windows.media.imaging.rendertargetbitmap)
- [Control.DrawToBitmap（WinForms）](https://learn.microsoft.com/en-us/dotnet/api/system.windows.forms.control.drawtobitmap)
- [WPF Threading Model](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/threading-model)
- [WPF Layout](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/layout)
- [Technology Regions Overview（airspace）](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/technology-regions-overview)
