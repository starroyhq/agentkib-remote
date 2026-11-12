# Agent 来源图标

与 AgentKib Web 的 `packages/agent-identity/src/assets` 保持一致。

- 来源仓库：`starroyhq/agentkib`
- 来源提交：`cf9a58672485088cee90548ebdf81df48bfb6fdd`
- `source/` 中的 10 个 SVG 为原样复制；来源及 MIT 许可见 [NOTICE.txt](NOTICE.txt)
- PNG 为透明背景，保留源颜色；主题反相、透明度、Cursor 的底色和内边距由 App Widget 处理
- 32 px 基础资源与 `2.0x` / `3.0x` 中的 64 / 96 px 资源由 Flutter 按像素密度选择

| Agent ID / 文件名 | 显示名称 | Web 主题处理 |
| --- | --- | --- |
| `codex` | Codex | 原色 |
| `claude-code` | Claude Code | 原色 |
| `antigravity` | Antigravity | 原色 |
| `cursor` | Cursor | 深色圆角底色及内边距 |
| `opencode` | OpenCode | 深色主题反相 |
| `open-claw` | OpenClaw | 原色 |
| `hermes` | Hermes | 深色主题反相，透明度 0.92 |
| `grok-build` | Grok Build | 深色主题反相，透明度 0.92 |
| `deepseek-harness` | DeepSeek Harness | 原色 |
| `devin` | Devin | 原色 |

在安装 Xcode 的 macOS 上，从 App 仓库根目录运行，不需要第三方依赖：

```sh
swift tool/generate_agent_icons.swift
```

脚本只读取本仓库已复制的 SVG，不访问网络或相邻仓库。使用系统 WebKit 在临时、无持久化的页面内将 SVG data URL 绘制到透明 Canvas，再写入上述 30 个 PNG；不使用会错误解析部分上游紧凑 arc 语法的 CoreSVG。渲染时仅按 `viewBox` 比例设置内存 SVG 根元素的目标像素宽高，避免 `1em` 的隐含 16 px 视口让滤镜和遮罩先低分辨率栅格化；路径、颜色、滤镜及源文件保持原样。AppKit 重新解码检查尺寸、可见内容和透明背景；任一资源失败均返回非零状态。用于人工检查的浅深背景联系表输出到被 Git 忽略的 `build/agent-icons-contact-sheet.png`。联系表读取实际 PNG，只展示源颜色，不应用 Widget 的主题处理。
