# 界面基准

以用户在本次对话提供的 iOS ChatGPT 截图为布局与交互参考。保留 AgentKib 的品牌、电脑身份、能力限制与“电脑 / 会话 / 我的”三页签，不引入参考产品独有的功能或品牌素材。

- 底色：深色纯黑、浅色白色；文字、分隔与内容表面使用中性灰，颜色只表达状态和明确操作。
- 会话列表：工作区标题与简洁文本行，减少重复卡片、外框和分隔装饰；当前电脑始终可辨认。
- 对话：用户消息为右侧圆角气泡；助手回复直接排版；工具活动以紧凑图标与摘要进入详情。
- 输入：悬浮圆角容器，文字编辑归 Flutter 管理；附件/资源与发送/停止具有独立操作入口。没有语音服务时不放置语音按钮。
- 玻璃：集中用于导航、圆形按钮、操作胶囊、分段控件和浮动输入区；长正文、代码、列表不逐行加模糊。
- 相邻操作共享一个连续的玻璃胶囊，内部按钮保留各自命中区与语义标签，不再各套圆形玻璃。独立的返回、发送和停止操作可用圆形按钮；分隔在布局两端的操作无需强行合并。
- 旧iOS与Android的fallback参考 `yuandian/apps/mobile/lib/ui/components/` 中的导航操作组和浮动胶囊：采用单色半透明表面、细描边和轻阴影，去掉斜向高光、亮白边与装饰渐变。顶部按钮使用较轻材质，底栏与输入区使用较实的浮层；分段控件使用实色轨道和选中滑块。
- iOS 26+ 标签栏必须保留真正 UIKit `UITabBarController`。主题、减少动效、大字号和不透明偏好不将其切换为 Flutter 底栏。系统负责原生形状、选中态和玻璃材质；旧 iOS 与 Android 使用包内 fallback。
- 界面文案：标题、按钮、状态、短提示及权限说明末尾不加中文或英文句号，四语言保持一致；多句说明中间的断句、问号和省略号保留。只调整 App 自有文案，不处理用户或 Agent 正文、代码、URL、文件内容与协议数据。
- 无障碍：最小触摸目标 48dp；图标操作有四语言语义标签；布局允许大字号与窄屏，减少动效与透明度偏好可用。

原生控件的组成、命中、弹窗与路由切换须通过模拟器实际交互检查；Widget 测试不替代原生合成验收。示例与合成数据不包含用户截图里的真实聊天内容。

## 组件约定

页面不直接使用 Material 的对话框、`AppBar`、分段按钮、开关、下拉框、搜索栏和悬浮按钮；`test/ui_consistency_test.dart` 在发现时失败。圆角、颜色和等宽字体同样只能来自下表的令牌与组件。

| 场景 | 使用 | 位置 |
| --- | --- | --- |
| 标签页标题 | `AppLargeTitle`：28pt 内联大标题，可带玻璃操作胶囊；三个标签页共用，切换时位置不跳动 | `lib/ui/chrome.dart` |
| 推入页顶栏 | `appNavigationBar`：玻璃返回键、标题与玻璃操作。推入页压在根导航器上，覆盖标签栏 | `lib/ui/chrome.dart` |
| 对话页头部 | `_ConversationHeader`：玻璃返回键、最多两行标题、一行智能体与电脑信息、玻璃操作胶囊。放在页面正文里，高度随文字增长，大字号与窄屏不溢出 | `lib/conversations/conversation_screen.dart` |
| 确认、提示 | `confirmAction`、`showLiquidGlassAlert` | `lib/ui/common.dart` |
| 表单、详情弹层 | `showAppSheet` + `AppSheetPage`：按内容定高的底部玻璃面板（玻璃包的 `fitContent` sheet），最高占可用空间的 92%，超出后内容滚动、按钮行固定并随键盘上移；确认动作放最后，它是靠右的实心主按钮，其余动作合并为靠左的一个玻璃胶囊（玻璃包的 `LiquidGlassActionBar`）；拖动手柄或点遮罩关闭，`dismissible: false` 用于必须读完的内容 | `lib/ui/sheets.dart` |
| 从几项里选一项 | `AppPickerField`：与填充输入框同形，玻璃菜单弹出 | `lib/ui/pickers.dart` |
| 互斥范围 | `LiquidGlassSegmentedControl` | 玻璃包 |
| 开关 | `LiquidGlassSwitch` | 玻璃包 |
| 搜索 | `LiquidGlassSearchField` | 玻璃包 |
| 页内通知 | `AppBanner`；错误用 `ErrorNotice`，中性底，只有图标带错误色 | `lib/ui/common.dart` |
| 等宽文字 | `appMono`：iOS 没有 `monospace` 字体族，直接写会静默退回比例字体 | `lib/ui/tokens.dart` |
| Markdown | `appMarkdownStyle`：聊天与文件预览共用，代码文字与代码块同一底色，避免逐行色条 | `lib/ui/markdown.dart` |
| 间距、圆角、图标 | `AppSpace`（页面边距 20）、`AppRadius`（8 / 16 / 24 / 28）、`AppIconSize`（16 / 20 / 24） | `lib/ui/tokens.dart` |
| 按钮、芯片、输入框、提示条 | 由 `lib/ui/app_theme.dart` 统一：胶囊按钮 48 高，填充输入框带内置标签，提示条浮动且为中性底 | `lib/ui/app_theme.dart` |

约定中的取舍：

- 页内主按钮可用 `LiquidGlassButton(prominent: true)`，也可用主题化的 `FilledButton`；两者同为 48 高的反色胶囊，不再各自设定尺寸和字重。
- 历史搜索的筛选继续使用玻璃菜单按钮，它们的无障碍标签与连续点按行为有专门测试；目录页的范围用分段控件，智能体筛选用芯片，因为需要显示智能体图标。
- 智能体图标按 `assets/agents/README.md` 与 AgentKib Web 保持一致，不在 App 内统一底板。
- 审批页必须完整展示请求内容。`approvalSummary` 只把命令或文件路径提到最前，不会隐藏其余字段。
