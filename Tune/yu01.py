"""CPU inference for MingYanSir's published yu01, RVC v2, sid 0.

The original model and matching retrieval index are required. This module never
substitutes a different speaker and never fetches data. The author lists
CC BY-NC-SA 4.0 at https://modelscope.cn/models/seed200/MYSIR_DFY_YU1.
The 100 Hz pitch trajectory drives both the encoder and the excitation signal.
"""
import collections
import hashlib
import io
import math
from pathlib import Path
import pickle
import zipfile

import numpy as np
from scipy.special import softmax

if __package__:
    from .whale import FixedVowel, leaky, windows
else:
    from whale import FixedVowel, leaky, windows


PTH_SHA = '736cf9b393e3bd98e1829d443debc678a23c527e18c87104964917e7d790b391'
INDEX_SHA = 'be36478d2e4e6f821f5e72aa4baa4d09faae2378b7dfcebf52b90f87407bf9e6'
PTH_SIZE = 55_193_472
INDEX_SIZE = 111_206_619


def _verified(path, size, digest):
    path = Path(path).expanduser()
    if path.stat().st_size != size:
        raise ValueError(f'{path.name}: not the published yu01 file ({size} bytes expected)')
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f'{path.name}: SHA-256 differs from the published yu01 file')
    return data


class _Tensors(pickle.Unpickler):
    """Read the contiguous tensor storages in a verified torch.save zip."""
    def __init__(self, archive):
        self.archive = archive
        name, = (p for p in archive.namelist() if p.endswith('/data.pkl'))
        self.prefix = name[:-4]
        super().__init__(io.BytesIO(archive.read(name)))

    def find_class(self, module, name):
        known = {
            ('collections', 'OrderedDict'): collections.OrderedDict,
            ('torch', 'HalfStorage'): np.float16,
            ('torch', 'FloatStorage'): np.float32,
            ('torch', 'LongStorage'): np.int64,
            ('torch._utils', '_rebuild_tensor'): self.tensor,
            ('torch._utils', '_rebuild_tensor_v2'): self.tensor,
        }
        if (module, name) not in known:
            raise pickle.UnpicklingError(f'Unsupported checkpoint field {module}.{name}')
        return known[module, name]

    def persistent_load(self, key):
        kind, dtype, number, _, count = key
        if kind != 'storage' or dtype not in (np.float16, np.float32, np.int64):
            raise pickle.UnpicklingError('Unsupported tensor storage')
        return np.frombuffer(self.archive.read(f'{self.prefix}/{number}'), dtype, count)

    @staticmethod
    def tensor(storage, start, shape, stride, *_):
        x = storage[start:start+math.prod(shape)].reshape(shape)
        expected = tuple(s // storage.itemsize for s in x.strides)
        if any(n > 1 and a != b for n, a, b in zip(shape, stride, expected)):
            raise ValueError('Non-contiguous checkpoint tensor')
        return x.astype(np.float32)


def _weights(verified):
    with zipfile.ZipFile(io.BytesIO(verified)) as archive:
        return _Tensors(archive).load()


class Yu01(FixedVowel):
    """Short isolated vocalizations. Pass the actual paths to the two files."""
    def __init__(self, pth_path, index_path):
        import faiss

        checkpoint = _weights(_verified(pth_path, PTH_SIZE, PTH_SHA))
        if (checkpoint.get('version') != 'v2' or int(checkpoint.get('f0', 0)) != 1
                or int(checkpoint['config'][-1]) != 40_000):
            raise ValueError('Expected pitch-conditioned RVC v2 at 40000 Hz')
        raw = _verified(index_path, INDEX_SIZE, INDEX_SHA)
        self.index = faiss.deserialize_index(np.frombuffer(raw, dtype=np.uint8))
        if self.index.d != 768 or self.index.metric_type != faiss.METRIC_L2:
            raise ValueError('Expected a 768-dimensional squared-L2 index')
        if hasattr(self.index, 'nprobe'):
            self.index.nprobe = 4
        self.points = self.index.reconstruct_n(0, self.index.ntotal)
        self._configure(checkpoint)

    def _configure(self, checkpoint):
        cfg = checkpoint['config']
        self.sample_rate = int(cfg[-1])
        self.strides = tuple(cfg[12])
        self.hop = math.prod(self.strides)
        if self.hop * 100 != self.sample_rate:
            raise ValueError('Expected a 100 Hz frame rate')
        self.w = checkpoint['weight'].copy()
        for name in list(self.w):
            if name.endswith('.weight_v'):
                key = name[:-2]
                v = self.w.pop(name)
                mag = np.linalg.norm(v, axis=(1, 2), keepdims=True)
                self.w[key] = v * (self.w.pop(key + '_g') / np.maximum(mag, 1e-12))
        self.speaker = self.w['emb_g.weight'][:1]
        self.head = self.w['dec.conv_post.weight'].reshape(-1)

    def _blend(self, x, rate):
        if rate == 0:
            return x
        distances, ids = self.index.search(x, 8)
        if (ids < 0).any() or not np.isfinite(distances).all():
            raise ValueError('The model index did not return eight nearest vectors')
        weights = np.maximum(distances, 1e-7) ** -2
        weights /= weights.sum(axis=1, keepdims=True)
        target = np.einsum('ij,ijd->id', weights, self.points[ids])
        return x + rate * (target - x)

    def encode(self, phone, hz):
        # Unlike the fixed-vowel path, use the pitch embedding of each frame.
        coarse = 1 + 254 * np.log((700 + hz) / 750) / math.log(1800 / 750)
        pitch = np.rint(np.clip(coarse, 1, 255)).astype(np.int32)
        x = self.conv('enc_p.emb_phone', phone) + self.w['enc_p.emb_pitch.weight'][pitch]
        x = leaky(x * math.sqrt(192))
        t = len(x)
        # Use only 21 relative positions, not a T x T x 96 embedding tensor.
        centre = np.arange(t)
        for layer in range(6):
            a = f'enc_p.encoder.attn_layers.{layer}.'
            q, k, v = [self.conv(a+'conv_'+s, x).reshape(t, 2, 96).transpose(1, 0, 2)
                       for s in 'qkv']
            rel_k = self.w[a+'emb_rel_k'][0]
            rel_v = self.w[a+'emb_rel_v'][0]
            radius = len(rel_k) // 2
            i, j = np.nonzero(abs(centre[:, None] - centre[None, :]) <= radius)
            slots = j - i + radius
            scores = q @ k.transpose(0, 2, 1)
            scores[:, i, j] += (q @ rel_k.T)[:, i, slots]
            attn = softmax(scores / math.sqrt(96), axis=-1)
            narrow = np.zeros((2, t, len(rel_v)), dtype=np.float32)
            narrow[:, i, slots] = attn[:, i, j]
            y = attn @ v + narrow @ rel_v
            x = self.norm(f'enc_p.encoder.norm_layers_1.{layer}',
                          x+self.conv(a+'conv_o', y.transpose(1, 0, 2).reshape(t, 192)))
            f = f'enc_p.encoder.ffn_layers.{layer}.'
            y = self.conv(f+'conv_2', np.maximum(0, self.conv(f+'conv_1', x)))
            x = self.norm(f'enc_p.encoder.norm_layers_2.{layer}', x+y)
        return np.split(self.conv('enc_p.proj', x), 2, axis=1)

    def up(self, x, i, stride):
        # RVC v2 40k can have 16-tap kernels at stride 10. The 48k shortcut
        # using exactly twice the stride for every kernel would not apply.
        name = f'dec.ups.{i}'
        w = self.w[name+'.weight']
        _, channels, kernel = w.shape
        padding, odd = divmod(kernel-stride, 2)
        if padding < 0 or odd:
            raise ValueError('Unexpected decoder upsampling geometry')
        parts = (x @ w.transpose(0, 2, 1).reshape(len(w), -1)).reshape(len(x), kernel, channels)
        z = np.zeros(((len(x)-1)*stride + kernel, channels), np.float32)
        for k in range(kernel):
            z[k:k+len(x)*stride:stride] += parts[:, k]
        return z[padding:padding+len(x)*stride] + self.w[name+'.bias']

    def render_features(self, phone, hz, seed=440, noise_scale=.42):
        rng = np.random.default_rng(seed)
        mean, logstd = self.encode(phone, hz)
        z = self.reverse_flow(mean + noise_scale * np.exp(logstd)
                              * rng.standard_normal(mean.shape, dtype=np.float32))
        x = self.conv('dec.conv_pre', z) + self.conv('dec.cond', self.speaker)
        # Integrate instantaneous frequency across frames so glides cannot
        # reset the phase. Unvoiced frames use the NSF noise excitation.
        hz = np.repeat(hz, self.hop)
        phase = np.cumsum(hz, dtype=np.float64) * (math.tau / self.sample_rate)
        noise = rng.standard_normal(len(phase))
        src = np.where(hz > 0, .1 * np.sin(phase) + .003 * noise, noise / 30)
        source = np.tanh(self.conv('dec.m_source.l_linear', src.astype('f')[:, None]))
        for i, stride in enumerate(self.strides):
            down = math.prod(self.strides[i+1:])
            x = self.up(leaky(x), i, stride) + self.conv(f'dec.noise_convs.{i}', source, s=down)
            total = 0
            for j in range(3):
                prefix = f'dec.resblocks.{3*i+j}.'
                h = x
                for k, dilation in enumerate([1, 3, 5]):
                    y = self.conv(prefix+f'convs1.{k}', leaky(h), d=dilation)
                    h = h + self.conv(prefix+f'convs2.{k}', leaky(y))
                total = total + h
            x = total / 3
        return leaky(x, .01)

    def render(self, phone, f0, index_rate=.75, seed=440, noise_scale=.42):
        """Render [T,768] or [T/2,768] features and T frame pitches to mono 40 kHz."""
        x = np.ascontiguousarray(phone, dtype=np.float32)
        hz = np.asarray(f0, dtype=np.float64)
        if hz.ndim != 1 or len(hz) == 0 or not np.isfinite(hz).all() or (hz < 0).any():
            raise ValueError('Expected finite nonnegative 100 Hz F0 contour')
        if x.ndim != 2 or x.shape[1] != 768 or not np.isfinite(x).all():
            raise ValueError('Expected finite T x 768 phone features')
        if len(x) != len(hz) and 2*len(x) != len(hz):
            raise ValueError('ContentVec frame count must be T or T/2')
        if not 0 <= index_rate <= 1 or not 0 <= noise_scale <= 1:
            raise ValueError('index_rate and noise_scale must be within [0, 1]')
        x = self._blend(x, index_rate)
        if len(x) != len(hz):
            x = np.repeat(x, 2, axis=0)
        hidden = self.render_features(x, hz, seed, noise_scale)
        y = np.tanh(windows(hidden, 7).reshape(len(hidden), -1) @ self.head)
        if len(y) != len(hz)*self.hop or not np.isfinite(y).all():
            raise ValueError('Invalid decoder output')
        return y
