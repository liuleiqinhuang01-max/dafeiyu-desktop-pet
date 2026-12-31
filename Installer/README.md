# 可选语音能力安装器 · macOS Apple Silicon

大肥鱼本体无需数GB模型即可安装。公开候选的实验性歌声引擎使用本机Seed-VC 44.1 kHz F0模型，Fishy两种朗读声线独立。首次转换需预生成；本机按歌谱、音色和引擎版本缓存，复唱不重复计算。

- 检查：`python3 Installer/install_voice.py --check`（不联网）。
- 安装：打开「安装歌声能力.command」并阅读许可，确认后自动识别现有正确文件，仅下载缺失的指定代码、运行环境、权重；菜单1或 `--install --speech-only` 单独安装Fishy；菜单3或 `--install --enable-experimental-singing` 明确选择实验性短谱歌声（需要阅读并接受个人非商业许可）。拒绝覆盖校验错误的已有文件。
- 公共权重清单固定 GitHub 发布版本、Seed-VC 提交和 Hugging Face 模型 revision；逐项 SHA-256 校验，含 RMVPE、CAMPPlus、BigVGAN、Whisper；不下载示例歌曲、不发送文本/音频。安装文件在当前用户 Library/Application Support/Dafeiyu/Runtime-6.7，不写源码仓库，也不依赖开发机路径；不会默认上传或发布。
- 独立 Fishy V2 导唱按乐谱现场生成，不需要旧私人引导文件、录音或派生音素库。开发机两声线各一条3.8秒原创短练习共10/10音符通过客观门槛，真实Seed-VC仍用50步。安装器核验两声线、模型、引导脚本和manifest后才写实验性标记。`--check` 的正式 `singing_ready` 保留false；`experimental_singing_ready` 按声线报告实验性就绪。未通过真人听感、广音域、长曲和干净账号全流程验收前不称正式歌声。实验范围仅0.5–120秒、256音节、MIDI48–79、音符≥70毫秒、单声部且无重叠及副唱；超范围可选纯钢琴。Fishy哼唱采样与说话独立，不因仅成功安装TTS而标记可用。
- Seed-VC 代码 GPL-3.0；各模型和训练材料许可分开审查。Fishy 权重仅个人非商业。公开仓库排除模型权重、缓存、私人谱、参考音频、试唱、旧应用和本机绝对路径。仅公开确认允许再分发的源文件与资产。

安装前只物化固定版本目录的经 SHA-256 检验的代码模板，缺模型、坏归档或损坏已有脚本均不静默覆盖。仅在明确安装许可后才联网下载；默认检查无写入、无网络。

- 实验性缓存使用 `Runtime-6.7/cache/SeedVC-portable-guide-v2-r1` 和独立引擎键，不能命中旧引导结果。当前源码候选未打包或发布；已有不同内容的 Runtime-6.7 不会静默覆盖，正式版本需验证独立运行目录/迁移后方可升级。
- [实验性验收规范与证据](../Mac/EXPERIMENTAL-SINGING-ACCEPTANCE.md)。
