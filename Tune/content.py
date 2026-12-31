"""Offline ContentVec Base for the desktop pet's isolated, pre-rendered vowels.

The model and FAISS index stay in the local voice workspace. Output shape
is [time at 50 Hz, 768], before retrieval or the RVC frame-rate doubling.
"""
import argparse
from pathlib import Path
import subprocess

import numpy as np
from numpy.lib.stride_tricks import sliding_window_view
from safetensors.numpy import load_file
from scipy.special import ndtr, softmax

ROOT = Path(__file__).resolve().parents[1]
VOICE = ROOT / "VoiceRuntime"


def get_input(filename, ffmpeg):
    pcm = subprocess.check_output([str(ffmpeg), "-nostdin", "-loglevel", "error",
                                   "-i", str(filename), "-f", "f32le", "-ac", "1",
                                   "-ar", "16000", "-"])
    signal = np.frombuffer(pcm, dtype="<f4")
    if len(signal) < 400 or not np.isfinite(signal).all() or not np.any(signal):
        raise ValueError(f"Invalid or silent vowel {filename}")
    return signal * (0.99 / np.max(np.abs(signal)))


def conv(x, weight, stride):
    # MLX convolution layout [out, window, input channels].
    k = weight.shape[1]
    chunks = sliding_window_view(x, k, axis=0)[::stride].transpose(0, 2, 1)
    return chunks.reshape(len(chunks), -1) @ weight.reshape(len(weight), -1).T


def encode(audio, weights):
    def norm(x, prefix, axis=-1):
        centered = x - x.mean(axis=axis, keepdims=True)
        rms = np.sqrt((centered * centered).mean(axis=axis, keepdims=True) + 1e-5)
        return centered / rms * weights[prefix + ".weight"] + weights[prefix + ".bias"]

    def linear(x, prefix):
        return x @ weights[prefix + ".weight"].T + weights[prefix + ".bias"]

    x = audio.reshape(-1, 1)
    for layer, stride in enumerate((5, 2, 2, 2, 2, 2, 2)):
        p = f"feature_extractor.conv_layers.{layer}."
        x = conv(x, weights[p + "conv.weight"], stride)
        if layer == 0:
            x = norm(x, p + "norm", axis=0)  # One group per channel.
        x *= ndtr(x)
    x = linear(norm(x, "layer_norm"), "post_extract_proj")

    # 16 independent positional convolutions, with normalization per kernel
    # position across output channels and the input channels of each group.
    p = "encoder.pos_conv.layers.0."
    v = weights[p + "v"]
    scale = weights[p + "g"] / np.maximum(1e-5, np.linalg.norm(v, axis=(0, 2), keepdims=True))
    padded = np.pad(x, ((64, 63), (0, 0)))
    pos = np.concatenate([conv(y, w, 1) for y, w in zip(
        np.split(padded, 16, axis=1), np.split(v * scale, 16, axis=0))], axis=1)
    pos += weights[p + "module.bias"]
    x = norm(x + pos * ndtr(pos), "encoder.layer_norm")

    for layer in range(12):
        p = f"encoder.layers.{layer}."
        q, k, v = (linear(x, p + f"self_attn.{t}_proj").reshape(len(x), 12, 64)
                   .transpose(1, 0, 2) for t in "qkv")
        scores = (q / 8) @ k.transpose(0, 2, 1)
        attn = (softmax(scores, axis=-1) @ v).transpose(1, 0, 2).reshape(len(x), 768)
        x = norm(x + linear(attn, p + "self_attn.out_proj"), p + "self_attn_layer_norm")
        h = linear(x, p + "fc1")
        x = norm(x + linear(h * ndtr(h), p + "fc2"), p + "final_layer_norm")
    if x.shape != ((len(audio) - 400) // 320 + 1, 768) or not np.isfinite(x).all():
        raise ValueError("Unexpected ContentVec result")
    return np.ascontiguousarray(x, dtype=np.float32)


def encode_vowel(audio, weights):
    # Group normalization on a loop without any quiet context can pull even a
    # clearly voiced input toward the index's low-energy cluster. Fade only
    # the analysis copy and add exactly 25 ContentVec hops at each end.
    n = np.arange(len(audio))
    env = np.minimum(1, np.minimum(n, n[::-1]) / 800).astype(np.float32)
    framed = np.pad(audio * env, (8000, 8000))
    return encode(framed, weights)[25:-25].copy()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--voice-root", type=Path, default=VOICE)
    parser.add_argument("--weights", type=Path)
    parser.add_argument("--ffmpeg", type=Path)
    args = parser.parse_args()
    cache = args.voice_root / ".hf-cache/hub/models--lexandstuff--mlx-contentvec/snapshots"
    checkpoint = args.weights or next(cache.glob("*/contentvec_base.safetensors"))
    weights = load_file(str(checkpoint))
    out = ROOT / "work/tune"
    out.mkdir(parents=True, exist_ok=True)
    for n, name in [(63, "content.npy"), (55, "content55.npy")]:
        audio = get_input(ROOT / f"Assets/ah-{n}.wav", args.ffmpeg or args.voice_root / "bin/ffmpeg")
        features = encode_vowel(audio, weights)
        np.save(out / name, features, allow_pickle=False)
        print(name, features.shape, "mean/std", features.mean(), features.std(),
              "mean norm", np.linalg.norm(features, axis=1).mean(), flush=True)
    del weights
    import faiss
    index = faiss.read_index(str(args.voice_root / "voice/release/dafeiyu-speech-rvc-v1.index"))
    index.nprobe = 8  # Diagnostic only. Does not modify the saved index.
    vectors = index.reconstruct_n(0, index.ntotal)
    for name in ("content.npy", "content55.npy"):
        features = np.load(out / name, allow_pickle=False)
        distances, ids = index.search(features, 8)
        if (ids < 0).any() or not np.isfinite(distances).all():
            raise ValueError("Insufficient index matches")
        matches = vectors[ids[:, 0]]
        cosine = (features * matches).sum(axis=1) / np.maximum(
            np.linalg.norm(features, axis=1) * np.linalg.norm(matches, axis=1), 1e-8)
        print(name, "metric", index.metric_type, "nprobe", index.nprobe,
              "1NN min/median/max", np.percentile(distances[:, 0], (0, 50, 100)),
              "8NN median", np.median(distances[:, -1]), "1NN cosine median", np.median(cosine))


if __name__ == "__main__":
    main()
