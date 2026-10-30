// 目录可见性规则由协议包 @agentkib/session-catalog 提供：仅显式的内部来源
// （auxiliary / execution）被隐藏，未知来源与普通分叉仍可被发现。这里直接
// re-export 包里的同一个 isSessionVisible，作为应用内的规范入口，并避免本文件
// 与包 barrel 被同时 import 时出现歧义导入。
export 'package:agentkib_client/agentkib_client.dart' show isSessionVisible;
