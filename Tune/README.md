# 5.2 的哼唱调音

仅供个人非商业使用。使用 YinZilu / 尹紫鹭幻想社的[大肥鱼 RVC Speech v1](https://github.com/HermitST/dafeiyu-rvc)，遵循 [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/)。下述参数、鼻音特征和元音采样均为本机制作的改编。没有使用歌曲、真人声源、铭言 Sir 的 yu01 或其他演唱模型。原始模型和索引保持原样。

## 文件与范围

- `weights/soft.npy`、`weights/light.npy` 分别为软萌和清亮档的完整输出层，形状均为 1 × 32 × 7，替换参数名为 `dec.conv_post.weight`。它们只适用于本项目校验过的 Speech v1 固定元音流程。不能单独当成整套 RVC 模型使用。
- `weights/nasal-features.npy` 记录四个鼻音片段各自的平均 ContentVec 向量，来自本机已有的大肥鱼合成旁白。没有整段语音和语序。默认直接使用该文件。
- `weights/fit.json` 记录底模校验值、拟合与复核使用的音高、波形峰值、周期误差及目标误差。7 个音高用于拟合，另外 6 个采样位置用于复核。最高位置 75 与 71 采用分别渲染的 B4，其中 75 再单独升高 4 个半音。
- 输出层对预设频谱目标做带正则项的最小二乘拟合。其余参数冻结。目标误差比衡量输出卷积对设计曲线的拟合程度，不能代表人耳相似度，也不能证明模型获得了通用歌唱能力。
- `Sources/Humming.swift` 控制起音、颤音、气声与尾音。实时播放使用打包后的 WAV，原始 5.1 音色不变。

## 本机复算

普通使用与编译应用都不需要这些步骤。重新生成会改写本工程中两档新采样和拟合参数。先将工作目录切到包含 Sources、Assets 和 Tune 的项目根目录。以下命令使用既有的 Python 3.12 环境，本机已缓存 ContentVec 权重、FFmpeg、RVC 模型和配套索引。Python 依赖包括 numpy、scipy、safetensors、soundfile 和 faiss。整个流程可离线运行。

```sh
export OMP_NUM_THREADS=1 HF_HUB_OFFLINE=1 PYTHONDONTWRITEBYTECODE=1
VOICE_ROOT="VoiceRuntime"
export WHALERVC="$VOICE_ROOT/voice/release"
PY="$VOICE_ROOT/.venv/bin/python"
"$PY" Tune/content.py --voice-root "$VOICE_ROOT"
"$PY" Tune/render.py
"$PY" Tune/nasal.py
"$PY" Tune/fit.py
./test.sh
work/voice-check --compare
./build.sh
```

其他电脑需要自行准备兼容环境和原始权重。也可给 content.py 指定 `--weights` 和 `--ffmpeg`。默认使用已保存的鼻音特征。仅当本机存在同一条原始测试旁白时，才可使用 `Tune/nasal.py --extract` 从原始时段重算特征。

## 后续可以比较的模型

| 作者 | 发布页 | 适合验证的内容 | 作者标注 |
| --- | --- | --- | --- |
| 铭言 Sir | [yu01](https://modelscope.cn/models/seed200/MYSIR_DFY_YU1) | 40 kHz 大肥鱼声线，须配同版索引 | CC BY-NC-SA 4.0，声源信息需另核 |
| YinZilu / 尹紫鹭幻想社 | [Singing v1](https://github.com/HermitST/dafeiyu-rvc/blob/main/models/singing/README.md) | 48 kHz 独立演唱版，不能混用说话版索引 | CC BY-NC 4.0 |
| wu-hupy | [dafeiyu-svc v6](https://modelscope.cn/models/wuhupy/dafeiyu-svc-v6) | DDSP-SVC 单声部干声转换 | CC BY-NC 4.0，另有非商业研究教学范围说明 |

以上三套均未用于本次生成。公开权重各有使用限制，公开发布或商用前请另核授权。
