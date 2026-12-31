# Fishy 离线说话

这里安装了 [dsh-pet-voice-fishy 的两个 v2 离线模型](https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy/releases/tag/v1.3.0)，沿用上游 1.25 倍语速。项目里的 `say` 直接调用 sherpa-onnx 在 CPU 上朗读中文短句。桌宠处理音频播放和口型。6.4 统一两套声线：朗读直接调用模型，歌声用本机 Fishy 发音及基音同步处理，哼唱使用同声线的私有采样；歌唱听感仍待验收。未安装 DSH 桌宠、在线 Breeze、原声台词库，运行时不需要密钥或网络。

[上游许可说明](https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy#许可)区分插件代码和模型。插件代码为 MIT。两款权重基于 Piper 中文 Xiao Ya 和 BZNSYP，模型卡均限定**仅供个人非商业使用**。请将离线模型、下载缓存、虚拟环境留在本机，勿随应用或源码包分发。两款音色的原始说明见[鱼鱼酱模型卡](models/dsh-vits-yuyujiang-v2/MODEL_CARD.txt)和[鱼鱼姐模型卡](models/dsh-vits-yuyujie-v2/MODEL_CARD.txt)。

## 调用

运行 `Fishy/say yuyujiang` 使用鱼鱼酱，`Fishy/say yuyujie` 使用鱼鱼姐。只能传入一个音色编号。将 UTF-8 文本写入标准输入，关闭写端。短句上限为 200 字，原始输入最多 800 字节，须含汉字或数字。生僻字、英文及中英混读可能发音不准。标准输出是完整 RIFF WAV，单声道 22050 Hz、有符号小端 PCM16。父进程应并行读取管道至 EOF，再检查退出状态。错误写入标准错误，输入不合法退出 2，合成失败退出非零，不自动切换音色。

每次调用独立加载模型，整句合成完成后才输出，适合短句。支持直接终止工作进程。合成器不操作音量、不录音、不保存输入文字或生成的语音。不要将其放入音频回调。

## 本机验证

[验证记录](tests.log)包含两个官方包的完整 SHA-256、逐文件比对、依赖一致性、无效输入拒绝、音频格式、峰值、均方根和从进程启动到收到音频的耗时。两者均完成多句中文合成，测试不播放，听感与桌宠集成另行验收。复核时在 `Fishy` 目录运行以下命令。

```sh
.venv/bin/python -IB install_models.py --check
.venv/bin/python -Im pip --no-cache-dir --disable-pip-version-check check
.venv/bin/python -IB test_speech.py
```

## 本地重建

已安装环境是 macOS 26.3、Apple 芯片与 CPython 3.12。依赖锁定至此平台的 PyPI 二进制轮子，[清单](requirements-macos-arm64-py312.txt)记录版本与散列。sherpa-onnx 和 sherpa-onnx-core 使用 Apache 2.0，NumPy 保留其安装包内许可证。Intel 环境尚未验证。

若需重建，在空的本机私有副本中进入 `Fishy`。下列获取依赖及模型的命令需要联网，日常运行无需执行。已保留两个原始压缩包时可以跳过下载，直接用 `install_models.py` 离线校验和安装。该脚本按官方 release 核对散列并仅解包七个指定文件，发现本机已有内容不同会停止。

```sh
python3.12 -m venv .venv
.venv/bin/python -Im pip --isolated install --only-binary=:all: --require-hashes --index-url https://pypi.org/simple -r requirements-macos-arm64-py312.txt
mkdir -p .download
for id in yuyujiang yuyujie; do
  file="dsh-vits-$id-v2.tar.bz2"
  curl --proto '=https' -fLSs "https://github.com/bbfang2025-cyber/dsh-pet-voice-fishy/releases/download/v1.3.0/$file" -o ".download/$file"
done
.venv/bin/python -IB install_models.py
.venv/bin/python -IB test_speech.py
```
