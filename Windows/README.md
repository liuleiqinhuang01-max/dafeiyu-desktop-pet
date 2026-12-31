# 桌面大肥鱼 Windows 6.7 预览版

与 macOS 使用同一产品版本 6.7，协议版本不等于产品版本。Windows 10/11，Python 3.12（含 Tcl/Tk），无需额外 Python 依赖即可运行：在本目录执行 `python app.py`。使用 Windows 自带 WinMM MIDI 钢琴，不复制 Apple/Yamaha 采样。角色显示使用仓库已复核的 Assets/Whale.png（缺失才回退简化鲸图，立绘按 THIRD_PARTY_NOTICES.md 中 CC BY-NC-SA 4.0 署名和许可）。不打包未经复核的立绘、人声、权重或私谱。内置曲谱读取同项目公版 Assets/Scores；独立打包严格复制30 首公版白名单。曲谱源及许可见 Assets/Scores/SOURCES.md。

功能：置顶拖动单实例、点歌、随机演出自然接播、停止、导入 v3 双手钢琴 JSON、私谱去重/持久化、琴键状态显示、受限本机 MCP。私谱及控制 token 存放于当前 Windows 用户 LOCALAPPDATA/DafeiyuWindows，不随仓库发布。MCP 默认关闭，右键开启后才接受命令；退出或关闭控制后不能操作。Windows 命名管道使用本机用户目录 token，不开放 TCP 端口。默认 Windows 用户目录 ACL 保护 token；域/多人环境的 ACL 尚待真机安全验证。

运行能力检查 `python app.py --check`，也可以追加 `--report 新文件.json`。不会打开桌宠、建立用户资料目录、检查私谱、联网或下载模型；检查6.7版本、公版30首白名单、PNG头、谱源清单、Fishy必要文件及Tk导入。设备检测不代表发声，Windows MIDI 设备仅在 GUI 初始化时实际打开。`python app.py --help`、`python app.py --version`、`python mcp.py --version` 可离线查询。Fishy 离线说话为可选候选能力（安装见下节）；哼唱、歌声、系统声音跟弹及精细人物动作尚未移植，明确关闭。Windows 需要独立 WASAPI loopback、音频分类与 Seed-VC 环境兼容测试。Windows 版不是 macOS 6.7 功能等价版。

MCP：使用 stdio，配置示例（路径自行替换）：
```toml
[mcp_servers.dafeiyu_windows]
command = "C:/Python312/python.exe"
args = ["C:/Dafeiyu/Windows/mcp.py"]
```
工具：get_status、list_songs、play_song、list_saved_scores、import_score、play_saved_score、delete_saved_score、start_random_show、skip_playback、stop_playback、speak_text、stop_speaking、set_speech_voice。当前只支持 piano 与 mixed（mixed 降级明确返回 requested_mode、effective_mode 和 degraded），工具模式枚举不再广告 vocal，主动请求则返回不可用；不兼容 Mac 的 command_id 状态查询及全部工具。导入需要 v3 JSON，规范参见 DafeiyuMCP/README.md 的 JSON Schema 说明，不抓取网络谱或录音。

测试：`python -B -m unittest -v test_core test_speech test_behavior test_portability`。当前Windows仅源码预览，未提供未经真机验证的EXE；完整度与放行条件见 [验收矩阵](ACCEPTANCE-6.7.md)。如需在 Windows 自行打包，使用合法安装的 PyInstaller 和 PowerShell `./build.ps1`；Mac无法执行Windows原生打包。Windows 真机仍待验证；此版本仅供预览测试，正式稳定版须验证真实音频、窗口拖动/双屏、私谱重启及 MCP host。


## 屏幕边缘陪伴（Windows 候选）
- 默认收起在所在显示器的工作区边缘，只保留 22×70 可点击召回片。点击展开人物，右键可以点歌、开启/关闭游走、召回、收起、退出。手动拖动支持负坐标和不同显示器工作区。内部屏幕边缘用裁切显示代替真实越界，不会把隐藏部分挤到另一块屏幕上。
- 静置 12 秒后，随机等待 30–80 秒；若边缘附近和桌面有可容纳完整角色的安全空白，则裁切显示半个头约 0.8–1.5 秒，沿无重叠的水平/垂直路径游走，短暂停驻后沿原路径退回贴边隐藏。找不到路径、用户重新操作、窗口变化、探测失败或音频演出中均不自主游走，立即退藏；主动召回/演出时允许保留用户选定位置。全屏/最大化时不展开，只保留最小召回片。因此极端全屏布局下小召回片仍可能覆盖窗口边缘。
- 仅用 Win32 窗口矩形、可见/最小化/虚拟桌面 cloaked 状态、工作区、系统最后输入时间和鼠标当前位置，不读取窗口标题、屏幕截图、文件内容、键鼠事件内容；不传输信息。约 200ms 更新矩形，并预留 8px 窗口间距，可能存在短暂系统窗口变化的延迟。完整帧的矩形必须安全，路径阻挡则退藏而不是跨越。手动召回属于明确用户操作，找不到空白时可覆盖窗口，不会用于自主游走。
- 12项纯几何/状态跨平台测试覆盖整个隐藏-探头-移动-回藏流程、阻挡路径、最大化、活跃输入、演出、探测未知、屏幕变化及负坐标；真实 Windows Tk 布局、Win32 多显示器/DPI、全屏窗口和声音仍待真机验证。不是 macOS 精细骨骼动画的等价版本。

## Fishy Windows 离线说话（候选）

使用官方 dsh-pet-voice-fishy v1.3.0 两个 v2 模型（鱼鱼酱/鱼鱼姐），限定个人非商业用途。用户自行在 Windows Python 3.12 x64 环境执行：
- `python install_fishy.py`：离线检查七文件逐项 SHA-256/大小及 Python 依赖导入。
- `python install_fishy.py --install`：先显示许可并要求输入 ACCEPT，才创建本机 venv、从 PyPI 获取固定版本的 sherpa-onnx 与 numpy、下载缺失的官方压缩包。压缩包和七项文件全部核对既有官方 release 实测 SHA-256；拒绝覆盖篡改文件，不自动降级。Windows wheel 的可用性与对应 wheel 哈希尚未真机验证。
- 安装路径 LOCALAPPDATA/DafeiyuWindows/Fishy，保留权重和缓存于本机，绝不分发。重新启动桌宠可识别安装结果；安装器不发起合成、播放或上传。
- 通过 MCP speak_text（单行中文或含数字，1–120 字，独立子进程，钢琴演奏中拒绝）、set_speech_voice（只允许 yuyujiang/yuyujie）、stop_speaking 使用。返回 accepted 表示开始合成，不表示已发声；get_status 可检查 speech_busy 和 speech_error。语音输出临时 WAV 在系统临时目录，停止或正常播放结束后删除，异常强杀时可能残留；输入不写入日志。

本机核对：两套官方模型各七个文件的 SHA-256 均与清单一致；这轮合成夹具验证了归档根目录及非法路径/链接拒绝；全项目35项跨平台单测通过。未执行 Windows Fishy 安装、模型推理、扬声器播放、取消操作或命名管道实测。
Windows CI 模板 windows-ci.yml 可由项目主控放入 .github/workflows，模板仅构建/测试，不安装模型或打包音色权重。
