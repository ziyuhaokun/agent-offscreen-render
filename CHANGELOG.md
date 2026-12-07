# 更新日志

版本号记录在 `VERSION`，并与 `.claude-plugin/plugin.json`、`.codex-plugin/plugin.json`、`plugin.json`、`mcp/AgentRender/AgentRender.csproj` 保持一致（`tests/validate-plugins.ps1` 检查）。渲染结果的 `manifest.json` / `summary.json` 记录生成它的 `toolVersion`。

## 2.6.0 – 2026-12-07

### 架构深化第五批（工具链、能力表、预设、GPUI 运行时与 GIF 规划）
- **统一宿主工具链 seam**（`scripts/HostToolchain.ps1` + `scripts/DotnetHost.ps1` + `scripts/CargoHost.ps1`）：将 `.NET` 与 `Cargo` 两个宿主构建系统的推断、缓存键片段、工程生成、缓存刷新与构建定位收拢到对等 adapter；`Cache.ps1` 新增通用 `Get-AgentRenderCacheKey` 并移除硬编码工程标记，`render.ps1` / `new-agent-harness.ps1` / `invoke-agent-render.ps1` 不再各自维护 `dotnet`/`cargo` 平行分支。
- **能力表与前置门禁单一来源**（`scripts/Stack.ps1`）：补齐步骤动作清单、`waitFor` 支持、动画模式、`custom` 处理器符号模式与默认矩阵主题，新增共享校验 `Assert-AgentRenderStackInputs`；`Steps.ps1`、`CargoHost.ps1`、`new-agent-harness.ps1`、`render.ps1` 与 MCP `RenderTools.cs` 不再各自硬编码栈名分支（修复自动识别 WinForms 矩阵默认误传 `dark` 以及 `new-agent-harness.ps1` 遗漏 `pack://` 拦截的问题），并同步更新 `stack-profile` 用例覆盖 4 栈。
- **深化预设模块**（`scripts/Preset.ps1`）：新增 `Find-WpfRenderConfig`、`Resolve-PresetRelativePath` 与 `Resolve-WpfRenderPresetParameters`，统一 `render.ps1`、`list-views.ps1` 与 `hooks/verify-on-stop.ps1` 的配置向上查找、路径/URI 归一与显式参数互斥覆盖逻辑，消除 `$script:ExplicitParameterOverrides` 跨模块泄漏。
- **拆分 GPUI 运行时与收拢入口**（`assets/gpui/agent-render-gpui/`）：将 1,008 行单体 `lib.rs` 拆分为纯逻辑 `contract.rs`、Win32 抓帧 adapter `capture.rs` 与编排 `lib.rs`；以单一链式入口 `Host::new(...).with_assets(...).with_steps(...).run()` 取代 4 个排列组合函数，去重步骤截屏逻辑，并补齐 6 项 `cargo test` 纯单测。
- **分离 GIF 纯规划与 FFmpeg 执行**（`scripts/GifPlan.ps1` + `scripts/export-gif.ps1`）：将帧选择、PNG IHDR 校验、DPI 元素裁剪、滤镜构造与厘秒级 `ffconcat` 时间轴量化抽离为不依赖 FFmpeg 的进程内模块。

## 2.5.0 – 2026-12-07

### Rust GPUI 离屏渲染与原生动作/GIF 录制
- 新增 Rust GPUI（0.2.x）离屏渲染技术栈（`-Stack gpui` / `cargoManifest`），通过独立临时 Cargo 宿主工程源码链接业务 crate 并复用业务 workspace 的 `target/` 目录，支持 `noDefaultFeatures` / `features`、`light` / `dark` 主题、多组合矩阵与快照对比。
- 扩展 GPUI 原生步骤驱动与实时录帧能力：
  - 支持 `animate: { atMs }`（离散时刻数组或 `{ fromMs, toMs, fps | stepMs }`）实时采样，录制循环内采用内存帧缓冲 + 让出事件循环完成 D3D11 呈现，采样结束后再统一编码 PNG，避免 debug 模式下 PNG 压缩阻塞动画重绘。
  - 支持 `custom` 步骤调用 `view_factory.rs` 中的 `pub fn run_step(&Entity<V>, &str, &HashMap<String, String>, &mut Window, &mut App) -> Result<(), String>`，由 `CargoHost.ps1` 自动检测并绑定 `run_with_steps` / `run_with_assets_and_steps` 入口（未实现 `run_step` 的既有工程保持完全兼容）。
  - 支持无动作 `waitMs` 延时截图步骤，计算逐帧 `changedBoundsDip` 并输出标准 `steps.json` 与 `steps-overview.png`，直接兼容 `export-gif.ps1` 与 MCP 工具 `export_gif`。

## 2.4.0 – 2026-12-03

### 动画抽帧与 GIF 导出增强
- 新增 MCP 工具 `export_gif`，支持通过 MCP 直接将单次渲染动画帧、步骤截图或有序 PNG 导出为循环 GIF。
- `scripts/export-gif.ps1`（及 `export_gif`）新增按控件 `x:Name` 自动裁剪（`-Element` / `-Padding`）、等比缩放（`-MaxWidth`）、调色板模式（`-PaletteMode full|diff`）、抖动算法（`-Dither`）与静止帧合并（`-MergeStaticFrames`）；阶段一解码归一化改用无压缩 `pam` 中间帧以减少 I/O 与压缩耗时。
- 交互步骤 `animate.atMs` 支持区间采样对象 `{ fromMs?, toMs, stepMs | fps }`（最多展开 300 帧）；动画帧文件名增加序号前缀（`frame-000-0150ms.png`）避免重复时刻覆盖，并为 `animate` 步骤补充对应 `layout.json`。

## 2.3.0 – 2026-11-30

### 动画 GIF 导出
- `scripts/export-gif.ps1` 支持从单次渲染结果或有序 PNG 导出循环 GIF。可选择动画步骤、保留采样间隔、指定逐帧时长、裁剪画面与添加首尾停顿。
- 导出时统一解码为 RGBA，并在发布文件前核对实际帧数。混合像素格式的 PNG 可一起导出，损坏帧或帧数不符会报错。
- 新增 GIF 导出回归，检查帧数、顺序、颜色、时长、裁剪和损坏帧。

### 深度审计第一批修正
- `get_layout`：补 `totalIssueCount`（布局真实条数，与筛选后的 `issueCount` 区分）与 `nodesTruncated`；`kind` 拼错时直接报错并列出可选值（以前返回空列表 + `issueCount: 0`，看起来像「这类问题一个都没有」）；节点被截断时 `note` 不再断言「视图里没有这个元素」。
- `render_matrix`：默认主题按技术栈取，`stack: winforms` 时只渲染 `light`（以前默认 `light` + `dark`，WinForms 的 dark 必失败，整个矩阵汇总成 exit 1）。
- `render_matrix` 的服务端超时从 30 分钟降到 25 分钟：Codex 插件的 `tool_timeout_sec` 正是 1800 秒，两边同时超时时客户端会抢走服务端的超时结论与 `outDir`。
- 业务 `build` 移到缓存宿主互斥量之内：以前两个会话同时 `build: true` 会对同一 `bin` / `obj` 并发构建，偶发 `failed:build`。
- 缓存键：改用**推断出的** TFM / 位数 / Avalonia 包版本（不再用原始参数），大小写与空格归一；并把 `scripts\*.ps1` 与 `VERSION` 一并纳入 —— 只改推断规则（TFM、位数、Avalonia 基线）而不改模板时，旧宿主也必须失效。
- 修一个比审计结论更严重的真问题：资产目录用 `..\assets\<栈>` 这类相对路径，**按调用方当前位置解析**。CWD 不在 `scripts\` 时一个模板 `.cs` 都哈希不到，于是改了宿主源码后缓存不失效、继续跑旧宿主（测试假绿的一个来源）。现在统一转绝对路径，并有用例锁定。
- `-RetentionDays` 的清理范围补上 `-NoCache` 的一次性宿主目录（`%TEMP%\agent-render-<GUID>`）与构建失败留下的 `agent-render-build-*.log`：这类目录以前只增不减（本机已积 35 个）。
- 文档：SKILL 里 Avalonia 的能力写窄了（说只有初始截图 / 绑定日志 / 布局报告）、`verification.md` 说 `layout.json` 的 `rect` 是相对根元素（实际是截图坐标）、SKILL 脚本模式漏了 `-Build`（不加会渲染旧程序集并拿到假的 `ok`）、README 说「两份插件清单」（实际三份）、README 覆盖表漏 Avalonia 与交互步骤两行、旧入口 SKILL 还写着两栈；`cli.md` 补 `summary.json` 的 `outDir` / `toolVersion` / `exitCode` / `mode` / `pixelSize` / `actualSizeDip` / `stack` 与 overlap 的 15% 阈值。
- `list_views`：配置里没有 `views` 时以前报「不能对 Null 值表达式调用方法」，现在返回空数组。
- 用例：新增 `cache-key`（缓存键的规范化、模板与脚本失效、Avalonia 基线、资产目录必须是绝对路径）与 `get_layout` 的两条 MCP 断言（总条数、拼错 `kind` 报错）。

### 深度审计第二批（测试可信度）
- 每个成功渲染都校验截图本体：PNG 的实际尺寸必须与 `manifest.pixelWidth` / `pixelHeight` 一致（以前 `pixelSize` 只是 `ceil(dip*dpi/96)` 的算术回显），采样点与背景色不同才算「画了内容」，`background` 标为全透明时 PNG 里必须真的有 alpha=0 像素。实测这套检查能抓到全空白图与尺寸不符，也能放过稀疏界面（12px 高的小字会被 256 分频采样捕到）。
- 新增 `resource-dictionary` 用例：`-ResourceDictionary` 与 `{theme}` 占位符以前全仓零覆盖，现在用两份颜色不同的字典证明按主题真的换了文件（截图中心像素判色），并断言 Avalonia 拒绝 `pack://` 字典。
- Avalonia 11 档不再静默跳过：缺包时用 `tests/fixtures/Avalonia11Refs` 还原 11.3.22，仍缺则算失败（以前干净机器上这条 `continue` 掉，11 档等于没有覆盖）。
- Avalonia 补 `-Element` **成功**路径：断言元素矩形为截图坐标 `10,110,100,36`，144 DPI 下 `element.png` 宽度 150（以前只测了「找不到」）。
- `logic-tests` 加上「实际执行了多少用例」的断言（`Passed:` ≥ 10）：过滤条件写错或 discovery 失效时，退出码 0 不再等于通过。
- MCP E2E 补 `render_matrix` 对 `stack: winforms` 默认只渲染 light 的断言。
- Stop hook 按剩余预算给每次渲染传 `-TimeoutSeconds`（上限 600）：以前只约束「等缓存宿主的锁」，锁拿到后不再看时间，多组合预设能把 hook 顶穿 900 秒被客户端杀掉，状态写不下来、下一轮从头重跑。

### 深度审计第三批（结构加固）
- 新增技术栈能力表 `Get-AgentRenderStackProfile`（`scripts/Stack.ps1`）：松散 XAML / 资源字典 / pack:// 字典 / windowHost / 交互步骤 / 暗色主题与宿主目录都从这张表读。此前同一组限制散在 `render.ps1`、`new-agent-harness.ps1`、`Steps.ps1` 三处 `if` 与一个宿主目录 `switch` 里，加新栈时漏改一处不会报错。
- 生成器的宿主目录不再有 `default { '..\assets\wpf' }` 回落：未知技术栈直接报错，不会静默生成 WPF 宿主。
- 三个宿主的外围骨架收进 `assets/shared/HostSupport.cs`：命令行取值（`CommandLine`）、`layout.json` 落盘（`LayoutFile.Write`）、截图哈希（`SnapshotHash.OfFile`）。三份几乎逐字的拷贝去掉，Avalonia 的哈希改用与另两档相同的 `BitConverter` 写法（`Convert.ToHexString` 在 net472 上不存在，同一份共享代码必须避开）。
- `binding-errors.json` 的单条形状（8 个字段与顺序）收进 `BindingIssueJson.Create`：此前三档 Diagnostics 各拼一次，改一处字段就漂移，而 summary / MCP / hook 都只认这条形状。
- 新增 `stack-profile` 用例：三档能力逐项对表、未知栈报错、三处 `-Stack` 的 `ValidateSet` 与能力表清单一致、生成器不得再出现带 `default` 的宿主目录 `switch`。

## 2.2.0 – 2026-11-20

### WinForms 技术栈（第三档）
- 新增 `assets/winforms/` 宿主与 `-Stack winforms`，按程序集引用自动识别（只引用 `System.Windows.Forms` 判为 winforms；同时引用 `PresentationFramework` 仍按 wpf）。
- 视图 Dock 进一个**从不显示**的容器 `Form`，用 `Control.CreateControl(true)` 强制创建句柄（`UserControl.Load` / 嵌入的 `Form.Load` 照常触发，不抢焦点），再用 `DrawToBitmap` 出图；业务 `Form` 视图以 `TopLevel=false` 嵌入，只截客户区。
- 绑定检查：没有 WPF 的绑定跟踪日志，改为「挂上之前逐个预检 + 挂上之后重读」：成员写错时摘掉该绑定并记为绑定问题（退出码 2）；格式化 / 转换失败记在重读阶段；所有绑定都正常且预检能检出探针的错误成员，才算 `bindingTraceVerified`。
- 布局检查五类与 WPF 同名，按控件树计算（客户区裁切、AutoScroll 视口、文本测量用 `TextRenderer`）。
- 明确拒绝（不静默忽略）：`dark` 主题、松散 `xaml`、资源字典、`windowHost`、`steps`；DataContext 注入到视图里 `DataSource` 为空或指向该类型的 `BindingSource`，以及 .NET 7+ 的 `Control.DataContext`；一个 `BindingSource` 都没接上时直接报错（不因 TFM 不同而一个报错一个静默成功）。
- `BindingSource.DataSource` 尚未赋值的绑定先摘下并保持未解析：这类绑定挂上时 WinForms 会直接抛 `Cannot bind to the property or column`，以前会把整次渲染带崩。
- 限制：`DrawToBitmap` 画不出 `RichTextBox`、`WebBrowser`、ActiveX 等原生内容；`Load` 里才添加且有错的绑定会让整次渲染失败。

### 修复
- .NET Framework 宿主（WPF 与 WinForms）生成的 `App.config` 打开 `loadFromRemoteSources`：业务程序集位于网络盘或「来自网络」目录时，此前会以 `0x80131515 Operation is not supported` 直接失败。修复前本机的 5 个 `net472-*` 用例全红（`steps-net472` 未单独复现），修复后全绿。

### 检查
- WinForms：17 个新用例（样例、net8 / net48 视图、工厂数据、绑定错误且只报一条、按钮单行裁切、空 BindingSource 不误报、640×360 小视口、五类布局问题、滚动不误报、Form.Load、元素截图几何与 DPI、元素缺失、暗色拒绝、windowHost 拒绝、steps 拒绝、XAML 拒绝）全部通过。
- 完整回归（65 个用例）：64 通过，1 失败。失败的是 `logic-tests`（`dotnet test` 的 testhost.x86 报 `Win32Exception (5) Access is denied` 打不开父进程），在未改动的 HEAD 快照里同样失败，属本机环境问题，与本次改动无关。
- 注入验证：`UserControl.Load`、嵌入的 `Form.Load` 都会触发，隐藏容器下前台窗口不变（手工探测，net48 / net8 / net10 结果一致）；渲染结果本身由 net48 与 net8 两个用例覆盖。

## 2.1.1 – 2026-11-20

### 超时对齐
- `render.ps1` 新增 `-LockTimeoutSeconds`：等待被占用的缓存宿主的上限。此前固定为 3780 秒，远超 MCP 工具（20 / 30 分钟）与 Stop hook（900 秒）的超时，调用方先被终止，代理只看到笼统的「超时」。
- MCP：`render_view` / `render_matrix` 的等锁上限分别为 600 / 900 秒。
- MCP：脚本进程退出后，stdout / stderr 最多再等 10 秒且响应客户端取消；此前残留的 MSBuild 节点持有输出管道时，工具调用可能永久挂住。
- Stop hook：全部视图共用 780 秒预算，等锁时间压在剩余预算内；预算不足的视图报「未渲染」，不再被客户端终止后每轮重跑。

### 修复
- Avalonia：`-Element` 找不到元素时整次渲染失败（退出码 1，列出可用名称），与 WPF 及文档一致；此前只记 `elementError`，状态仍为 `ok`。

### 检查
- 新增用例 `render-lock-timeout`；`avalonia` 用例增加元素缺失断言。

## 2.1.0 – 2026-11-02

### Avalonia 12 支持（11 / 12 双档）
- 宿主按业务程序集引用的 `Avalonia.Base` 主版本选基线：11 → 11.3.22，12 → 12.1.4；同一主版本内跟随更高的引用版本。
- 没有业务程序集（纯松散 AXAML）时默认 12.1.4；11.x 程序集仍走 11.3.22。
- 业务程序集同时引用 11 与 12 时报错，请分别渲染；未列出的主版本明确拒绝。
- 宿主删除 `Window.SystemDecorations` 赋值（12 已移除该 API；无头窗口不绘制原生边框，实测设置与否输出逐字节一致），同一份源码同时编译 11 / 12。
- 修复 `cache-cleanup` 用例仍持有改名前的 `Local\wpf-render-*` 互斥量而误报缓存被删除的问题。

### 检查
- 完整回归：47 通过，0 失败。
- 12.1.4 宿主：松散 AXAML、绑定错误、元素截图、按钮模板像素。
- 真实视图：tinyimage（12.1.4）、slave-in3（12.1.0）、slave-opt（12.0.1）均渲染成功。
- 11 与 12 同一样例像素一致；net8.0 与 net10.0 输出一致。

## 2.0.0 – 2026-11-02

### Agent Render 多技术栈宿主
- 公开插件名、MCP 服务器和 skill 改为 `agent-render`；旧的 `wpf-offscreen-render` 配置文件、环境变量和脚本入口保留兼容读取。
- WPF 宿主移入 `assets/wpf`，新增 Avalonia 11.3.22 Headless + Skia 宿主，使用 `RenderTargetBitmap` 输出确定性 PNG。
- `render.ps1` 新增 `-Stack wpf|avalonia`，未指定时按业务程序集引用自动识别；结果摘要新增 `stack`。
- Avalonia 支持类型视图、运行时 AXAML、DataContext、主题、布局检查、元素截图和绑定错误日志；交互步骤与 `windowHost` 明确拒绝。
- 预设优先读取 `agent-render.json`，继续兼容 `wpf-render.json`。

### review 后修复
- Avalonia 视图改为挂到屏外无头窗口再出图：此前游离控件没有应用样式，Button 等模板化控件整块空白而状态仍为 `ok`；新增像素断言防止回归。
- Avalonia `layout.json` 与 WPF 契约对齐：节点深度优先并带真实 `depth`，矩形为截图坐标，`clipped` 按祖先 `ClipToBounds` 判定。
- Avalonia 宿主的 TFM、位数与 Avalonia 包版本跟随业务程序集（不低于 net8.0 / 11.3.22，拒绝 .NET Framework 与非 11.x）；缓存宿主在版本变化时重新生成。
- 技术栈判定：WPF 与 Avalonia 混合引用时报错，不再把 `WindowsBase` 当作 WPF 依据，未知 `-Stack` 报错。
- 授权：`trust-project.ps1` 支持 `agent-render.json` 与旧的 `wpf-render.json`；默认位置的旧授权库一次性迁入新位置。
- 预设里的 `avares://` 资源不再被改写成文件路径；Avalonia 宿主结果写完后直接结束进程，避免业务前台线程造成超时。
- CI 改指向 `mcp/AgentRender.Tests`。
- 明确 DPI 行为：无头窗口 `RenderScaling` 固定为 1，请求的 DPI 只放大输出位图。

### 检查
- WPF Quick 回归：2 通过，0 失败。
- MCP 客户端回归：10 通过，0 失败。
- Avalonia 内置渲染、松散 AXAML、绑定错误和 steps 拒绝路径通过。

## 1.4.0 – 2026-10-28

架构整理：契约单一来源、脚本职责拆分与宿主入口分阶段，行为不变。

### 修复与改进
- 预设（wpf-render.json）的查找、解析、合并与互斥规则集中到 `scripts/Preset.ps1`：`render.ps1` 与新增的 `scripts/list-views.ps1`（MCP `list_views` 的实现）共用同一套规则，不再在脚本与 MCP 服务器中各写一份（此前曾因此漂移：带注释的 wpf-render.json 能渲染却列不出视图）。
- 宿主缓存的键、构建戳与过期清理集中到 `scripts/Cache.ps1`，缓存策略只在一处定义。
- 新增 `tests/WpfRenderLogic.Tests`：BindingIssues 解析与 Json 写入器（宿主纯逻辑）的单元测试，改解析逻辑时先跑这里，快于端到端回归。
- `assets/Program.cs` 按阶段拆分为绑定监听、视图创建、元素截图、布局报告、manifest 构建与结果写出六个函数，入口只留编排。
- 文档明确错误输出契约：`binding-errors.json` 为程序化消费的机器可读契约，`binding-errors.txt` 仅供人读。

### 新增测试
- `preset-merge`：断言 `list-views.ps1` 与 `Merge-WpfRenderPreset` 的合并结果一致（互斥与继承规则不得在两端漂移）。
- `logic-tests`：在完整回归中运行单元测试工程。

### 检查
- 单元测试：6 通过，0 失败。
- 回归抽测：sample-×5、preset×2、render-cache、cache-cleanup、mcp-server、logic-tests 均通过；完整回归见下节更新。

## 1.3.1 – 2026-10-24

优化 WPF 离屏渲染 Skill 的工具路由、仓库根解析、产物生命周期和矩阵结果契约。

### 修复与改进
- Skill 不再依赖机器相关的仓库绝对路径，明确 `WPF_RENDER_ROOT`、插件祖先目录和 MCP / 脚本路由。
- 区分 `render_view` 与 `render_matrix` 的能力边界，补充 `windowHost` 桌面会话、退出码和临时产物清理规则。
- 矩阵结果为每个组合返回 `bindingTraceVerified`，并加入回归断言。
- 更新 README、CLI 参考和完整验证流程。

### 检查
- 完整回归：37 通过，0 失败。
- 快速自检：2 通过，0 失败。

## 1.3.0 – 2026-10-17

支持 Google Antigravity 原生安装与插件集成。

### 新增
- 根目录新增 Antigravity 插件清单 `plugin.json` 与 MCP 配置文件 `mcp_config.json`，支持直接作为 Antigravity Plugin 加载。
- 新增 `scripts/install-antigravity.ps1` 自动化管理脚本，支持全局（`~/.gemini/config/`）与工作区两种模式的 MCP 配置、Skill 软链接、卸载（`-Uninstall`）及快速自检（`-Test`）。
- 新增 `templates/antigravity-hooks.json` 针对 Antigravity 生命周期的 Stop hook 模板。
- 更新 `templates/agent-rules.md`、`references/integration.md` 与 `README.md`，提供 Antigravity 安装与接入文档。

### 检查
- `tests/validate-plugins.ps1` 扩展对 Antigravity 清单、MCP 配置和模板路径的完整性与跨清单一致性校验。

## 1.2.0 – 2026-10-11

### 新增：交互步骤与动画取帧
- 在初始截图之后按顺序执行动作，每步截图并做绑定与布局检查：`set`（控件属性）、`setData`（ViewModel 数据）、`invoke`（经 UI 自动化点击按钮 / 切换 / 展开 / 选中）、`command`、`state`（VisualState，如 MouseOver）、`focus`、`animate`（Storyboard 按时刻取帧，结果可复现）、`custom`（业务 `ViewFactory.RunStepAsync`，可选实现，不影响现有工厂编译）。
- 元素可按 `x:Name`、`AutomationId`、类型、显示文本与序号定位；`waitFor` 支持等待属性 / 数据达到指定值或 `ViewFactory.WaitUntilReadyAsync`。
- 每步给出相对上一张截图的变化区域、新增的绑定错误（标明首次出现的步骤）与布局问题；全部截图拼成 `steps-overview.png`。
- 动作打开的 WPF 对话框移到屏外、截图后关闭，业务代码随后继续执行；`MessageBox` 记录标题与文字后关闭。
- 入口：MCP `render_view` 的 `steps` / `continueOnError` / `animations` / `includeStepImages`，`wpf-render.json` 预设的 `steps`，`render.ps1` / `new-wpf-harness.ps1` 的 `-Steps`。步骤不能与多主题 / 尺寸 / DPI 同时使用。
- 新状态 `failed:step`（退出码 3）。文档：[references/steps.md](references/steps.md)，设计：[docs/design/interaction-steps.md](docs/design/interaction-steps.md)。
- 限制：WPF 默认主题的悬停 / 按下由只读的 `IsMouseOver` / `IsPressed` 触发器实现，离屏无法模拟，`state` 步骤会明确报错；拖拽、手势与真实输入序列不在范围内。

### 检查
- 新增 `InteractionView` 样例与 5 组用例：窗口模式完整流程（net8 / net472）、默认模式取帧可复现、失败与 `continueOnError`、`custom` 步骤；预设 `steps` 与多主题冲突；MCP `render_view` 的 `steps`。

## 1.1.3 – 2026-10-10

第四轮全量 review 的修复。

### 修复
- **只装了 .NET 9 / 10 的机器**：MCP 服务器（面向 net8.0）与 .NET 宿主设置 `RollForward=Major`，原先因缺少 .NET 8 运行时无法启动。
- **Codex**：插件配置设置启动 / 工具调用超时（180 秒 / 30 分钟，原先使用 Codex 默认的 10 秒 / 60 秒，首次渲染与自检经常超时）。Codex 以插件目录为工作目录启动服务器，相对路径会指向插件内部：此时工具对相对路径与缺少 `config` 的 `preset` 明确报错。更正 1.1.2 中“各工具相对路径含义一致”的说法，它只在以项目目录启动服务器的客户端（如 Claude Code）中成立。
- **窗口模式**：结果全部写出后才执行业务清理，并且不再关闭窗口或调用 `Application.Shutdown`，业务窗口 `Closing` 中的确认对话框不会再卡住渲染、丢失结果；窗口显示后再强制一次屏外位置与普通状态（业务窗口常在 `Loaded` 中恢复最大化）；RightToLeft 的业务 Window 在摘要中给出 `warning`。
- 业务代码启动的子进程占用输出管道时，读取宿主输出最多等待 5 秒，不再无限等待。
- MCP 服务器编译截断上层目录的 `Directory.Build.*` / `Directory.Packages.props`（集中包管理会让编译失败）；安装路径含 `\bin\` / `\obj\` 时不再过滤掉全部源码。
- 预设中视图的设置按组覆盖 `defaults`（视图写 `xaml` 时不继承 `viewType`，写 `width` / `height` 时不继承 `sizes`）；`list_views` 同样处理。
- `trust-project.ps1 -Revoke` 在配置已删除的目录中运行时撤销该目录的记录，不再误撤销父目录的配置。
- 其余：找不到 `dotnet` 时也写出摘要；资源字典与预设路径只把 `pack://`、`file://`、`http(s)://` 视为 URI（自定义 PowerShell 驱动器路径可用）；构建命令为 `.ps1` 时不沿用上一次的退出码；工作区一侧的重命名同样计入新旧路径；授权提示按配置与授权状态分别提示；截断检查比较 Run 的实际字体（含样式设置）并考虑 `LineHeight`；README 提示词统一用 `pwsh -File` 运行脚本。

### 检查
- MCP 测试新增 Codex 启动方式（`codex.mcp.json` 的相对脚本路径与工作目录）；CI 新增只装 .NET 10 的 MCP 测试。
- 测试补强：hook 测试同时断言退出码；`-Xaml` 覆盖断言实际渲染的视图类型；新增视图 `xaml` 覆盖 `defaults.viewType`、十六进制名称但无标记文件的目录不被清理。

## 1.1.2 – 2026-10-10

第三轮全量 review 的修复。

### 修复
- **SDK 隔离**：`dotnet` 按当前目录（而不是工程目录）查找 `global.json`，1.1.1 写入宿主的空 `global.json` 在从业务仓库目录调用时并不生效。宿主与 MCP 服务器现在都在各自目录内构建，业务仓库锁定的 SDK 不再影响它们。
- **缓存清理**：原先会删除 `-CacheRoot` 下所有超过保留期的子目录；现在只处理本工具创建的缓存目录。
- **Stop hook 编码**：hook 的输入、git 输出与 hook 输出统一按 UTF-8 处理（原先使用控制台代码页，中文 Windows 上中文路径的项目找不到配置、中文文件名匹配不到 `watch`、拦截原因变成乱码）；输出 JSON 的非 ASCII 字符转义。
- **布局坐标**：`layout.json`、`elementRectDip` 改用截图坐标，计入根元素自身的 Margin / 对齐偏移（固定尺寸的视图居中时原先整体偏差），`out-of-viewport` 不再漏报。
- 业务代码留下的前台线程不再让已完成的渲染因进程无法退出而判为 `failed:timeout`。
- 预设与显式参数按组覆盖：显式 `-Xaml` 取消预设的 `viewType`（原先报“只能二选一”），显式 `-Width` / `-Height` 取消预设的 `sizes`（原先被静默忽略）。
- `-Element` 元素截图超过 6000 万像素时不再让整次渲染失败，原因写入 `elementError`。
- 渲染进程无法启动时（AppLocker 拦截、找不到 `dotnet`）也写出 `summary.json`，状态为 `failed:start`；宿主崩溃且没有 `error.txt` 时，`error` 取 stderr 末尾。
- MCP 启动器：首次编译使用一次性目录、成功后改名，客户端启动超时后重试不会与遗留的编译冲突；新增 `-BuildOnly` 预热；不再用 `Start-Process -Wait`（会等待 MSBuild 节点等子孙进程，服务器退出后启动器不退出）；源码哈希按统一换行计算，离线拷贝的缓存可复用。
- MCP 服务器不再读取用户项目目录中的 `appsettings*.json`（格式错误时启动即崩溃）；脚本在服务器的工作目录中运行，相对路径与向上查找 `wpf-render.json` 在各工具中含义一致；`list_views` 容忍注释与尾逗号。
- `-WindowHost` 重置业务窗口的 `WindowState`，最大化的窗口不再出现在真实屏幕上。
- `watch` 中的 `**` 可匹配零层目录；重命名时新旧路径都算改动。
- 程序集 TFM 或位数变化（路径不变）时重新生成缓存宿主；组合为空时报错；`-NoBuild` 找不到产物后缓存能自行恢复。
- 相对路径按 PowerShell 当前位置解析，UNC 路径可用；`trust-project.ps1 -Revoke` 可撤销已删除配置的授权；`Run` 自带字体的文本不再做截断检查（原先误报）；资源字典可用相对路径。

### 检查
- 新增用例：固定尺寸视图居中时的元素坐标、上层目录锁定未安装 SDK 时的构建、中文目录中的 Stop hook、预设的按组覆盖、缓存根目录中的无关目录不被删除。

## 1.1.1 – 2026-10-10

第二轮全量 review 的修复。

### 修复
- 所有 pwsh 启动配置（两份插件的 MCP 配置、Stop hook、MCP 服务器调用脚本、README 与模板中的命令）加上 `-ExecutionPolicy Bypass`：从 ZIP 解压安装（文件带“来自网络”标记）或策略为 `AllSigned` 时脚本原先无法运行。只作用于当次进程，组策略强制的设置仍优先。
- 生成的宿主写入空的 `global.json`，不再继承上层仓库锁定的 SDK 版本（`-WorkDir` 位于业务仓库内时可能无法构建）。
- 安装路径含 `[` `]` 时，生成器原先静默地没有复制任何宿主源文件；改为按字面路径复制。
- 渲染超时的状态由 `failed:render` 改为 `failed:timeout`，错误信息给出排查方向。

### 检查
- MCP 测试改用 `.claude-plugin/plugin.json` 中的真实启动命令；CI 新增在 `AllSigned` 策略下运行 MCP 测试的步骤。
- `tests/validate-plugins.ps1` 断言所有 pwsh 启动配置带 `-ExecutionPolicy Bypass`。
- CI 固定 Claude Code CLI 版本。

## 1.1.0 – 2026-10-10

安全与稳健性修复（全量 review）。

### 行为变化
- **Stop hook 需要授权**：hook 会执行 `wpf-render.json` 中的 `build` 命令并运行业务程序集，现在只对用户用 `scripts/trust-project.ps1` 授权过的配置生效。授权保存在本机、绑定配置内容哈希，配置修改后需重新授权；未授权时每个会话只提示一次。
- 渲染类 MCP 工具（`render_view`、`render_matrix`、`compare_snapshots`、`self_test`）不再声明只读，避免客户端据此自动批准会构建与运行代码的调用。
- Codex 插件的 MCP 配置由根目录 `.mcp.json` 改名为 `codex.mcp.json`，打开本仓库时不再被 Claude Code 当作项目 MCP 配置加载。

### 修复
- 过期缓存清理先尝试获取目录的互斥量，不再删除其他进程正在使用的缓存宿主；开始使用时立即刷新时间戳。
- 按类型名查找视图时优先在 `-AssemblyPath` 的业务程序集中查找，减少加载无关程序集。

### 文档与检查
- 离线 / 内网环境说明、hook 的启动开销、`layout.json` 矩形含义、新增故障排查条目。
- `tests/validate-plugins.ps1` 同时检查 README 版本徽章。

## 1.0.0 – 2026-10-10

首个带版本号的发布，汇总从独立仓库建立以来的全部能力。

### 代理接入
- MCP 服务器（`mcp/`）：`render_view`、`render_matrix`、`compare_snapshots`、`get_layout`、`list_views`、`self_test`，结果为 JSON 摘要加内联截图。
- Claude Code 插件（`.claude-plugin/`）与 Codex 插件（`.codex-plugin/`、`.mcp.json`、`.agents/plugins/`），共用 `skills/wpf-offscreen-render`。
- 业务项目接入：`wpf-render.json` 视图预设、`dataContextFactory` 静态工厂、`factoryFile` 外部 ViewFactory；Stop hook 在结束本轮前渲染受影响的视图；`templates/` 提供配置与 AGENTS.md / CLAUDE.md 规则。

### 渲染
- 支持 .NET Framework 4.7.2 / 4.8 / 4.8.1 与 .NET 5 – 10，按业务程序集自动推断 TFM 与位数（含 x86 / “首选 32 位”）。
- `render.ps1` 一步渲染：缓存宿主、程序集未变时跳过构建、多主题 × 尺寸 × DPI 组合与总览图、`-Element` 元素截图。
- `compare-snapshots.ps1`：差异图、变化占比、变化区域与环境差异。

### 诊断
- 绑定错误解析为单行结论（目标元素、属性、路径、数据源、原因）。
- `layout.json`：视觉树坐标与五类布局问题（文本截断、被裁切、文本重叠、尺寸为 0、超出视口）。

### 质量
- `tests/run-tests.ps1` 端到端回归测试；CI 在 Windows 上运行全部用例，在 Linux 上运行 MCP 协议测试与插件清单校验。

### 已知待验证
- Codex 插件安装、`.mcp.json` 的 `cwd` 解析与 Codex Stop hook 尚未在真实 Codex 客户端中验证。
