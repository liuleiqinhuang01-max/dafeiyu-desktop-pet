# 大肥鱼桌宠 6.7 · 安装与使用教程

独立社区个人非商业源码预览，不是 DeepSeek 官方产品，也不是 OSI 商业开放许可。角色、钢琴录音和第三方组件分别适用原许可。先读 [源码许可](LICENSE) 和 [第三方署名](THIRD_PARTY_NOTICES.md)。

## 1. Mac

### 下载版（如提供 Mac universal preview 附件）
1. 下载 Dafeiyu-6.7-macOS-universal-preview.zip，核对 SHA-256 后解压。
2. 将「鲸鱼娘钢琴.app」拖入“应用程序”或自己的本地文件夹，再打开。
3. 这是开发预览的本地临时签名构建，**不是 Apple 公证分发**。若系统策略阻止，请先核实下载来源和完整性；也可按源码方式自行构建。不要关闭系统范围安全保护。
4. 第一次启动待机，基本钢琴不需要联网、模型或密钥。默认没有自动录音、系统音频捕获、MCP 或 API 唤醒。菜单“语音与 AI”“外观与位置”“点歌演奏”提供操作。

需要 macOS 14.2+。应用编译为 arm64 和 x86_64；开发机仅 Apple Silicon，Intel 实机尚未验证。可选语音安装器仅验证过 Apple Silicon 环境。

### 源码版
需要 Xcode Command Line Tools（或完整 Xcode）、Python 3。将源码解压到可写目录，打开终端进入目录：

    bash build.sh

打开生成的 outputs/鲸鱼娘钢琴6.7-MCP/鲸鱼娘钢琴.app。源码构建不下载声音权重；公共谱和钢琴音色随本体提供。重复构建同版本若已有模板内容不同，构建器会保留旧文件并报错；请在新解压的源码目录构建，不覆盖私人运行环境。

### 可选语音与实验歌声
右键“语音与 AI”→“检查 / 安装语音能力…”。根据终端提示选择：
- 只检查：离线检查，缺模型仍可弹琴。
- Fishy 说话：需 Apple Silicon Python 3.12，明确接受模型个人非商用许可后下载两款官方 v2 朗读包及依赖，逐项校验。文件在当前用户 Application Support/Dafeiyu/Runtime-6.7，不写回应用。
- 哼唱：需要独立的本机可用采样，装好 Fishy 说话不代表已能哼唱。
- 实验歌声：明确选择实验安装才下载可选的数GB Seed-VC 权重。只验证过两条原创短练习的客观门槛，不代表长曲、实时或任意音色正式可用。范围见 [安装器说明](Installer/README.md)。缺失合法引导/环境时不可唱，不会偷偷换声线。

模型下载需明确选择。本机运行不需要云 API。若主动配置线上对话/转写，按界面告知了解发送内容和费用。凭据留在本机钥匙串。设备静音、权限及实际音质请本人检查。

## 2. Windows（源码预览）
未在 Windows 真机验收，不提供未经验证的 Windows EXE。Windows 10/11、Python 3.12（含 Tcl/Tk），下载并解压 Dafeiyu-6.7-Windows-source-preview.zip（或完整源码）后在 PowerShell 进入：

    cd Windows
    python -B app.py --check
    python app.py

Windows 使用系统 MIDI 钢琴；没设备时会提示。独立边缘游走与 Mac 的精细Q版走跑并不等价。点歌、随机演出、导入私谱、MCP 和可选 Fishy 说话见 [Windows 说明](Windows/README.md)。

可选语音检查（离线）：

    python install_fishy.py

仅明确接受个人非商业许可后使用 python install_fishy.py --install。Windows 真机推理、声音、多屏、命名管道和安装仍需验证。哼唱、Seed-VC 歌声、系统音频跟弹尚未移植完成。

若自行构建 Windows EXE：在 Windows 安装可信的官方 PyInstaller 后运行 ./build.ps1。先跑测试再生成 dist 文件夹；本机 Mac 无法生成和验证 Windows 原生 EXE。权重不随包分发。

## 3. 点歌、随机演出、收起与跟弹
- 右键点歌选公版曲，30首完整乐谱包含不同独立乐章；可停止、下一首、随机演出。
- Mac 角色拖到边缘可吸附，空闲后收起；点击召回还原琴房。低频探头，确认安全空白才独立走跑。真实窗口矩形决定可达路径（不读截图、标题或内容）；最多520点、同一显示器，遇操作、演出、遮挡或信息不可用即退藏，不强行穿窗。
- Mac 系统声音跟弹需本人启用并按系统提示授权。识音是单旋律/节奏估计，复杂歌曲可能误判；哼唱仅在识别到人声和空隙时工作。
- 私人曲谱通过本机 v3 JSON 导入。只允许有权使用的确切原谱、明确公版底本或原创，不按曲名生成受保护作品。
- 唤醒和云API有独立权限说明；默认关闭，可随时关闭控制、停止演出或退出。

## 4. 接入 MCP
Mac 源码目录执行：

    bash DafeiyuMCP/build.sh

桌宠右键“语音与 AI”→允许本机 MCP 控制。构建生成 DafeiyuMCP/构建/codex.toml 或 mcp.json 仅为本机路径示例，**不自动修改任何 Host**。下载版配套桥接程序随 RuntimeTemplate 提供，明确开启控制后物化到用户运行目录；选可信本机客户端。详见 [MCP说明](DafeiyuMCP/README.md)。

Windows stdio 使用当前 Windows Python 3.12 和本机 Windows/mcp.py，桌宠右键明确启用。检查 get_status、list_songs 后使用 play_song（列表中的 song_id），停止用 stop_playback。语音/歌声以状态实际检测为准。不要开启公网监听，只授权可信本机客户端。

## 5. 隐私与数据
私人曲谱、音色、缓存、生成语音和钥匙串不属于发行包。macOS 在当前用户 Application Support/Dafeiyu、Library/Caches；Windows 使用 LOCALAPPDATA/DafeiyuWindows。清缓存前确认不误删收藏。API、麦克风和系统音频仅在用户开启时使用；基础钢琴离线。

版本为 **6.7 预览**。Intel/Windows 真机、全新环境可选语音及真人听感仍有限；见 [RELEASE-6.7](RELEASE-6.7.md)。
