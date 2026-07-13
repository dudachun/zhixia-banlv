# 知夏伴侣开源版

`zhixia-banlv` 是一个原生 SwiftUI iOS AI 陪伴 App 示例项目，包含新用户开场、手机号登录、角色选择、相册、聊天、语音/视频通话入口、关系等级、会员墙和本地记录页等核心结构。

这是开源学习和二次开发版本，不包含生产密钥、生产服务器权限、App Store 上传材料、证书、构建产物或真实后台密码。代码和随仓库提供的示例资源按 MIT License 发布，允许商用。

## 默认运行方式

开源版默认是 `AppRuntimeMode.mock`：

- 手机号登录不会发送真实短信，验证码固定为 `123456`。
- AI 回复使用本地 `MockAIProvider` 行为，不需要 DeepSeek 或 MiniMax Key。
- TTS 使用本地静音 WAV mock，不调用真实 MiniMax 语音接口。
- iOS 客户端不会包含任何云服务密钥。

真实生产模式需要你自己搭建后端代理，并把 DeepSeek、MiniMax、阿里云短信、Apple IAP 等配置放在服务端环境变量里。

## 快速开始

1. 打开工程：

```bash
open NativeIOS/ZhiXiaCompanion/ZhiXiaCompanion.xcodeproj
```

2. 在 Xcode 中修改：

- Bundle Identifier
- Signing Team
- App Icon
- 会员商品 ID
- 隐私政策和服务条款 URL

3. 运行 App。

4. 在登录页输入任意 11 位中国大陆手机号格式，例如 `13800138000`，验证码输入 `123456`。

## Whisper 语音识别模型

仓库保留了 `whisper.xcframework` 和相关桥接代码，但没有提交 Whisper 模型文件，因为 `ggml-small.bin` 约 465MB，不适合放进普通 GitHub 仓库。

如果你要启用本地语音识别，需要自己下载 whisper.cpp 兼容模型，并放到：

```text
NativeIOS/ZhiXiaCompanion/ZhiXiaCompanion/Resources/Whisper/ggml-small.bin
```

然后在 Xcode 中把该文件加入 `ZhiXiaCompanion` target 的 Copy Bundle Resources。没有这个模型时，文字聊天和基础 mock 流程仍然可以运行，但语音识别相关功能不能正常工作。

## 生产接入

生产模式建议流程：

1. 自行部署服务端代理。
2. 在服务端配置 `.env`，参考 `.env.example`。
3. iOS 端只配置后端代理地址，不写任何第三方 API Key。
4. 后端代理负责调用 DeepSeek、MiniMax、阿里云短信和 Apple 收据校验。

更多说明：

- [MiniMax 接入](docs/minimax-setup.md)
- [阿里云短信接入](docs/sms-setup.md)
- [Whisper 模型安装](docs/whisper-setup.md)
- [系统架构](docs/architecture.md)

## 不包含的内容

- 真实 API Key、AccessKey、Token、后台密码
- 生产服务器 IP、SSH 权限或部署私有信息
- App Store Connect 上传包、审核截图、证书、provisioning profile
- `*.ipa`、`*.xcarchive`、`*.dSYM`、DerivedData、日志、pid 文件
- 大型 Whisper 模型文件

## 许可证

MIT License。详见 [LICENSE](LICENSE)。

