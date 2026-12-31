#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ "$(uname -m)" != arm64 ]]; then
  echo '可选语音安装器目前只支持 Apple Silicon Mac。基本钢琴不受影响。'
  exit 2
fi
PY=""
for candidate in /Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12 /opt/homebrew/bin/python3.12 "$(command -v python3.12 || true)"; do
  if [[ -x "$candidate" ]]; then PY="$candidate"; break; fi
done
if [[ -z "$PY" ]]; then
  echo '请先从 Python 官方渠道安装 Python 3.12（Apple Silicon），然后重新运行。不会自动下载安装器、模型或更改系统 Python。'
  exit 2
fi
echo '可选 Fishy 离线说话；另有实验性独立 Seed-VC 歌声（短样本工程通过，听感、长曲和净装真机仍待验收）。'
echo '不会自动下载约数 GB 的歌声模型。'
read -r -p '请选择 1 安装说话 / 2 仅检查 / 3 启用实验性歌声（约3.5GB） / 其他退出: ' choice
case "$choice" in
  1) exec "$PY" -B install_voice.py --install --speech-only ;;
  2) exec "$PY" -B install_voice.py --check ;;
  3) exec "$PY" -B install_voice.py --install --enable-experimental-singing ;;
  *) exit 0 ;;
esac
