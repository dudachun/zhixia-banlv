# MiniMax 接入

开源版默认不调用 MiniMax。生产接入时，不要把 MiniMax Key 写入 iOS 客户端，应通过自己的服务端代理调用。

## 服务端环境变量

参考根目录 `.env.example`：

```env
MINIMAX_API_KEY=replace-with-your-minimax-key
MINIMAX_GROUP_ID=replace-with-your-minimax-group-id
MINIMAX_TTS_ENDPOINT=https://api.minimax.chat/v1/t2a_v2
MINIMAX_CHAT_ENDPOINT=https://api.minimax.chat/v1/text/chatcompletion_v2
```

## 推荐数据流

```text
iOS App -> your server proxy -> MiniMax API
```

iOS 端只知道你的后端地址。服务端负责鉴权、限流、日志脱敏、错误处理和接口适配。

## TTS

项目的 TTS 调用入口在 `VoicePlaybackService.synthesizeSpeech(...)`。开源版 `AppRuntimeMode.mock` 会返回本地静音 WAV；切到 production 后，应让 iOS 调你的后端 `/tts/` 代理。

