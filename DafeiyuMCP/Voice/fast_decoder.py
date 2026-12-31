"""Optional float32 Metal decoder for the local, verified Yu01 checkpoint.

Use with Tune/ on the Python import path. No model loading, audio generation,
or changes to MLX's global configuration at import time.
"""
import math
import os

import numpy as np
from scipy.linalg.blas import sgemm
from yu01 import Yu01


class FastYu01(Yu01):
    """Keep Yu01's CPU encoder, retrieval, flow, excitation and output head."""

    def __init__(self, pth_path, index_path):
        super().__init__(pth_path, index_path)
        self._setup_backend()

    def _setup_backend(self):
        self._reference = os.environ.get("DAFEIYU_REFERENCE") == "1"
        self._mx = None
        self._kernels = {}
        if self._reference or os.environ.get("DAFEIYU_CPU_ONLY") == "1":
            return
        try:
            import mlx.core as mx
            if mx.metal.is_available():
                self._mx = mx
        except (ImportError, RuntimeError, OSError):
            # For example a process with no access to a Metal device.
            pass

    def conv(self, name, x, d=1, s=1):
        if (self._reference or not name.startswith("dec.resblocks.") or
                s != 1 or x.dtype != np.float32 or not x.flags.c_contiguous):
            return super().conv(name, x, d=d, s=s)
        # CPU residual fallback: the full im2col copy can exceed 160 MB per
        # layer at 3 s. Accumulate one time shift at a time, skipping padding.
        # The C-contiguous channel-last slices transpose into BLAS columns.
        if name not in self._kernels:
            w = self.w[name + '.weight']
            self._kernels[name] = np.ascontiguousarray(w.transpose(2, 0, 1))
        taps = self._kernels[name]
        n = len(x)
        pad = (len(taps) - 1) * d // 2
        out = np.zeros((n, taps.shape[1]), dtype=np.float32)
        for i, w in enumerate(taps):
            shift = i * d - pad
            lo, hi = max(0, -shift), min(n, n - shift)
            if lo >= hi:
                continue
            dst = out[lo:hi].T
            result = sgemm(1., w, x[lo+shift:hi+shift].T, beta=1.,
                           c=dst, overwrite_c=1)
            if result is not dst:
                dst[:] = result
        out += self.w[name + '.bias']
        return out

    def _kernel(self, name, axes):
        key = name, axes
        if key not in self._kernels:
            w = self.w[name + '.weight'].transpose(axes)
            self._kernels[key] = (
                self._mx.array(np.ascontiguousarray(w), dtype=self._mx.float32),
                self._mx.array(self.w[name + '.bias'], dtype=self._mx.float32),
            )
        return self._kernels[key]

    def _upsample(self, x, i, stride):
        # Expand only actual input samples. Fold the overhanging taps into
        # the next stride, preserving the CPU decoder's symmetric crop.
        mx = self._mx
        weight, bias = self._kernel(f'dec.ups.{i}', (0, 2, 1))
        channels, kernel, output = weight.shape
        padding, odd = divmod(kernel - stride, 2)
        if padding < 0 or odd:
            raise ValueError('Unexpected decoder upsampling geometry')
        if kernel > 2 * stride:
            return mx.conv_transpose1d(x[None], weight.transpose(2, 1, 0),
                                       stride=stride, padding=padding)[0] + bias
        parts = (x @ weight.reshape(channels, -1)).reshape(len(x), kernel, output)
        if kernel == stride:
            return parts.reshape(-1, output) + bias
        left = mx.pad(parts[:, :stride], ((0, 1), (0, 0), (0, 0)))
        right = mx.pad(parts[:, stride:], ((1, 0), (0, 2 * stride - kernel), (0, 0)))
        joined = (left + right).reshape(-1, output)
        return joined[padding:padding + len(x) * stride] + bias

    def _residual_conv(self, name, x, dilation=1):
        w, b = self._kernel(name, (0, 2, 1))
        padding = dilation * (w.shape[1] - 1) // 2
        return self._mx.conv1d(x[None], w, padding=padding, dilation=dilation)[0] + b

    def _decode(self, x, source):
        mx = self._mx

        def leaky(a, slope=.1):
            return mx.maximum(a, slope * a)

        x = mx.array(x, dtype=mx.float32)
        for i, stride in enumerate(self.strides):
            down = math.prod(self.strides[i+1:])
            noise = self.conv(f'dec.noise_convs.{i}', source, s=down)
            x = self._upsample(leaky(x), i, stride) + mx.array(noise, dtype=mx.float32)
            total = 0
            for j in range(3):
                prefix = f'dec.resblocks.{3*i+j}.'
                h = x
                for k, dilation in enumerate((1, 3, 5)):
                    y = self._residual_conv(prefix+f'convs1.{k}', leaky(h), dilation)
                    h = h + self._residual_conv(prefix+f'convs2.{k}', leaky(y))
                total = total + h
            x = total / 3
            mx.eval(x)
        return np.asarray(leaky(x, .01))

    def render_features(self, phone, hz, seed=440, noise_scale=.42):
        if self._mx is None:
            return super().render_features(phone, hz, seed, noise_scale)
        # Same order, dtypes and generator draws as Tune/yu01.py.
        rng = np.random.default_rng(seed)
        mean, logstd = self.encode(phone, hz)
        z = self.reverse_flow(mean + noise_scale * np.exp(logstd)
                              * rng.standard_normal(mean.shape, dtype=np.float32))
        x = self.conv('dec.conv_pre', z) + self.conv('dec.cond', self.speaker)
        hz = np.repeat(hz, self.hop)
        phase = np.cumsum(hz, dtype=np.float64) * (math.tau / self.sample_rate)
        noise = rng.standard_normal(len(phase))
        src = np.where(hz > 0, .1 * np.sin(phase) + .003 * noise, noise / 30)
        source = np.tanh(self.conv('dec.m_source.l_linear', src.astype('f')[:, None]))
        with self._mx.stream(self._mx.gpu):
            return self._decode(x, source)
