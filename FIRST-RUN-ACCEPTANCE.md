# 面向新用户：Mac / 共享配置审查（6.7 源码候选，未放行发行）

范围：独立公开候选，不接触开发机主线、当前运行应用、用户私谱、模型权重、实际系统偏好或密钥。只使用静态配置与临时干净目录；不联网、不下载模型、不启动第二只桌宠、不实际构建发行包。此目录 App.swift/WindowDock.swift 早于本机后续小人物动作、来源契约、准备提示及重复点击修复，以下改动必须由主控有选择合入最新版，而非以旧 App 覆盖主线。

## 配置清单与结论

| 文件/配置 | 已审查和修正 | 验收/剩余 |
|---|---|---|
| VERSION / Info.plist | 6.7、670、Mac 14.2+、LSUIElement、禁止多实例、系统音频/麦克风/本机语音识别目的说明。公开 plist 不含 DafeiyuLocalVoiceRoot 或任何开发机绝对路径；只允许明确本机测试版本注入该键。 | 静态版本一致。正式签名、公证及新用户系统权限提示待真机。 |
| build.sh / DafeiyuMCP/build.sh | 构建计划将30首公版谱、署名、立绘、许可钢琴素材与经 SHA-256 校验的 RuntimeTemplate（仅脚本/JSON/许可/本机bridge）随 App 资源；不捆绑模型、私人文件、虚拟环境。MCP二进制按 arm64+x86_64 构建，生成Host配置仍放构建目录，不写用户实际配置。 | 未执行构建/签名。源代码桥接脚本的路径存在；必须正式放行后查最终包内容、权限、两种架构。 |
| Mac/runtime_template.py / PetLocal | 新的固定当前用户目录 Library/Application Support/Dafeiyu/Runtime-6.7，代码脚本白名单、大小和SHA-256检查、执行位0700/数据0600、目录0700。拒绝不安全路径与不同内容的已有脚本；复用相同内容。移除原静态 root 缓存、任意父目录扫描和旧开发机 runtime-root 指针，root 动态检测；不主动探测其他账户/文件夹。公开安装器入口有完整模板时显式物化，模板缺失给用户提示并保留基本钢琴。 | **隔离测试通过**。未启动真实独立App。重复构建同一版本若模板内容已变则拒绝覆盖旧模板，主控应使用新的构建暂存目录；运行目录版本升级迁移需要单独验证/明确用户动作，不能静默复制用户旧权重。 |
| App.swift / 默认与权限 | 首次无显式命令保持待机，未启用MCP、唤醒、麦克风/系统音频采集；不默认读取钥匙串或联网。默认琴声可用、哼唱关闭；旧用户已同意设置保留，不重置收藏。仅首次明确开启本机控制或安装时物化脚本；缺配套清楚弹窗。语音菜单分三类、缺失音色不接受无效持久化、换声线不静默开启缺采样的哼唱，试听不可用时只弹钢琴。 | 当前候选全源码 PORTABLE typecheck 通过。旧App与主线新UI须按此小范围合并。需真实新用户首次启动（拒权/同意、无Python、安装后识别、不发声、升级）检查。 |
| Installer/install_voice.py / 安装歌声能力.command | 明确支持Apple Silicon+Python3.12，缺失解释；用户菜单默认仅检查/选择Fishy说话，不主动下载数GB歌声。明确接受非商业许可才联网安装。固定当前用户版本运行目录，不写源码或旧 pointer。坏归档拒绝覆盖；官方Fishy压缩包及每套7文件校验、依赖固定版本/哈希、安装验证标记。HF明确token=False、禁止继承常用HF token及隐式令牌、关闭遥测。 | 空HOME离线 check 无文件创建和网络，能力均false；未执行安装、依赖下载、推理或模型导入。Intel安装明确未验证。Seed依赖固定版本但未完整wheel hash/下载环境隔离审查；独立V2默认不安装，本轮无下载。 |
| Installer/model-manifest.json / seed-requirements / GPL文本与patch | 官方两Fishy与Seed-VC固定revision、大小、SHA；新增独立Fishy V2引导SHA、版本、实验性策略；不含旧私人引导项。原许可保留。 | 两声线实际短练习10/10音符客观通过，源码接入与隔离检查通过；新账号真实安装、广音域、长曲、听感仍待验。 |
| Fishy/say、synth.py、units.py、两音色配置、requirements | 运行时从固定用户目录读取确切两模型，只有安装后有验证记录、依赖可执行与七文件大小吻合才承认说话文件就绪；Fishy独立朗读不等于哼唱或歌声。 | 空模型分支通过；真实两声线安装、无网推理、耳听和取消待净装验证。安装后文件大小检测是快速状态，不代替重新Hash检查/真实推理。 |
| Bank.swift / Humming.swift / hum-bank | 六个48k单声道预渲染采样分别检测，缺任一个都不可用；缺失不能持久化虚假启用或回退旧合成声线。公开不随包分发现有本机 hum-bank。 | **哼唱阻塞**：需要从有权Fishy模型在用户本机重建合法音素采样、复验RMS及听感；目前安装说话不会自动创建bank。 |
| Performance / Seed-VC / DafeiyuMCP/Voice | P0进度协议和50步保持，独立Fishy V2导唱、实验性marker、独立版本缓存与选定声线门槛；无旧私人依赖，超可支持范围只允许纯琴。 | **净装真实歌声未通过**：源码回归、模拟marker和边界通过；仍需真实净装与听感/广音域/长曲验收。 |
| DafeiyuMCP/config_examples.py / Bridge / PetIPC / PetDesk / CloudSettings | stdio、同UID Unix socket0700目录/0600socket、默认关闭；本机API仅开启控制后启动，Host示例在用户显式构建动作后本机生成，禁止随包复制带机器路径的codex.toml/mcp.json。云API只按用户主动选择；Keychain绑定地址与模型，未读取实际密钥。 | 静态检查。standalone模板中真实 bridge 二进制、系统 /usr/bin/python3 在无CLT设备的可用性、正常Host路径配置及实际本机API回归尚需在真实净装进行。缺Python/CLT须清楚反馈，不影响独立钢琴/MCP原生监听。 |
| SavedScores / 私人目录 / UserDefaults | PrivateScores位于独立 Application Support、单谱0600/目录0700，读时约束普通文件、大小及摘要；缓存与收藏独立。用户升级既有偏好仍可用，不需清空。公开模板不物化任何谱、录音或凭据。 | 静态检查。真实干净账户与现有账户升级对照、缓存清理保留收藏、备份恢复待验。 |
| Assets/Scores 30 JSON / SOURCES* / Salamander manifest / NOTICE / LICENSE / THIRD_PARTY_NOTICES | 仅明确署名的公版曲谱与可再分发钢琴采样、已授权鲸鱼娘立绘，素材与代码许可分别管理；不能把开发机私人谱、语音模型作为发布资源。代码仅个人非商业，source-available，不是OSI商业准入许可。 | 来源文件静态检查；最终发行物逐文件白名单与许可证核查待正式打包前。 |
| .gitignore / 输出 / 用户数据 | 排除模型、虚拟环境、缓存、旧包、密钥、私人谱目录、日志、私有音频；许可钢琴wav白名单例外。生成的MCP绝对路径示例仅存在被忽略构建目录。未改另一个代理正在维护的Windows配置和CI。 | 当前公开候选尚有本地忽略构建产物，最终发布只选择干净白名单审计后的 Git 内容，绝不全目录压缩。 |
| Windows/ 与 .github/workflows/windows.yml | 另一个代理负责Windows净装审查，当前不并行修改。 | Windows真机、安装、MCP、语音、CI不能从Mac通过推断。 |

## 实际验证（隔离，不使用用户资源）

- Mac/test_first_run.py：3项全部通过。白名单模板复制仅脚本和测试桥；故意放置假的私谱/录音/模型/密钥/Host配置不会复制；权限0700/0600，重复物化幂等，检测遭修改的脚本并保留不覆盖。临时HOME中执行真实 Installer --check，返回说话/哼唱/歌声未就绪，HOME仍为空。公开manifest无私人guide项。
- Mac/RuntimePathsTest.swift：从临时模板和测试占位bridge（不执行）构建固定用户目录语义；Swift实际 SHA、路径、权限、重复物化、缺模型三项能力false、修改过的本机helper拒绝覆盖通过。
- 完整 Sources/*.swift 使用 PORTABLE 宏类型检查通过；bash脚本语法、Python AST通过。未执行真实App/MCP/语音下载/正式包装。
- 主线用户现运行的App与此候选源码版本不等价，请以主控后续合并的确切本机版/净装版实际入口验收作为证据。

## 建议的最终发行结构（未实际打包）

1. 自包含桌宠 App：钢琴、30公版曲、立绘与署名；独立离线启动，不默认采集、联网、开MCP。
2. App Resources/RuntimeTemplate：签名范围内白名单脚本、版本、SHA清单、本机bridge及许可。缺模板不影响基础钢琴，安装入口清楚报缺。运行时经用户明确操作写 Application Support/Dafeiyu/Runtime-6.7。
3. 可选组件：Fishy说话、哼唱、Seed-VC歌声分别检查、许可、安装、验收；本机单独存放，不随包分发；用户无3.12或无CLT给明确信息。
4. 持久用户数据：PrivateScores 与 Config/Keychain 独立；Cache 可清除而不删私谱。不得纳入 Git/发行压缩包。
5. 配套文档/源代码：安装、权限、MCP示例、非商业许可及第三方声明。经完整净装、旧用户升级、真实入口和模型双声线听感验收后，才请用户决定发布。

**未准入：公开新用户实验性歌声完成源码接入和短练习客观验证，但真实净装和综合歌声验收尚未完成，哼唱bank缺独立重建，Mac standalone资源实际打包及无CLT路径未验证，Windows真机待验。用户要求所有功能验收完才打包，保持不打包、不上传。**

### 2026-12-31 语音交互验收补充

- 同句唤醒/命令、仅最终识别、独立说话速度已回归；Kimi Code 短期纯聊上下文仅用户主动选择后开启，默认关闭，5 分钟、2 轮、同一绑定，锁屏/撤销/换配置清空。不包含录音、乐谱及文件。
- 联网查询只返回历史谱书目，需进一步核实。公开目录元数据请求已真实通过；未下载任何音乐，不自动演奏。
- Wake/VoiceInput、HandsFree、Dialogue 离线测试通过。用户真实麦克风识别和对话自然度、净装及 Windows 仍待验，不把模拟通过算作发布验收。
