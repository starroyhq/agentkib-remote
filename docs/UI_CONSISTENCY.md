# 界面一致性整改

## 起因

在 iOS 18.6（fallback）与 iOS 27.0（原生玻璃）模拟器上用合成数据做动态走查，发现三套视觉语言并存：玻璃组件、Material 3 默认组件、各页手写样式。同一条流程里会来回切换，例如手动输入地址用 Material 对话框，下一步确认连接却是玻璃 Alert；新建会话先弹玻璃 action sheet，再弹 Material 表单；历史搜索的一行里同时有玻璃筛选与 Material 芯片；「我的」二级页出现外壳标题加页面标题的双层标题栏。

走查还找到几处实际缺陷：

- `fontFamily: 'monospace'` 在 iOS 上没有对应字体，命令输出、审批请求、diff、恢复码都以比例字体显示。
- 审批页直接倾倒原始 JSON，要批准的命令埋在 `requestId`、`turnId` 之间；三个决定按钮同样式，没有主次。
- 聊天里的代码块逐行出现色条，聊天与文件预览用两套 Markdown 样式。
- 深色模式的 `SnackBar` 是整条白色横幅，错误卡片是饱和粉红。
- 电脑页同一台电脑出现两次，时间显示 `2026-10-13 16:00:00` 这种原始格式。

## 改动

| 方面 | 做法 |
| --- | --- |
| 令牌与主题 | 新增 `lib/ui/tokens.dart`（间距、圆角 8/16/24/28、图标 16/20/24、`appMono`）与 `lib/ui/app_theme.dart`（原 `main.dart` 的配色原样搬入，补齐按钮、芯片、输入框、提示条、列表行主题；输入框改用带圆角的下划线族边框，标签不再压在边框上） |
| 导航外壳 | 三个标签页统一为 `AppLargeTitle`；十处 Material `AppBar` 全部换成 `appNavigationBar`；「我的」二级页与扫码页压在根导航器上，修复双层标题栏 |
| 弹层 | 新增 `lib/ui/sheets.dart`（`showAppSheet`、`AppSheetPage`），约十处 Material 对话框迁到玻璃 Alert 或玻璃 Sheet，保持原有校验、身份失效替换内容、必须读完才能关闭等行为。弹层按内容定高（玻璃包 `showLiquidGlassSheet(fitContent: true)`：最高占可用空间的 92%，超出后内容滚动、按钮行固定、随键盘上移），可拖动手柄或点遮罩关闭；按钮行用玻璃包的 `LiquidGlassActionBar`：最后一个动作是靠右的实心主按钮，其余动作合并为靠左的一个玻璃胶囊，同一行放不下时靠右上下堆叠，确认动作不可用时主按钮不再画实心主色。此前的包内 sheet 只有半屏与全屏两档，短表单会留下大片空白，按钮行也是同权重的一个胶囊 |
| 控件 | `SegmentedButton`、范围芯片改为 `LiquidGlassSegmentedControl`；`SwitchListTile` 改为 `LiquidGlassSwitch`；下拉框改为 `AppPickerField`（玻璃菜单）；搜索改为 `LiquidGlassSearchField`；历史搜索的「包含归档」改为玻璃切换按钮 |
| 审批页 | `approvalSummary` 把命令、工具输入或文件路径提到最前，完整请求仍然可见；取消在左、本次允许为实心主按钮，更宽范围的授权单独一行，仍先确认再发送 |
| 对话页 | 上下文用量不可用时不再显示；审批与待核对入口改为整行 `AppBanner`；模型入口并入输入区操作行；「回到最新」改为玻璃按钮；Markdown 抽成 `appMarkdownStyle`，聊天与文件预览共用；头部从固定 72 高的栏改为正文里随内容增高的 `_ConversationHeader`，标题最多两行，大字号与窄屏不再溢出 |
| 细节 | `displayTime` 改为「今天 16:00」「昨天 08:30」「10月13日」；电脑页不再重复列出已连接的电脑；`ErrorNotice` 改为中性底，只有图标带错误色；硬编码的圆角、颜色与图标尺寸换成令牌 |

## 刻意保留

- 历史搜索的筛选继续是玻璃菜单按钮：它们的无障碍标签和连续点按行为有专门测试。
- 菜单行需要副标题、分组线、末尾数值或不可用原因时用 `showPopoverMenu`（玻璃浮层，`lib/ui/popover_menu.dart`），其余菜单用 `LiquidGlassMenuButton`。这些能力进入玻璃包后改用包的菜单。
- 智能体图标按 `assets/agents/README.md` 与 AgentKib Web 保持一致，不在 App 内统一底板。
- 「会话控制」与审批页仍用卡片分区；这两页是并列的独立决定，不是列表。
- 单选提问仍用复选框列表（保留可清空、可改为自定义回答的行为）。
- 会话头部的功能入口数量不变；标题最多两行，智能体、电脑与模型信息仍只有一行，窄屏上会被截断。

## 防回退

`test/ui_consistency_test.dart` 扫描 `lib/`：出现 Material 对话框、`AppBar`、`SegmentedButton`、`Switch`、下拉框、`SearchBar`、悬浮按钮、`fontFamily: 'monospace'`、直接写的圆角数字、`Color(0x…)` 或 Material 色板（`Colors.red`、`Colors.green` 等）时失败。组件与令牌的约定见 `docs/UI_DIRECTION.md` 的「组件约定」。

## 验证

- `flutter analyze`：无问题。
- `flutter test`：323 项通过。整改前基线为 299 项；新增 24 项，覆盖时间格式（四种语言）、审批摘要与决定排序、扩大授权仍先确认、`AppPickerField`、以及上面的防回退规则。受影响的旧测试按新组件更新：返回键、对话框确认键、分段范围、搜索提交方式。
- fallback 流程：`integration_test/glass_app_flow_test.dart` 在 iOS 18.6 专用模拟器通过。
- 原生 XCUITest（iOS 26.5 专用模拟器，`GlassAcceptance` 方案，Debug-dev）：`GlassInteractionUITests` 6/6、`RemotePageUITests` 1/1、`RemoteEmptyTabUITests` 1/1，全部通过。其中 `testActualAppConfirmationInputAndActionSheet` 走的正是改用 `AppSheetPage` 的输入弹层，`input-cancel`、`input-confirm` 标识保持不变。
- 模拟器逐页对照：整改前后各在 iOS 18.6（fallback）与 iOS 27.0（原生）上走查电脑、会话、对话、审批、工具详情、文件、预览、历史搜索、会话控制、登录、「我的」及其二级页，深色与浅色。截图只留在本机被 Git 忽略的 `build/style-audit/`（整改前）与 `build/style-after/`（整改后）。
- 走查用的临时脚本已删除，没有留在仓库里。

未覆盖：真机、扫码页（模拟器没有摄像头）、系统大字号下的新布局、中文输入法候选条、登录失败等错误态、「会话控制」与会话设置的真实数据态（合成数据缺少对应接口，只看到错误态）。

## 会话头部

会话页头部原先是固定 72 高的栏，标题只有一行，在 320pt 宽、1.8 倍字号下溢出 19px。现在是正文里的 `_ConversationHeader`：玻璃返回键、最多两行的标题、一行智能体与电脑信息、玻璃操作胶囊，高度随文字增长。功能入口与 `conversation-history`、`conversation-files`、`conversation-controls` 标识不变。

验证（玻璃包是托管的 0.3.0，没有本地覆盖）：

- `flutter analyze`：无问题。`flutter test`：326 项通过，基线 323 项。新增 3 项在 `test/conversation_screen_test.dart`：较长标题折成两行、超长标题到两行为止、320×568 且 1.8 倍字号下头部不溢出且操作可点。把这 3 项放到旧头部上，折行与溢出两项按预期失败（溢出 19 像素），「到两行为止」一项在旧头部上本来就成立。
- 原生 XCUITest（iOS 26.5 专用模拟器，`GlassAcceptance` 方案，Debug-dev）：`RemotePageUITests` 1/1（进入真实会话页）、`RemoteEmptyTabUITests` 1/1 通过。`GlassInteractionUITests` 不进入会话页，这次没有重跑。
- fallback 流程：`integration_test/glass_app_flow_test.dart` 在 iOS 18.6 专用模拟器通过。
- 模拟器：用 `flutter drive` 开预览入口，看了 iOS 26.5（浅色长标题）、iOS 27.0（深色短标题）、iOS 18.6（系统「辅助功能大号字」下的浅色长标题）的截图：长标题折成两行并以省略号收尾，智能体行一行，返回键与操作胶囊没有被挤出。

未覆盖：真机；大字号只在 iOS 18.6 上看过；窄屏上智能体、电脑与模型信息仍会被截断，这是刻意保留的。

## 弹层按内容定高

弹层原先走玻璃包的半屏、全屏两档 sheet（`initialDetent: large`），短表单大片留白，按钮行又是同权重的一个胶囊。现在改用玻璃包的 `showLiquidGlassSheet(fitContent: true)` 与 `LiquidGlassActionBar`：`lib/ui/sheets.dart` 只剩参数与布局，没有 App 自绘的玻璃，也没有自建的弹层路由。原生玻璃面板在弹层滑入时偏矮或缺失的症状（`docs/GLASS_3A5779D_TRIAL.md` 里记过）改由玻璃包处理：包改用自有的 UIKit 面板后，iOS 26.5 模拟器上的测量不再出现。按包的验证记录，成因是原生容器经 SwiftUI 宿主绘制、保留了首次布局时的安全区 inset，依据是观察与两个让症状消失的补丁，没有向上游维护者确认；测量方法与结果见包的 `doc/native-surface-validation.md`。

验证（玻璃包是 pub.dev 托管的 `0.4.0`，没有本地覆盖，见 [组件接入记录](GLASS_0_4_0_ADOPTION.md)）：

- `flutter analyze`：无问题。
- `flutter test`：331 项通过，基线 323 项，其中 3 项属于会话头部。新增 `test/app_sheet_test.dart` 5 项：短表单与内容等高并贴着底部边距、确认动作是靠右的主按钮而其余动作在一个胶囊里、长表单封顶后滚动而按钮行仍可点、不可关闭的弹层没有手柄且忽略遮罩、手柄与遮罩能关闭普通弹层。旧测试没有改，只有 `test/support/sheet_actions.dart` 改为从 `LiquidGlassActionBar` 取动作。
- 原生 XCUITest（iOS 26.5 专用模拟器，`GlassAcceptance` 方案，Debug-dev）：`GlassInteractionUITests` 6/6、`RemotePageUITests` 1/1、`RemoteEmptyTabUITests` 1/1 通过，Swift 测试没有改动：确认键仍按 `input-confirm` 找到，因为玻璃包把动作 id 作为原生按钮的无障碍标识。
- fallback 流程：`integration_test/glass_app_flow_test.dart` 在 iOS 18.6 专用模拟器通过。
- 模拟器：用 `flutter drive` 开真实 App 的预览入口，看了 iOS 26.5（浅色输入弹层、浅色地址错误态带键盘、深色地址带键盘）、iOS 18.6（浅色地址带键盘、深色输入弹层）、iOS 27.0（深色地址）的截图，取自指向组件发布前 `9935ca7` 快照的临时构建，它与发布的 `0.4.0` 只差版本号与文档：面板与内容等高、贴着底部安全区，键盘出现时在键盘之上，按钮都在面板内；不可用的「继续」是普通胶囊，文字可读。

未覆盖：真机；其余弹层（新建会话、会话设置、目标、提问、审批）只由 Widget 测试与验收宿主覆盖，没有在原生模式下逐个看过；大字号下的新布局没有在 App 里看过（玻璃包的测试覆盖了动作条的堆叠）。没有构建或安装新的 iPhone 包。

## 改版阶段 1：令牌与基础组件

新版界面的颜色令牌落在 `lib/ui/app_theme.dart` 的 `AppColors`：浅色页面改为分组灰底、卡片白色，深色不变；六组状态色（等待你、运行中、已完成、失败与高风险、待核对、空闲与离线）各有主色、浅底、文字色。标签页大标题改为 34 / 700。新增组件见 `docs/UI_DIRECTION.md` 的「组件约定」，本阶段只有审批页接入 `ApprovalCard`。

为让旧页面在浅色灰底上保持原样，Material 的容器色同步调整：直接放在页面上的输入框、选择框、提示条、代码块从「比白底略深」改为白色，与卡片同层；分隔线、进度条轨道、选中芯片和提示条底色改用新的中性灰；错误色改用红色组主色。玻璃包读取的 `colorScheme.surface` 仍是白与黑，玻璃材质不随页面底色变化。文件差异的增删行原来直接用 Material 色板，改为状态色组的文字色；一致性测试新增一条规则，禁止在 `lib/` 里使用 Material 色板。

验证（玻璃包是 pub.dev 托管的 `0.4.0`，没有本地覆盖）：

- `flutter analyze`：无问题。`flutter test`：380 项通过，其中新增 48 项：`large_title_test`（三个标签页的标题在四种语言、浅色与深色下同为 34 / 700 且位置一致）、`status_tag_test`（每种状态在浅色与深色下都有文字、对应色组和语义标签，四种语言都已翻译，运行中的圆环在减少动效时静止）、`approval_card_test`（决定的分类与排序、更多选项、无法渲染的请求、完整请求、预留的说明与风险、令牌、320 宽 1.8 倍字号）、`ui_components_test`（全部新组件在四种语言、浅色与深色、320 宽 1.8 倍字号下不溢出，以及会话行两行标题与语义、提问卡单选多选与重置、待核对卡、状态条命中区、电脑切换胶囊、设置行）。审批页原有的排序与扩大授权确认测试只补了导入，断言未改；`navigation_style_test` 改为对照新令牌，框架色允许不超过 6/255 的冷灰偏差。
- 原生 XCUITest（iOS 26.5 专用模拟器，`GlassAcceptance` 方案，Debug-dev）：`GlassInteractionUITests` 6/6、`RemotePageUITests` 1/1、`RemoteEmptyTabUITests` 1/1 通过。
- fallback 流程：`integration_test/glass_app_flow_test.dart` 在 iOS 18.6 专用模拟器通过。
- 模拟器截图：iOS 26.5 上对照 `main` 与本分支的三个标签页和审批页（浅色、深色）。三个标签页在浅色下只有页面底色、大标题，以及直接放在页面上的语言选择框和电脑芯片（改为白色）变化，位置一致；深色只有大标题变化；审批页换成新的审批卡。新组件总览在 iOS 26.5 原生玻璃与 iOS 18.6 fallback 下各拍浅色、深色。截图在本机被 Git 忽略的 `build/redesign/phase-0-1/`。

未覆盖：真机；除审批页外的新组件还没有接入页面，只在组件总览和 Widget 测试里检查；系统大字号只由 Widget 测试覆盖。
