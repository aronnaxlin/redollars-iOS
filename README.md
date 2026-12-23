# Re:Dollars iOS

Re:Dollars iOS 是针对 Bangumi（[bgm.tv](https://bgm.tv)）实时聊天室 Bangumi Dollars 开发的原生客户端，可在 iPhone 与 iPad 上运行。项目基于 Swift 6、SwiftUI 与 UIKit 高性能消息引擎开发。iPad 在常规宽度下使用侧栏，把 Dollars 房间以及通知、搜索、图片墙、一起听和设置放在聊天旁边。

聊天读取与实时状态推送通过 [re-dollars-backend](https://github.com/maho0x/re-dollars-backend) 服务完成；发送消息则使用已登录的会话直接发往 Bangumi。支持基于 WebSocket 的实时消息流与历史记录漫游，并提供引用回复、表情回应（Reaction）、消息编辑/撤回、以及图片/视频上传与 BBCode 富媒体渲染（包括社区表情与 BMO 动态贴纸）等功能。

Native client for [Bangumi Dollars](https://bgm.tv/dollars), the realtime chat room on [Bangumi](https://bgm.tv), running on iPhone and iPad. Swift 6 + SwiftUI + UIKit. On iPad regular width, a sidebar sits beside the chat for the Dollars room, notifications, search, gallery, listen-together, and settings.

Reading and realtime updates go through the [re-dollars-backend](https://github.com/maho0x/re-dollars-backend) service; posting goes directly to Bangumi using your logged-in session. It supports WebSocket live messaging with history scrollback, replies, reactions, message edit/delete, media uploads, and BBCode rendering including smilies and BMO emoji.

## 致谢 / Acknowledgements

本项目的开发参考了以下优秀项目，在此表示感谢：

- [Re:Dollars Android](https://github.com/seriaTvT/re-dollars-Android) - Re:Dollars Android 客户端参考实现
- [Re:Dollars Backend](https://github.com/maho0x/re-dollars-backend) - Re:Dollars 后端 API & WebSocket 服务
- [Re:Dollars Preact](https://github.com/maho0x/re-dollars-preact) - Re:Dollars Web 端 / 油猴脚本参考实现
- [Bangumi iOS](https://github.com/bangumi/Bangumi-iOS) - Bangumi 官方 iOS 客户端
- [Exyte Chat](https://github.com/exyte/Chat) - SwiftUI 聊天 UI 框架参考
- [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS) - Telegram iOS 客户端高性能消息渲染参考

## 许可证 / License

[MIT License](LICENSE)
