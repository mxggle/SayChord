<p align="center">
  <img src="Resources/icon/Dock.png" width="128" height="128" alt="SayChord">
</p>

<h1 align="center">SayChord</h1>

<p align="center">在 Mac 上按一下快捷键，说完，文字就出现在光标所在的位置。</p>

<p align="center">
  <a href="https://github.com/mxggle/SayChord/releases/latest"><strong>下载 Mac 版</strong></a> ·
  <a href="#第一次使用">第一次使用</a> ·
  <a href="#数据和隐私">数据和隐私</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

SayChord 是一款常驻菜单栏的 macOS 语音输入工具。你可以在本机用 Qwen3-ASR 听写，也可以接入自己的云端模型。无需注册 SayChord 账号。

<p align="center">
  <img src="docs/overlay-recording.png" width="480" alt="在备忘录中使用商务日语 Action 的录音浮窗">
</p>

## 第一次使用

1. 在配备 Apple 芯片、运行 macOS 15 或更高版本的 Mac 上，下载 [最新版本](https://github.com/mxggle/SayChord/releases/latest) 的 `SayChord-*.zip`。解压后把 SayChord 拖入「应用程序」。
2. 打开应用，允许使用麦克风和辅助功能。麦克风用于录音，辅助功能用于全局快捷键和写入文字。
3. 在「设置 → 模型」里下载 Qwen3-ASR，或添加语音服务并选择模型。macOS 26 及以上还可选择 Apple 语音。
4. 将光标放在输入框里，轻按右侧 ⌥ 开始，再按一次结束。也可以按住说话、松开结束。按 Esc 取消。

发行包使用本地签名，未经 Apple 公证。macOS 可能会阻止首次打开。请先确认下载来源和发布页列出的 SHA-256，再决定是否在「系统设置 → 隐私与安全性」中允许打开。

## 日常使用

| 想做的事 | 操作 |
| --- | --- |
| 改写、翻译选中的文字 | 选中文字，按 Control + Shift + 空格打开 Actions 面板。先配置文字模型。 |
| 提高人名、术语和中英混合输入的准确度 | 在「词典」批量添加词条，或在「模型」开启开发词包。词包随模型切换，不额外发起请求。 |
| 修正常见错词 | 在「历史」里点「纠正」，预览后保存固定替换。也可以在「词典」开启自动纠错学习。 |
| 整理口头表达 | 在 Actions 中选择「轻度整理 · 中日英」。听写后自动整理默认关闭，开启后会多一次文字模型调用。 |
| 查看使用情况 | 在「概览」查看录音次数、总时长和每日明细。重新识别同一条录音不会重复计数。 |

<details>
<summary>查看 Actions 面板示例</summary>

<p align="center">
  <img src="docs/palette.png" width="520" alt="从选中文字打开 Actions 面板，选择整理、翻译或改写">
</p>

</details>

**自动纠错学习**默认关闭。开启后，SayChord 会在写入后的短时间内通过辅助功能核对刚写入的内容。在三次独立听写中将同一个词改成相同的写法后，它会记住这条替换。学习记录可单独删除，手动规则优先。

### 录音时暂停媒体

在「设置 → 通用 → 录音」里打开「录音时暂停媒体」。默认关闭。麦克风启动成功后，SayChord 会在后台向 macOS 当前播放器发送暂停指令。结束或取消录音后，只有确认原播放器仍暂停在同一内容时，才会自动继续。纯文字 Actions、重新识别和麦克风启动失败都不会触发暂停。

- 音乐、Spotify、QuickTime Player 和 VLC 可能需要你允许 macOS 的「自动化」权限，才能核对曲目和播放进度。
- 浏览器使用已有的「辅助功能」权限核对当前窗口的媒体页面及播放按钮，支持尝试识别 YouTube、哔哩哔哩和 Vimeo。其他标签页、隐藏的播放控件或部分网站可能无法核对。
- 无法核对时，媒体可能只暂停，需要手动恢复。播放器不支持系统媒体控制时，可能无法暂停。此功能通过 macOS 的非公开 MediaRemote 接口发送指令，兼容性可能随系统更新而变化。
- 曲目标识、媒体页面地址、标题和播放状态只在本机内存中临时用于核对，不写入历史记录，也不发给识别或 AI 服务。

## 数据和隐私

- **本机识别**使用 Qwen3-ASR 或 Apple 语音。下载模型需要联网。若开启云端整理，即使用本机识别，整理时也会将文本发送给所选服务。
- **云端识别**会将录音和适用的词典提示发送给你配置的服务。云端 Actions 会发送待处理的文字和相应提示。服务密钥保存在 macOS 钥匙串。
- **本地数据**包括设置、历史、纠错规则和保留的录音。为兼容旧版，数据目录沿用 `~/Library/Application Support/TypeWhisperLite/`。删除历史不会清除独立的录音统计或纠错规则。
- **应用更新**每天向 GitHub 检查一次公开版本，也可以手动检查。无需 GitHub 访问令牌。点击更新后，应用会核对下载摘要、应用标识、签名和版本号。自行构建或使用不同签名的版本需要手动更新。

## 多台 Mac 的录音统计

**iCloud 云盘同步默认关闭。** 在使用同一 Apple 账户的每台 Mac 上开启 iCloud 云盘，安装支持同步的版本，然后打开「设置 › 概览 › iCloud 云盘同步」。首次开启会同步已有统计。新录音保存在本机，听写结束后再在后台同步。打开概览会刷新数据，也可以点开关旁的刷新按钮。上传和下载进度由 iCloud 云盘决定，离线时仍可继续录音。

每个本机数据库在「iCloud 云盘 › SayChord › RecordingStats」里有一个独立的 JSON 文件，只包含格式版本、随机来源标识、日期、每日录音次数和总秒数。请勿共享此目录。录音、正文、词典、纠错记录和密钥不会写入这个文件。统计按录音所在电脑的本地日期归类。同一个来源每天取最高累计值，不同来源相加。请在每台 Mac 上使用各自的数据库，不要将同一份数据库复制到多台 Mac 并同时录音。

关闭后恢复仅显示本机统计，不会删除云端文件。再次开启会补上关闭期间的本机记录。切换 Apple 账户后需要重新开启。

## 从源码构建

需要 Apple 芯片、Xcode 和 Swift 6.2 或以上版本。首次构建会下载 Swift Package Manager 依赖。

```bash
git clone https://github.com/mxggle/SayChord.git
cd SayChord
swift test --build-system native
scripts/build-app.sh
open dist/SayChord.app
```

默认使用临时签名。若要在多次构建之间保持相同的签名身份，可以设置 `SIGN_IDENTITY` 为本机钥匙串中的代码签名身份。自行编译的版本与发行版共享数据目录，请避免同时运行两份应用。

## 来源与许可

SayChord 是独立维护的项目。录音、快捷键、文字写入和 Qwen3 分段等代码源自 [TypeWhisper](https://github.com/TypeWhisper/typewhisper-mac)。项目采用 [GPL-3.0-or-later](LICENSE)。各依赖保留其原有许可，模型权重需另行下载。
