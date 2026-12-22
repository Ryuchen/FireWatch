---
version: alpha
name: FireWatch 吹哨人
description: 桌面 Web、经典 Flutter 与原生 SwiftUI macOS 工作台的视觉身份——Apple 风 Liquid Glass、Apple Blue、单一琥珀信号，A 股红涨绿跌口径。Web 与 Flutter 的 token 真源为 apps/web/src/theme.css 与 apps/flutter/lib/main.dart；原生端语义映射为 apps/macos/FireWatch/DesignTokens.swift。
colors:
  primary: "#0062c7"
  primary-hover: "#004fa6"
  on-primary: "#ffffff"
  primary-dim: "#eff6ff"
  brand-ink: "#153d64"
  signal: "#ffbf5d"
  canvas: "#ffffff"
  card: "#ffffff"
  popover: "#ffffff"
  panel: "#ffffff"
  secondary: "#f5f5f5"
  inset: "#f5f5f5"
  hover: "#ebebeb"
  border: "#e5e5e5"
  lighter-border: "#d4d4d4"
  ink: "#0a0a0a"
  muted: "#525252"
  quiet: "#6b6b6b"
  up: "#d93a55"
  up-text: "#b02a40"
  down: "#119c72"
  down-text: "#0a7355"
  warning: "#d6731e"
  warning-text: "#9d5312"
  chart-1: "#0062c7"
  chart-2: "#8660aa"
  chart-3: "#d6731e"
  nav-surface: "#fafafa"
  nav-selected: "#eff6ff"
  nav-ink: "#0a0a0a"
  chrome: "rgba(250, 250, 250, .9)"
  chrome-line: "rgba(10, 10, 10, .08)"
  scrim: "rgba(10, 10, 10, .32)"
  track: "#e5e5e5"
typography:
  label-micro:
    fontFamily: MiSans
    fontSize: 11px
    fontWeight: "500"
    lineHeight: 1.5
    letterSpacing: 0.02em
  body:
    fontFamily: MiSans
    fontSize: 14px
    fontWeight: "400"
    lineHeight: 1.6
  body-strong:
    fontFamily: MiSans
    fontSize: 15px
    fontWeight: "650"
    lineHeight: 1.6
  heading-sm:
    fontFamily: MiSans
    fontSize: 17px
    fontWeight: "650"
    lineHeight: 1.35
    letterSpacing: -0.01em
  heading:
    fontFamily: MiSans
    fontSize: 19px
    fontWeight: "650"
    lineHeight: 1.25
    letterSpacing: -0.015em
  display:
    fontFamily: MiSans
    fontSize: 24px
    fontWeight: "700"
    lineHeight: 1.15
    letterSpacing: -0.02em
rounded:
  pill: 8px
  control: 8px
  card: 16px
  sheet: 20px
  full: 9999px
spacing:
  space-1: 4px
  space-2: 8px
  space-3: 12px
  space-4: 16px
  space-5: 20px
  space-6: 24px
  space-7: 28px
  space-8: 32px
  space-9: 36px
  space-10: 40px
  space-11: 44px
  space-12: 48px
components:
  page-canvas:
    backgroundColor: "{colors.canvas}"
    textColor: "{colors.ink}"
  card-panel:
    backgroundColor: "{colors.card}"
    textColor: "{colors.ink}"
    rounded: "{rounded.card}"
    padding: "{spacing.space-4}"
  inset-well:
    backgroundColor: "{colors.inset}"
    textColor: "{colors.ink}"
    rounded: "{rounded.control}"
    padding: "{spacing.space-3}"
  table-row-hover:
    backgroundColor: "{colors.hover}"
    textColor: "{colors.ink}"
  selected-row:
    backgroundColor: "{colors.primary-dim}"
    textColor: "{colors.ink}"
  input-field:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.ink}"
    typography: "{typography.body}"
    rounded: "{rounded.control}"
    padding: 8px
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    typography: "{typography.body-strong}"
    rounded: "{rounded.control}"
    padding: 8px
    height: 38px
  button-primary-hover:
    backgroundColor: "{colors.primary-hover}"
  button-ghost:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.ink}"
    rounded: "{rounded.control}"
  dialog-surface:
    backgroundColor: "{colors.popover}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sheet}"
    padding: "{spacing.space-5}"
  floating-toolbar:
    backgroundColor: "{colors.chrome}"
    textColor: "{colors.ink}"
    rounded: "{rounded.control}"
    padding: "{spacing.space-2}"
  dialog-scrim:
    backgroundColor: "{colors.scrim}"
  progress-track:
    backgroundColor: "{colors.track}"
  nav-rail:
    backgroundColor: "{colors.nav-surface}"
    textColor: "{colors.nav-ink}"
  nav-item-selected:
    backgroundColor: "{colors.nav-selected}"
    textColor: "{colors.nav-ink}"
    rounded: "{rounded.control}"
  badge-signal:
    backgroundColor: "{colors.signal}"
    textColor: "{colors.brand-ink}"
    typography: "{typography.label-micro}"
    rounded: "{rounded.pill}"
    padding: 4px
  status-up-chip:
    backgroundColor: "#fbebee"
    textColor: "{colors.up-text}"
    typography: "{typography.label-micro}"
    rounded: "{rounded.pill}"
  status-down-chip:
    backgroundColor: "#e2f3ee"
    textColor: "{colors.down-text}"
    typography: "{typography.label-micro}"
    rounded: "{rounded.pill}"
  status-up-dot:
    backgroundColor: "{colors.up}"
    rounded: "{rounded.full}"
  status-down-dot:
    backgroundColor: "{colors.down}"
    rounded: "{rounded.full}"
  alert-warning:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.warning-text}"
    typography: "{typography.body}"
    rounded: "{rounded.control}"
    padding: "{spacing.space-3}"
  metadata-line:
    textColor: "{colors.muted}"
    typography: "{typography.label-micro}"
  placeholder-text:
    textColor: "{colors.quiet}"
    typography: "{typography.body}"
  chart-series-1:
    backgroundColor: "{colors.chart-1}"
  chart-series-2:
    backgroundColor: "{colors.chart-2}"
  chart-series-3:
    backgroundColor: "{colors.chart-3}"
  divider-hairline:
    backgroundColor: "{colors.border}"
  chrome-hairline:
    backgroundColor: "{colors.chrome-line}"
  warning-accent:
    backgroundColor: "{colors.warning}"
---

## Overview

FireWatch 吹哨人是一个桌面研究工作台（Web、经典 Flutter 与原生 SwiftUI macOS）：安静 research desk，供个人投资者做行情研究——Apple 风 Liquid Glass、瓷白画布、海军蓝墨色、单一琥珀信号。品牌标志是白色哨体与两道琥珀声迹（{colors.signal}）；登录、工作台、研究回复、浏览器标签页、安装图标与 macOS 应用图标沿用同一轮廓，组合字标使用 MiSans。[全彩母版](docs/brand/firewatch.png) · [网页图标](apps/web/public/assets/brand/firewatcher.svg) · [组合字标](apps/web/public/assets/brand/firewatcher-lockup.svg)

设计意图是「研究台，不是交易大厅」：导航、面板与浮层使用半透明材质，数据密集的嵌套指标和表格保留清晰 inset 底面；密度服务扫读，首屏先说清标的、状态与下一步，再谈装饰。视觉层级遵循格式塔的接近、相似、连续与共同区域原则，4px 间距体系统一组件内外关系。

框架先于组件：外壳（侧栏、顶部上下文、页签与抽屉层）负责稳定，卡片只负责承载信息。先把信息分区和操作动线理顺，再决定哪一块需要面板；能用留白、对齐和发丝线分组的，不额外加卡片。

开工先打开一个最接近的真实页面：Web 查 [主题变量](apps/web/src/theme.css)、[布局变量](apps/web/src/layout.css) 与目标页面实现；Flutter 查 [应用入口与主题](apps/flutter/lib/main.dart) 及同类组件；原生 macOS 查 [语义 token](apps/macos/FireWatch/DesignTokens.swift)、[共享组件](apps/macos/FireWatch/Theme.swift) 及对应 SwiftUI 业务视图。原生端使用系统材质与 SF Symbols，不嵌入 WebView。截图辅助定位，不能代替当前运行结果。

## Colors

Apple Blue、半透明中性材质、单一琥珀信号；红绿属于行情，不属于装饰。

- **Primary（{colors.primary}）**——唯一的交互驱动：链接、选中态、主按钮；悬停 {colors.primary-hover}，文字保持 {colors.on-primary}，选中浅底用 {colors.primary-dim}。
- **Brand ink（{colors.brand-ink}）**——哨体的海军蓝：字标、{colors.signal} 上的深色文字与深页头。
- **Signal amber（{colors.signal}）**——两道声迹：徽章与唯一的暖色强调；它的稀缺才让它读作「信号」。
- **画布与面板（{colors.canvas} / {colors.panel}）**——导航、面板与浮层使用半透明材质并配合 `blur(18px) saturate(1.35)`；嵌套指标、表格和输入区使用 {colors.inset} 保持阅读清晰，悬停用 {colors.hover}，强调描边用 {colors.lighter-border}。
- **墨色阶（{colors.ink} → {colors.muted} → {colors.quiet}）**——正文、次级与占位文字。着色底上的小字用 *-text 变体（{colors.up-text}、{colors.down-text}、{colors.warning-text}），保证 11px 标签可读。
- **涨跌（{colors.up} / {colors.down}）**——A 股口径：红涨绿跌。涨跌永远同时带正负号或文字，不能只靠颜色。
- **图表三联（{colors.chart-1}、{colors.chart-2}、{colors.chart-3}）**——绘图线与图例色块的系列色；图例文字读各自的 text-safe 变体。
- **导航族（{colors.nav-surface}、{colors.nav-selected}、{colors.nav-ink}）**——侧栏比画布深一档，选中项抬到 {colors.nav-selected}。
- **Chrome 与遮罩（{colors.chrome}、{colors.scrim}）**——悬浮工具栏轻透并带 {colors.chrome-line} 发丝线；对话框在页面后压一层 scrim。

- **色彩稀缺性：** 主色只给关键操作、选中态与核心链接；数据卡与表单以中性墨色阶为主，一个视图里同权重主按钮最多一个，其余用次级/ghost 按钮。红绿只属于行情涨跌，不拿来给普通筛选或装饰上色。
- **渐变的边界：** 数据卡片、表格与表单保持实色/面板白，禁止大面积蓝紫渐变、霓虹光效与发光背景；极浅的品牌弥散渐变只允许出现在品牌封面或 AI 摘要这类身份型卡片上，且每张屏至多一处。

两套完整色板参考 [shadcn/ui 官方主题](https://ui.shadcn.com/docs/theming) 的 neutral 色阶（Tailwind v4 OKLCH 值换算为 sRGB 十六进制），主色沿用品牌蓝，涨跌保留 A 股红涨绿跌：

- **浅色 Light（默认 `:root`）**：canvas/background `#ffffff`、card/popover `#ffffff`、sidebar `#fafafa`、secondary/inset `#f5f5f5`、hover `#ebebeb`、border `#e5e5e5`、input/lighter-border `#d4d4d4`、foreground/ink `#0a0a0a`、muted 文本 `#525252`、quiet `#6b6b6b`、primary/accent `#0062c7`（on-primary `#ffffff`）、accent-dim `#eff6ff`、accent-text `#0054ab`、up `#d93a55`（up-text `#b02a40`）、down `#119c72`（down-text `#0a7355`）、scrim `rgba(10,10,10,.32)`。面板上叠加的 chip 浅色底由 `--up-bg` / `--down-bg`（约 10% 透明度）合成。
- **深色 Dark（`:root[data-theme="dark"]`）**：canvas/background `#0a0a0a`、card/popover/panel `#171717`（`oklch(0.205 0 0)`）、sidebar `#171717`、secondary/inset `#262626`（`oklch(0.269 0 0)`）、hover `#303030`、border `rgba(255,255,255,.1)`、input/lighter-border `rgba(255,255,255,.16)`、foreground/ink `#fafafa`、muted 文本 `#a1a1a1`、quiet `#949494`、primary/accent `#51a2ff`（on-primary/accent-ink `#0a0a0a`）、accent-dim `rgba(81,162,255,.14)`、accent-text `#8ec5ff`、up `#ff7d8c`、down `#7ee8c0`、scrim `rgba(0,0,0,.62)`。

切换与同步纪律：所有端统一支持 **浅色 / 深色 / 跟随系统** 三种模式，持久化键均为 `fw-theme`（Web `localStorage`、macOS `@AppStorage`）。Web 由 `src/theme.js` 与 `index.html` 首屏内联脚本把解析结果写到 `<html data-theme="light|dark">` 和 `color-scheme`，所有 CSS 只认 `[data-theme="dark"]` 而不直接写 `@media (prefers-color-scheme: dark)`，保证手动选择不被系统偏好覆盖；主题变化时派发 `fw-theme-change` 让 K 线 canvas、3D 散点图与图表实时重读 token。macOS 端 `FWColors` 用 `NSColor` dynamicProvider 提供动态色，根视图用 `.preferredColorScheme` 响应 `fw-theme`。Flutter 用 Material 3 镜像同一语义（seedColor `#0062c7`；primary 浅色 `#0062c7` / 深色 `#51a2ff`；primaryContainer `#eff6ff` / `#1f2b38`；surface `#ffffff` / `#171717`；scaffold `#ffffff` / `#0a0a0a`）——同一业务语义，不共用代码。

## Typography

MiSans 是界面与可编辑文本的产品字体（档位见上方 token；完整字阶 10–40px，--text-nano 到 --text-display-xl）。沿用既有字号与字重；代码与图标字体保留真等宽。MiSans © Xiaomi Inc.——署名与随附许可在应用页脚和 public/assets/fonts/misans/。

- **字阶纪律：** 流式 clamp 的端点必须落在字阶档上；两档之间允许插值，端点不允许散值。
- **字重档：** 500 次级、650 半粗（标签、表头、强调）、700 标题；`<strong>` 不得在粗体容器里继承 bolder（900 陷阱）。
- **行高档：** 微标签 1.5、正文 1.6、数值 1.3、标题 1.25（小标题 1.35、展示级 1.15）。
- **字距档：** 展示级 −0.035em、标题 −0.02em、小标题 −0.015em、眉标 −0.01em、eyebrow +0.02em；12–13px 按钮文字用正字距，与次级标签档一致。
- **数字：** 行情与表格用 lining-nums tabular-nums——数字对齐成列，不是目测居中。- **层级不靠大标题与前置图标：** 页标题、区块小标题、卡片标题各用一档并固定，同一页不发明中间字号；区块标题前不堆彩色图标，次要计数与时间用 {colors.muted} 微标签弱一档。

## Layout

- **层级：** 主任务、辅助信息、工具区。同层级用同规则，不同层级可以有不同密度；同组靠近、跨组拉开。
- **密度随表面：** 行情表的密度不必套用研究卡片；图表工具不抢过当前标的与时间窗。
- **间距档：** {spacing.space-1}–{spacing.space-12}（4–48px，全部为 4 的倍数）；区块与卡片节奏 {spacing.space-4}，控件间隙 {spacing.space-2}。桌面在 .shell 上按 24px / 32px 阶梯加宽（`--gutter` 不用流体 vw 散值），窄屏用 16px 档。
- **margin / padding 硬约束（`test/spacing.test.js` 自动校验）：** 所有 CSS `margin`（含 `scroll-margin`）像素值必须是 **4 的倍数**（0 除外），优先引用 `var(--space-*)`；所有 `padding` 像素值必须是 **2 的倍数（偶数）**，禁止 `3px`、`5px`、`7px` 这类奇数值（按就近/向上取偶收敛为 `2px`、`4px`、`6px`、`8px`）。`em`/`rem` 间距在组件与正文块中统一换算为对应 px 档位。SwiftUI 侧 `FWLayout.cardPadding` 固定 16，`FWRadius` 圆角与 Web 对齐（control/pill 8、card 16、sheet 20），原始 `.padding` 数值一律取偶数。
- **作用域纪律：** 同页特有逻辑留本页；同业务已有多处使用且语义一致，才抽到业务组件；共用层不为假想调用方增加配置。
- **样式变量放最小有意义的作用域：** 跨端语义值留在 Web 主题；单端值留单端；局部需求不改全局变量。

### 多栏骨架与职责划分

- **多栏各司其职：** 窄图标栏（收缩态约 64px，只放图标与浅色选中底衬）、导航侧栏（分组眉标 + 条目，选中行右侧计数用弱灰数字而非彩色徽章）、中央主工作区（密度最高、宽度最大）、右侧上下文栏（固定宽度约 320–360px，与主区以发丝线分隔，只放辅助上下文，不抢主任务）。
- **页面框架三段式：** 固定标题行（页标题 + 一句话副标题 + 右侧本页操作）＋ 固定页签/工具条区 ＋ 内容区。标题与一级页签固定在顶部，不随内容滚走；报错与状态横幅放在内容区顶部，出现时不顶动标题与页签位置。
- **上下文切换归属本页：** 市场、样本等局部切换放进所属页面的标题下或筛选区内，不横跨全局页面。原生 macOS 各页统一用 `FWPage` 容器承载这一结构，内容最大宽度收束在 1400px 并左对齐。
- **侧栏像素级跨端一致（Web `src/sidebar.css` ↔ macOS `AppSidebar`）：** 展开宽 216px（含两侧 1px 发丝边与左右 12px 内边距，内容列 190px、起始 x=13）、折叠宽 64px；品牌头高 34.5px（logo 32×32 距左 23px，标题 16px/700 与 9px `FIREWATCHER` 副标，右侧 28×28 `panel-left` 收起按钮），菜单上边距 20px，分组眉标 11px/600（字距 .04em、左右 10px、下 padding 6px），组内行距 2px、组间距 20px，条目高 36px、左右 padding 10px、图标 16px（1.75 描边）与文字间距 10px、字号 13px、圆角 8px；选中态用 {colors.primary-dim} 底 + 可读主色文字。折叠态按钮统一 40×36 居中，眉标隐藏、组间保留发丝分隔线。
- **侧栏底部四块统一结构：** 顶部发丝线 + 12px 上内边距，依次为本机工作区身份行（32px 圆角头像块 + 主副两行文字，右侧 36×36 设置按钮，访客副标「本地访客模式 / 本机工作区」）、账户管理（11px 标签 + 36px 账户下拉与 36×36 管理按钮同行）、浅色/深色/系统三态分段条（36px 嵌入底轨 + 2px 内边距 + 30px 分段，图标 14px + 12px 标签，选中实色底）、后端状态条（32px 嵌入条 + 6px 状态点 + 12px 状态文案）。折叠态改为纵向图标堆叠与 40px 宽竖向主题分段轨。
- **主从双栏：** 列表列固定合理宽度（约 340–360px），详情列自适应剩余宽度；两栏等高对齐，详情内部滚动，底部操作栏固定在卡片底部，不随文字长度上下浮动。

### 间距与对齐的格式塔赋值

- 按逻辑关系赋间距：同组紧邻 {spacing.space-1}–{spacing.space-2}（4–8px），同行控件 {spacing.space-2}–{spacing.space-3}（8–12px），同卡分区 {spacing.space-3}–{spacing.space-4}（12–16px），跨卡与跨组 {spacing.space-4}–{spacing.space-6}（16–24px）。组内紧、组间松，不靠加边框表达分组。
- **表单对齐：** 同组表单用固定宽度标签列左对齐（如 `FWFormRow`），或多列网格中标签在上、输入框在下（如 `FWField`）；不使用标签与控件一左一右漂开的布局，多行文本框标签顶部对齐。

### 抽屉与悬浮入口

- **就地研究优先用右侧抽屉：** 研究助手、来源明细等跨页复用能力做成全高右侧滑出抽屉（约 480px 宽，背景压 {colors.scrim} 遮罩），支持收起按钮、Esc 与点击遮罩关闭；关闭后原页面、滚动位置与选中项原样保留，不另开独立导航页。
- **悬浮按钮有边界：** 全局悬浮入口固定在右下角、不占据布局流；所有底部固定操作栏（如分页「下一页」）为其预留右侧空间，不允许互相遮挡。

## Elevation & Depth

深度靠分层，不靠装饰。

- 面板以 {colors.panel} 的半透明材质、{colors.border} 和柔和阴影浮在 {colors.canvas} 上；嵌套指标与表格不叠加模糊。
- 悬浮工具栏用轻透 chrome {colors.chrome} 加 {colors.chrome-line} 发丝线；开启减少透明度时改实色。
- 对话框与弹出层用 floating 阴影（0 20px 60px −16px rgba(24,42,64,.22)）抬升，页面后压 {colors.scrim} 遮罩。
- 细线分隔行与列，阴影只承担面板与浮层的层级，不为每个嵌套元素重复投影。

- **单层卡片与共同外框：** 避免卡片里再套悬浮卡片。同维度的并列状态（如通道健康、行情宽度、任务负荷）优先共用一个外层容器、内部用竖分割线划格，而不是 N 张各自投影的小卡；卡内子块用 {colors.inset} 底面加发丝线表达层级。
- **表格列宽收束：** 弹性列设置合理上限并在行尾收束，避免宽卡片中间拉出数百像素空白把末列推到极右；固定宽列与弹性列在所有行（含表头）严格一致。

## Shapes

- **统一圆角（控件同弧）：** 所有交互控件——按钮、图标按钮、输入框、下拉框、分段选择块、chip/标签/徽章、页签、折叠 `summary`、排序按钮——统一使用 `--control-radius`（{rounded.control}）；`--pill-radius` 是 `--control-radius` 的别名，不再单独做 6px 胶囊，避免一排按钮里混入胶囊形。卡片与面板用 {rounded.card}，对话框与抽屉用 {rounded.sheet}；行内代码与 `kbd` 键帽用 `--code-radius`（4px）。真圆/全圆角（`50%` / `999px`）只留给状态点、进度环、开关轨道与滑块、进度条轨道；结构性内层边（如复合搜索框内部贴合的按钮、输入区顶边）可保留 0 或仅外角圆。
- **圆形：** 状态点与数据环是真圆（{rounded.full}）；哨体标志的声迹是圆弧。
- **分段选择器**以滑动选区反馈切换；命令搜索支持方向键与回车。交互模式参照 [Lucian UXUI 组件库](https://lucianlabs.dev/uxui-prompt/)。
- **触控目标：** 工具栏按钮达到 44px 档；密集表格控件保持 38px 档。- **整框可点（命中区域）：** 按钮、分段块、下拉选项与列表行的整个视觉框（含内边距与透明留白）都必须响应点击；标签内部提供明确的命中形状（如 SwiftUI 在标签内写 `contentShape`），透明底 `clear` 不能造成点击盲区。

## Motion & Micro-interaction

动效只服务三件事：按下反馈、展开收起、状态变化。

- **时长档：** 160ms 控件微反馈、200ms 面板与状态、220ms 弹出与 spring 入场、1900ms 状态点呼吸（spec schema 无 motion 键，数值住这里）。
- **曲线：** 常规过渡用 `cubic-bezier(.2, .8, .2, 1)`；`cubic-bezier(.34, 1.45, .64, 1)` spring 只给挣得它的入场。同类交互复用同一时长与曲线，不逐页发明新值。
- **静态元素不逐个加进场动画**——研究密度下它们读作噪音。
- **减少动态效果：** 时长坍缩为即时状态切换；轻透 chrome 改实色。
- **行情更新保留滚动、焦点与视窗**——刷新不重排表格、不整屏闪动。
- 对话框与抽屉关闭后焦点回到触发处；展开与关闭用清楚的文本说明，键盘与触屏都能完成任务。- **抽屉滑入与遮罩：** 右侧抽屉从右缘短距离滑入（200ms 面板档）并配合遮罩淡入淡出；不做大幅弹跳或整页位移，减少动态效果时改为直接显隐。

- **研究助手极简抽屉规格（Orca 式极简对话，Web `src/research-assistant.css` ↔ macOS `ResearchAssistantDrawer`）：** 默认宽 440px（可加宽到 640px），铺 `canvas` 纯色底、左侧 1px 发丝线；悬浮入口高 40px、圆角 8px（右下各 24px，打开抽屉时隐藏）。顶部仅一行 44px 细栏：左侧「对话 / 证据」无边框文字页签（选中态 28px 高 `inset` 小圆角底），右侧 28×28 弱灰纯图标按钮（16px 图标，间距 2px），无额外面板分段轨。对话区内边距 20px（空态顶部 32px）、消息间距 24px：用户气泡右对齐、最大宽 320px、padding 10×14、`inset` 中性灰圆角 12px（不用蓝色气泡）、无描边；助手回复为「22px 小头像 + 12px 弱灰小标 + 14px 纯文本流（行高 1.75）」，不套气泡卡，下方一排 28×26 弱灰小图标动作（复制、成果、证据等），禁止出现浏览器默认折叠三角。空态是一条左对齐的助手开场白 + 3 条无边框蓝色文字示例链接，不是居中大卡片。
- **折叠标题行规范（`<summary>`）：** 抽屉内所有 `<summary>` 一律 `list-style: none` 并隐藏 `::-webkit-details-marker`，禁止默认 disclosure 黑三角；折叠标题统一 40px 行高、左右 12px 内边距、13px 半粗主文本色，右侧用 chevron-down CSS mask（14px，`--muted` 色），展开时旋转 180° 并在标题下方加 1px 发丝分隔线。证据页的「行情看板」折叠卡标题右侧直接显示当前行情状态小字（11px 弱灰或绿字，不带胶囊边框），展开内容直接是紧凑行情列表行（10px 纵向内边距、发丝分隔）和底部「管理自选」链接，不再重复「自选行情」二级标题；「数据来源」小标题 32px 高 13px 半粗、列表行 13px 弱灰标签配 12px 值。
- **极简输入盒与参数收纳：** 底部输入区铺 `canvas` 底色且无顶部分割线，内部只有一个 `inset` 浅/深灰底圆角 14px 输入盒（1px `border` 细边，聚焦细边换 {colors.lighter-border}，不发光），placeholder「输入研究问题…」。盒内底部一行是：透明无边框 `+` 材料菜单、滑块参数按钮、11px 当前范围摘要、右侧无边框文字模型下拉（`模型名 ⌄`，12px）和 28×28 圆形上箭头发送/停止键（未输入时弱灰圆底）。证券账户、用户账户、研究范围（自选池/单股/跨端同步组合）与推理强度收纳在滑块按钮弹出的「研究参数」浮层中（Web 原生 popover 定位在输入盒上方；原生 popover 内用行内展开选项列表避免嵌套窗口），不占首屏对话空间。模型切换调用 `/api/model-settings/active/{id}`，推理强度随 WS `ask` 传 `reasoning_effort` 并按服务商映射（OpenAI `reasoning.effort`、Ollama `think`、兼容接口 `reasoning_effort`），自建组合经 `/api/identity/portfolios` 跨端同步。
## Voice & Content Strategy

- 界面文案是中文、平实、操作性：说清对象、状态与下一步。
- **状态词汇固定：** 实时 / 延迟 / 收盘 / 未获取；加载中、无结果、失败可重试、旧数据刷新中。不把未知写成成功，不把缺口填成零。
- **方向永远带符号或文字**——红绿单独从不是信息。
- **研究回复**就地展示引用来源，分清行情事实、用户输入、模型推断与数据缺口；发送前让人看清本次选入的材料与模型；模型不可用时，在当前操作处给出原因与设置入口。
- **模拟盘始终标注「模拟」：** 提交前展示账户、市场、方向、数量、币种、估算金额与费用；行情报价、预估与实际模拟成交结果可区分——提示条不掩盖余额、持仓或报价问题。
- 关键金额、必要字段标签、操作前提与未解决的阻塞信息在相关步骤直接可见；简洁不等于藏起来。
- 设计文档更新不代表页面实现、接口对接或业务验收已完成。

## Components

少即是多：说明按需展示。首屏只保留完成主任务所需的信息——当前对象、关键状态与下一步。

| 组件 | 用于 | 不用于 |
| --- | --- | --- |
| Tooltip | 解释图标、指标或字段的一句话；键盘可聚焦，触屏有可点击入口 | 阻塞原因、必要字段或操作后果 |
| Popover / 折叠区 | 更多筛选、低频图层开关和同处的长说明 | 默认占满首屏或藏关键信息 |
| 可展开卡片 | 同一对象的摘要与明细（研报、选股结果）；收起仍见标的、时间、关键状态与主操作 | 嵌套卡片，或把风险与错误藏进折叠区 |
| Toast | 短暂非阻塞的确认（筛选已保存、已加自选） | 唯一的失败或待处理提示 |
| Alert / 行内提示 | 在相关区域持续展示数据源不可用、模型未连接、余额不足等问题，并写明下一步 | 代替普通说明或成功反馈 |
| 抽屉 | 从列表查来源、看明细或局部编辑；关闭保留筛选、滚动位置、选中项与焦点 | 独立导航的长流程，或继续叠层 |
| 模态框 | 短任务，或继续前须明确确认的操作（模拟买卖、删除记录） | 日常浏览、普通提示、嵌套弹窗 |

- **按钮**用 {rounded.control} 与 38px 档：主按钮 {colors.primary} 底 {colors.on-primary} 字；ghost 按钮透明背景坐在面板上（规格镜像 {colors.panel}），{colors.ink} 字。
- **输入与字段**坐在 {colors.panel} 上、{colors.border} 发丝边；输入值用主文本色而非 muted——用户填的内容不能比正文还弱。
- **徽章与筹码**用 {rounded.pill}：信号徽章 {colors.signal} 底 brand-ink 字；涨跌筹码用 *-text 色配 tinted 底——CSS 在面板上合成 rgba(217,58,85,.1) / rgba(17,156,114,.12)，规格镜像合成后的实色；状态点是 {colors.up} / {colors.down} 真圆。
- **文字角色：** 元信息行读 {colors.muted}（微标签档）；占位符读 {colors.quiet}。
- **分隔与强调：** 行列分隔与面板边缘是 {colors.border} 发丝线，强调态换 {colors.lighter-border}；悬浮工具栏底部发丝线是 {colors.chrome-line}；风险卡与警示列表的左侧强调条是 {colors.warning}（3px）。
- **组件先复用，按调用方抽象：** 先用已有组件与变体；同页逻辑留本页；晋升共享业务组件需要多处真实调用方且语义一致。Flutter 用自身的 Material 组件实现 shadcn 风格的细边框、等宽数字和低对比网格。

### 高密度组件范式

- **KPI 指标卡：** 上排标签（必要时带一句话说明入口）+ 单枚小图标，中间大号等宽数值，底部一行趋势或状态小字（带正负号或方向文字）。多张指标卡同宽同高，数值基线对齐。
- **横向状态格条：** 多个互斥状态（如健康/降级/熔断/离线）放进同一个长条容器，竖线分隔，每格内用迷你进度环或状态点 + 数值 + 一行副标签表达，比一排独立小卡片更整体。
- **页签与局部筛选分层：** 页面一级视图切换与页内局部筛选不混用同一种胶囊按钮铺屏；页内筛选统一用分段控件，并保证选中态在自定义样式下真实可见。
- **图表参照系：** 负荷、容量与目标对比类图表减少满屏网格线，数值直接标注；基准/目标区间用浅底纹或斜纹、目标用一条虚线，实色只给真实数据，让颜色承载业务含义。

## Do's and Don'ts

- **Do** 开工先打开最接近的真实页面，改完与它或改前截图对照；只验受影响的页面、状态、尺寸与交互，共享组件改动再扩到真实调用方。
- **Do** 按端复用既有 token、颜色、字号、间距、圆角、动效与控件；Web 与 Flutter 共享业务语义，不共享代码或布局。
- **Do** 让抽屉与模态框关闭后焦点、滚动、选中与筛选保持存活，焦点回到触发处。
- **Do** 设计工具无法渲染时如实记录「未验证」——诚实的注记好过分数。
- **Don't** 用静态检查、lint 分数或设计工具评分替代真实效果。
- **Don't** 为简洁藏起阻塞信息、关键金额或操作前提；不只靠悬停、颜色或动画传达状态。
- **Don't** 把缺失数据填成零、把未知写成成功，或让刷新重排表格、闪动整屏。
- **Don't** 嵌套模态框或抽屉、给静态元素逐个加进场动画、为局部需求改全局主题。
- **Don't** 在密集表格、行情点或 K 线下逐项叠加背景模糊。
- **Do** 让标题、页签与筛选栏保持固定，内容区单独滚动；切换标签后滚动与选中状态可预期。
- **Do** 用共享容器加发丝分割线表达同组并列项，用间距大小表达格式塔亲疏。
- **Don't** 为了强调给每张卡加投影、渐变或毛玻璃，或在一张页面放多个同权重主按钮。
- **Don't** 让按钮只有文字或图标本身能点击，或在悬浮按钮下方露出被遮挡的分页/操作按钮。

## Flutter 跨平台界面

Web、macOS、Windows 和 Linux 共用 [GlassSurface](apps/flutter/lib/design/glass_surface.dart)。宽屏侧栏、窄屏工具栏与底栏使用裁剪范围内的模糊、细描边和顶部高光。高对比度模式使用实色底。保持 MiSans 排版和既有涨跌配色。

[图表](apps/flutter/lib/market/charts.dart)保持时间顺序和真实采样点。价格曲线下方使用渐隐填充，禁止曲线平滑制造额外峰值。日 K 图用五条水平网格线对齐价格。选中时显示收盘价水平虚线和圆点，图下保留日期和 OHLC 数值。

桌面观测台把选中指数的价格与走势放在左边，右侧放可切换的行情列表。切换市场时重置选中指数，保留自选列表。日 K 图下分列显示开盘、最高、最低和收盘价。缺失值继续用短横线，缓存和断线行情保留状态提示。

背景色带独立绘制。玻璃边缘随光标移动，减少动态效果时使用固定高光。侧栏和指数面板各做一次背景模糊，列表、迷你走势和单根蜡烛不单独使用滤镜。

在仓库根目录运行 `swift apps/flutter/tool/icon.swift`，由全彩母版生成应用、网页和仓库字标。字标在 SVG 中嵌入 PNG，保留 MiSans 文字轮廓。
