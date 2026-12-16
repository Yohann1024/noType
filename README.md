<p align="center"><img src="Resources/logo.png" width="112" alt="noType"></p>

<h1 align="center">noType</h1>

<p align="center">按住说，松开就是字。<br>自己用的开源 AI 语音输入法，支持 macOS 和 iOS。</p>

macOS 版默认在本机运行 Cohere Transcribe 2 Nano（MLX）转写，录音不离开电脑；再用你自己的 DeepSeek API key 把口语整理成能直接发出去的文字。没有账号，没有订阅，没有中间服务器。

## 功能

- **听写**：去口头语、处理中途改口（「去北京，不对，去郑州」只留「去郑州」）、补标点、多个要点自动分点
- **随便问**：选中文字后说怎么改，直接替换；没选中时可以提问、代写或搜索
- **翻译**：说中文，直接输出目标语言
- **边说边出字**：可选，停顿一下就上屏一句（macOS 需使用本地引擎）
- **自动学习**：你改过的错字自动进词典，常用的标点和语气变成个人文风
- **快捷短语**：说「我的邮箱」，直接展开成完整内容
- **上下文感知**：参考窗口标题和光标前后的文字，修正专有名词，按应用调整语气
- **日程与提醒**：口述行程时自动写入、修改或取消系统日历和提醒事项，在「记忆」页可以撤销
- **声纹过滤**（macOS，可选）：只留你自己的声音，滤掉旁人说话
- **历史**：保留录音，可以复制、重试、纠正

## 快捷键（macOS）

| 按键 | 功能 |
|---|---|
| 按住 `Fn` | 说话，松开结束 |
| 轻点 `Fn` | 进入免提，再点一下结束 |
| `Fn` + `Space` | 随便问，说完按 `Fn` 结束 |
| `Fn` + `Shift` | 翻译，说完按 `Fn` 结束 |
| `⌃` + `⌘` + `V` | 粘贴上一条 |
| `Esc` | 取消 |

都可以在设置里改。如果 `Fn` 会弹出表情面板或切换输入法，到「系统设置 → 键盘」把「按下 🌐 键时」改成「不执行任何操作」。

## 安装 macOS 版

需要 Apple 芯片的 Mac、macOS 14 或更高版本、Xcode，以及 [uv](https://docs.astral.sh/uv/)（用来装本地转写环境）。

```bash
brew install uv
git clone https://github.com/Yohann1024/noType.git
cd noType
./build.sh --install
```

注意：`--install` 会替换 `/Applications` 里已有的 `noType.app`。

第一次打开后：

1. 允许**麦克风**和**辅助功能**权限。辅助功能用来监听快捷键、把文字输入到其他应用。
2. 在「设置 → AI 引擎」填 [DeepSeek API key](https://platform.deepseek.com/)。不填也能听写，但输出的是没整理过的原文，翻译、随便问和日程用不了。
3. 初始化本地转写环境。首次会下载约 565 MB 的模型；下载慢可以在设置里填 Hugging Face 镜像地址。

不想在本地跑，可以把转写引擎切到 Cohere 云端，填 Cohere API key。

没有 Apple 开发证书时，脚本会用临时签名。能正常用，但每次重新编译后可能要重新授权。

### 可选：启用声纹过滤

声纹过滤的依赖和模型不会自动安装。本地转写环境初始化完成后运行：

```bash
DATA="$HOME/Library/Application Support/ShuoXie"
uv pip install --python "$DATA/local-asr-venv/bin/python" sherpa-onnx
mkdir -p "$DATA/models"
curl -L -o "$DATA/models/campplus_sv_zh_en.onnx" https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
curl -L -o "$DATA/models/silero_vad.onnx" https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx
```

重启 noType，再到「设置 → 音频」录入声纹。这两个模型也会让超过 33 秒的长录音在停顿处切分。

## 安装 iOS 版

iOS 版包含主应用和键盘扩展，需要 iOS 17 或更高版本。默认用 Apple 的语音识别，也可以切到 Cohere 云端。

```bash
brew install xcodegen
cd iOS
DEVELOPMENT_TEAM=你的团队ID xcodegen generate
./install_to_iphone.sh
```

签名前，先把 `iOS/project.yml` 和 `iOS/Shared/SharedBridge.swift` 里的 `com.clay.notype` 全部换成你自己的标识（包括 App Group `group.com.clay.notype`），再生成工程。

装好后到「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」添加 noType，并打开「允许完全访问」。

## 隐私：什么会离开你的设备

| 内容 | 去向 |
|---|---|
| 录音 | macOS 本地引擎：不上传。Cohere 云端：上传到 Cohere。iOS 默认引擎：由 Apple 语音识别处理，设备支持时只在本机识别，否则可能发给 Apple |
| 转写文字，以及你对结果的手动修改 | DeepSeek，用于整理、翻译、问答和自动学习 |
| 窗口标题、光标前后的文字 | DeepSeek，可在设置里关闭上下文感知 |
| 词典、快捷短语、文风样本、个人记忆 | DeepSeek，随整理请求一起发送 |
| 选中的文字、剪贴板文字 | DeepSeek，仅在使用「随便问」时 |
| 近期日历日程、未完成提醒 | DeepSeek，仅在开启日程功能、已授权，且说的话像是在安排事情时 |

不要把密码之类的内容存成快捷短语。把 DeepSeek 地址换成其他兼容 OpenAI 格式的接口，上面的内容就会发到那里。

macOS 版的数据都在 `~/Library/Application Support/ShuoXie`，包括录音、历史和 API key。key 以明文保存在 `config.json`，文件权限为仅本人可读。

## 项目结构

```
Sources/ShuoXie/         macOS 应用（Swift / SwiftUI）
Resources/local_asr.py   本地转写与声纹过滤进程（MLX）
iOS/App                  iOS 主应用
iOS/Keyboard             iOS 键盘扩展
iOS/Shared               主应用与键盘共享的代码
build.sh                 编译、签名、安装 macOS 版
```

代码里的 `ShuoXie`（说写）是项目最初的名字。

## 致谢

[Cohere Transcribe 2](https://docs.cohere.com/docs/transcribe)、[mlx-audio](https://github.com/Blaizzy/mlx-audio)、[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)、[3D-Speaker](https://github.com/modelscope/3D-Speaker)、[Silero VAD](https://github.com/snakers4/silero-vad)、[DeepSeek](https://www.deepseek.com/)

交互方式参考了 Typeless 和 Wispr Flow。本项目是独立实现，与它们没有关联，也没有使用它们的代码或素材。

## 许可证

[MIT](LICENSE)。模型和第三方依赖遵循各自的许可证。
