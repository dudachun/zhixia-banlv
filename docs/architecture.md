# 架构说明

## 模块

```text
NativeIOS/ZhiXiaCompanion
  SwiftUI iOS App
  onboarding / login / persona / album / chat / call / membership

DevTools/AiProxy
  AI 代理示例代码

DevTools/ExpressiveTts
  TTS 代理和测试脚本示例
```

## 默认 mock 数据流

```text
iOS App
  -> Mock SMS: code 123456
  -> Mock AI: local template reply
  -> Mock TTS: silent WAV
```

## 生产建议数据流

```text
iOS App
  -> Your server proxy
    -> DeepSeek or MiniMax chat API
    -> MiniMax TTS API
    -> Aliyun SMS API
    -> Apple receipt validation / App Store Server API
```

## 安全边界

- iOS 客户端不保存第三方云服务密钥。
- 后端代理负责密钥、限流、鉴权、日志脱敏和供应商错误归一化。
- 聊天内容属于敏感用户数据，生产环境应在隐私政策和 App 内授权页说明会发送给哪些第三方 AI 服务。

## App Store 说明

二次开发者需要自行配置：

- Bundle ID 和 Apple Team
- App Icon 和启动图
- IAP 商品和订阅组
- 隐私政策 URL 和服务条款 URL
- App Privacy 信息
- AI 数据共享授权弹窗

