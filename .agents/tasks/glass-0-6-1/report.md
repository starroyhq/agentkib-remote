# flutter_adaptive_liquid_glass 0.5.2 → 0.6.1 升级验证报告

分支：`glass-0-6-1`（基于 `feat/redesign-p8`）
工作区：`/Users/kouzen/Documents/data/agentkib-flutter/.worktrees/glass-0-6-1`
应用：`agentkib_remote`（Flutter）

> 说明：任务书把现约束写作 `^0.5.0`，仓库实际为 `^0.5.2`（`pubspec.lock` 锁定 0.5.2）。本次按实际从 `^0.5.2` 升到 `^0.6.1`。

---

## 1. 结论速览

- **API 兼容：无破坏。** 公共 API 未变，应用零代码改动即可通过 `flutter analyze` 与 `flutter test`。在「本地 sibling（path override）」与「pub.dev hosted」两种解析方式下均验证通过。
- **交付方式：已提升约束。** `0.6.1` 已发布在 pub.dev（latest，发布于 2026-10-28）。据此按交付要求把约束提升为 `^0.6.1` 并重锁 `pubspec.lock` 为 pub.dev hosted 0.6.1；临时 `path` override 仅用于验证，已移除。
- **Flutter 版本满足要求。** 本机 Flutter 3.41.9 ≥ 0.6.1 要求的 `>=3.41.2`。
- **行为/视觉有变化，需真机回归。** `analyze`/`test` 只能证明编译与 API 兼容；分段控件宽度、图标按钮渲染、原生 slider 跟手、竖向标签栏回退、导航栏禁用态、RTL 等变化属 iOS 真机运行时表现，需按第 5 节清单在真机核验。

---

## 2. 环境与版本

`flutter --version` 输出：

```
Flutter 3.41.9 • channel stable • https://github.com/flutter/flutter.git
Framework • revision 00b0c91f06 (6 months ago) • 2026-04-29 10:03:19 -0700
Engine • hash 9161402dc0e134b3fb5adee5046b6e84b1a5e1c1 (revision 42d3d75a56) • 2026-04-28
Tools • Dart 3.11.5 • DevTools 2.54.2
```

0.6.1 的 `environment` 要求：`flutter: '>=3.41.2'`、`sdk: ^3.11.0`。

| 要求 | 本机 | 判定 |
| --- | --- | --- |
| flutter >= 3.41.2 | 3.41.9（stable） | ✅ 满足 |
| sdk ^3.11.0（Dart） | Dart 3.11.5 | ✅ 满足 |

---

## 3. API 兼容性结果（analyze / test 精确结果）

### 3.1 验证方式 A：临时 `path` override → 本地 sibling 0.6.1

- `flutter pub get`：**成功**。解析为 `flutter_adaptive_liquid_glass 0.6.1 from path /Users/kouzen/Documents/data/flutter-adaptive-liquid-glass (overridden)`。同时移除了以下传递依赖（0.6.0 起不再依赖 `native_liquid_glass` 及其 SVG 栈）：
  - `native_liquid_glass 0.3.1`
  - `flutter_svg 2.3.0`
  - `path_parsing 1.1.0`
  - `vector_graphics 1.2.3`
  - `vector_graphics_codec 1.1.13`
  - `vector_graphics_compiler 1.3.0`
- `flutter analyze`：**`No issues found!`（干净）**。
  - 附注：首次 analyze 报 970 条错误，**全部**位于 `packages/agentkib_client/` 的 `test/` 与 `integration/`，内容均为 `Target of URI doesn't exist: 'package:test/test.dart'`（连带 `test`/`expect` 等未定义）。根因是全新 worktree 下该子包从未执行过 `pub get`（无 `.dart_tool/`），`package:test` 无法解析。**与 glass 升级完全无关**，`lib/`、应用自身 `test/` 以及任何 `LiquidGlass*` 处 0 报错。在子包执行 `dart pub get` 后重跑 analyze 即为 0 问题。
- `flutter test`：**`All tests passed!`** — **630 通过、1 跳过、0 失败**（`test/` 目录，63 个测试文件）。

### 3.2 验证方式 B：交付态 → pub.dev hosted 0.6.1（无 override）

- `flutter pub get`：**成功重锁**。`pubspec.lock` 中 glass 条目：`source: hosted`、`url: https://pub.dev`、`version: "0.6.1"`、`sha256: 832fdc0cfc24cf28118cb12a32e83ae3793293c2c5393eba832c007a6e07f4d2`（与 pub.dev 的 `archive_sha256` 完全一致）。上述 6 个传递依赖在交付 lock 中同样确认移除。
- `flutter analyze`：**`No issues found!`（干净）**。
- `flutter test`：**`All tests passed!`** — **630 通过、1 跳过、0 失败**。

### 3.3 结论

0.6.0/0.6.1 **公共 API 未变**，应用无需任何代码改动即可编译、静态分析与单测全绿，与 CHANGELOG「public API unchanged」一致。附带收益：iOS 侧不再引入 `native_liquid_glass` 及其 pods（SVGKit、CocoaLumberjack、`flutter_svg`、`path_parsing` 等），生产依赖仅剩 Flutter SDK。

---

## 4. `LiquidGlass*` 组件清单（grep `lib`）

应用共使用 **27** 个 `LiquidGlass*` 公共类型/入口（`showLiquidGlass*` 为对应的呈现入口）：

| 类型 | 使用位置（`lib/` 下） |
| --- | --- |
| LiquidGlassAppearance | main.dart |
| LiquidGlassTheme | main.dart, ui/status_tag.dart |
| LiquidGlassThemeData | main.dart |
| LiquidGlassNavigatorObserver | main.dart |
| LiquidGlassTabBar | main.dart（底部标签栏） |
| LiquidGlassTabItem | main.dart |
| LiquidGlassNavigationBar | ui/chrome.dart（推入页导航栏 `appNavigationBar`） |
| LiquidGlassButton | account_screen, auth_screen, recovery_codes_sheet, advanced_screen, catalog_screen, chat_composer, conversation_screen, queue_sheet, diagnostics_screen, artifact_preview_screen, files_screen, history_record_screen, computers_screen, connection_flow, pairing_sheet, inbox_screen, search_screen, ui/chrome, ui/common, ui/file_rows, ui/preview_parts, ui/quick_reply（22 文件，含 `.icon` 图标按钮） |
| LiquidGlassButtonGroup | chat_composer, diff_view, history_record_screen, computers_screen, search_screen, ui/chrome |
| LiquidGlassAction | 25 文件（按钮组/工具栏/动作栏/导航栏/标签栏的动作模型，分布于 account、conversations、files、history、hosts、inbox、search、ui 等） |
| LiquidGlassSegmentedControl | account_screen, factor_fields, advanced_screen, catalog_screen, files_screen, approval_sheet, search_screen |
| LiquidGlassSegment | 同上 7 文件 |
| LiquidGlassMenuButton | catalog_screen, ui/pickers, ui/popover_menu |
| LiquidGlassMenuItem | catalog_screen, ui/pickers |
| showLiquidGlassPopover | ui/popover_menu |
| LiquidGlassSlider | ui/preview_parts（媒体进度条/拖拽定位） |
| LiquidGlassSwitch | ui/settings_row |
| LiquidGlassSurface | chat_composer, ui/common, ui/computer_switcher, ui/file_rows, ui/preview_parts, ui/toast |
| LiquidGlassSurfaceStyle | ui/computer_switcher |
| showLiquidGlassSheet | ui/sheets |
| LiquidGlassActionBar | ui/sheets |
| LiquidGlassToolbar | ui/preview_parts |
| showLiquidGlassAlert | ui/common, conversations/conversation_status |
| LiquidGlassAlertAction | ui/common, conversations/conversation_status |
| LiquidGlassSearchField | search/search_screen |
| LiquidGlassActivityIndicator | hosts/pairing_sheet |
| LiquidGlassProgressView | conversations/advanced_screen |

---

## 5. 真机（iOS）视觉回归清单

> 以下为 0.6.0/0.6.1 CHANGELOG 中「外观/行为变化」在本应用对应界面的核验项。`flutter test` 走 Flutter 回退渲染，**不覆盖**这些原生表现，必须在真机核验。建议至少覆盖 **iOS 26** 真机；竖向标签栏项需 **iOS 27.1 / iPhone Duo** 场景。浅/深色、动态字号（大字号）各过一遍。

### A. 分段控件 `LiquidGlassSegmentedControl` / `LiquidGlassSegment`
- 变化：不再额外 **+32pt 加宽**；父级不采纳选择时下一帧**回弹到已选段**，禁用态仍上报选择。
- 界面：账户页、双因子（factor_fields）、高级设置、目录页（3 处）、文件列表、审批弹层（approval_sheet）、搜索页。
- 核验：控件宽度与给定空间一致、不再比容器更宽、不与相邻元素重叠或被裁切；选中切换即时；父级拒绝选择时正确回弹。

### B. 按钮/图标按钮 `LiquidGlassButton`
- 变化：**图标按钮（无长按）**现应用 `iconColor`/`iconSize`/`menuIndicator`；**带长按的图标按钮**外观与无长按统一（半粗 SF Symbol，按下/禁用颜色不变）；启用/禁用**就地**更新原生视图。
- 界面：媒体控件（preview_parts 播放/静音）、聊天输入条、各页头与工具栏图标按钮。
- 核验：图标尺寸/颜色符合预期、与同屏 Material 图标视觉等大；长按菜单型图标按钮按下/禁用时颜色不跳变；启用↔禁用切换不闪烁、不丢失按压。

### C. 按钮组/工具栏/动作栏 `LiquidGlassButtonGroup` / `LiquidGlassToolbar` / `LiquidGlassActionBar`
- 变化：组内单个动作启用/禁用**就地**更新共享胶囊；仅新增/删除/重排或改标签/图标/`showLabel` 才重建视图；禁用瞬间 UIKit 早先上报的按压被拒绝。
- 界面：页头动作组（chrome `AppPageHeader`/`appNavigationBar`）、差异视图、历史记录、计算机列表、搜索、聊天输入条。
- 核验：切换某动作可用性时胶囊就地刷新、其余动作不重绘；禁用后不误触发。

### D. 菜单按钮/弹出层 `LiquidGlassMenuButton` / `LiquidGlassMenuItem` / `showLiquidGlassPopover`
- 变化：图标型菜单按钮默认**长按**触发，其外观与普通图标按钮统一；`showLiquidGlassPopover` 可传 `barrierColor`，默认遮罩仍为 8% 黑。
- 界面：目录筛选、选择器（pickers）、弹出菜单（popover_menu）。
- 核验：点击/长按正常打开；菜单项命中且可滚动；遮罩透明度正常。

### E. 标签栏 `LiquidGlassTabBar` / `LiquidGlassTabItem`（main.dart 底部栏）
- 变化：当系统把标签栏放到屏幕**边缘竖条**（iOS 27.1 及以后，如 iPhone Duo）时，旧版系统竖条只显示选中项、其余 tab 点不到；0.6.1 检测到后**隐藏系统竖条并回退 Flutter 标签栏**，根 VC 返回 `.disabled` 的 app 则保留系统竖条。另：RTL 下首 tab 在右、`trailingAction` 在左；无 `sfSymbol` 的 tab 图标按屏幕像素比与栏内符号同尺寸绘制。
- 核验：
  - **iOS 26 iPhone**：底部三标签（收件箱/会话/账户）+ 右侧搜索 `trailingAction` + 收件箱角标正常；点击切换路由正确。
  - **iOS 27.1 / iPhone Duo（竖边条场景）**：确认不再出现「只剩选中项、其余 tab 不可达」，而是回退 Flutter 标签栏且三项均可点。

### F. 导航栏 `LiquidGlassNavigationBar`（chrome `appNavigationBar`）
- 变化：某个动作被**禁用**时保留系统 `UINavigationBar` 并就地更新该动作（旧版会整条切到 Flutter 标题布局）。
- 核验：任意推入页（返回 chevron + trailing 动作），当某 trailing 动作禁用时，导航栏仍是系统玻璃样式、标题与布局不跳变。注意：debug 下若单侧 leading/trailing 动作多于一个，会 `debugPrint` 一次回退原因。

### G. 滑块 `LiquidGlassSlider`（preview_parts 媒体进度条）
- 变化：从拇指上开始的拖动现在**保持手指按下点、拇指跟手**（旧版在越过约 18pt 触摸阈值前的位移丢失，拇指滞后约这么多）；在轨道空白处按下仍按 UIKit 行为；可滚动区域内的竖向拖动仍滚动列表。
- 核验：工件/会话媒体预览的进度条——按住拇指水平拖动确认无 ~18pt 滞后、跟手；点轨道空白跳转正常；在可滚动容器内竖向拖动仍能滚动而非误触滑块。

### H. RTL（从右到左）
- 现状：应用仅内置 `en` / `zh-Hans` / `zh-Hant` / `ja`（**均为 LTR**）；`lib/ui/chrome.dart` 有一处 `Directionality.rtl` 判断。
- 变化：原生按钮/按钮组/工具栏/动作栏/导航栏胶囊/分段控件/标签栏现跟随 **Flutter `Directionality`**（而非设备语言）；RTL 下图标在标题右侧、组内首动作在右、语义 SF Symbol（如 `chevron.backward`）取 RTL 形态。
- 核验：因不发行 RTL 语言，终端用户风险低；建议在**强制 `Directionality.rtl`**（或 RTL 系统语言）下抽查：返回 chevron 与分段控件顺序是否符合预期、既有 LTR 布局无回归。

### I. 其他需关注项
- **Home indicator**：移除 `native_liquid_glass` 后，iOS home indicator 回到系统默认，**可能在以前被隐藏处重新出现**；本包不再控制它。若需自动隐藏，可按 CHANGELOG 用 `SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: [SystemUiOverlay.top])` 处理。
- **`LiquidGlassSurface` 被覆盖**：当其路由被上层覆盖（如 alert 下的 sheet），保持不透明 Flutter 材质（0.5.2 起行为，一并复核）。
- **Debug 回退打印**：debug 构建中原生控件走 Flutter 回退时会 `debugPrint` 一次原因（loading 按钮、大字号下的按钮/按钮组/分段控件、单侧多于一个动作的导航栏、长按、无 `sfSymbol` 或大字号的图标等）；release 不打印。属调试信息，非视觉回归，但可用于定位为何某控件走了回退。
- **弃用项**：`LiquidGlassThemeData.resolve` 的 `disableAnimations` 参数被弃用（本就无实际效果）。本项目在 `main.dart` 使用 `reduceMotion`/`reduceTransparency`，**未使用**该参数，无需改动。

---

## 6. 交付声明（约束是否提升）

**已提升交付约束（0.6.1 可从 pub.dev 解析）。**

- `0.6.1` 已发布在 pub.dev：latest 版本，发布时间 `2026-10-28T11:03:26Z`，`archive_sha256 = 832fdc0cfc24cf28118cb12a32e83ae3793293c2c5393eba832c007a6e07f4d2`。
- 据此按交付要求：
  - `pubspec.yaml`：`flutter_adaptive_liquid_glass` 约束由 `^0.5.2` → **`^0.6.1`**。
  - `flutter pub get` 重锁：`pubspec.lock` 将 glass 固定为 **pub.dev hosted 0.6.1**，`sha256` 与 pub.dev 完全一致；并移除 `native_liquid_glass` 等 6 个传递依赖。
- **临时 `path` override**（指向本地 sibling，仅用于本次验证）**已移除**。交付依赖为 pub.dev 发布版，符合 `AGENTS.md`：glass 使用 pub.dev 发布包、由 `pubspec.lock` 固定版本与 archive SHA-256；本地 override 不作为交付验证依据。
- 未执行 push / merge / PR，留待编排方处理。

---

## 7. 本次运行记录（用于复核）

| 步骤 | 命令 | 结果 |
| --- | --- | --- |
| 验证(override) 解析 | `flutter pub get`（path override → 本地 0.6.1） | 成功；移除 native_liquid_glass/flutter_svg/path_parsing/vector_graphics(×3) |
| 子包解析（修复 analyze 环境） | `dart pub get`（`packages/agentkib_client`） | 成功（生成 `.dart_tool`，解析 `package:test`） |
| 验证(override) 静态分析 | `flutter analyze` | `No issues found!` |
| 验证(override) 单测 | `flutter test` | `All tests passed!`（630 通过 / 1 跳过 / 0 失败） |
| 交付 约束提升+重锁 | 改 `^0.6.1`、删 override、`flutter pub get` | 重锁为 hosted 0.6.1（sha256 832fdc0c…f4d2），无 override 残留 |
| 交付态 静态分析 | `flutter analyze` | `No issues found!` |
| 交付态 单测 | `flutter test` | `All tests passed!`（630 通过 / 1 跳过 / 0 失败） |
