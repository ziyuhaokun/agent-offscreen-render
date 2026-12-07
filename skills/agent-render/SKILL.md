---
name: agent-render
description: 在独立临时进程中把真实 WPF UserControl、Page、Window、松散 XAML，Avalonia Control / AXAML，WinForms UserControl / Form，或 Rust GPUI 视图离屏渲染成 PNG，同时返回绑定错误、布局问题、实际尺寸与 DPI 摘要，用于界面预览、布局 / 主题 / 数据绑定检查和视觉回归。用户要渲染、截图、预览 WPF / Avalonia / WinForms / GPUI / Rust / XAML / AXAML 界面，或对比改动前后效果时使用（render, screenshot, preview, WPF visual regression, WinForms screenshot, GPUI screenshot）。不适用于 WinUI、UWP、MAUI。
---

# Agent 多技术栈离屏渲染

**给 AI 一双看 WPF / Avalonia / WinForms / Rust GPUI 的眼睛。**

在独立临时进程中创建 WPF、Avalonia、WinForms 或 Rust GPUI 的界面，输出 PNG；使用真实控件、真实样式和确定的样例数据，不启动业务程序。渲染需要 Windows；WPF 的 `windowHost` 与 GPUI 离屏弹窗截图还需要交互式桌面会话。

## 仓库根

「仓库根」是 **agent-render 工具仓库根目录（仓库地址仍为 ayueryi/wpf-offscreen-render）**，必须同时存在：

- `scripts/render.ps1`
- `mcp/start.ps1`
- `references/cli.md`、`references/integration.md`、`references/steps.md`、`references/verification.md`

按顺序取第一个通过全部校验的路径：

1. 环境变量 `AGENT_RENDER_ROOT`。
2. 若本 `SKILL.md` 位于工具仓库的 `skills/agent-render/` 下，沿其祖先目录向上查找。

Skill 被单独复制到其他目录时必须设置 `AGENT_RENDER_ROOT`；不要按固定层数、当前工作区名称或模糊搜索猜路径。找不到时停止并告诉用户，不要调用脚本。MCP 启动器会通过 `--root` 把同一仓库根传给服务器。

脚本、文档和 MCP 参数一律使用仓库根的绝对路径；`preset` 还需要业务项目根目录的绝对 `config`。

## 工具路由

| 需求 | MCP 工具 | 脚本 / 限制 |
| --- | --- | --- |
| 读取业务预设 | `list_views` | 需要业务根的绝对 `config` |
| 按预设或单次渲染 | `render_view` | 支持 `config`、`preset`、`factoryFile`、`steps`；不传视图参数会按默认技术栈渲染内置样例 |
| 直接程序集的多主题 / 尺寸 / DPI | `render_matrix` | 不支持 `config`、`preset`、`factoryFile`、`steps`；预设多组合使用 `render_view` 或 `render.ps1` |
| 导出动画 GIF | `export_gif` | 也可用脚本 `export-gif.ps1`；支持 `element` 自动裁剪、`maxWidth` 缩放与 `mergeStaticFrames`，需要 FFmpeg 5.1+ |
| 前后对比 | `compare_snapshots` | 脚本为 `compare-snapshots.ps1` |
| 查询布局树 | `get_layout` | 读取某次渲染的 `layout.json` |
| 环境自检 | `self_test` | 或运行 `{仓库根}\tests\run-tests.ps1 -Quick` |

## 决策

1. 工具列表有 `render_view` 时优先使用 MCP；没有时使用 `{仓库根}\scripts\render.ps1` 等脚本，不要假装调用 MCP。
2. 业务根有 `agent-render.json`（兼容旧 `wpf-render.json`）时先 `list_views`，再用 `render_view(config, preset)`；修改业务代码时加 `build: true`。脚本模式使用 `render.ps1 -Config <业务根> -Preset <名称>`，改了业务代码要加 `-Build`（否则渲染的是上次构建的旧程序集，拿到的 ok 是假的）。
3. 没有预设时先构建业务项目，再传 `assemblyPaths`（优先应用 exe 输出目录）和 `viewType` 或 `xaml`。不传视图参数得到的是内置样例，不可作为业务验收。
4. 默认使用 `layout-only`。只有依赖 `Loaded`、`PresentationSource`、窗口祖先、实际承载尺寸，或工厂返回 `Window` 时才用 `windowHost`；无交互桌面会话中不要选它。
5. DataContext 无参预览 VM 用 `dataContextType`；需要构造参数或 stub 用 `dataContextFactory`；需要资源、异步就绪、选中态或清理用 `factoryFile`。字段见 `{仓库根}\references\integration.md`。Avalonia 可传 `stack: "avalonia"` 或让工具从程序集引用自动识别；Avalonia 使用 `avares://` / 文件资源，不使用 WPF `pack://`。

Avalonia 只支持初始截图、主题 / 尺寸 / DPI、绑定与布局检查、元素截图和快照对比；不支持 `windowHost` 与交互步骤，传 `steps` 会明确失败而不会静默跳过。

WinForms 同样只支持初始截图、尺寸 / DPI、绑定与布局检查、元素截图和快照对比：只支持 `light` 主题，传 `theme: dark`、`steps`、`xaml`、`resourceDictionaries` 或 `windowHost` 都会明确失败；视图用 `viewType` 指定 `UserControl` / `Form`，预览数据注入到视图里 `DataSource` 为空或指向该类型的 `BindingSource`。限制：`DrawToBitmap` 画不出 `RichTextBox`、`WebBrowser`、ActiveX 等原生内容；绑定成员写错时会被**摘掉并记为绑定问题**（退出码 2，不会弄崩这次渲染），只有 `Load` 里才添加的坏绑定无法先摘掉，会让整次渲染失败；数据源还没赋值（`BindingSource.DataSource` 为空）的绑定会被跳过并保持未解析，不报成绑定问题；请求的 DPI 只把位图按比例放大，布局仍按 96 DPI。

Rust / GPUI（`stack: "gpui"` 或传入 `cargoManifest`）：宿主在缓存目录生成独立 Cargo 工程，直接源码链接业务 crate（复用业务 workspace 的 `target` 目录），通过屏外无焦点 `PopUp` 窗口 + `PrintWindow(PW_CLIENTONLY | PW_RENDERFULLCONTENT)` 截图。使用 `cargoManifest`、`package`、`viewFactory`（`fn(&str, &mut Window, &mut App) -> Entity<V>`），可选 `assetsFactory`、`features`、`noDefaultFeatures`（用于跳过训练 / CUDA 等重型非 UI 特性）与 `factoryFile`（`view_factory.rs`）。支持 `light` / `dark` 主题、尺寸、多组合矩阵、快照对比，以及原生动作录制与步骤驱动（`animate: { atMs }` 实时按时刻/fps 录帧、`custom` 调用 `view_factory.rs` 的 `pub fn run_step`、无动作 `waitMs` 延时截图），产物可直接交给 `export_gif` / `export-gif.ps1` 导出循环 GIF；不支持 `xaml`、`resourceDictionaries`、`windowHost`、`element` 裁剪及 WPF 专用动作（`set` / `setData` / `invoke` / `command` / `state` / `focus` / `waitFor`）；Rust 为编译期强类型，无运行时绑定错误（`bindingTraceVerified` 为 `null`）。

`self_test` 用于首次安装、工具或 Windows Desktop Runtime 变化、`failed:start`，或怀疑环境异常时；不要每次改 UI 都运行。

## 最短路径

1. 渲染一次：MCP 按上面的路由调用；脚本用 `render.ps1`。多主题 / 尺寸 / DPI 的预设用 `render_view` 或脚本预设，多组合直传参数才用 `render_matrix`。
2. **先读 JSON，再检查 PNG。** 不把摘要、退出码或 manifest 当成视觉验收的替代品。

`status`：`ok` / `binding-issues` / `failed:<阶段>`（`build` / `locate` / `start` / `render` / `timeout` / `step`）。退出码 `0` 表示通过，`2` 表示绑定问题，`1` 或 `3` 表示失败。`bindingTraceVerified` 为 false 时绑定统计不可信。`layoutIssues`（`text-truncated` / `clipped` / `overlap` / `zero-size` / `out-of-viewport`）是线索，不影响状态；对照截图确认，坐标用 `get_layout`。`get_layout` 按 `kind` 筛选时，`issueCount` 是筛选后的条数，别把 0 当成「没问题」——看 `totalIssueCount`；`nodesTruncated` 为 true 时查不到元素不代表它不存在。失败看 `buildErrors` / `error` 和 `outDir` 下日志。排障见 `{仓库根}\references\verification.md`。

报告真实页面还是样例、模式、主题、尺寸、DPI、状态、绑定监听可信度、绑定与已确认的布局问题，以及未覆盖的 Popup / HWND / native host / 默认主题悬停触发器 / 未等待的异步。

## 需要时再走

- **交互**：用 `steps` 验证展开、输入、点击、Tab、VisualState 和动画。步骤不能与多个主题 / 尺寸 / DPI 同时使用；用 `waitFor` 等明确完成信号，不要只靠 `waitMs`。默认主题 `IsMouseOver` / `IsPressed` 触发器离屏截不到，`state` 会明确报错。动作会运行真实业务代码，只对样例 VM / stub 服务执行。写法见 `{仓库根}\references\steps.md`。
- **动画交付**：`animate.atMs` 支持数组或 `{ fromMs, toMs, stepMs | fps }` 采样区间。完成取帧后，可用 MCP `export_gif` 或 `{仓库根}\scripts\export-gif.ps1 -RenderDir <渲染结果目录> -Step <步骤名> -OutputPath <GIF 路径>` 导出循环动图；用 `element`（脚本 `-Element`）按 `x:Name` 自动裁剪控件区域，`maxWidth` 控制尺寸，`paletteMode: "diff"` 优化局部动画色彩，`mergeStaticFrames: true` 合并静止帧。交付前检查首帧、展开态、回收态及 GIF 时长。参数见 `{仓库根}\references\cli.md`。
- **改动对比**：改前后保持机器、字体、资源、样例数据、尺寸、主题、DPI 和动画状态一致，再用 `compare_snapshots`。查看 `changedBoundsDip`、`environmentDifferences` 和差异图。
- **一次性探查**：用 `{仓库根}\scripts\new-agent-harness.ps1 -Stack wpf|avalonia|winforms` 生成工程，再用 `invoke-agent-render.ps1 -HarnessDir` 渲染；异步页面在 `ViewFactory.WaitUntilReadyAsync` / `WaitUntilReady` 等明确完成信号。

## 产物生命周期

1. 先读取 JSON、日志并实际查看 PNG。
2. 用户要保留时，先把快照或基线移动到稳定目录，再清理其余临时文件并报告稳定路径。
3. 用户不需要时，在最终回复前删除本次 `render-*` / `matrix-*` `outDir` 和一次性 harness；不要把已删除的临时路径当作交付物。
