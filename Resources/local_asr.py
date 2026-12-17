#!/usr/bin/env python3
"""
Local Cohere Transcribe 2 Nano (MLX) + CAM++ Voiceprint Filter resident worker for 说写 (ShuoXie).
Speaks newline-delimited JSON on stdin/stdout; all diagnostics go to stderr.
"""

import glob
import json
import os
import sys
import time
import traceback

# Scrub stale/non-existent SSL CA bundle paths that may be inherited from proxy shells
for _cert_var in ("SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "SSL_CERT_DIR", "PIP_CERT"):
    _val = os.environ.get(_cert_var)
    if _val and not os.path.exists(_val):
        os.environ.pop(_cert_var, None)

# Avoid hf-xet stalls on some networks and disable noisy tokenizer warnings
os.environ.setdefault("HF_HUB_DISABLE_XET", "1")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")

# Reserve real stdout exclusively for JSON-lines protocol
PROTOCOL_OUT = sys.stdout
sys.stdout = sys.stderr


def send(obj: dict) -> None:
    line = json.dumps(obj, ensure_ascii=False)
    PROTOCOL_OUT.write(line + "\n")
    PROTOCOL_OUT.flush()


def emit_status(state: str, model: str = "", message: str = "") -> None:
    send({"event": "status", "state": state, "model": model, "message": message})


CACHE_LIMIT = 512 * 1024 * 1024


def release_cache() -> None:
    """一句话处理完就把显存还给系统，不等下一句。"""
    mx = sys.modules.get("mlx.core")
    if mx is not None:
        mx.clear_cache()


class VoiceprintFilter:
    """Silero VAD + 3D-Speaker CAM++ local speaker verification filter."""

    def __init__(self) -> None:
        self._extractor = None
        self._vad = None
        self._vad_window = 512
        self._vad_model_path = ""
        self._cached_vp_path = ""
        self._cached_vp_mtime = 0.0
        self._cached_vp_vec = None

    def _models_dir(self) -> str:
        data_dir = os.environ.get("SHUOXIE_DATA") or os.path.expanduser(
            "~/Library/Application Support/ShuoXie"
        )
        return os.path.join(data_dir, "models")

    def _ensure_loaded(self) -> bool:
        if self._extractor is not None and self._vad is not None:
            return True
        models_dir = self._models_dir()
        sv_path = os.path.join(models_dir, "campplus_sv_zh_en.onnx")
        vad_path = os.path.join(models_dir, "silero_vad.onnx")
        if not (os.path.isfile(sv_path) and os.path.isfile(vad_path)):
            return False
        import sherpa_onnx

        cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(
            model=sv_path,
            num_threads=4,
            debug=False,
            provider="cpu",
        )
        self._extractor = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
        self._vad_model_path = vad_path

        vad_cfg = sherpa_onnx.VadModelConfig()
        vad_cfg.silero_vad.model = vad_path
        vad_cfg.silero_vad.threshold = 0.45
        vad_cfg.silero_vad.min_silence_duration = 0.30
        vad_cfg.silero_vad.min_speech_duration = 0.25
        vad_cfg.silero_vad.max_speech_duration = 6.5
        vad_cfg.sample_rate = 16000
        self._vad_window = vad_cfg.silero_vad.window_size
        self._vad = sherpa_onnx.VoiceActivityDetector(vad_cfg, buffer_size_in_seconds=90)
        return True

    def _load_wav_16k(self, path: str):
        import numpy as np
        import soundfile as sf

        samples, sr = sf.read(path, dtype="float32")
        if samples.ndim > 1:
            samples = samples.mean(axis=1)
        if sr != 16000 and len(samples) > 0:
            from scipy.signal import resample_poly
            from math import gcd

            g = gcd(sr, 16000)
            samples = resample_poly(samples, 16000 // g, sr // g).astype(np.float32)
        return np.ascontiguousarray(samples, dtype=np.float32)

    def _segment_speech(self, samples, max_speech_sec: float = 6.5):
        import numpy as np

        vad = self._vad
        vad.reset()
        win = self._vad_window
        segments = []
        n = len(samples)
        for i in range(0, n, win):
            chunk = samples[i : i + win]
            if len(chunk) < win:
                chunk = np.pad(chunk, (0, win - len(chunk)))
            vad.accept_waveform(chunk)
            while not vad.empty():
                seg = vad.front
                segments.append((seg.start, seg.start + len(seg.samples)))
                vad.pop()
        vad.flush()
        while not vad.empty():
            seg = vad.front
            segments.append((seg.start, seg.start + len(seg.samples)))
            vad.pop()
        return segments

    def _embed(self, samples):
        import numpy as np

        s = self._extractor.create_stream()
        s.accept_waveform(16000, samples)
        s.input_finished()
        emb = np.array(self._extractor.compute(s), dtype=np.float32)
        norm = float(np.linalg.norm(emb))
        if norm < 1e-8:
            return None
        return emb / norm

    def enroll(self, paths: list[str], save_path: str) -> dict:
        import numpy as np

        if not self._ensure_loaded():
            return {"ok": False, "error": "声纹模型文件缺失（campplus_sv_zh_en.onnx / silero_vad.onnx）"}

        embeddings = []
        total_sec = 0.0
        for p in paths:
            if not p or not os.path.isfile(p):
                continue
            wav = self._load_wav_16k(p)
            segs = self._segment_speech(wav, max_speech_sec=6.0)
            if not segs and len(wav) >= 8000:
                segs = [(0, len(wav))]
            for start, end in segs:
                seg_wav = wav[max(0, start) : min(len(wav), end)]
                if len(seg_wav) < 6400:  # < 0.4s
                    continue
                emb = self._embed(seg_wav)
                if emb is not None:
                    embeddings.append(emb)
                    total_sec += len(seg_wav) / 16000.0

        if not embeddings:
            return {"ok": False, "error": "未检测到清晰人声，请对着麦克风正常说 4~5 秒再试"}

        mean_vec = np.mean(np.stack(embeddings, axis=0), axis=0)
        mean_vec = mean_vec / (np.linalg.norm(mean_vec) + 1e-9)

        os.makedirs(os.path.dirname(save_path), exist_ok=True)
        with open(save_path, "w", encoding="utf-8") as f:
            json.dump(
                {
                    "model": "campplus_sv_zh_en",
                    "dim": int(len(mean_vec)),
                    "segments": len(embeddings),
                    "speech_seconds": round(total_sec, 2),
                    "embedding": [round(float(x), 6) for x in mean_vec.tolist()],
                },
                f,
                ensure_ascii=False,
            )
        self._cached_vp_path = ""
        return {
            "ok": True,
            "segments": len(embeddings),
            "speech_seconds": round(total_sec, 2),
            "dim": int(len(mean_vec)),
        }

    def _load_voiceprint(self, path: str):
        import numpy as np

        if not path or not os.path.isfile(path):
            return None
        mtime = os.path.getmtime(path)
        if self._cached_vp_path == path and self._cached_vp_mtime == mtime and self._cached_vp_vec is not None:
            return self._cached_vp_vec
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        vec = np.array(data.get("embedding", []), dtype=np.float32)
        if vec.size == 0:
            return None
        vec = vec / (np.linalg.norm(vec) + 1e-9)
        self._cached_vp_path = path
        self._cached_vp_mtime = mtime
        self._cached_vp_vec = vec
        return vec

    def filter_audio(self, wav_path: str, voiceprint_path: str, threshold: float = 0.45):
        """Returns (filtered_samples_or_None, kept_count, dropped_count, max_sim)."""
        import numpy as np

        vp = self._load_voiceprint(voiceprint_path)
        if vp is None or not self._ensure_loaded():
            return None, 0, 0, 0.0

        wav = self._load_wav_16k(wav_path)
        if len(wav) < 3200:
            return wav, 1, 0, 1.0

        segs = self._segment_speech(wav, max_speech_sec=3.0)
        if not segs:
            return np.zeros(0, dtype=np.float32), 0, 0, 0.0

        pad = int(0.12 * 16000)
        gap = np.zeros(int(0.15 * 16000), dtype=np.float32)
        kept_chunks = []
        kept = 0
        dropped = 0
        max_sim = -1.0

        for start, end in segs:
            s0 = max(0, start - pad)
            s1 = min(len(wav), end + pad)
            seg_wav = wav[s0:s1]
            emb = self._embed(seg_wav)
            if emb is None:
                continue
            sim = float(np.dot(vp, emb))
            if sim > max_sim:
                max_sim = sim
            # Short single-word segments (< 0.55s) have slightly higher variance; give small margin
            eff_thresh = threshold - 0.07 if (end - start) < int(0.55 * 16000) else threshold
            if sim >= eff_thresh:
                if kept_chunks:
                    kept_chunks.append(gap)
                kept_chunks.append(seg_wav)
                kept += 1
            else:
                dropped += 1

        if not kept_chunks:
            return np.zeros(0, dtype=np.float32), 0, dropped, round(max_sim, 3)

        merged = np.concatenate(kept_chunks, axis=0)
        return merged, kept, dropped, round(max_sim, 3)

    def smart_chunk_long_audio(self, samples, max_chunk_sec: float = 33.0):
        """Split audio > 33s on natural Silero VAD silence pauses instead of mid-syllable energy cuts."""
        sr = 16000
        if len(samples) <= int(max_chunk_sec * sr):
            return [samples]
        if not self._ensure_loaded():
            return [samples]

        segs = self._segment_speech(samples)
        if not segs:
            return [samples]

        chunks = []
        cursor = 0
        total = len(samples)
        while cursor < total:
            if total - cursor <= int(max_chunk_sec * sr):
                chunks.append(samples[cursor:])
                break
            min_cut = cursor + int(16.0 * sr)
            max_cut = cursor + int(max_chunk_sec * sr)
            best_cut = None
            best_gap = -1
            for i in range(len(segs) - 1):
                g0, g1 = segs[i][1], segs[i + 1][0]
                mid = (g0 + g1) // 2
                if min_cut <= mid <= max_cut:
                    gap = g1 - g0
                    # Prefer the latest clear pause (>= 0.25s) or the longest pause in the window
                    if gap >= int(0.25 * sr) or gap > best_gap:
                        best_cut = mid
                        best_gap = gap
            if best_cut is None or best_cut <= cursor:
                best_cut = max_cut
            chunks.append(samples[cursor:best_cut])
            cursor = best_cut
        return chunks


class ASRWorker:
    def __init__(self) -> None:
        self.model = None
        self.model_id = ""
        self.vp = VoiceprintFilter()
        # 最近一次识别的每一段：文字 + 编码后的声音，给候选词打分时直接用，不必重新编码
        self.kept: list = []

    def _decode_keep(self, samples, lang: str, mode: str):
        """和模型自带的 generate 一样逐字解码，但把编码后的声音留下来。"""
        import mlx.core as mx

        m = self.model
        feats, lengths = m._frontend([mx.array(samples)])
        feats = feats.astype(m.model["encoder"].subsampler.layers[0].weight.dtype)
        encoded, valid, _ = m.encode(feats, lengths)
        memory = m.model["decoder"].proj(encoded)
        cache, ids, tokens = m.make_cache(), mx.array([m.prompt_tokens(lang, mode)]), []
        for _ in range(1024):
            nxt = mx.argmax(m.decode(ids, memory, valid, cache)[:, -1], axis=-1)
            t = int(nxt.item())
            if t == m.config.eos_token_id:
                break
            tokens.append(t)
            ids = nxt[:, None]
        text = m._tokenizer.decode(tokens, skip_special_tokens=True).strip()
        return text, memory, valid

    def _can_score(self) -> bool:
        m = self.model
        return all(hasattr(m, a) for a in ("_frontend", "encode", "decode", "prompt_tokens", "make_cache", "_tokenizer")) and "v2" in type(m).__module__

    def score(self, items: list) -> dict:
        """把候选词放回原句，对着录音重新打分。返回每个候选比原来低多少（0 表示一样像）。"""
        import mlx.core as mx
        import numpy as np

        t0 = time.perf_counter()
        out = [None] * len(items)
        for text, memory, valid, lang, mode in self.kept:
            todo = [(i, h, w) for i, (h, w) in enumerate(items) if h and w and h in text and out[i] is None]
            if not todo:
                continue
            m = self.model
            prompt = m.prompt_tokens(lang, mode)
            rows = [m._tokenizer.encode(t, add_special_tokens=False).ids + [m.config.eos_token_id]
                    for t in [text] + [text.replace(h, w) for _, h, w in todo]]
            sums = []
            for b in range(0, len(rows), 8):
                part = rows[b : b + 8]
                width = max(map(len, part))
                ids = mx.array([prompt + r + [0] * (width - len(r)) for r in part])
                k = len(part)
                logits = m.decode(ids[:, :-1], mx.repeat(memory, k, 0), mx.repeat(valid, k, 0), m.make_cache())
                lp = logits[:, len(prompt) - 1 :].astype(mx.float32)
                got = mx.take_along_axis(lp, ids[:, len(prompt) :][..., None], -1)[..., 0] - mx.logsumexp(lp, -1)
                got = np.array(got)
                sums += [float(got[i, : len(r)].sum()) for i, r in enumerate(part)]
            for (i, h, _), s in zip(todo, sums[1:]):
                out[i] = round((s - sums[0]) / max(1, text.count(h)), 2)
        return {"ok": True, "scores": [-99.0 if v is None else v for v in out], "elapsed": round(time.perf_counter() - t0, 3)}

    def _resolve_local_snapshot(self, model_id: str) -> str | None:
        """If the HF model is already cached locally, return its snapshot path for instant 100% offline loading."""
        if os.path.isdir(model_id):
            return model_id
        hub_root = os.environ.get("HF_HUB_CACHE") or os.path.join(
            os.environ.get("HF_HOME") or os.path.expanduser("~/.cache/huggingface"),
            "hub",
        )
        repo_dir = os.path.join(hub_root, "models--" + model_id.replace("/", "--"))
        candidates: list[str] = []
        ref_main = os.path.join(repo_dir, "refs", "main")
        if os.path.isfile(ref_main):
            try:
                rev = open(ref_main, encoding="utf-8").read().strip()
                if rev:
                    candidates.append(os.path.join(repo_dir, "snapshots", rev))
            except Exception:
                pass
        candidates.extend(sorted(glob.glob(os.path.join(repo_dir, "snapshots", "*")), reverse=True))
        for snap in candidates:
            cfg = os.path.join(snap, "config.json")
            weights = glob.glob(os.path.join(snap, "*.safetensors"))
            if os.path.isfile(cfg) and weights and _weights_complete(snap):
                return snap
        return None

    def load_model(self, model_id: str) -> dict:
        if self.model is not None and self.model_id == model_id:
            emit_status("ready", model=model_id, message="本地模型已就绪")
            return {"ok": True, "model": model_id, "cached": True}

        self.unload_model(emit=False)
        local_snap = self._resolve_local_snapshot(model_id)
        emit_status(
            "loading",
            model=model_id,
            message="正在从本地缓存加载模型…" if local_snap else "正在下载并加载本地模型…",
        )
        t0 = time.perf_counter()

        from mlx_audio.stt import load
        import mlx.core as mx
        import numpy as np

        # MLX 默认几乎不限制缓存，每句话长短不同就不断攒新的，几小时能攒到几十 GB
        mx.set_cache_limit(CACHE_LIMIT)

        model = load(local_snap or model_id)
        # Short silent warmup so Metal kernels compile before the first user dictation
        try:
            silence = np.zeros(4000, dtype=np.float32)  # 0.25s @ 16kHz
            _ = model.generate(
                silence,
                sample_rate=16000,
                language="zh",
                transcript_mode="clean",
                word_timestamps=False,
            )
        except Exception:
            pass

        self.model = model
        self.model_id = model_id
        elapsed = round(time.perf_counter() - t0, 2)
        emit_status("ready", model=model_id, message=f"本地模型已就绪（耗时 {elapsed}s）")
        return {"ok": True, "model": model_id, "elapsed": elapsed}

    def unload_model(self, emit: bool = True) -> dict:
        self.model = None
        self.model_id = ""
        self.kept = []
        try:
            import gc
            import mlx.core as mx

            gc.collect()
            mx.clear_cache()
        except Exception:
            pass
        if emit:
            emit_status("stopped", model="", message="本地模型已卸载")
        return {"ok": True}

    def transcribe(
        self,
        path: str,
        model_id: str,
        language: str = "zh",
        transcript_mode: str = "clean",
        voiceprint_path: str = "",
        voiceprint_threshold: float = 0.45,
    ) -> dict:
        if not path or not os.path.exists(path):
            return {"ok": False, "error": f"找不到音频文件：{path}"}
        if self.model is None or (model_id and self.model_id != model_id):
            self.load_model(model_id)

        lang = language if language else "auto"
        mode = transcript_mode if transcript_mode in ("clean", "verbatim") else "clean"
        t0 = time.perf_counter()

        kept_segs = 0
        dropped_segs = 0
        audio_input = path

        if voiceprint_path and os.path.isfile(voiceprint_path):
            filtered, kept_segs, dropped_segs, _ = self.vp.filter_audio(
                path, voiceprint_path, threshold=float(voiceprint_threshold)
            )
            if filtered is not None:
                if len(filtered) == 0:
                    return {
                        "ok": True,
                        "text": "",
                        "elapsed": round(time.perf_counter() - t0, 3),
                        "model": self.model_id,
                        "kept_segments": 0,
                        "dropped_segments": dropped_segs,
                        "filtered_all": True,
                    }
                audio_input = filtered

        if isinstance(audio_input, str):
            audio_samples = self.vp._load_wav_16k(audio_input)
        else:
            audio_samples = audio_input

        # 对超过 33 秒的长录音，按 Silero VAD 自然停顿切分，避免在音节中间硬切造成错字或截断
        chunks = self.vp.smart_chunk_long_audio(audio_samples, max_chunk_sec=33.0)
        texts = []
        self.kept = []
        keep = self._can_score()
        for ch in chunks:
            if len(ch) < 400:
                continue
            if keep:
                t, memory, valid = self._decode_keep(ch, lang, mode)
                if t:
                    texts.append(t)
                    self.kept.append((t, memory, valid, lang, mode))
                continue
            res = self.model.generate(
                ch,
                sample_rate=16000,
                language=lang,
                transcript_mode=mode,
                word_timestamps=False,
            )
            t = (getattr(res, "text", None) or "").strip()
            if t:
                texts.append(t)
        elapsed = round(time.perf_counter() - t0, 3)
        sep = "" if lang in ("zh", "ja") else " "
        text = sep.join(texts).strip()
        return {
            "ok": True,
            "text": text,
            "elapsed": elapsed,
            "model": self.model_id,
            "kept_segments": kept_segs,
            "dropped_segments": dropped_segs,
        }

    def handle(self, req: dict) -> dict:
        cmd = req.get("cmd", "")
        if cmd == "ping":
            return {"ok": True, "model": self.model_id, "ready": self.model is not None}
        if cmd == "load":
            model_id = req.get("model") or "mlx-community/cohere-transcribe-2.0-nano-8bit"
            return self.load_model(model_id)
        if cmd == "unload":
            return self.unload_model(emit=True)
        if cmd == "enroll_voiceprint":
            return self.vp.enroll(
                paths=req.get("paths") or [],
                save_path=req.get("save_path") or "",
            )
        if cmd == "transcribe":
            return self.transcribe(
                path=req.get("path", ""),
                model_id=req.get("model") or self.model_id or "mlx-community/cohere-transcribe-2.0-nano-8bit",
                language=req.get("language", "zh"),
                transcript_mode=req.get("transcript_mode", "clean"),
                voiceprint_path=req.get("voiceprint_path", ""),
                voiceprint_threshold=req.get("voiceprint_threshold", 0.45),
            )
        if cmd == "score":
            return self.score([(str(a), str(b)) for a, b in (req.get("items") or [])])
        if cmd == "quit":
            self.unload_model(emit=False)
            return {"ok": True, "quit": True}
        return {"ok": False, "error": f"未知命令：{cmd}"}


def main() -> None:
    worker = ASRWorker()
    emit_status("started", message="本地转写服务已启动")
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            resp = worker.handle(req)
            if req_id is not None:
                resp["id"] = req_id
            send(resp)
            # 结果先发出去再清，不耽误出字；识别完紧接着要核对，留到核对后再清
            if req.get("cmd") == "score":
                release_cache()
            if resp.get("quit"):
                break
        except Exception as exc:
            traceback.print_exc(file=sys.stderr)
            err = {"ok": False, "error": str(exc)}
            if req_id is not None:
                err["id"] = req_id
            send(err)


def _weights_complete(snap: str) -> bool:
    index = os.path.join(snap, "model.safetensors.index.json")
    if os.path.isfile(index):
        with open(index, encoding="utf-8") as f:
            names = set(json.load(f).get("weight_map", {}).values())
        return bool(names) and all(os.path.isfile(os.path.join(snap, n)) for n in names)
    return any(os.path.isfile(w) for w in glob.glob(os.path.join(snap, "*.safetensors")))


def download(model_id: str) -> int:
    """单独的下载进程：不占用识别进程，下载期间照常用旧模型。逐行输出进度 JSON。"""
    import threading

    from huggingface_hub import HfApi, constants, snapshot_download

    total = 0
    try:
        info = HfApi().model_info(model_id, files_metadata=True)
        total = sum(s.size or 0 for s in info.siblings)
    except Exception:
        pass
    blobs = os.path.join(constants.HF_HUB_CACHE, "models--" + model_id.replace("/", "--"), "blobs")
    stop = threading.Event()

    def report() -> None:
        while not stop.wait(1.0):
            try:
                done = sum(e.stat().st_size for e in os.scandir(blobs))
            except OSError:
                continue
            if total:
                send({"event": "progress", "percent": min(99, int(done * 100 / total))})

    threading.Thread(target=report, daemon=True).start()
    try:
        snap = snapshot_download(model_id)
        ok = _weights_complete(snap)
        send({"event": "done", "ok": ok, "error": "" if ok else "模型文件不完整"})
        return 0 if ok else 1
    except Exception as exc:
        send({"event": "done", "ok": False, "error": str(exc)[:200]})
        return 1
    finally:
        stop.set()


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--download":
        sys.exit(download(sys.argv[2]))
    main()
