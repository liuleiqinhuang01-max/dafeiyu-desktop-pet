# Windows 6.7 与 macOS 6.7 对齐验收（待补齐，禁止发布）

本文件只记录本地候选代码检查与合成夹具验证。用户已暂停正式打包和 GitHub 发布。当前 **Windows 6.7 只是预览，不是全功能等价版**。未下载依赖或模型、未运行 PyInstaller、未启动任何桌宠；未访问用户私谱、参考录音或私有缓存。

## 1. 本次已验收与未验收
- **35 项本地跨平台单测通过**（原21+14），含纯几何状态测试12项、资源/版本/共享IPC合约/归档保护14项。公版资源自检30/30，版本6.7，Whale.png PNG头有效，Tk可导入。Mac 上 app.py --check 准确显示 windows=false、真实设备能力未验证，singing/humming/system_audio_follow=false。MCP产品版本和PE描述同6.7，协议版本2024-11-05独立。
- 修复：白名单限定公版文件、缺损资源提前报告、minimumDuration保留尾部休止、输入长度/类型/枚举/未知字段校验、拒绝被撤销授权的排队请求、读取token不建目录、合法tar根目录支持/阻断路径和链接、WinMM与mutex原生指针声明、首次运行前资源保护。真实PE资源内容须在未来批准构建后检查。
- 尚未运行真实 Windows：窗口/DPI/跨屏拖动，WinMM实际发声/断开恢复，Tk实际人物显示，Fishy Windows二进制轮子和设备输出，AF_PIPE权限/超时/撤销，实际PE文件，Unicode路径首次运行和退出，用户界面焦点。不能以本地逻辑通过替代上述检查。

## 2. 功能缺口与技术路径

| 优先级 | 能力/状态 | 可复用代码 | Windows独立实现与依赖（尚未安装或验证） | 通过条件 |
| --- | --- | --- | --- | --- |
| P0 | 钢琴基础、初次运行、边缘陪伴：已实现，待Win真机 | Windows/core.py、behavior.py、desktop_win.py、app.py；30首公版谱与Whale.png | WinMM、Win32、Tcl/Tk 3.12。若要对齐 Mac 的采样音质，需独立共享或原生PCM混音器，使用已审核 CC BY 3.0 Salamander采样，而非Apple Logic音色；目前仅系统MIDI合成 | Windows10/11目标构建，100/150/200% DPI、负坐标、多屏、挑战全屏/最大化、切换前景、手动召回；不抢焦点，新遮挡即退藏，重复启动仅一实例。30首可选择，播放结束/中途停止/断开设备，和弦/重叠音/休止逐项验证，实际试听与延迟/错音 |
| P0 | 本机MCP及私谱：已实现核心，接口不全 | Windows/protocol.py、mcp.py、core.py；DafeiyuMCP/vocal_contract.py、piano_import.py、Tests供参考 | AF_PIPE HMAC认证+独立本机用户目录ACL；握手阶段系统/库边界尚无经过测试的超时防护，需要真实客户端及多用户/锁屏场景。当前Windows只接受piano v3，未完整支持Mac command_id、弹唱谱与命令收据 | 启停前后合法/非法请求、未知字段、授权变更后的排队请求、错误token、过期、不同账号隔离、畸形/超长消息、客户端不响应、管道断开恢复；私谱只用合成夹具。确认没有TCP外网监听；对齐用户需要的接口或明确不支持、不发布 |
| P0 | Fishy说话：仅候选可移植 | Windows/install_fishy.py、fishy_worker.py、speech.py；Fishy/synth.py | Windows x64 Python3.12、sherpa-onnx 与 numpy 的固定版 Windows wheel需独立核对哈希、依赖；CPU ONNX推理和 winsound WAV播放/取消。安装前逐项许可同意，权重不随包分发 | 全新机第一次启动不自动联网/下载；用户明示批准安装两套许可匹配模型，核对全部SHA和轮子；离线实际说话、听取两声线，反复取消/重启无残留子进程、短中文数字与非法输入、拒绝与钢琴同时演出、错误反馈、临时PCM清理。文件检查不等于已发声 |
| P0 | 系统音频跟弹：未移植 | Sources/SystemAudio.swift（CoreAudio process tap）、Melody.swift（Accelerate FFT）、VocalGate.swift（Apple SoundAnalysis）、Accompaniment.swift（规则） | 独立Windows WASAPI共享模式loopback PCM接入，优先可排除本进程树的process-loopback接口；普通端点loopback混入自身输出，旧Windows版本须验证能力，不能宣称无反馈。建议原生C++/Windows SDK小型适配层、有限ring buffer，Python numpy/scipy FFT或原生DSP移植。显式开启、无落盘、无麦克风、不上传 | 明确支持的Windows版本/设备，用原创或有许可的音频夹具，实际60秒跟弹记录音高、延迟、节奏、漏/误触发。同条件与Mac行为基线比较；自身发声不反馈，系统音量/默认设备不改，捕获关闭立即清缓冲退出；音乐/语音/纯乐器/静音切换真正验证 |
| P0 | 哼唱：未移植，依赖上一项 | Sources/GapResponse.swift（可移植的歌声分类对齐与停顿回应）、VocalGate.swift（分类）、Humming.swift/Timbre.swift/Yu01.swift（AVAudio和音色） | 先移植纯规则；Windows需离线分类 singing/voice/speech/instrument/silence，考虑有许可的 ONNX Runtime CPU分类器；Apple SoundAnalysis模型不可直接搬。Humming DSP需共享PCM低延迟输出、真实人声音色或批准可重建声库，不以WinMM乐器假装人声 | 合成事件夹具复验唱歌停顿/结束才回应，普通说话/无声/纯乐器/低置信不哼，再唱立即停；授权歌声/纯乐器/说话/静音独立盲测，测误触发、音高、延迟、停声；人声哼唱听感过关 |
| P0 | Seed-VC歌声/弹唱：未移植 | DafeiyuMCP/vocal_contract.py 纯合约；Voice/seed_singer.py 的缓存键、长度PCM校验、遮罩、私密落盘；realtime.py/fast_decoder.py 的numpy/scipy CPU部分；Fishy参考音；Installer/model-manifest.json固定权重 | 现有安装器只支持macOS arm64，.venv/bin/python、~/Library/Caches、killpg、/usr/bin/say、Qwen/MLX及MPS patch不可原样继承。另建Windows x64 venv、CPU/CUDA分开目标；核对 PyTorch/torchaudio、NumPy/SciPy、soundfile/ffmpeg、Transformers/HF离线依赖、RMVPE/CAMPPlus/BigVGAN/Whisper与Seed-VC许可；用Windows Job Object或受控子进程树替代POSIX组。yu01引导权重与派生units未随候选发布，须明确许可独立重建，不可读Mac私有缓存或用低质量Fishy替代 | 独立Windows真机、全新用户目录：单独获准下载模型核对SHA，离线合成原创短/完整中文谱、44.1k PCM与长度±0.15秒、休止遮罩、两声线、缓存命中、失败/取消/主程序退出无残留子进程；同许可夹具和Mac盲测中文字/节奏/音准/音色/断句；v1/v2弹唱谱导入、播放、停止、失败、命令收据对齐；CPU/GPU按目标实际采样 |
| P1 | 精细视觉动作与其他Mac交互：部分或缺失 | Sources/HandRig.swift、Fingering.swift、ScoreMotion.swift、PetWake/PetDialogue/PetVoiceInput/PetHistory | Tk现为真实立绘和键灯，没有Mac手部演奏动作、唤醒、对话录制、历史等完整对齐。Windows麦克风/ASR等需独立许可批准；不默认启用麦克风/保存录音 | 列出Mac6.7所有用户可见功能与Windows逐项矩阵；用户验收手部动作、交互和隐私，不能用同版本号代替能力完整度，未完成不发布 |
| P0 | 正式Windows包/PE：暂停 | VERSION共享、Windows/release_version.py、build.ps1、CI模板 | 仅全部功能和用户验收通过、明确批准后，Windows机或获准CI使用固定PyInstaller和已核对依赖；PE文件版本6.7.0.0/ProductVersion 6.7与Mac一致；包内已审核资源、许可，无权重、用户缓存、私谱及参考音 | 获准后在干净Windows VM/设备造包检查PE版本、APP/MCP独立运行、Unicode空格路径、缺损资源明确拒绝、重复运行/退出、签名/系统提示、离线运行；最终包同一版本完整复验，而不仅是源码测试 |

## 3. 停止线和下步
1. 先确定Windows10/11目标支持范围与可测试设备。现有Mac可以验证纯规则、契约、资源和夹具，不能测试WASAPI、真实WinMM、AF_PIPE、ACL、PE和实际交互。Windows CI适合语法/依赖/PE/接口自动化，托管CI可能无有效声音或交互桌面，听感、实时跟随和窗口行为须经真实Windows桌面验收。
2. 可继续本地纯逻辑端口及无模型测试；系统音频、语音需先确定合法依赖和平台范围。未经用户单独确认，不下载新权重，不改变系统音量，不采集实际用户音频，不迁移私有资产。
3. 全部真实使用场景通过验收再提交和正式发布候选，明确用户授权后才执行。当前不构建、不上传、不发布。
