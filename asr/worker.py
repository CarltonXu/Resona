#!/usr/bin/env python3
"""Resona ASR sidecar worker.

Protocol (stdin, binary frames):
  1 byte  track id (0 = system, 1 = microphone)
  4 bytes little-endian payload length
  payload PCM16 mono 16 kHz samples

Protocol (stdout, one JSON object per line):
  {"type": "ready"}
  {"type": "segment", "track": "system"|"mic", "start": sec, "end": sec,
   "language": "<|en|>", "raw_text": "...", "text": "..."}
  {"type": "partial", ...same fields as segment...}  streaming preview
  {"type": "error", "message": "..."}

The Swift app owns capture, translation, storage and UI. This worker only
does VAD segmentation + SenseVoice recognition, reusing the exact pipeline
validated in the stage-0 spike. It can later be replaced by the native
sherpa-onnx C API without changing the app architecture.
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path

import numpy as np

TRACK_NAMES = {0: "system", 1: "mic"}


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


_TRAD_TO_SIMP_TABLE = str.maketrans(
    "萬與專業叢東絲兩嚴喪個臨為麗舉麼義烏樂喬習鄉書買亂爭於虧雲亞產親億僅從倉儀們價眾優夥會傘偉傳傷倫偽伯估伴伸似但佈位低住體何餘佛作你佩佳使來例侍供依俠偵側僑係保信修俱個倍們倒候借倡倦倫假偉偏做停健側偶偷償傑備傢催傳傷傾僅像僑僕偽僧價儀億儉儒儘償優儲允元兄充兆先光克免兒黨入全兩八公六共關興兵其具典兼內冊再冒寫軍農冠冬冰冶冷准涼凌減湊幾凡鳳憑凱出擊函刀分切刑劃列初判別利刪刮到制刷券刺刻則削前剛剝剩剪副割創劃劇劈劉劍劑力功加助努劫勁動務勝勞勢勤勸勿包匆化北匙匯區十千升午半華協南博占印危即卻卷廠廳歷厲壓厭厙原去參又及友反叔取受變敘口古句另只叫召可台史右葉號司各合吉同名後吐向嚇嗎君吝吞吟否吧含聽啟吳吸吹吻吼吾呀呂呆呈告員嗚呢周味呵呼命和咱哀品哇哈響哎啞員哥哦哩哪哭哮哲哺哼唆唇唉唐喚唔售唯唱唸商問啓啥啦啪喀喂善喇喊喋喘喜喝喧喪喬單嗎嗆嗎嗚嗎"
    "這進遠違連遲還邁還邊邏輯遺選適遭遮避邀鄰鄭鄧郵部都郭鄉醫醬釀採釋里重野量金針釣鈴銀銅銘銷銳錯錄錢錦錫錯鍋鍵鍾鎮鏡長門閃閉開閒間閣閥閱關闡防阻阿附際陳陸陽陰階隨險隱隻雄雅集雇雙雜離難雲零雷電需震霧露霸青靜非面革鞋音頁頂項順須預頑頓頗領頭題額顏願類顯風飄飛食飯飲飾飽餅養餐餘館首香馬駐駕驗驚骨高髮鬧鬱鬼魂魅魔魚魯鮮鯉鳥鳳鳴鴨鴻鵝鹿麥麵麻黃黎黑默點黨鼓鼠齊齒齡龍龜",
    "万与专业丛东丝两严丧个临为丽举么义乌乐乔习乡书买乱争于亏云亚产亲亿仅从仓仪们价众优伙会伞伟传伤伦伪伯估伴伸似但布位低住体何余佛作你佩佳使来例侍供依侠侦侧侨系保信修俱个倍们倒候借倡倦伦假伟偏做停健侧偶偷偿杰备家催传伤倾仅像侨仆伪僧价仪亿俭儒尽偿优储允元兄充兆先光克免儿党入全两八公六共关兴兵其具典兼内册再冒写军农冠冬冰冶冷准凉凌减凑几凡凤凭凯出击函刀分切刑划列初判别利删刮到制刷券刺刻则削前刚剥剩剪副割创划剧劈刘剑剂力功加助努劫劲动务胜劳势勤劝勿包匆化北匙汇区十千升午半华协南博占印危即却卷厂厅历厉压厌厍原去参又及友反叔取受变叙口古句另只叫召可台史右叶号司各合吉同名后吐向吓吗君吝吞吟否吧含听启吴吸吹吻吼吾呀吕呆呈告员呜呢周味呵呼命和咱哀品哇哈响哎哑员哥哦哩哪哭哮哲哺哼唆唇唉唐唤唔售唯唱念商问启啥啦啪喀喂善喇喊喋喘喜喝喧丧乔单吗呛吗呜吗"
    "这进远违连迟还迈还边逻辑遗选适遭遮避邀邻郑邓邮部都郭乡医酱酿采释里重野量金针钓铃银铜铭销锐错录钱锦锡错锅键钟镇镜长门闪闭开闲间阁阀阅关阐防阻阿附际陈陆阳阴阶随险隐只雄雅集雇双杂离难云零雷电需震雾露霸青静非面革鞋音页顶项顺须预顽顿颇领头题额颜愿类显风飘飞食饭饮饰饱饼养餐余馆首香马驻驾验惊骨高发闹郁鬼魂魅魔鱼鲁鲜鲤鸟凤鸣鸭鸿鹅鹿麦面麻黄黎黑默点党鼓鼠齐齿龄龙龟",
)


def to_simplified(text: str) -> str:
    return text.translate(_TRAD_TO_SIMP_TABLE)


def load_glossary(path: Path | None) -> list[tuple[str, str]]:
    if not path or not path.exists():
        return []
    pairs = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2:
            pairs.append((parts[0], parts[1]))
    return pairs


class TrackPipeline:
    def __init__(self, name: str, vad_model: Path, recognizer, glossary, batch_mode: bool = False):
        self.batch_mode = batch_mode
        import sherpa_onnx

        self.name = name
        self.recognizer = recognizer
        self.glossary = glossary
        config = sherpa_onnx.VadModelConfig()
        config.silero_vad.model = str(vad_model)
        config.silero_vad.threshold = 0.40 if name == "system" else 0.52
        config.silero_vad.min_silence_duration = 1.2 if batch_mode else 0.42
        config.silero_vad.min_speech_duration = 0.25 if name == "system" else 0.30
        config.silero_vad.max_speech_duration = 18.0 if batch_mode else 10.0
        config.sample_rate = 16000
        self.vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=120)
        self.pending = np.zeros(0, dtype=np.float32)
        # Rolling history for streaming partial previews (mirrors the
        # native engine): re-decode the open utterance every ~0.6 s.
        self.history = np.zeros(0, dtype=np.float32)
        self.history_start = 0
        self.total_samples = 0
        self.last_final_end = 0
        self.last_partial_at = 0

    def feed(self, pcm16: bytes) -> None:
        samples = np.frombuffer(pcm16, dtype=np.int16).astype(np.float32) / 32768.0
        self.pending = np.concatenate([self.pending, samples])
        window = 512
        while len(self.pending) >= window:
            chunk = self.pending[:window]
            self.pending = self.pending[window:]
            self._append_history(chunk)
            self.total_samples += window
            self.vad.accept_waveform(chunk)
            self._drain()
            self._maybe_partial()

    def flush(self) -> None:
        if len(self.pending) > 0:
            padded = np.zeros(512, dtype=np.float32)
            padded[: len(self.pending)] = self.pending
            self.vad.accept_waveform(padded)
            self.pending = np.zeros(0, dtype=np.float32)
        self.vad.flush()
        self._drain()

    def _append_history(self, chunk) -> None:
        capacity = 20 * 16000
        self.history = np.concatenate([self.history, chunk])
        if len(self.history) > capacity:
            drop = len(self.history) - capacity
            self.history = self.history[drop:]
            self.history_start += drop

    def _maybe_partial(self) -> None:
        if self.batch_mode:
            return
        detected = getattr(self.vad, "is_speech_detected", None)
        if detected is None or not detected():
            return
        if self.total_samples - self.last_partial_at < 6400:
            return
        start = max(self.last_final_end, self.history_start)
        available = self.total_samples - start
        if available < 6400:
            return
        if available > 192000:
            start = self.total_samples - 192000
            available = 192000
        offset = start - self.history_start
        samples = self.history[offset:offset + available]
        if len(samples) < available:
            return
        self.last_partial_at = self.total_samples
        self._decode(start, samples, partial=True)

    def _drain(self) -> None:
        while not self.vad.empty():
            segment = self.vad.front
            samples = np.array(segment.samples, dtype=np.float32)
            self._decode(segment.start, samples)
            self.vad.pop()

    def _decode(self, start_sample: int, samples: np.ndarray, partial: bool = False) -> None:
        stream = self.recognizer.create_stream()
        stream.accept_waveform(16000, samples)
        if hasattr(self.recognizer, "decode_stream"):
            self.recognizer.decode_stream(stream)
        else:
            self.recognizer.decode(stream)
        result = stream.result
        raw_text = (getattr(result, "text", "") or "").strip()
        if not raw_text:
            return
        raw_text = to_simplified(raw_text)
        text = raw_text
        for source, target in self.glossary:
            text = text.replace(source, target)
        if not partial:
            self.last_final_end = start_sample + len(samples)
            self.last_partial_at = self.total_samples
        emit({
            "type": "partial" if partial else "segment",
            "track": self.name,
            "start": round(start_sample / 16000.0, 3),
            "end": round((start_sample + len(samples)) / 16000.0, 3),
            "language": str(getattr(result, "lang", "") or ""),
            "raw_text": raw_text,
            "text": text,
        })


def read_exact(stream, count: int) -> bytes:
    chunks = []
    remaining = count
    while remaining > 0:
        chunk = stream.read(remaining)
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def main() -> int:
    parser = argparse.ArgumentParser(description="Resona ASR worker")
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--vad-model", type=Path, required=True)
    parser.add_argument("--glossary", type=Path, default=None)
    parser.add_argument("--user-glossary", type=Path, default=None)
    parser.add_argument("--threads", type=int, default=2)
    parser.add_argument("--batch", action="store_true")
    args = parser.parse_args()

    try:
        import sherpa_onnx
    except ImportError:
        emit({"type": "error", "message": "sherpa-onnx is not installed in this Python environment"})
        return 2

    model_file = args.model_dir / "model.int8.onnx"
    if not model_file.exists():
        model_file = args.model_dir / "model.onnx"
    tokens_file = args.model_dir / "tokens.txt"
    for required in (model_file, tokens_file, args.vad_model):
        if not required.exists():
            emit({"type": "error", "message": f"Missing model file: {required}"})
            return 2

    recognizer = sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(model_file),
        tokens=str(tokens_file),
        num_threads=args.threads,
        use_itn=True,
    )
    glossary = load_glossary(args.glossary)
    if args.user_glossary:
        user_pairs = load_glossary(args.user_glossary)
        user_keys = {src for src, _ in user_pairs}
        glossary = [p for p in glossary if p[0] not in user_keys] + user_pairs
    glossary.sort(key=lambda pair: len(pair[0]), reverse=True)
    pipelines = {
        track_id: TrackPipeline(name, args.vad_model, recognizer, glossary, batch_mode=args.batch)
        for track_id, name in TRACK_NAMES.items()
    }

    emit({"type": "ready"})
    stdin = sys.stdin.buffer
    while True:
        header = read_exact(stdin, 5)
        if len(header) < 5:
            break
        track_id = header[0]
        length = struct.unpack("<I", header[1:5])[0]
        payload = read_exact(stdin, length)
        if len(payload) < length:
            break
        pipeline = pipelines.get(track_id)
        if pipeline is not None and payload:
            try:
                pipeline.feed(payload)
            except Exception as exc:  # keep the worker alive per frame
                emit({"type": "error", "message": f"{pipeline.name} pipeline: {exc}"})

    for pipeline in pipelines.values():
        try:
            pipeline.flush()
        except Exception as exc:
            emit({"type": "error", "message": f"{pipeline.name} flush: {exc}"})
    emit({"type": "done"})
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
