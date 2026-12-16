using System.IO;
using System.Media;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace NoType.Core;

/// <summary>录音：16 kHz 单声道 16 位</summary>
public sealed class Recorder
{
    private WaveInEvent? _in;
    private readonly MemoryStream _pcm = new();
    private readonly object _gate = new();
    public event Action<float>? Level;
    private float _peak;

    public static List<(int id, string name)> Devices()
    {
        var l = new List<(int, string)>();
        for (var i = 0; i < WaveInEvent.DeviceCount; i++) l.Add((i, WaveInEvent.GetCapabilities(i).ProductName));
        return l;
    }

    public double Seconds { get { lock (_gate) return _pcm.Length / 32000.0; } }

    public void Start(int device)
    {
        Close();
        lock (_gate) { _pcm.SetLength(0); _peak = 0; }
        if (WaveInEvent.DeviceCount == 0) throw new UserError("没找到麦克风");
        if (device >= WaveInEvent.DeviceCount) device = -1;
        var w = new WaveInEvent { DeviceNumber = device, WaveFormat = new WaveFormat(16000, 16, 1), BufferMilliseconds = 40, NumberOfBuffers = 4 };
        w.DataAvailable += (_, e) =>
        {
            double sum = 0; var n = e.BytesRecorded / 2;
            for (var i = 0; i < n; i++) { var v = BitConverter.ToInt16(e.Buffer, i * 2) / 32768.0; sum += v * v; }
            var rms = n == 0 ? 0 : (float)Math.Sqrt(sum / n);
            lock (_gate) { _pcm.Write(e.Buffer, 0, e.BytesRecorded); _peak = Math.Max(_peak, rms); }
            Level?.Invoke(rms);
        };
        try { w.StartRecording(); }
        catch (Exception e) { w.Dispose(); throw new UserError("麦克风打不开，到「设置 › 隐私 › 麦克风」里允许桌面应用使用：" + e.Message); }
        _in = w;
    }

    public (byte[] pcm, double seconds, float peak) Stop()
    {
        Close();
        lock (_gate) return (_pcm.ToArray(), _pcm.Length / 32000.0, _peak);
    }

    private void Close()
    {
        var w = _in; _in = null;
        if (w is null) return;
        try { w.StopRecording(); } catch { }
        w.Dispose();
    }

    public static float[] Floats(byte[] pcm)
    {
        var f = new float[pcm.Length / 2];
        for (var i = 0; i < f.Length; i++) f[i] = BitConverter.ToInt16(pcm, i * 2) / 32768f;
        return f;
    }

    public static byte[] Wav(byte[] pcm)
    {
        using var m = new MemoryStream(); using var b = new BinaryWriter(m);
        b.Write("RIFF"u8); b.Write(36 + pcm.Length); b.Write("WAVEfmt "u8); b.Write(16); b.Write((short)1); b.Write((short)1);
        b.Write(16000); b.Write(32000); b.Write((short)2); b.Write((short)16); b.Write("data"u8); b.Write(pcm.Length); b.Write(pcm);
        return m.ToArray();
    }

    public static byte[] ReadPcm(string wav)
    {
        using var r = new WaveFileReader(wav);
        var b = new byte[r.Length]; r.ReadExactly(b);
        return b;
    }
}

public static class Sounds
{
    private static void Play(string n)
    {
        if (!Store.Settings.Sounds) return;
        try
        {
            using var s = typeof(Sounds).Assembly.GetManifestResourceStream(n + ".wav")!;
            var m = new MemoryStream(); s.CopyTo(m); m.Position = 0;
            new SoundPlayer(m).Play();
        }
        catch { }
    }
    public static void Start() => Play("crisp_start");
    public static void Stop() => Play("crisp_stop");
    public static void Cancel() => Play("crisp_cancel");
}

/// <summary>说话时把电脑上的其他声音静音，说完恢复</summary>
public static class Speaker
{
    private static MMDevice? _muted;
    public static void Mute()
    {
        try
        {
            using var e = new MMDeviceEnumerator();
            var d = e.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            if (d.AudioEndpointVolume.Mute) { d.Dispose(); return; }
            d.AudioEndpointVolume.Mute = true; _muted = d;
        }
        catch { }                                          // 没有扬声器
    }
    public static void Restore()
    {
        var d = _muted; _muted = null;
        if (d is null) return;
        try { d.AudioEndpointVolume.Mute = false; d.Dispose(); } catch { }
    }
}
