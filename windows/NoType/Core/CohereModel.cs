using System.IO;
using System.Text;
using Microsoft.ML.OnnxRuntime;

namespace NoType.Core;

/// <summary>
/// 在本机跑 Cohere Transcribe 2 Nano（sherpa-onnx 官方导出的 int8 ONNX）。
/// 流程与 sherpa-onnx scripts/cohere_transcribe/v2/test_onnx.py 一致：128 维梅尔特征 → 编码器 → 逐字贪心解码。
/// </summary>
public sealed class CohereModel : IDisposable
{
    private const int Eos = 3;
    private readonly InferenceSession _enc, _dec;
    private readonly string[] _tokens;
    private readonly Dictionary<string, int> _ids;
    private readonly long[] _cacheShape;
    private readonly RunOptions _run = new();

    public CohereModel(string dir, int threads = 0)
    {
        // 物理核数通常是逻辑核的一半，开太多线程反而慢
        if (threads <= 0) threads = Math.Clamp(Environment.ProcessorCount / 2, 2, 8);
        using var o = new SessionOptions { IntraOpNumThreads = threads, LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR };
        // 没有 VNNI 指令的老 CPU 跑 int8 会溢出丢精度，开了这个就不会（慢一点）
        o.AddSessionConfigEntry("session.x64quantprecision", "1");
        _enc = new InferenceSession(Path.Combine(dir, "cohere-encoder.int8.onnx"), o);
        _dec = new InferenceSession(Path.Combine(dir, "cohere-decoder.int8.onnx"), o);
        _cacheShape = _dec.InputMetadata["in_n_layer_self_k_cache"].Dimensions.Select(d => d > 0 ? (long)d : 1).ToArray();
        _ids = [];
        foreach (var line in File.ReadLines(Path.Combine(dir, "tokens.txt"), Encoding.UTF8))
        {
            var i = line.LastIndexOf(' ');
            if (i >= 0) _ids[line[..i]] = int.Parse(line[(i + 1)..]);
        }
        _tokens = new string[_ids.Values.Max() + 1];
        foreach (var (t, i) in _ids) _tokens[i] = t;
    }

    /// <param name="samples">16 kHz 单声道</param>
    public string Transcribe(float[] samples, string language = "zh", bool clean = false, CancellationToken ct = default)
    {
        var sb = new StringBuilder();
        // 长录音在安静处切开，每段不超过 33 秒
        foreach (var (start, len) in Split(samples))
        {
            ct.ThrowIfCancellationRequested();
            if (len < 3200 || Silent(samples.AsSpan(start, len))) continue;   // 模型对着静音会编出句子来
            var t = Decode(samples.AsSpan(start, len), language, clean, ct).Trim();
            if (t.Length == 0) continue;
            if (sb.Length > 0 && language is not ("zh" or "ja")) sb.Append(' ');
            sb.Append(t);
        }
        return sb.ToString();
    }

    /// 最响的 0.1 秒都没有人声该有的音量
    private static bool Silent(ReadOnlySpan<float> s)
    {
        for (var i = 0; i < s.Length; i += 1600)
        {
            double e = 0; var w = s.Slice(i, Math.Min(1600, s.Length - i));
            foreach (var v in w) e += v * v;
            if (Math.Sqrt(e / w.Length) > 0.0015) return false;
        }
        return true;
    }

    private static IEnumerable<(int, int)> Split(float[] s)
    {
        const int sr = 16000, max = 33 * sr, min = 16 * sr, win = sr / 10;
        var at = 0;
        while (s.Length - at > max)
        {
            int best = at + max; var low = double.MaxValue;
            for (var i = at + min; i + win * 3 <= at + max; i += win)
            {
                double e = 0;
                for (var k = i; k < i + win * 3; k += 4) e += s[k] * s[k];
                if (e <= low) { low = e; best = i + win * 3 / 2; }
            }
            yield return (at, best - at);
            at = best;
        }
        yield return (at, s.Length - at);
    }

    private string Decode(ReadOnlySpan<float> audio, string lang, bool clean, CancellationToken ct)
    {
        var mel = Mel.Compute(audio, out var frames);
        if (frames == 0) return "";
        using var melV = OrtValue.CreateTensorValueFromMemory(mel, [1, Mel.Bins, frames]);
        using var cross = _enc.Run(_run, ["mel"], [melV], ["n_layer_cross_k", "n_layer_cross_v"]);

        long[] prompt = [_ids["▁"], _ids["<|startofcontext|>"], _ids["<|startoftranscript|>"], _ids["<|pnc|>"],
                         _ids[clean ? "<|clean|>" : "<|verbatim|>"], _ids.GetValueOrDefault($"<|{lang}|>", _ids["<|zh|>"])];
        var size = _cacheShape.Aggregate(1L, (a, b) => a * b);
        var k = OrtValue.CreateTensorValueFromMemory(new float[size], _cacheShape);
        var v = OrtValue.CreateTensorValueFromMemory(new float[size], _cacheShape);
        IDisposable? owner = null;
        var ids = new List<int>();
        var budget = Math.Min(Math.Max(32, (int)(frames / 100.0 * 12)), (int)_cacheShape[3] - prompt.Length);
        var input = prompt;
        long offset = 0;
        try
        {
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                using var tok = OrtValue.CreateTensorValueFromMemory(input, [1, input.Length]);
                using var off = OrtValue.CreateTensorValueFromMemory(new[] { offset }, []);
                var r = _dec.Run(_run, ["tokens", "in_n_layer_self_k_cache", "in_n_layer_self_v_cache", "n_layer_cross_k", "n_layer_cross_v", "offset"],
                    [tok, k, v, cross[0], cross[1], off], ["logits", "out_n_layer_self_k_cache", "out_n_layer_self_v_cache"]);
                if (owner is null) { k.Dispose(); v.Dispose(); } else owner.Dispose();
                owner = r; k = r[1]; v = r[2];   // 上一步的输出直接当下一步的输入，不复制

                var logits = r[0].GetTensorDataAsSpan<float>();
                var vocab = logits.Length / input.Length;
                var next = System.Numerics.Tensors.TensorPrimitives.IndexOfMax(logits[^vocab..]);
                if (next == Eos || ids.Count >= budget) break;
                ids.Add(next);
                offset += input.Length;
                input = [next];
                if (Looping(ids)) break;
            }
        }
        finally { owner?.Dispose(); }
        return Text(ids);
    }

    /// 静音或噪音时模型偶尔会重复同一串字，发现就停
    private static bool Looping(List<int> ids)
    {
        for (var n = 1; n <= 8; n++)
        {
            var need = n == 1 ? 8 : 4;
            if (ids.Count < n * need) continue;
            var same = true;
            for (var i = 1; same && i < n * (need - 1) + 1; i++) same = ids[^i] == ids[^(i + n)];
            if (same) return true;
        }
        return false;
    }

    private string Text(List<int> ids)
    {
        var buf = new List<byte>();
        foreach (var i in ids)
        {
            var t = _tokens[i] ?? "";
            if (t.StartsWith("<|") && t.EndsWith("|>")) continue;
            // <0xE4> 这样的词是单个 UTF-8 字节
            if (t.Length == 6 && t.StartsWith("<0x") && t[5] == '>') buf.Add(Convert.ToByte(t.Substring(3, 2), 16));
            else buf.AddRange(Encoding.UTF8.GetBytes(t));
        }
        return Encoding.UTF8.GetString(buf.ToArray()).Replace('▁', ' ');
    }

    public void Dispose() { _enc.Dispose(); _dec.Dispose(); _run.Dispose(); }
}

/// <summary>128 维对数梅尔特征，参数与 sherpa-onnx 一致（25ms 窗、10ms 步、librosa 滤波器、按维归一化）</summary>
public static class Mel
{
    public const int Bins = 128;
    private const int Win = 400, Hop = 160, Fft = 512;
    private static readonly float[] Window = Enumerable.Range(0, Win).Select(i => (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / (Win - 1)))).ToArray();
    private static readonly (int start, float[] w)[] Filters = Build();

    /// <returns>按 [频带, 帧] 排列</returns>
    public static float[] Compute(ReadOnlySpan<float> x, out int frames)
    {
        var n = x.Length;
        var count = frames = (n + Hop / 2) / Hop;
        if (count == 0) return [];
        var audio = x.ToArray();
        var outp = new float[Bins * count];
        Parallel.For(0, count, () => (new double[Fft], new double[Fft]), (f, _, buf) =>
        {
            var (re, im) = buf;
            Array.Clear(re); Array.Clear(im);
            var s = Hop * f + Hop / 2 - Win / 2;
            for (var i = 0; i < Win; i++)
            {
                var j = s + i;   // 两头用镜像补齐
                while (j < 0 || j >= n) j = j < 0 ? -j - 1 : 2 * n - 1 - j;
                re[i] = audio[j];
            }
            for (var i = Win - 1; i > 0; i--) re[i] -= 0.97 * re[i - 1];
            re[0] -= 0.97 * re[0];
            for (var i = 0; i < Win; i++) re[i] *= Window[i];
            Transform(re, im);
            for (var b = 0; b < Bins; b++)
            {
                var (st, w) = Filters[b];
                double e = 0;
                for (var k = 0; k < w.Length; k++) e += w[k] * (re[st + k] * re[st + k] + im[st + k] * im[st + k]);
                outp[b * count + f] = (float)Math.Log(e + 5.9604645e-8);
            }
            return buf;
        }, _ => { });
        for (var b = 0; b < Bins; b++)
        {
            var row = outp.AsSpan(b * count, count);
            double mean = 0, var = 0;
            foreach (var v in row) mean += v;
            mean /= count;
            foreach (var v in row) var += (v - mean) * (v - mean);
            var sd = Math.Sqrt(var / count) + 1e-5;
            for (var i = 0; i < count; i++) row[i] = (float)((row[i] - mean) / sd);
        }
        return outp;
    }

    private static double HzToMel(double f) => f < 1000 ? f * 3 / 200 : 15 + Math.Log(f / 1000) * 27 / Math.Log(6.4);
    private static double MelToHz(double m) => m < 15 ? m * 200 / 3 : 1000 * Math.Exp((m - 15) * Math.Log(6.4) / 27);

    private static (int, float[])[] Build()
    {
        var top = HzToMel(7600);   // 与 sherpa-onnx 实际取值一致（8000 - 400）
        var hz = Enumerable.Range(0, Bins + 2).Select(i => MelToHz(top * i / (Bins + 1))).ToArray();
        var r = new (int, float[])[Bins];
        for (var b = 0; b < Bins; b++)
        {
            double l = hz[b], c = hz[b + 1], h = hz[b + 2];
            var list = new List<float>(); var start = -1;
            for (var k = 0; k <= Fft / 2; k++)
            {
                var f = k * 16000.0 / Fft;
                var w = Math.Min((f - l) / (c - l), (h - f) / (h - c));
                if (w <= 0) { if (start >= 0) break; continue; }
                if (start < 0) start = k;
                list.Add((float)(w * 2 / (h - l)));
            }
            r[b] = (Math.Max(0, start), list.ToArray());
        }
        return r;
    }

    private static void Transform(double[] re, double[] im)
    {
        for (int i = 1, j = 0; i < Fft; i++)
        {
            var bit = Fft >> 1;
            for (; (j & bit) != 0; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) { (re[i], re[j]) = (re[j], re[i]); (im[i], im[j]) = (im[j], im[i]); }
        }
        for (var len = 2; len <= Fft; len <<= 1)
        {
            var ang = -2 * Math.PI / len;
            double wr = Math.Cos(ang), wi = Math.Sin(ang);
            for (var i = 0; i < Fft; i += len)
            {
                double cr = 1, ci = 0;
                for (var k = 0; k < len / 2; k++)
                {
                    int a = i + k, b = a + len / 2;
                    double tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
                    re[b] = re[a] - tr; im[b] = im[a] - ti;
                    re[a] += tr; im[a] += ti;
                    (cr, ci) = (cr * wr - ci * wi, cr * wi + ci * wr);
                }
            }
        }
    }
}
