---
version: alpha
name: FireWatch 吹哨人
description: FireWatch 原生 macOS 工作台排版、颜色和交易语义。
colors:
  primary: "#5054bd"
  primary-hover: "#454aae"
  primary-text: "#494db1"
  on-primary: "#ffffff"
  primary-dim: "#ecedff"
  brand-ink: "#122e5c"
  signal: "#ffd073"
  canvas: "#ffffff"
  card: "#ffffff"
  popover: "#ffffff"
  secondary: "#f5f6f8"
  panel: "#ffffff"
  inset: "#f5f6f8"
  hover: "#eeeff2"
  border: "#e5e7eb"
  lighter-border: "#d4d7de"
  ink: "#202128"
  muted: "#474b55"
  quiet: "#646874"
  up: "#d83b50"
  up-text: "#b32842"
  down: "#11936a"
  down-text: "#087252"
  warning: "#bf6618"
  warning-text: "#88480e"
  chart-1: "#585dbc"
  chart-2: "#94600d"
  chart-3: "#187c86"
  chart-4: "#8660aa"
  nav-surface: "#f8f9fb"
  nav-selected: "#e7e8ee"
  nav-ink: "#202128"
  chrome: "#ffffff"
  chrome-line: "#e5e7eb"
  scrim: "rgba(10, 10, 10, .32)"
  track: "#e4e5eb"
typography:
  caption:
    fontFamily: MiSans
    fontSize: 12px
    fontWeight: "400"
    lineHeight: 1.5
  detail:
    fontFamily: MiSans
    fontSize: 13px
    fontWeight: "400"
    lineHeight: 1.5384615
  label:
    fontFamily: MiSans
    fontSize: 13px
    fontWeight: "500"
    lineHeight: 1.5384615
  body:
    fontFamily: MiSans
    fontSize: 14px
    fontWeight: "400"
    lineHeight: 1.5714286
  name:
    fontFamily: MiSans
    fontSize: 14px
    fontWeight: "500"
    lineHeight: 1.5714286
  section:
    fontFamily: MiSans
    fontSize: 16px
    fontWeight: "600"
    lineHeight: 1.5
  page:
    fontFamily: MiSans
    fontSize: 18px
    fontWeight: "600"
    lineHeight: 1.4444444
  code:
    fontFamily: monospace
    fontSize: 13px
    fontWeight: "400"
    lineHeight: 1.5384615
rounded:
  pill: 6px
  control: 6px
  card: 8px
  sheet: 12px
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
    typography: "{typography.detail}"
    rounded: "{rounded.control}"
    padding: 12px
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    typography: "{typography.label}"
    rounded: "{rounded.control}"
    padding: 12px
    height: 32px
  button-primary-hover:
    backgroundColor: "{colors.primary-hover}"
  button-ghost:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.muted}"
    typography: "{typography.label}"
    rounded: "{rounded.control}"
  dialog-surface:
    backgroundColor: "{colors.popover}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sheet}"
    padding: "{spacing.space-5}"
  inline-link:
    textColor: "{colors.primary-text}"
    typography: "{typography.body}"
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
    typography: "{typography.body}"
    backgroundColor: "{colors.nav-surface}"
    textColor: "{colors.nav-ink}"
  nav-item-selected:
    typography: "{typography.name}"
    backgroundColor: "{colors.nav-selected}"
    textColor: "{colors.nav-ink}"
    rounded: "{rounded.control}"
  badge-signal:
    backgroundColor: "{colors.signal}"
    textColor: "{colors.brand-ink}"
    typography: "{typography.caption}"
    rounded: "{rounded.pill}"
    padding: 4px
  status-up-chip:
    backgroundColor: "#fbebee"
    textColor: "{colors.up-text}"
    typography: "{typography.caption}"
    rounded: "{rounded.pill}"
  status-down-chip:
    backgroundColor: "#e2f3ee"
    textColor: "{colors.down-text}"
    typography: "{typography.caption}"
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
    textColor: "{colors.quiet}"
    typography: "{typography.caption}"
  placeholder-text:
    textColor: "{colors.quiet}"
    typography: "{typography.detail}"
  chart-series-1:
    backgroundColor: "{colors.chart-1}"
  chart-series-2:
    backgroundColor: "{colors.chart-2}"
  chart-series-3:
    backgroundColor: "{colors.chart-3}"
  divider-hairline:
    backgroundColor: "{colors.border}"
  input-hairline:
    backgroundColor: "{colors.lighter-border}"
  chrome-hairline:
    backgroundColor: "{colors.chrome-line}"
  warning-accent:
    backgroundColor: "{colors.warning}"
---

## Overview

FireWatch 吹哨人面向个人投资者，提供行情研究、策略回测和模拟交易。

保留 SwiftUI 和 AppKit 的输入、键盘与读屏行为。修改样式时同步 [原生定义](apps/macos/FireWatch/DesignTokens.swift) 和这份文档，运行 [主题测试](apps/macos/FireWatchTests/ThemeTests.swift)。

## 品牌标志

![FireWatch](docs/brand/firewatch-mark.svg)

FireWatch 使用海蓝色的哨子标志。哨口朝右上，琥珀菱形位于出声处。海蓝标识研究内容和分时价格。涨跌仅用行情色，配正负号或文字，零值用主文字，缺失显示「—」。错误提示用错误色、原因和重试入口。

| 底板 | 亮面 | 暗面 | 共用琥珀点 |
|---|---|---|---|
| `#122E5C` | `#AED6FF` | `#659FF6` | `#FFD073` |

- [标准母版](docs/brand/firewatch-mark.svg) 使用 100 × 100 网格，底板内收 6、圆角 22。独立展示时四周保留底板宽度的 ¼。16–28 用[简化图形](docs/brand/firewatch-small.svg)，32 起用标准版。
- 明暗底板保持一致。组合字标高度至少 32，按背景选择[浅底版](docs/brand/firewatch-light.svg)或[深底版](docs/brand/firewatch-dark.svg)。[单色图形](docs/brand/firewatch-mono.svg)随前景色显示。字标保留 MiSans Semibold 转曲轮廓。

## 界面配色

界面使用 sRGB。表中为共享语义名，按用途映射到[本项目颜色定义](apps/macos/FireWatch/DesignTokens.swift)。三款产品共用中性底、靛蓝操作色与状态色。明暗切换只更新显示，品牌色用在内容上。文字对比度至少 4.5∶1，必要图形和控件边界至少 3∶1。弱分隔线仅用于辅助分组。遮罩按 #RRGGBBAA 记录。

### 基础界面

| 语义 | 用途 | 浅色 | 深色 |
|---|---|---|---|
| `workspace` | 工作区 | `#FFFFFF` | `#18191C` |
| `sidebar` | 侧栏 | `#F8F9FB` | `#121316` |
| `panel` | 菜单与弹窗 | `#FFFFFF` | `#25262B` |
| `inset` | 分段底与代码块 | `#F5F6F8` | `#222328` |
| `hover` | 普通悬停 | `#EEEFF2` | `#2C2D34` |
| `navSelected` | 选中导航 | `#E7E8EE` | `#303137` |
| `tab` | 选中页签 | `#FFFFFF` | `#36373E` |
| `line` | 弱分隔 | `#E5E7EB` | `#303137` |
| `outline` | 控件边线 | `#D4D7DE` | `#41434B` |
| `strongLine` | 必要轮廓 | `#808490` | `#868996` |
| `text` | 主文字 | `#202128` | `#E9E9ED` |
| `secondary` | 次文字 | `#474B55` | `#C7C8D0` |
| `muted` | 说明与时间 | `#646874` | `#A0A2AE` |
| `disabledText` | 禁用文字 | `#5B606D` | `#B0B2BE` |
| `disabledBg` | 禁用背景 | `#EDEEF2` | `#303137` |
| `scrim` | 弹窗遮罩 | `#0A0A0A52` | `#0000009E` |

### 操作与反馈

| 语义 | 用途 | 浅色 | 深色 |
|---|---|---|---|
| `primary` | 主按钮与开关 | `#5054BD` | `#5E62CC` |
| `onPrimary` | 实底按钮字 | `#FFFFFF` | `#FFFFFF` |
| `primaryHover` | 主按钮悬停 | `#454AAE` | `#6064CD` |
| `primaryDown` | 主按钮按下 | `#393E9C` | `#4B50BA` |
| `action` | 链接与选段字 | `#494DB1` | `#B7BAFF` |
| `selected` | 选段与焦点底 | `#ECEDFF` | `#303457` |
| `focus` | 键盘焦点 | `#5054BD` | `#A7ACFF` |
| `switchOff` | 开关关闭 | `#7A7F8B` | `#6E7280` |
| `success` | 成功文字 | `#12694E` | `#7ED9B5` |
| `successBg` | 成功底 | `#EAF7F0` | `#17362D` |
| `warning` | 警告文字 | `#88480E` | `#FFB978` |
| `warningBg` | 警告底 | `#FFF4DF` | `#402F1B` |
| `danger` | 失败文字 | `#A9253B` | `#FF99A3` |
| `dangerBg` | 失败底 | `#FFF0F2` | `#43272C` |
| `destructive` | 破坏性按钮 | `#B32842` | `#C0384D` |
| `info` | 信息文字 | `#24559F` | `#98C5FF` |
| `infoBg` | 信息底 | `#ECF4FF` | `#1E324E` |

### 业务与图表

| 语义 | 用途 | 浅色 | 深色 |
|---|---|---|---|
| `firewatch` | 海蓝文字 | `#255DAC` | `#98C5FF` |
| `firewatchBg` | 研究底 | `#EBF4FF` | `#1E324E` |
| `inkdock` | 墨紫文字 | `#6844AB` | `#CDB4FF` |
| `inkdockBg` | 稿件底 | `#F4EFFF` | `#342847` |
| `cicadax` | 青瓷文字 | `#19644F` | `#92DABE` |
| `cicadaxBg` | 引文底 | `#EFF8F4` | `#1E332E` |
| `up` | 上涨数值 | `#B32842` | `#FF8B97` |
| `down` | 下跌数值 | `#087252` | `#6CDCB6` |
| `upPlot` | 上涨图形 | `#D83B50` | `#FF808C` |
| `downPlot` | 下跌图形 | `#11936A` | `#55D4AE` |
| `series1` | 主线 | `#585DBC` | `#A5A9FF` |
| `series2` | 对照线 | `#94600D` | `#F3C075` |
| `series3` | 第三序列 | `#187C86` | `#68CFDB` |
| `series4` | 第四序列 | `#8660AA` | `#C1A6DD` |
| `graphLine` | 画布连线 | `#7C8190` | `#878C99` |
| `grid` | 辅助网格 | `#D9DCE3` | `#33343A` |

系统、浅色、深色三种外观沿用 `fw-theme`。图表、浮层和预览同步响应，保留位置、筛选、选择和输入。行情图形和文字分别使用 upPlot / downPlot 和 up / down，对应 Swift 中的 up / down 和 upText / downText。

## Typography

中文用 MiSans，400、500、600 对应 Regular、Medium、Semibold。西文优先 Inter，缺失时用系统无衬线。MiSans © Xiaomi Inc.，许可随[原生字体资源](apps/macos/FireWatch/Resources/Fonts/MiSans-LICENSE.pdf)分发。

| 用途 | macOS | 字号 / 行高 / 字重 | 文字色 |
| --- | --- | --- | --- |
| 页面标题、关键值 | page / pageTitle | 18 / 26 / 600 | 主 |
| 分组、弹窗与抽屉标题 | section / sectionTitle | 16 / 24 / 600 | 主 |
| 设置项、选中导航 | name / cardTitle | 14 / 22 / 500 | 主 |
| 正文、列表、表格、聊天、编辑器 | body / body | 14 / 22 / 400 | 主，普通导航用次要 |
| 标签、按钮、页签、表头 | label / label | 13 / 20 / 500 | 次要 |
| 字段、搜索、下拉项 | detail / detail | 13 / 20 / 400 | 主，说明和占位用辅助 |
| 编号、时间、计数 | caption / caption | 12 / 18 / 400 | 辅助 |
| 代码块 | code / code | 13 / 20 / 400 | 主，等宽 |

单位为 macOS pt。上方 YAML 的 lineHeight 为比例。正文四行首末基线相距 66。SwiftUI 只补字体自然行高的差额。阅读列约 720，段间 16，小标题前 24 后 8。行内代码随正文行高。长链接与错误提示换行。

## Layout

- 顶栏两端和内容边缘对齐。标题、正文和文本列左对齐，同行文字对齐首行基线。操作在末端，图标与控件对齐文字块中心。
- 侧栏宽 208，收起为 64。导航高 36，仅选中和键盘焦点突出。组内间距 4–8，同行 8–12，组间 16–24，区块间 32。列表、详情、消息分别滚动。
- 数据行至少 38。表头与数据同向，比较数值使用等宽数字靠右。列标明单位，保留精度。图表保留原始顺序、采样点、币种、来源、时间和复权口径，不用平滑曲线伪造峰值。缺失值为「—」，零值按原有精度呈现。

## Elevation & Depth

工作区与侧栏用实色和细分隔线。相关指标共用一个容器。只给菜单、浮层和抽屉外侧轻阴影。

## Shapes

控件圆角 6，面板 8，浮层 8–12。按钮和单行输入默认高 32，水平内边距 12。紧凑操作高 28，水平内边距 8。线性图标默认 16，纯图标操作有名称与提示。

## Motion & Micro-interaction

- 160ms 控件微反馈、200ms 面板与状态、200ms 弹出与 spring 入场、1900ms 状态点呼吸。使用 `cubic-bezier(.2, .8, .2, 1)`，入场曲线为 `cubic-bezier(.34, 1.45, .64, 1)`。尊重减少动态效果设置。
- 切换与悬停不改变布局。聚焦用 2px 靛蓝描边。侧栏菜单悬停不改底色。

## Voice & Content Strategy

- 界面文案是中文、平实、操作性：说清对象、状态与下一步。
- **状态词汇固定：** 实时 / 延迟 / 收盘 / 未获取。加载中、无结果、失败可重试、旧数据刷新中。不把未知写成成功，不把缺口填成零。
- **方向永远带符号或文字**——红绿单独从不是信息。
- **研究回复**就地展示引用来源，分清行情事实、用户输入、模型推断与数据缺口。发送前让人看清本次选入的材料与模型。模型不可用时，在当前操作处给出原因与设置入口。
- **模拟盘始终标注「模拟」：** 提交前展示账户、市场、方向、数量、币种、估算金额与费用。行情报价、预估与实际模拟成交结果可区分——提示条不掩盖余额、持仓或报价问题。
- 关键金额、必要字段标签、操作前提与未解决的阻塞信息在相关步骤直接可见。简洁不等于藏起来。
- 设计文档更新不代表页面实现、接口对接或业务验收已完成。

## Components

- 表单标签上置，间距 8，字段左右缘对齐。短字段宽屏双列、窄屏单列。错误就近提示，失败保留输入。开关左侧放说明，轨道 36×20，滑块直径 14。
- 页签采用高 32 的中性分段条，选中项实底、主文字，无阴影。下拉菜单内边距 4，单行选项高 32，右侧打勾。支持方向键、回车和 Esc，空间不足翻转或滚动。
- 短弹窗宽度不超过 420 和窗口的 94%，内边距 16–20。右上关闭，右下取消和主操作。Esc 取消，关闭后焦点回到触发控件。
- 研究助手宽 440，可加宽到 640，不超过窗口。顶栏高 52，底部输入框固定。问题靠右，宽不超过 80%。回复靠左，可复制并定位来源。消息间距 16。
- 输入框距边 16，圆角 12，1–4 行自适应。下排右侧发送键 28×28。Enter 发送、Shift+Enter 换行，中文选词时不发送。生成中原位停止，切换面板或主题不丢草稿，账户间隔离。

## Do's and Don'ts

先复用同类组件。用真实长度的中文、代码、金额和日期检查窄窗、两种配色、键盘焦点和加载、空白、失败状态。避免把关键字段藏进悬浮提示，避免浮动入口遮住表格和分页。
