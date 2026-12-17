<p align="center"><img src="Resources/logo.png" width="112" alt="noType"></p>

<h1 align="center">noType</h1>

<p align="center">按住说，松开就是字。<br>自己用的开源 AI 语音输入法，支持 macOS、Windows 和 iOS。</p>

macOS 和 Windows 版默认在本机运行 Cohere Transcribe 2 Nano 转写，录音不离开电脑；再用你自己的 DeepSeek API key 把口语整理成能直接发出去的文字。没有账号，没有订阅，没有中间服务器。

## 功能

- **听写**：去口头语、处理中途改口（「去北京，不对，去郑州」只留「去郑州」）、补标点、多个要点自动分点
- **随便问**：选中文字后说怎么改，直接替换；没选中时可以提问、代写或搜索
- **刘海岛**（macOS）：随便问时，屏幕顶上的刘海会长大，听你说、想、回答，说完缩回去。没有刘海的屏幕从顶边长出来，也可以在设置里关掉
- **动动嘴操作电脑**（macOS）：「来点音乐」「放周杰伦的晴天」「声音小点」「下一首」「打开计算器」「切成深色模式」
- **翻译**：说中文，直接输出目标语言
- **边说边出字**：可选，停顿一下就上屏一句（Mac 版需使用本机的 Cohere 引擎）
- **越用越懂你**：出字后直接改掉错字，它会弹出「学会了」并记进词典；常用的标点和语气会变成个人文风
- **懂你的行业**：可以填职业（不填也行），自动准备这一行的专业词，听得更准、写得更对
- **首次引导**：一步步带你开权限、填 key，最后当场试说一句
- **快捷短语**：说「我的邮箱」，直接展开成完整内容
- **上下文感知**：参考窗口标题和光标前后的文字，修正专有名词，按应用调整语气
- **对着录音核对**（macOS、Windows，本机模型）：读音像你的常用词、词典或屏幕上文字的地方，让识别模型回到录音里比一比，再决定用哪个词
- **重复的话只留一遍**：换着说法讲了两三次的同一件事会合成一句，数字、人、条件和理由都留着
- **不编假话**（macOS、Windows）：AI 整理时如果硬换成读音不搭的词，或把整句话删掉，会自动退回你的原话
- **日程与提醒**：口述行程时自动写入、修改或取消，日历和提醒事项同步，在「记忆」页可以撤销
- **声纹过滤**（macOS，可选）：只留你自己的声音，滤掉旁人说话
- **语音回车**（macOS）：说完停一下，再说「按回车」，打完字就替你按
- **一键开说**（iOS）：在快捷指令里把「开始说话」绑到操作按钮或轻点背面
- **历史**：记录都留着，可以复制、纠正；macOS 版还保留录音，可以重试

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

## 安装和更新

安装和更新是同一条命令，在「终端」里运行：

```bash
curl -fsSL https://raw.githubusercontent.com/Yohann1024/noType/main/install.sh | bash
```

它会下载（或更新）源码、在你的电脑上编译，然后装到「应用程序」并打开。设置、词典和历史不受影响。

需要 Apple 芯片的 Mac、macOS 14 或更高版本、苹果命令行工具（没有会提示安装，不需要完整的 Xcode），以及 [Homebrew](https://brew.sh/)（用来自动安装 [uv](https://docs.astral.sh/uv/)，已经有 uv 就不需要）。

源码放在 `~/.notype-src`。想自己管理源码，就 `git clone` 之后在目录里运行 `./install.sh`。

第一次打开后：

1. 允许**麦克风**和**辅助功能**权限。辅助功能用来监听快捷键、把文字输入到其他应用。
2. 在「设置 → AI 引擎」填 [DeepSeek API key](https://platform.deepseek.com/)。不填也能听写，但输出的是没整理过的原文，翻译、随便问和日程用不了。
3. 按住 `Fn` 说第一句话。noType 会自动安装 Python 环境和 mlx-audio，并下载约 565 MB 的转写模型，等它完成就会出字，以后不用再装。需要能访问 GitHub 和 Hugging Face；模型下载慢可以在设置里填镜像地址。

不想在本地跑，可以把转写引擎切到 Cohere 云端，填 Cohere API key。

没有 Apple 开发证书时，脚本会用临时签名。能正常用，但每次更新后可能要重新打开麦克风和辅助功能权限。

### 可选：启用声纹过滤

到「设置 → 音频」录 5 秒声音就行。第一次录入时会自动安装 sherpa-onnx，并从 GitHub 下载两个模型（共约 29 MB）。装好后，超过 33 秒的长录音也会在停顿处切分。

## 安装 Windows 版

到 [Releases](https://github.com/Yohann1024/noType/releases) 下载 `noType-Setup-*.exe`，双击安装，不需要管理员权限。更新也是装新的安装包，设置和历史会保留。支持 64 位 Windows 10（1809 以上）和 Windows 11。

安装包没有代码签名，Windows 可能提示「已保护你的电脑」，点「更多信息 → 仍要运行」。第一次打开会下载约 515 MB 的识别模型。

| 按键 | 功能 |
|---|---|
| 按住右 `Alt` | 说话，松开结束；轻点一下进入免提，再点一下结束 |
| 右 `Alt` + `空格` | 随便问 |
| 右 `Alt` + 右 `Shift` | 翻译 |
| `Ctrl` + `Alt` + `V` | 重贴上一条 |
| `Esc` | 取消 |

说话键可以在设置里换成右 Ctrl、F8 或 F9。

Windows 版目前没有：边说边出字、自动写日历和提醒、声纹过滤、自动总结个人文风（可以手动写一条文风要求）。以管理员身份运行的程序里打不进字，这是 Windows 的限制。

数据在 `%APPDATA%\noType`，识别模型在 `%LOCALAPPDATA%\noType`。API key 用 Windows 账户加密保存。

自己编译：装好 .NET 10 SDK 后运行 `dotnet publish windows/NoType/NoType.csproj -c Release`，在 Mac 上也能编译。

## 安装 iOS 版

iOS 版包含主应用和键盘扩展，需要完整的 Xcode 和 iOS 17 或更高版本。默认用 Apple 的语音识别，也可以切到 Cohere 云端。在键盘上点一下麦克风说话，按住再滑到语言上松手就是翻译，左下角的按钮用来代写或修改选中的文字。

```bash
brew install xcodegen
cd iOS
DEVELOPMENT_TEAM=你的团队ID xcodegen generate
./install_to_iphone.sh
```

以后更新，连上手机，在源码目录里运行：

```bash
./install.sh --ios
```

签名前，先把 `iOS/project.yml` 和 `iOS/Shared/SharedBridge.swift` 里的 `com.clay.notype` 全部换成你自己的标识（包括 App Group `group.com.clay.notype`），再生成工程。

装好后到「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」添加 noType，并打开「允许完全访问」。

### 在手机上怎么用

1. 在任意输入框按住 🌐，切到 noType。
2. 点一下麦克风，说完再点一下，文字就会打进去。
3. 如果 noType 在后台休眠了，第一次点会跳到 noType 并开始录音。点左上角返回，接着说就行；之后一段时间不用再跳。

## 隐私：什么会离开你的设备

| 内容 | 去向 |
|---|---|
| 录音 | Mac 版默认在本机运行开源的 Cohere Transcribe 2 Nano，不上传。切到 Cohere 云端时上传到 Cohere。iOS 版默认用 Apple 语音识别，设备支持时只在本机识别，否则可能发给 Apple |
| 转写文字，以及你对结果的手动修改 | DeepSeek，用于整理、翻译、问答和自动学习 |
| 窗口标题、光标前后的文字 | DeepSeek，可在设置里关闭上下文感知 |
| 词典里和这句话读音相近的词、快捷短语、文风样本、个人记忆、职业和行业词 | DeepSeek，随整理请求一起发送 |
| 常用词里的英文词，和听起来分不清的几个候选词 | DeepSeek，随整理请求一起发送 |
| 当前窗口里的整页文字 | 不发送，只在本机内存里挑词；挑中的候选词会发给 DeepSeek |
| 选中的文字、剪贴板文字 | DeepSeek，仅在使用「随便问」时 |
| 近期日历日程、未完成提醒 | DeepSeek，仅在开启日程功能、已授权，且说的话像是在安排事情时 |

自动学习会在出字后的几分钟内读取那个输入框，看你有没有改刚打出的字；只有改过时，才把那一段发给 DeepSeek。可以在设置里关掉。

电脑操作只能从固定清单里选（音乐、音量、打开应用、深色模式、锁屏），AI 不能执行清单以外的命令。点歌时，歌名会输入到你电脑上的 Spotify 里搜索。

不要把密码之类的内容存成快捷短语。把 DeepSeek 地址换成其他兼容 OpenAI 格式的接口，上面的内容就会发到那里。

macOS 版的数据都在 `~/Library/Application Support/ShuoXie`，包括录音、历史和 API key。key 以明文保存在 `config.json`，文件权限为仅本人可读。

## 项目结构

```
Sources/ShuoXie/         macOS 应用（Swift / SwiftUI）
Resources/local_asr.py   本地转写与声纹过滤进程（MLX）
windows/NoType           Windows 应用（C# / WPF，识别用 ONNX Runtime）
iOS/App                  iOS 主应用
iOS/Keyboard             iOS 键盘扩展
iOS/Shared               主应用与键盘共享的代码
build.sh                 编译、签名、安装 macOS 版
```

代码里的 `ShuoXie`（说写）是项目最初的名字。

## 致谢

[Cohere Transcribe 2](https://docs.cohere.com/docs/transcribe)、[mlx-audio](https://github.com/Blaizzy/mlx-audio)、[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)（Windows 版用它导出的模型）、[ONNX Runtime](https://onnxruntime.ai/)、[3D-Speaker](https://github.com/modelscope/3D-Speaker)、[Silero VAD](https://github.com/snakers4/silero-vad)、[DeepSeek](https://www.deepseek.com/)

交互方式参考了 Typeless 和 Wispr Flow。本项目是独立实现，与它们没有关联，也没有使用它们的代码或素材。

## 许可证

[MIT](LICENSE)。模型和第三方依赖遵循各自的许可证。
