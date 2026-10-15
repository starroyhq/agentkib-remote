# 界面基准

以用户在本次对话提供的 iOS ChatGPT 截图为布局与交互参考。保留 AgentKib 的品牌、电脑身份与能力限制，不引入参考产品独有的功能或品牌素材。新版界面以「需要我」为中心，按阶段落地：底部为“待处理 / 会话 / 我的”三页签，电脑管理移到“我的 → 电脑”；设计稿与开发交付文档在本地 `designs/`，不纳入仓库。

- 底色：浅色页面为分组灰底，卡片与分组列表为白色；深色页面纯黑，卡片为深灰。文字、分隔与内容表面使用中性灰，颜色只表达状态和风险（见下节）。
- 会话列表：工作区标题与简洁文本行，减少重复卡片、外框和分隔装饰；当前电脑始终可辨认。
- 对话：用户消息为右侧圆角气泡；助手回复直接排版；工具活动以紧凑图标与摘要进入详情。
- 输入：悬浮圆角容器，文字编辑归 Flutter 管理；附件/资源与发送/停止具有独立操作入口。没有语音服务时不放置语音按钮。
- 玻璃：集中用于导航、圆形按钮、操作胶囊、分段控件和浮动输入区；长正文、代码、列表和内容卡片（审批、提问、待核对）是实体表面，不逐行加模糊。
- 相邻操作共享一个连续的玻璃胶囊，内部按钮保留各自命中区与语义标签，不再各套圆形玻璃。独立的返回、发送和停止操作可用圆形按钮；分隔在布局两端的操作无需强行合并。
- 旧iOS与Android的fallback参考 `yuandian/apps/mobile/lib/ui/components/` 中的导航操作组和浮动胶囊：采用单色半透明表面、细描边和轻阴影，去掉斜向高光、亮白边与装饰渐变。顶部按钮使用较轻材质，底栏与输入区使用较实的浮层；分段控件使用实色轨道和选中滑块。
- iOS 26+ 标签栏必须保留真正 UIKit `UITabBarController`。主题、减少动效、大字号和不透明偏好不将其切换为 Flutter 底栏。系统负责原生形状、选中态和玻璃材质；旧 iOS 与 Android 使用包内 fallback。
- 界面文案：标题、按钮、状态、短提示及权限说明末尾不加中文或英文句号，四语言保持一致；多句说明中间的断句、问号和省略号保留。只调整 App 自有文案，不处理用户或 Agent 正文、代码、URL、文件内容与协议数据。
- 文案位置：全部在 `lib/l10n/app_<语言>.arb`，英文 `app_en.arb` 为模板，简体为 `app_zh.arb`，繁体为 `app_zh_Hant.arb`；四个文件的键必须一致（`l10n_test` 检查）。代码通过 `context.strings.<键>` 读取；电脑或客户端在运行时给出的值（错误码、状态、决定名）由 `*_strings.dart` 中的扩展方法映射，未知值原样显示。英文计数用 ICU 复数，中文与日文保持单一写法。
- 无障碍：最小触摸目标 48dp；图标操作有四语言语义标签；状态不能只靠颜色表达；布局允许大字号与窄屏，减少动效与透明度偏好可用。

原生控件的组成、命中、弹窗与路由切换须通过模拟器实际交互检查；Widget 测试不替代原生合成验收。示例与合成数据不包含用户截图里的真实聊天内容。

## 颜色与状态

颜色只表达状态和风险。导航、按钮、列表、卡片等界面框架保持黑白灰；主按钮是实心反色（浅色黑底白字，深色白底黑字）。颜色值只写在 `lib/ui/app_theme.dart` 的 `AppColors`（`ThemeExtension`），页面通过 `AppColors.of(context)` 或主题读取；`test/ui_consistency_test.dart` 禁止在其他文件写 `Color(0x…)` 或 Material 色板（`Colors.red` 等）。

| 令牌 | 浅色 | 深色 | 用途 |
| --- | --- | --- | --- |
| `background` | #F2F2F5 | #000000 | 页面底色 |
| `surface` | #FFFFFF | #1C1C1E | 卡片、分组列表 |
| `surface2` | #F2F2F5 | #2C2C2E | 卡片内的次级底色：命令框、选项 |
| `textPrimary` / `textSecondary` / `textTertiary` | #0B0B0C / #6B6B72 / #A1A1A8 | #F5F5F7 / #A1A1A8 / #6B6B72 | 主文字 / 次要文字 / 辅助说明 |
| `separator` | #E5E5EA | #38383A | 分隔线 |
| `prominent` / `onProminent` | #0B0B0C / #FFFFFF | #F5F5F7 / #0B0B0C | 实心主按钮 |

状态色分六组，每组有主色（圆点、转圈、图标）、浅底（标签底色）、文字色三个值（`StatusColors`）。同一状态在全局只有一种含义：

| 色组 | 状态 | 含义 |
| --- | --- | --- |
| 琥珀 `waiting` | 等待你（等待审批、等待回答） | 需要人处理；待处理角标同色 |
| 蓝 `running` | 运行中 | 环形转圈，减少动效时静止 |
| 绿 `completed` | 已完成；电脑在线 | 正常结束或可用 |
| 红 `failed` | 失败、高风险 | 失败原因可查看；风险由电脑判定 |
| 紫 `verify` | 待核对 | 结果未知，先核对，绝不自动重发 |
| 灰 `neutral` | 空闲、离线、低风险 | 无需处理 |

- 状态必须带文字：`StatusTag`、`StatusStrip`、`ComputerSwitcher` 都显示状态文字，并以同一文字作语义标签。
- 只显示电脑实际报告的状态。目录里拿不到的运行中、已完成、失败不显示，也不猜测；协议补充前不在列表与首页出现。
- 错误色（`colorScheme.error`）取红色组主色，与失败、高风险一致。
- 浅色页面改为灰底后，直接放在页面上的输入框、选择框、提示条和代码块改为白色（与卡片同层）；放在卡片里的次级元素用 `surface2`。玻璃包的材质仍按原来的白与黑推导，不随页面灰底改变；弹层底色和遮罩由玻璃包绘制，没有 App 令牌。

## 字号与边距

正文用系统字体，等宽文字用 `appMono`。字号与字重在 `lib/ui/tokens.dart` 的 `AppText`：

| 用途 | 字号 / 字重 |
| --- | --- |
| 标签页大标题 `largeTitle` | 34 / 700 |
| 分区标题 `sectionTitle`，后面的数字用辅助文字色 | 20 / 700 |
| 工作区分组标题 `groupTitle` | 17 / 700 |
| 列表行与卡片标题 `rowTitle` / 副标题 `rowSubtitle` / 元信息 `meta` | 15 / 600、13 / 400、12 / 400 |
| 状态标签 `tag` | 12 / 600 |
| 命令、路径 | 等宽 13，工作目录 12 |
| 对话正文 | `kChatFontSize` 17 |

页面左右边距保持 `AppSpace.gutter` 20，不改为设计稿的 16：现有页面都按 20 排版，统一改动会让每个页面整体位移；新组件的卡片和分组列表同样从 20 开始，标题、卡片与列表行对齐在同一条线上。按钮文字仍是主题的 14 / 600，设计稿的 15 / 600 在各页面改版时再统一。

## 组件约定

页面不直接使用 Material 的对话框、`AppBar`、分段按钮、开关、下拉框、搜索栏和悬浮按钮；`test/ui_consistency_test.dart` 在发现时失败。圆角、颜色和等宽字体同样只能来自下表的令牌与组件。

| 场景 | 使用 | 位置 |
| --- | --- | --- |
| 标签页标题 | `AppLargeTitle`：34 / 700 内联大标题，可带玻璃操作胶囊；三个标签页共用，切换时位置不跳动 | `lib/ui/chrome.dart` |
| 推入页顶栏 | `appNavigationBar`：玻璃返回键、标题与玻璃操作。推入页压在根导航器上，覆盖标签栏 | `lib/ui/chrome.dart` |
| 对话页头部 | `_ConversationHeader`：玻璃返回键、最多两行标题、一行智能体与电脑信息、玻璃操作胶囊。放在页面正文里，高度随文字增长，大字号与窄屏不溢出 | `lib/conversations/conversation_screen.dart` |
| 确认、提示 | `confirmAction`、`showLiquidGlassAlert` | `lib/ui/common.dart` |
| 表单、详情弹层 | `showAppSheet` + `AppSheetPage`：按内容定高的底部玻璃面板（玻璃包的 `fitContent` sheet），最高占可用空间的 92%，超出后内容滚动、按钮行固定并随键盘上移；确认动作放最后，它是靠右的实心主按钮，其余动作合并为靠左的一个玻璃胶囊（玻璃包的 `LiquidGlassActionBar`）；拖动手柄或点遮罩关闭，`dismissible: false` 用于必须读完的内容 | `lib/ui/sheets.dart` |
| 从几项里选一项 | `AppPickerField`：与填充输入框同形，玻璃菜单弹出 | `lib/ui/pickers.dart` |
| 互斥范围 | `LiquidGlassSegmentedControl` | 玻璃包 |
| 开关 | `LiquidGlassSwitch` | 玻璃包 |
| 搜索 | `LiquidGlassSearchField` | 玻璃包 |
| 页内通知 | `AppBanner`；错误用 `ErrorNotice`，中性底，只有图标带错误色 | `lib/ui/common.dart` |
| 状态标签 | `StatusTag`：胶囊、圆点（运行中为匀速旋转的四分之三圆环，减少动效时静止）与文字，颜色取自状态色组；`label` 可换成「等待审批」等具体说法 | `lib/ui/status_tag.dart` |
| 会话行 | `SessionRow`：智能体图标、最多两行的标题、可选状态标签、副标题、元信息与上下文用量；整行是一个按钮，读出智能体、标题和状态。放在 `AppGroup` 里，分隔线从 `SessionRow.textInset` 开始 | `lib/ui/session_row.dart` |
| 工作区分组标题 | `WorkspaceGroupHeader`：文件夹图标、名称、会话数；电脑授予文件权限时才显示「文件」入口 | `lib/ui/session_row.dart` |
| 分组列表 | `AppGroup`：白色圆角卡片里的多行，细分隔线从行文字处开始，可带小标题 | `lib/ui/group.dart` |
| 审批卡 | `ApprovalCard`：标题、等待审批标签、命令或文件（`approvalSummary` 提到最前）、工作目录与决定。拒绝在实心的「允许一次」左侧，更大范围的授权各占一行；传入 `onMoreOptions` 时更大范围的授权移到弹层。`explanation`、`risk` 预留给电脑提供的一句话说明和风险等级，默认不显示 | `lib/ui/approval_card.dart` |
| 提问卡 | `QuestionCard`：问题与选项（单选、多选），选择留在卡片上直到提交；自定义回答打开完整的回答弹层；换成新的请求时清空选择 | `lib/ui/question_card.dart` |
| 待核对卡 | `VerifyCard`：结果未知的操作与「核对结果」；核对前不重发 | `lib/ui/verify_card.dart` |
| 状态条 | `StatusStrip`：对话页导航栏下的通栏状态，状态浅底、状态文字与说明；可点时 48 高 | `lib/ui/status_strip.dart` |
| 电脑切换胶囊 | `ComputerSwitcher`：玻璃包的 `LiquidGlassSurface` 上放电脑名与在线状态，36 高的胶囊在 48 高的命中区里 | `lib/ui/computer_switcher.dart` |
| 设置行 | `SettingsRow`：图标、标签、说明与值或控件；打开下一页的行带右箭头，断开连接、退出登录这类动作不带（`chevron: false`，`destructive` 默认不带）；`SettingsRow.toggle` 用 `LiquidGlassSwitch`；`destructive` 用红色标签 | `lib/ui/settings_row.dart` |
| 等宽文字 | `appMono`：iOS 没有 `monospace` 字体族，直接写会静默退回比例字体 | `lib/ui/tokens.dart` |
| Markdown | `appMarkdownStyle`：聊天与文件预览共用，代码文字与代码块同一底色，避免逐行色条 | `lib/ui/markdown.dart` |
| 间距、圆角、图标、字号 | `AppSpace`（页面边距 20）、`AppRadius`（8 / 16 / 24 / 28）、`AppIconSize`（16 / 20 / 24）、`AppText` | `lib/ui/tokens.dart` |
| 颜色 | `AppColors`：中性色与状态色组，浅色与深色各一套 | `lib/ui/app_theme.dart` |
| 按钮、芯片、输入框、提示条 | 由 `lib/ui/app_theme.dart` 统一：胶囊按钮 48 高，填充输入框带内置标签，提示条浮动且为中性底 | `lib/ui/app_theme.dart` |

约定中的取舍：

- 页内主按钮可用 `LiquidGlassButton(prominent: true)`，也可用主题化的 `FilledButton`；两者同为 48 高的反色胶囊，不再各自设定尺寸和字重。
- 审批、提问、待核对卡片里的按钮用主题化的 `FilledButton` 与 `OutlinedButton`，不用玻璃按钮：决定的文字由电脑提供，长度不定，原生玻璃按钮只有一行且会裁掉超出部分，同一张卡片也不混用两种按钮。
- 历史搜索的筛选继续使用玻璃菜单按钮，它们的无障碍标签与连续点按行为有专门测试；目录页的范围用分段控件，智能体筛选用芯片，因为需要显示智能体图标。
- 智能体图标按 `assets/agents/README.md` 与 AgentKib Web 保持一致，不在 App 内统一底板；新组件把 24 的图标放在 32 的位置里，以智能体名称作语义标签。
- 审批页必须完整展示请求内容。`approvalSummary` 只把命令或文件路径提到最前，不会隐藏其余字段；审批页给 `ApprovalCard` 传 `showRequest: true`。
- `ApprovalCard`、`QuestionCard`、`VerifyCard` 已用于审批页与待处理首页；其余组件在后续阶段接入页面（对话页、会话列表、我的）。

## 导航与电脑切换

- 首屏是“待处理”（`/inbox`）。没有电脑时显示连接步骤、扫码连接与输入地址；连接中显示配对步骤；已连接且没有待办时显示“一切就绪”；有待办时显示“需要你处理”，见下节。
- “待处理”与“会话”的大标题下方是 `CurrentComputerSwitcher`，点按打开切换电脑弹层：当前电脑、本机已配对的其他电脑、账号下的电脑，以及输入地址与扫码连接。选择后由打开它的页面执行连接；每台电脑仍需独立配对。
- 电脑胶囊里电脑名优先占用宽度，状态文字最多占胶囊的三分之一，窄屏与大字号下两者都以省略号截断。
- 电脑列表与配对管理在“我的 → 电脑”（`/account/computers`），旧链接 `/computers` 重定向到 `/inbox`。只有发起连接的前台页面在电脑批准后跳到“待处理”。
- 搜索（`/search`）只搜当前电脑：“会话”按标题过滤目录，“全文”仅在电脑声明 `historySearch` 时可用并进入历史搜索。入口是标签栏末尾独立的搜索按钮（玻璃包 0.5.0 `LiquidGlassTabBar.trailingAction`，iOS 26 为系统原生的圆形按钮），未连接电脑时搜索页提示先选择电脑。
- 待处理角标与“需要你处理”后的数字相同：已读到实时状态的会话按其审批与提问逐条计数（电脑已接收的决定立即不再计数），尚在读取的会话与超出跟随上限的会话各计 1，再加等待核对的操作数；未连接时不显示。

## 待处理首页

- “需要你处理”列出当前电脑上等待你的审批与提问、刚被电脑接收的决定和待核对的操作。“进行中”“最近完成”两组设计稿内容暂不显示。
- 跟随目录中标记为等待你的会话，按更新时间取最新 6 个（`InboxController.limit`）。每个会话用不读取历史的 `ConversationController`（`loadHistory: false`），审批与回答走与对话页相同的控制路径：请求 ID、boot ID、期望 revision 与 pending 存储。超出的会话显示“还有 N 个会话在等你，请在会话中处理”。
- 回到前台、下拉刷新会重新读取目录与每个会话；进入后台时暂停各会话的事件流。切换电脑会丢弃全部会话控制器，迟到的响应不再显示。
- 审批卡只直接提供“拒绝”和“允许一次”。“更多选项”打开审批弹层：完整请求（JSON，默认收起）、工作目录、文件改动列表（文件名与目录，暂不显示内联 diff），以及从“仅本次”开始的授权范围。范围超出本次请求的授权在发送前另行确认；电脑未提供「始终」类选项时弹层说明它只在电脑允许时出现。
- 电脑提供的原生决定选项需要电脑授予的 `extendedApproval`；没有时卡片不提供可发送的决定，弹层说明原因。单纯拒绝本次请求的选项显示 App 自己的“拒绝”，其他选项（如拒绝并停止本轮）保留电脑提供的文字。
- 电脑接收决定或回答后，原卡片换成“已允许 / 已拒绝 / 已回答 · 电脑已接收”，3 秒后移出。结果未知时不重发，只出现待核对卡片，“核对结果”只读取回执并刷新会话。
- 同一会话存在待核对的操作时，该会话的审批与提问暂不可操作，需先核对。
