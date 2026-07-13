# Whisper 模型安装

开源仓库没有包含 `ggml-small.bin`。原因是该模型约 465MB，超过普通 GitHub 仓库的合理体积，也不适合随示例代码直接分发。

## 需要你自己准备

1. 下载 whisper.cpp 兼容的 `ggml-small.bin` 或你希望使用的其他模型。
2. 创建目录：

```bash
mkdir -p NativeIOS/ZhiXiaCompanion/ZhiXiaCompanion/Resources/Whisper
```

3. 放置模型：

```text
NativeIOS/ZhiXiaCompanion/ZhiXiaCompanion/Resources/Whisper/ggml-small.bin
```

4. 打开 Xcode，把 `ggml-small.bin` 加入 `ZhiXiaCompanion` target 的 `Copy Bundle Resources`。

## 没有模型时会怎样

文字聊天、登录、相册、记录页、我的页和 mock AI 回复可以运行。依赖本地语音识别的语音通话、视频通话语音输入会提示找不到模型或无法识别。

