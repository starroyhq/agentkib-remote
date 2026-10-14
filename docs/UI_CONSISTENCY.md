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
| 弹层 | 新增 `lib/ui/sheets.dart`（`showAppSheet`、`AppSheetPage`），约十处 Material 对话框迁到玻璃 Alert 或玻璃 Sheet，保持原有校验、身份失效替换内容、必须读完才能关闭等行为 |
| 控件 | `SegmentedButton`、范围芯片改为 `LiquidGlassSegmentedControl`；`SwitchListTile` 改为 `LiquidGlassSwitch`；下拉框改为 `AppPickerField`（玻璃菜单）；搜索改为 `LiquidGlassSearchField`；历史搜索的「包含归档」改为玻璃切换按钮 |
| 审批页 | `approvalSummary` 把命令、工具输入或文件路径提到最前，完整请求仍然可见；取消在左、本次允许为实心主按钮，更宽范围的授权单独一行，仍先确认再发送 |
| 对话页 | 上下文用量不可用时不再显示；审批与待核对入口改为整行 `AppBanner`；模型入口并入输入区操作行；「回到最新」改为玻璃按钮；Markdown 抽成 `appMarkdownStyle`，聊天与文件预览共用；头部从固定 72 高的栏改为正文里随内容增高的 `_ConversationHeader`，标题最多两行，大字号与窄屏不再溢出 |
| 细节 | `displayTime` 改为「今天 16:00」「昨天 08:30」「10月13日」；电脑页不再重复列出已连接的电脑；`ErrorNotice` 改为中性底，只有图标带错误色；硬编码的圆角、颜色与图标尺寸换成令牌 |

## 刻意保留

- 历史搜索的筛选继续是玻璃菜单按钮：它们的无障碍标签和连续点按行为有专门测试。
- 智能体图标按 `assets/agents/README.md` 与 AgentKib Web 保持一致，不在 App 内统一底板。
- 「会话控制」与审批页仍用卡片分区；这两页是并列的独立决定，不是列表。
- 单选提问仍用复选框列表（保留可清空、可改为自定义回答的行为）。
- 会话头部的功能入口数量不变；标题最多两行，智能体、电脑与模型信息仍只有一行，窄屏上会被截断。

## 防回退

`test/ui_consistency_test.dart` 扫描 `lib/`：出现 Material 对话框、`AppBar`、`SegmentedButton`、`Switch`、下拉框、`SearchBar`、悬浮按钮、`fontFamily: 'monospace'`、直接写的圆角数字或 `Color(0x…)` 时失败。组件与令牌的约定见 `docs/UI_DIRECTION.md` 的「组件约定」。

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
