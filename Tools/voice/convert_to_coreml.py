#!/usr/bin/env python3
"""
Convert the Mel-Band RoFormer vocals model (Kim's checkpoint, MIT) from its ONNX weights into a Core ML ML Program.

    bash Tools/voice/convert.sh        # on a Mac: sets everything up, converts, tests and zips

Or by hand:

    python3 convert_to_coreml.py --onnx mel-roformer.fp16.onnx --out MelBandRoformerVocals.mlpackage

Input `spec` and output `voice` are float32 [1, 4, 1025, 801] in the order Lre, Lim, Rre, Rim: the STFT of 352,800 samples of
44.1 kHz stereo (n_fft 2048, hop 441, periodic Hann, reflect padding). The STFT and overlap-add belong to the caller.

The weights are read from the ONNX file, so the converted model holds the same numbers. The network below is written again for
tracing: real arithmetic, fixed shapes, and the same attention chunks as the ONNX graph (which keeps memory low).
"""

from __future__ import annotations

import argparse
import json
import math
import platform
import re
import statistics
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

import numpy as np

SAMPLE_RATE, N_FFT, HOP, SEGMENT = 44100, 2048, 441, 352800
FRAMES, BINS, BANDS = 801, 1025, 60
SHAPE = (1, 4, BINS, FRAMES)
TIME_CHUNKS = [4] * 15              # bands per time-attention batch
FREQ_CHUNKS = [269, 269, 263]       # frames per frequency-attention batch
DEPTH, HEADS, DIM_HEAD, DIM = 6, 8, 64, 384
INPUT_NAME, OUTPUT_NAME = "spec", "voice"
MIN_SNR_DB = 50.0
VERSION = "kim-vocals-1"


# MARK: - Weights

def read_weights(path: str) -> dict:
    """Collects the initialisers in the order the graph first uses them."""
    import onnx
    from onnx import numpy_helper

    graph = onnx.load(path).graph
    init = {i.name: i for i in graph.initializer}
    alias = {n.output[0]: n.input[0] for n in graph.node if n.op_type == "Cast" and n.input[0] in init}
    used: dict = {"MatMul": {}, "Add": {}, "Mul": {}}
    gathers: dict = {}
    for node in graph.node:
        for x in node.input:
            name = alias.get(x, x)
            if name not in init:
                continue
            if node.op_type in used:
                used[node.op_type].setdefault(name, None)
            elif node.op_type == "Gather" and len(init[name].dims) > 0:
                gathers.setdefault(name, None)

    def array(name):
        return np.array(numpy_helper.to_array(init[name]))

    matmul = [array(n) for n in used["MatMul"]]
    add = [array(n) for n in used["Add"] if len(init[n].dims) > 0 and n in init]
    mul = [array(n) for n in used["Mul"] if len(init[n].dims) > 0]
    index = [array(n) for n in gathers]

    rotation = [m for m in matmul if m.shape == (DIM_HEAD, DIM_HEAD)]
    matmul = [m for m in matmul if m.shape != (DIM_HEAD, DIM_HEAD)]
    layers = 2 * DEPTH
    groups = (len(matmul) - 4 * layers) // 4
    gammas = [m for m in mul if m.shape == (DIM,)]
    tables = [m for m in mul if m.ndim == 2 and m.shape[1] == DIM_HEAD]
    scale = [m for m in mul if m.shape == (4 * BINS,)]
    counts = (len(rotation), groups, len(add), len(gammas), len(tables), len(scale), len(index))
    expected = (1, 10, 4 * groups + 3 * layers, layers, 4, 1, groups + 2)
    if counts != expected:
        raise SystemExit(f"unexpected ONNX graph: found {counts}, expected {expected}. Is this the right file?")

    w = {"rotation": rotation[0], "time_cos": tables[0], "time_sin": tables[1], "freq_cos": tables[2],
         "freq_sin": tables[3], "average": scale[0], "band_index": index[:groups],
         "out_a": index[groups], "out_b": index[groups + 1], "bands": [], "layers": [], "masks": []}
    for g in range(groups):
        w["bands"].append((matmul[g], add[g]))
    for i in range(layers):
        qkv, out, ff_in, ff_out = matmul[groups + 4 * i: groups + 4 * i + 4]
        gate, ff_in_bias, ff_out_bias = add[groups + 3 * i: groups + 3 * i + 3]
        w["layers"].append((qkv, gate, out, ff_in, ff_in_bias, ff_out, ff_out_bias, gammas[i]))
    first_m, first_a = groups + 4 * layers, groups + 3 * layers
    for g in range(groups):
        m, a = matmul[first_m + 3 * g: first_m + 3 * g + 3], add[first_a + 3 * g: first_a + 3 * g + 3]
        w["masks"].append(tuple(v for pair in zip(m, a) for v in pair))
    return w


# MARK: - Model

def build_model(weights: dict):
    import torch
    import torch.nn as nn
    import torch.nn.functional as F

    def tensor(a):
        a = np.asarray(a)
        return torch.from_numpy(a.astype(np.int64 if a.dtype.kind == "i" else np.float32))

    class Store(nn.Module):
        def __init__(self, arrays):
            super().__init__()
            self.n = len(arrays)
            for i, a in enumerate(arrays):
                self.register_buffer(f"w{i}", tensor(a))

        def all(self):
            return [getattr(self, f"w{i}") for i in range(self.n)]

    def norm(x):
        return F.normalize(x, dim=-1, eps=1e-12)

    class Block(nn.Module):
        """Attention with rotary embedding and output gates, then feed-forward, then the closing norm."""

        def __init__(self, arrays, rotation, cos, sin, chunks, length):
            super().__init__()
            self.weights = Store(arrays)
            self.register_buffer("rotation", tensor(rotation))
            self.register_buffer("cos", tensor(cos))
            self.register_buffer("sin", tensor(sin))
            self.chunks, self.length = chunks, length

        def rotate(self, x):
            return x * self.cos + torch.matmul(x, self.rotation) * self.sin

        def one(self, x, batch):
            qkv, gate_bias, out, ff_in, ff_in_bias, ff_out, ff_out_bias, gamma = self.weights.all()
            y = torch.matmul(norm(x), qkv)
            shape = (batch, self.length, HEADS, DIM_HEAD)
            q = y[:, :, 0:512].reshape(shape).permute(0, 2, 1, 3)
            k = y[:, :, 512:1024].reshape(shape).permute(0, 2, 1, 3)
            v = y[:, :, 1024:1536].reshape(shape).permute(0, 2, 1, 3)
            gates = torch.sigmoid(y[:, :, 1536:1544] + gate_bias)
            attention = torch.softmax(torch.matmul(self.rotate(q), self.rotate(k).transpose(-1, -2)), dim=-1)
            h = torch.matmul(attention, v) * gates.permute(0, 2, 1).unsqueeze(3)
            h = h.permute(0, 2, 1, 3).reshape(batch, self.length, HEADS * DIM_HEAD)
            x = torch.matmul(h, out) + x
            h = F.gelu(torch.matmul(norm(x), ff_in) + ff_in_bias)
            x = torch.matmul(h, ff_out) + ff_out_bias + x
            return norm(x) * gamma

        def forward(self, x):
            done, start = [], 0
            for size in self.chunks:
                done.append(self.one(x[start:start + size], size))
                start += size
            return torch.cat(done, dim=0)

    class Vocals(nn.Module):
        def __init__(self, w):
            super().__init__()
            self.bands = nn.ModuleList(Store([index, weight, bias])
                                       for index, (weight, bias) in zip(w["band_index"], w["bands"]))
            self.sizes = [tuple(index.shape) for index in w["band_index"]]
            self.blocks = nn.ModuleList()
            for i, arrays in enumerate(w["layers"]):
                axis = ("time", TIME_CHUNKS, FRAMES) if i % 2 == 0 else ("freq", FREQ_CHUNKS, BANDS)
                self.blocks.append(Block(arrays, w["rotation"], w[axis[0] + "_cos"], w[axis[0] + "_sin"], axis[1], axis[2]))
            self.masks = nn.ModuleList(Store(arrays) for arrays in w["masks"])
            self.register_buffer("zero", torch.zeros(FRAMES, 1))
            self.register_buffer("out_a", tensor(w["out_a"]))
            self.register_buffer("out_b", tensor(w["out_b"]))
            self.register_buffer("average", tensor(w["average"]))

        def forward(self, spec):
            frames = spec.reshape(2, 2, BINS, FRAMES).permute(3, 2, 0, 1).reshape(FRAMES, 4 * BINS)
            padded = torch.cat([frames, self.zero], dim=1)

            parts = []
            for store, (count, width) in zip(self.bands, self.sizes):
                index, weight, bias = store.all()
                x = padded.index_select(1, index.reshape(-1)).reshape(FRAMES, count, width).permute(1, 0, 2)
                parts.append(torch.matmul(norm(x), weight) + bias)
            x = torch.cat(parts, dim=0)                      # (bands, frames, dim)

            for i, block in enumerate(self.blocks):
                x = block(x).permute(1, 0, 2)                # alternates (bands, frames) and (frames, bands)

            parts, start = [], 0
            for store, (count, width) in zip(self.masks, self.sizes):
                w1, b1, w2, b2, w3, b3 = store.all()
                h = torch.tanh(torch.matmul(x[start:start + count], w1) + b1)
                h = torch.tanh(torch.matmul(h, w2) + b2)
                h = torch.matmul(h, w3) + b3
                h = h[:, :, 0:width] * torch.sigmoid(h[:, :, width:2 * width])
                parts.append(h.permute(1, 0, 2).reshape(FRAMES, count * width))
                start += count

            mask = torch.cat(parts + [self.zero], dim=1)
            mask = (mask.index_select(1, self.out_a) + mask.index_select(1, self.out_b)) * self.average
            z = frames.reshape(FRAMES, BINS, 2, 2)
            m = mask.reshape(FRAMES, BINS, 2, 2)
            re = z[:, :, :, 0] * m[:, :, :, 0] - z[:, :, :, 1] * m[:, :, :, 1]
            im = z[:, :, :, 0] * m[:, :, :, 1] + z[:, :, :, 1] * m[:, :, :, 0]
            return torch.stack([re, im], dim=3).permute(2, 3, 1, 0).reshape(1, 4, BINS, FRAMES)

    return Vocals(weights).eval()


def trace_model(model, example):
    import torch
    with torch.no_grad():
        return torch.jit.trace(model, torch.from_numpy(example), check_trace=False)


def to_mil(traced, **options):
    import coremltools as ct

    def half(op):
        # The norms stay in float32: in float16 their 1e-12 floor becomes zero (NaN on silence) and the sum of squares overflows.
        return op.op_type not in ("reduce_l2_norm", "maximum", "tile", "real_div")

    return ct.convert(
        traced,
        source="pytorch",
        inputs=[ct.TensorType(name=INPUT_NAME, shape=SHAPE, dtype=np.float32)],
        outputs=[ct.TensorType(name=OUTPUT_NAME, dtype=np.float32)],
        compute_precision=options.pop("precision", None) or ct.transform.FP16ComputePrecision(op_selector=half),
        minimum_deployment_target=ct.target.macOS13,
        **options,
    )


# MARK: - Test windows

def stft(x: np.ndarray) -> np.ndarray:
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(N_FFT) / N_FFT)
    padded = np.pad(x, ((0, 0), (N_FFT // 2, N_FFT // 2)), mode="reflect")
    frames = np.lib.stride_tricks.sliding_window_view(padded, N_FFT, axis=1)[:, ::HOP]
    s = np.fft.rfft(frames * window, axis=-1).transpose(0, 2, 1)
    return np.stack([s[0].real, s[0].imag, s[1].real, s[1].imag])[None].astype(np.float32)


def speech(folder: Path) -> np.ndarray:
    """A spoken voice from the system's own synthesiser, so that there is something to separate."""
    out = folder / "say.wav"
    text = ("The night is long and the river is wide, and we are singing all the way home. "
            "One, two, three, four. Carry the light over the hill, and call my name again.")
    subprocess.run(["/usr/bin/say", "-o", str(out), "--data-format=LEI16@44100", text], check=True)
    with wave.open(str(out), "rb") as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype="<i2").reshape(-1, f.getnchannels())[:, 0] / 32768.0
    if samples.size < SAMPLE_RATE:
        raise SystemExit("the system voice produced no audio; pass --windows with real input instead")
    return np.resize(samples, SEGMENT)


def test_windows(folder: Path) -> dict:
    t = np.arange(SEGMENT) / SAMPLE_RATE
    voice = speech(folder)
    rng = np.random.default_rng(0)
    music = np.zeros((2, SEGMENT))
    for k, hz in enumerate((110.0, 164.81, 220.0, 277.18, 329.63)):
        for harmonic in range(1, 6):
            music[k % 2] += np.sin(2 * np.pi * hz * harmonic * t + k) / harmonic
    music *= 0.05
    music += 0.3 * rng.standard_normal((2, SEGMENT)) * np.exp(-((t % 0.5) * 30))
    loud = voice[None] * 0.7 + music
    loud = 0.9 * loud / np.abs(loud).max()
    gap = loud.copy()
    gap[:, SEGMENT // 4: 3 * SEGMENT // 4] = 0
    return {"loud": stft(loud), "quiet": stft(loud * 0.01), "silent_part": stft(gap), "silence": np.zeros(SHAPE, np.float32)}


def snr_db(reference: np.ndarray, test: np.ndarray) -> float:
    reference, test = reference.astype(np.float64), test.astype(np.float64)
    error = np.sum((reference - test) ** 2)
    signal = np.sum(reference ** 2)
    if error == 0:
        return float("inf")
    return 10 * math.log10(signal / error) if signal > 0 else float("-inf")


# MARK: - Stages (each in its own process, so load time and memory are measured cleanly)

def stage_reference(args) -> None:
    import onnxruntime as ort
    import torch

    windows = dict(np.load(args.windows)) if args.windows else test_windows(Path(args.work))
    np.savez(Path(args.work) / "windows.npz", **windows)
    session = ort.InferenceSession(args.onnx, providers=["CPUExecutionProvider"])
    reference = {name: session.run(None, {"mix_spec": spec})[0] for name, spec in windows.items()}
    np.savez(Path(args.work) / "reference.npz", **reference)
    del session

    model = build_model(read_weights(args.onnx))
    for name, spec in windows.items():
        with torch.no_grad():
            got = model(torch.from_numpy(spec)).numpy()
        if not np.any(spec):
            if not np.all(np.isfinite(got)) or np.abs(got).max() > 1e-6:
                raise SystemExit(f"PyTorch vs ONNX, {name}: output is not silent")
            continue
        level = 10 * math.log10(np.sum(reference[name].astype(np.float64) ** 2) / np.sum(spec.astype(np.float64) ** 2))
        value = snr_db(reference[name], got)
        print(f"PyTorch vs ONNX, {name}: {value:.1f} dB SNR (voice is {level:.1f} dB relative to the mix)")
        if value < 60:
            raise SystemExit("the PyTorch network does not match the ONNX file")


def stage_predict(args) -> None:
    import coremltools as ct

    units = ct.ComputeUnit.CPU_AND_GPU if args.units == "gpu" else ct.ComputeUnit.CPU_ONLY
    windows = dict(np.load(Path(args.work) / "windows.npz"))
    start = time.perf_counter()
    model = ct.models.MLModel(args.out, compute_units=units)
    load = time.perf_counter() - start
    start = time.perf_counter()
    model.predict({INPUT_NAME: windows["loud"]})
    first = time.perf_counter() - start
    times, outputs = [], {}
    for name, spec in windows.items():
        start = time.perf_counter()
        outputs[name] = np.asarray(model.predict({INPUT_NAME: spec})[OUTPUT_NAME], dtype=np.float32)
        times.append(time.perf_counter() - start)
    np.savez(Path(args.work) / f"coreml-{args.units}.npz", **outputs)
    timing = {"load": load, "first": first, "window": statistics.median(times)}
    (Path(args.work) / f"timing-{args.units}.json").write_text(json.dumps(timing))


def run_stage(args, stage: str, units: str = "") -> str:
    """Runs one stage in a new process and returns its peak memory as text."""
    command = [sys.executable, "-I", str(Path(__file__).resolve()), "--stage", stage, "--onnx", args.onnx,
               "--out", args.out, "--work", args.work]
    if units:
        command += ["--units", units]
    if args.windows:
        command += ["--windows", args.windows]
    memory = Path(args.work) / "memory.txt"
    if platform.system() == "Darwin":
        command = ["/usr/bin/time", "-l", "-o", str(memory)] + command
    sys.stdout.flush()
    subprocess.run(command, check=True)
    if platform.system() != "Darwin":
        return "not measured"
    text = memory.read_text()
    match = re.search(r"(\d+)\s+peak memory footprint", text) or re.search(r"(\d+)\s+maximum resident set size", text)
    return f"{int(match.group(1)) / 1e9:.2f} GB" if match else "not reported"


def verify(args) -> int:
    reference = dict(np.load(Path(args.work) / "reference.npz"))
    failures = []
    for units, label in (("gpu", "CPU+GPU"), ("cpu", "CPU only")):
        peak = run_stage(args, "predict", units)
        outputs = dict(np.load(Path(args.work) / f"coreml-{units}.npz"))
        timing = json.loads((Path(args.work) / f"timing-{units}.json").read_text())
        print(f"{label}: first load {timing['load']:.1f} s, first window {timing['first']:.2f} s, "
              f"then {timing['window']:.2f} s per window of {SEGMENT / SAMPLE_RATE:.1f} s, peak memory {peak}")
        for name, expected in reference.items():
            got = outputs[name]
            if not np.all(np.isfinite(got)):
                failures.append(f"{label}, {name}: NaN or infinity in the output")
                continue
            if not np.any(expected) or name == "silence":
                print(f"  {name}: largest output {np.abs(got).max():.2e}")
                if np.abs(got).max() > 1e-4:
                    failures.append(f"{label}, {name}: silence does not stay silent")
                continue
            value = snr_db(expected, got)
            print(f"  {name}: {value:.1f} dB SNR against ONNX")
            if units == "gpu" and value < MIN_SNR_DB:
                failures.append(f"{label}, {name}: {value:.1f} dB is under {MIN_SNR_DB:.0f} dB")
    for line in failures:
        print(f"FAILED: {line}", file=sys.stderr)
    if failures:
        print("To see whether float16 is the cause, run again with --fp32.", file=sys.stderr)
    return 1 if failures else 0


def convert(args) -> int:
    import coremltools as ct
    import torch

    torch.manual_seed(0)
    print("reading weights and tracing")
    model = build_model(read_weights(args.onnx))
    traced = trace_model(model, np.zeros(SHAPE, np.float32))
    del model
    print("converting")
    mlmodel = to_mil(traced, convert_to="mlprogram", skip_model_load=True,
                     precision=ct.precision.FLOAT32 if args.fp32 else None)
    mlmodel.short_description = "Mel-Band RoFormer vocal separation: mix spectrogram in, voice spectrogram out"
    mlmodel.author = "Kimberley Jensen (vocals checkpoint), Phil Wang (model code)"
    mlmodel.license = "MIT"
    mlmodel.version = VERSION
    mlmodel.input_description[INPUT_NAME] = "Mix STFT [1, 4, 1025, 801]: left real, left imaginary, right real, right imaginary"
    mlmodel.output_description[OUTPUT_NAME] = "Voice STFT in the same layout"
    for key, value in {"sampleRate": SAMPLE_RATE, "fftSize": N_FFT, "hop": HOP, "samples": SEGMENT}.items():
        mlmodel.user_defined_metadata["com.aureon." + key] = str(value)
    mlmodel.save(args.out)
    print(f"saved {args.out}")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--onnx", required=True, help="mel-roformer.fp16.onnx")
    p.add_argument("--out", required=True, help="output .mlpackage")
    p.add_argument("--work", default="", help="folder for test files (default: a temporary one)")
    p.add_argument("--windows", help="npz of real input spectrograms to test with, one [1,4,1025,801] array named 'loud' and any others")
    p.add_argument("--fp32", action="store_true", help="float32 compute, to diagnose a failed accuracy test")
    p.add_argument("--stage", choices=["reference", "predict"], help=argparse.SUPPRESS)
    p.add_argument("--units", choices=["gpu", "cpu"], help=argparse.SUPPRESS)
    args = p.parse_args()
    if not args.out.endswith(".mlpackage"):
        sys.exit("--out must end in .mlpackage")
    if args.stage:
        {"reference": stage_reference, "predict": stage_predict}[args.stage](args)
        return 0
    if platform.system() != "Darwin":
        return convert(args)
    with tempfile.TemporaryDirectory() as folder:
        args.work = args.work or folder
        Path(args.work).mkdir(parents=True, exist_ok=True)
        print("comparing PyTorch with ONNX and making the reference output")
        run_stage(args, "reference")
        convert(args)
        return verify(args)


if __name__ == "__main__":
    sys.exit(main())
