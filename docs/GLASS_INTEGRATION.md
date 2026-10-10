# Liquid Glass 组件接入验收

日期：2026-10-10。本文记录独立组件新版接入，不替换既有内测产物的构建身份或验收结果。

## 版本与范围

- 旧固定提交：`d5acda752f4ce291a8353e8a901c8e586004d035`。
- 目标提交：`0dbd9cc99b86a8abdbb963700d8c335ae53f34df`。
- 当前状态：组件 [CI 38035711296](https://github.com/starroyhq/flutter-adaptive-liquid-glass/actions/runs/38035711296) 成功；App 的 Git ref 与锁文件已更新，实际依赖缓存确认使用目标提交。
- 使用已推送的 Git 提交，不使用 sibling path 或本地 dependency override 代替交付验证。
- App 保持默认中性色和现有深浅主题设置，本轮不新增颜色选择或主题设置页。
- 自定义颜色由组件公共 `LiquidGlassColors` 接口提供；测试单独向真实聊天页面注入蓝、绿配色，不表示 App 已有用户可选自定义颜色功能。

## App 针对性测试

新增 `test/glass_integration_test.dart`，全部使用既有内存凭据与合成主机数据，不访问真实账号或会话。

| 场景 | 验证内容 | 状态 |
| --- | --- | --- |
| 电脑、会话、我的 | 实际 `AgentKibApp` 导航、共享胶囊、主题与分段选中状态同步 | Widget 测试通过 |
| 新建会话弹层 | 代理选择 sheet 使用根 Navigator，覆盖 tab 所属根路由；取消后恢复，不选择代理或派发任务 | Widget 测试通过 |
| 聊天输入 | 动态深浅切换后保持控制器、中文/emoji 草稿与文本选择；不自动发送 | Widget 测试通过 |
| 工具详情 | 详情往返和详情页切主题后保留原草稿，仍可单次发送 | Widget 测试通过 |
| 颜色注入 | 真实聊天页面中切换蓝/绿、深/浅，发送按钮材质使用注入 accent，草稿不重建 | Widget 测试通过 |
| 退出页面 | 挂载树释放后取消合成流订阅 | Widget 测试通过 |

实际执行命令：

```sh
flutter test test/glass_integration_test.dart --reporter expanded
flutter analyze
flutter test --reporter expanded
```

结果：定向测试 **2 项通过**；静态分析 **No issues found**；App 根目录全量单元/Widget 测试 **215 项通过**。未为通过测试修改业务逻辑或降低断言；本结果不包含设备集成测试。

## 构建与平台验收

| 检查 | 状态 |
| --- | --- |
| 新 ref 与 resolved-ref 一致，实际 package cache 为目标提交 | 已确认，缓存 Git HEAD 也是 `0dbd9cc99b86a8abdbb963700d8c335ae53f34df` |
| 无本地依赖覆盖的 App 静态分析和全量测试 | 通过，无 `pubspec_overrides.yaml` 或 `dependency_overrides` |
| Android App 构建 | 待本轮记录 |
| iOS App 构建 | 待本轮记录 |
| iOS 26+ 原生弹层、嵌套弹层及 tab 恢复 | 待主验证记录 |
| 旧版 iOS / Android fallback 深浅色、键盘、切页和列表 | 待本轮记录 |

Widget 测试只验证 Flutter 页面结构、业务状态与 fallback 的颜色传播，不能证明 UIKit 合成、原生点击或玻璃效果正确。系统中文输入法候选词、实体设备性能、VoiceOver/TalkBack 等项目只有实际执行后才更新验收状态。

## 交付记录

最终 App 提交与构建/设备结果待补充。上述测试运行于已更新依赖的 App 工作区。既有 `build/delivery-beta/` 产物仍以其原始构建清单为准，不因本轮依赖更新自动成为新版组件产物。
