# 子代理只读浏览

主对话输入区上方的单个胶囊展示已确认活跃的子代理数量。点击后向上展开紧凑列表，再点击条目进入只读对话 Sheet。Sheet 内可切回列表，不创建可写子会话，不改变主会话的草稿、附件或 SSE 所有权。

界面沿用现有玻璃组件和四种语言。子代理身份色点与运行状态分开；Codex／Claude Code 来源继续可见。完成项保留安静的历史入口，未知和待同步状态不计入活跃数量。

## 协议与恢复

客户端通过已授权的父会话请求 `subagents` 和 `subagent/events`。接口版本独立为 1，缺失时安静隐藏入口；不会解封普通会话列表中的辅助记录，也不会向这些接口发出控制操作。

列表接受父会话 `live.subagents` 投影，并以静默读取兜底。只读详情只更新当前可见项；后台、失效和离页时停止计时器，隔离迟到响应。读取失败保留上次成功内容并标记待同步，不显示全页刷新状态。

`partial:true` 表示 worker 的局部观察，缺少某一子项不代表删除。Remote 保留历史项和已打开的正文，完整目录才执行移除清理。完整 HTTP 请求期间收到局部更新时，将新状态叠加到返回的完整目录，既补齐历史，也不覆盖较新的完成状态；明确失去读取能力仍立即清除对应正文。

子历史支持分页、流式临时项替换以及源 `epoch` 变化。内存窗口切到原生记录时重新建立正文、分页和阅读位置，不混用旧 cursor。移除子代理或失去读取能力会清理其旧正文。达到阅读窗口上限后保留用户正在阅读的旧页，回到最新时重新读取最新分页基线。

## 验证与交付边界

- `packages/agentkib_client/test/subagents_test.dart`：只读请求、父子身份、协议版本、未知状态、异常渲染字段
- `test/subagents_test.dart`：胶囊／列表／Sheet、四语言深浅主题与大字号、分页换源、迟到响应、授权失效和主草稿隔离

桌面运行时接线与隔离 HTTP／CLI 联调已完成，但自动测试不代表真实 Agent 或 iPhone 端到端验收已完成。本次提交未安装到用户设备；Release 构建身份仍应在干净提交中重新生成，不能沿用旧构建 SHA 宣称交付。

## 2026-11-02 本地验证记录

| 检查 | 结果 |
| --- | --- |
| `flutter analyze --no-pub lib packages test integration_test tool` | 无问题 |
| `flutter test --no-pub --reporter expanded` | 815 通过，1 条条件跳过 |
| 协议包 `dart test --reporter expanded` | 238 通过，包含 6 项子代理协议回归 |
| `test/subagents_test.dart` | 31 项通过，包含局部更新竞态及 4 语言 × 深浅主题 × 2 倍字号 |
| 主题规则 | 全量测试已包含并通过 |
| 桌面相关 8 个 Vitest 文件 | 310 项通过，包含真实 WebRead、Owner 和既有跟随／流合并回归 |
| Backend TypeScript 检查 | 通过 |

Android 使用 `flutter build apk --debug --no-pub --flavor dev --dart-define-from-file=tool/beta/compile-only-defines.json` 编译通过。iOS 先用相同定义执行 `flutter build ios --simulator --debug --config-only --no-pub --flavor dev`，再用 `xcodebuild` 的 `dev` / `Debug-dev`、`iphonesimulator`、`ARCHS=arm64`、`CODE_SIGNING_ALLOWED=NO` 编译通过。

两者仅为提交前代码的开发编译验证，使用显式回环测试地址，没有生成正式发布身份或安装到设备。全仓库不带路径的分析另有 `build/glass-0.5.2/adoption-files/pubspec.yaml` 两条已有产物路径警告；上述源码范围分析不含旧构建产物。

独立审查对当前 App 和桌面接线未再发现明确 P1/P2。真实连接身份、worker 内存 epoch、快照顺序及局部目录合并均已接入并覆盖回归，细节见桌面仓库 `docs/READ_ONLY_SUBAGENTS.md`。后续真机仍需核对原生玻璃、键盘、手势，以及真实 Codex／Claude Code 子代理的完整读取链路。
