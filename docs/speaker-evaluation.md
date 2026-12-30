# 本地说话人评测

`scripts/evaluate_speakers.py` 是一个只使用 Python 标准库的离线 CLI。它只读取预测结果和人工标注的时间轴，不打开音频、不读取录音目录中的其他文件，也不会把输入文本写入输出。

## 使用

预测输入可以是录音目录（其中包含 `segments.json`）或 JSON 文件；真值可以是同样的 JSON 格式或 RTTM：

```sh
python3 scripts/evaluate_speakers.py \
  --segments /path/to/recording-directory \
  --truth /path/to/ground-truth.rttm \
  --pretty
```

结果是单个 JSON 对象，适合保存为评测产物或被其他脚本读取。命令不会打印姓名、speaker ID 或转写原文。输出中的 `ref_1`、`hyp_1` 是按排序后标签生成的匿名序号，不是输入身份标签。

JSON 可以是数组，也可以是 `{ "segments": [...] }`。每段需要 `start` 与 `end`，或 `start` 与 `duration`；说话人字段优先使用 `speakerID`，也接受 `speaker_id`、`speaker`、`label`、`name`。`isPartial: true` 的段会跳过，不进入任何统计。空段（`end == start`）被接受但不计时。空字符串、`unknown`、`unk`、`none`、`null`、`<unk>`、`<unknown>` 以及大小写不敏感的 `local-unknown-*` 作为未知标签。

RTTM 使用标准 `SPEAKER` 行，时间单位为秒；第 8 列是说话人标签。例如：

```text
SPEAKER recording 1 0.000 1.200 <NA> <NA> speaker-a <NA> <NA>
```

## 指标和口径

- `mapping` 是用所有时间轴交集做权重的矩形匈牙利算法最佳一对一映射，时间复杂度为多项式 `O(max(说话人数)^3)`。它最大化总重叠时长；因此置换身份标签不会被误报为错误，同一个预测身份不能映射给两个真值身份。
- `der` 是轨道口径 DER：`(missed + false_alarm + confusion) / reference_track_seconds`。真值中两个同时说话的轨道各计 1 个轨道秒，所以重叠会增加分母；它不是只按并集时长计算的单轨 DER，数值可能超过 1。
- `missed_seconds` 是真值已知身份轨道没有任何已知预测轨道覆盖的时长；`false_alarm_seconds` 是预测已知轨道没有真值已知轨道可对应的时长；`confusion_seconds` 是双方未匹配轨道在同一时间的配对时长。未知标签不参与身份映射。
- `coverage` 是真值所有非空段的并集被任意预测段覆盖的比例，包含未知段，因此只表示时间覆盖，不表示身份正确率。`reference_speech_seconds` 和 `hypothesis_speech_seconds` 也是并集时长。
- `reference_overlap_seconds` 与 `hypothesis_overlap_seconds` 分别统计同一时间至少有两个输入段的时长，可用来发现双轨和重叠标注。它们不会被强行压成单人。
- `fragment_count` 是每个真值身份对应的预测身份连续运行数相对真值运行数的超额总和；同一真值连续区间被两个不同预测 ID 接续覆盖会增加 1。相邻或相交的同 ID 段合并计算。重叠区先独占映射中一一对应的正确 ref/hyp 对，只有剩余错配才进入碎片候选，因此两个人完全重叠且两边一致时碎片数为 0；仍需结合 `confusion_seconds` 解读剩余错配。
- 时间轴先将所有起止点变成事件并做 sweep，活动身份集合、段计数和区间权重在每个事件区间增量更新，不对每个区间重新扫描全部段。整体时间评测为事件排序加 sweep，映射另为匈牙利算法复杂度。

## 未知、偏差和限制

未知标签不会被替换成一个公共的“unknown”说话人，也不会互相形成身份匹配。未知段保留在覆盖率和重叠统计中，但不参与最佳映射；未知预测替代已知真值会表现为漏检，而不会被虚构成一个稳定身份。输出只提供未知段数量，不输出其标签。

评测是时间轴评测，不验证录音内容、ASR 文本、声纹质量、跨会话一致性或说话人姓名。起止时间偏移、VAD 断句方式、标注粒度、重叠标注是否完整、未知区域的处理，都会改变结果。最佳映射使用整段评测窗口的信息，不能代表实时系统当时是否已经知道映射。这里的 track 只表示并行的说话人时间轨道，用于全局跨轨身份映射和轨道口径 DER；输入中的 track 字段或物理麦克风轨道不会被单独分组，也不会分别计算每条硬件轨道的 DER。单一 `der` 也不能替代按说话人、按轨道和按重叠区域的诊断。

仓库中的 `Tests/SpeakerEvaluation/test_evaluate_speakers.py` 使用公开的合成小数据覆盖身份标签置换、错人、碎片、漏检、空段、双轨、重叠、误检和 RTTM；测试不访问用户录音。运行：

```sh
python3 -m unittest discover -s Tests/SpeakerEvaluation -p 'test_*.py'
```

## v0.17.1 AMI 可复现实验

以下流程固定 v0.17.1 的离线 speaker replay 口径。v0.17.1 仅将 `s46_t46_f70` 应用于离线系统轨；实时、麦克风、实名和历史手动重聚类不采用该校准。实验数据、模型和输出放在仓库之外；不要把音频、RTTM、模型或包含私人数据的预测文件加入仓库。AMI 音频须遵守 AMI Corpus 的授权和使用条件。

### 数据与参考标注

固定使用 16 kHz、mono、16-bit PCM 的 `Mix-Headset` 音频，并只评测每个会议的前 300 秒。会议集合固定为：

- `dev`：`ES2011a`、`IS1008a`、`TS3004a`、`IB4001`
- `test`：`ES2004a`、`IS1009a`、`TS3003a`、`EN2002a`

AMI 音频 URL 模板为：

```text
https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/$id/audio/$id.Mix-Headset.wav
```

可以下载完整 WAV；也可以按固定的前 300 秒 WAV 字节范围下载。`curl` 的 Range 端点是闭区间，因此 `0-9600043` 包含 44 字节 WAV 头和 300 秒的 16-bit mono PCM 数据：

```sh
EVAL_ROOT=/path/outside/resona-speaker-eval-v0.17.1
AMI_AUDIO="$EVAL_ROOT/ami-audio"
mkdir -p "$AMI_AUDIO"

for id in ES2011a IS1008a TS3004a IB4001 ES2004a IS1009a TS3003a EN2002a; do
  curl --fail --location --retry 3 \
    --range 0-9600043 \
    "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/$id/audio/$id.Mix-Headset.wav" \
    -o "$AMI_AUDIO/$id.download"
done
```

如需整文件，将上述 `--range 0-9600043` 删除，并将输出文件名改为 `$id.Mix-Headset.wav`。下载后不要把音频复制到仓库。

参考 RTTM 使用固定提交的 [AMI-diarization-setup](https://github.com/BUTSpeechFIT/AMI-diarization-setup/tree/2509d8933721023fab4def2618aabd5c28eb82e9) 中的 `only_words/rttms`；应保留该提交，不要用未固定的主分支替代：

```sh
AMI_SETUP="$EVAL_ROOT/AMI-diarization-setup"
git clone https://github.com/BUTSpeechFIT/AMI-diarization-setup.git "$AMI_SETUP"
git -C "$AMI_SETUP" checkout 2509d8933721023fab4def2618aabd5c28eb82e9
RTTM_ROOT="$AMI_SETUP/only_words/rttms"
```

人工标注口径以 AMI Corpus Manual v1.6.2 为准；`only_words/rttms` 是本次运行使用的可机器读取参考时间轴。报告中同时引用 VBx 方法：Landini et al., *Bayesian HMM clustering of x-vector sequences (VBx) in speaker diarization: theory, implementation and analysis on standard tasks*, **Computer Speech & Language** 71 (2022), 101254。

### 固定运行步骤

1. 将八个会议的音频放在 `AMI_AUDIO`，并确认 `RTTM_ROOT/dev` 与 `RTTM_ROOT/test` 下分别存在上述会议 ID 的 `.rttm` 文件。准备脚本会校验 WAV 格式、截取前 300 秒、匿名化 RTTM speaker 标签，并生成固定 manifest：

   ```sh
   PREPARED="$EVAL_ROOT/prepared"
   python3 scripts/prepare_ami_evaluation.py \
     --audio-dir "$AMI_AUDIO" \
     --rttm-root "$RTTM_ROOT" \
     --output "$PREPARED" \
     --seconds 300
   ```

2. 构建 v0.17.1 replay binary。`OUTPUT_BINARY` 必须指向仓库外的输出路径：

   ```sh
   BINARY="$EVAL_ROOT/bin/speaker-replay"
   bash scripts/build_speaker_replay.sh "$BINARY"
   ```

3. 设置 CAM++ speaker model 路径并逐会议重放。默认模型路径由 binary 使用；如使用其他已授权模型，显式设置 `RESONA_SPEAKER_MODEL`。`RESONA_ALLOW_EMPTY_REPLAY=1` 只用于允许空结果落盘，不能把空结果当作成功识别；建议保留 stderr 的 warning：

   ```sh
   export RESONA_SPEAKER_MODEL=/path/to/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
   export RESONA_ALLOW_EMPTY_REPLAY=1

   for id in ES2011a IS1008a TS3004a IB4001 ES2004a IS1009a TS3003a EN2002a; do
     "$BINARY" "$PREPARED/wav/$id.wav" "$PREPARED/predictions/$id"
   done
   ```

   replay binary 会在每个会议目录写出 56 个候选文件：`s{system}_t{short}_f{fragment}.json`。候选阈值为 system/short `46, 50, 54, 58, 62, 66, 70`（short 不大于 system），fragment 为 `70` 或 `80`；共 `28 × 2 = 56` 组。固定基线是 `s54_t50_f70.json`，代表 v0.17.0 的系统轨基线；v0.17.1 选定 `s46_t46_f70.json`，仅用于离线系统轨。

4. 运行校准脚本。它在 `dev` 上计算所有 56 组，并以参考 speaker-track 秒数加权的 DER 选择候选；`test` 只评估所选候选和固定基线，不对 56 组全部测试：

   ```sh
   python3 scripts/calibrate_speakers.py \
     --manifest "$PREPARED/manifest.json" \
     > "$EVAL_ROOT/v0.17.1-calibration.json"
   ```

   结果文件由脚本生成；本页不预填其他运行的数字。记录所选文件名、dev 加权 DER、test 中候选与基线的 DER，以及各会议的诊断字段。dev/test 不共享会议组，避免同组泄漏；匿名标签只用于评测，不恢复真实姓名。

### v0.17.1 实测记录

以下数字来自上文 `$PREPARED/manifest.json` 的实际运行：

```sh
python3 -B scripts/calibrate_speakers.py \
  --manifest "$PREPARED/manifest.json"
```

选定候选为 `s46_t46_f70.json`；固定基线 `s54_t50_f70.json` 代表 v0.17.0。v0.17.1 仅离线系统轨应用选定候选。百分比四舍五入到小数点后三位，miss、false alarm、confusion 为秒：

| split | DER（基线 → 候选） | miss（基线 → 候选） | false alarm（基线 → 候选） | confusion（基线 → 候选） |
| --- | ---: | ---: | ---: | ---: |
| dev 加权 | 48.565% → 45.230% | 291.303 → 261.084 | 61.086 → 65.596 | 71.951 → 68.521 |
| test 加权 | 48.929% → 45.988% | 333.416 → 297.497 | 69.614 → 78.200 | 54.158 → 54.011 |

逐场结果如下；DER 是该场的轨道口径 DER，三项代价仍为秒：

| split | meeting | DER（基线 → 候选） | miss（基线 → 候选） | false alarm（基线 → 候选） | confusion（基线 → 候选） |
| --- | --- | ---: | ---: | ---: | ---: |
| dev | ES2011a | 51.804% → 43.767% | 56.563 → 48.572 | 10.626 → 11.186 | 32.544 → 24.502 |
| dev | IS1008a | 36.918% → 37.279% | 9.542 → 9.542 | 35.638 → 35.638 | 31.258 → 32.006 |
| dev | TS3004a | 96.621% → 96.621% | 188.360 → 188.360 | 1.420 → 1.420 | 4.949 → 4.949 |
| dev | IB4001 | 19.600% → 14.314% | 36.838 → 14.610 | 13.402 → 17.352 | 3.200 → 7.064 |
| test | ES2004a | 58.375% → 56.095% | 73.785 → 57.198 | 9.828 → 17.104 | 7.096 → 12.864 |
| test | IS1009a | 38.959% → 36.964% | 27.206 → 22.125 | 29.588 → 30.609 | 13.032 → 13.516 |
| test | TS3003a | 40.760% → 36.177% | 76.870 → 76.870 | 12.649 → 12.649 | 13.313 → 1.750 |
| test | EN2002a | 55.777% → 53.245% | 155.555 → 141.304 | 17.549 → 17.838 | 20.717 → 25.880 |

校准门槛为：dev DER 至少改善 1 个百分点、test DER 至少改善 1 个百分点、test 至少 3/4 场严格改善，且没有单场恶化超过 2 个百分点。本次结果为 dev 改善 3.335 个百分点、test 改善 2.941 个百分点，test 四场均下降，且没有单场恶化超过 2 个百分点，因此满足门槛。候选的代价结构也应保留记录：整体 miss 与 confusion 下降，但 false alarm 上升。

### 风险与非候选诊断

- `TS3003a` 的漏检和误检时长不变，混淆减少 `11.563` 秒。但参考标注有 4 人，分配的临时说话人 ID 却从 2 个降到 1 个，仍有明显的过度合并或漏分风险。
- 验收组四场合计误检增加 `8.586` 秒，混淆仅减少 `0.147` 秒，另外三场的混淆都增加了。总体 DER 下降主要来自漏检减少 `35.919` 秒，不能据此认定身份区分更准确。
- 开发组另做过纯增益诊断：整段 RMS 目标 `-26 dBFS`、增益上限 `24 dB`、峰值上限 `0.97`。这组实验不应用于产品、不参与 56 组候选选择，也不改变任何阈值策略。仅作为信号条件敏感性记录：`TS3004a` 使用 `+24 dB` 时，候选 DER 从 `96.62%` 到 `35.13%`，有效窗口从 3 个到 193 个；`ES2011a` 使用 `+5.714 dB` 时，候选 DER 从 `43.77%` 到 `32.15%`。
- 上述增益数字不能解释为 speaker 算法增益，也不能外推为 live、实名、麦克风或实际用户场景的收益；live、实名和麦克风策略均保持原状。

### 解释边界

- 这套实验只验证匿名说话人时间轴和阈值候选，不能外推到实名识别、中文表现、实时延迟、在线映射时序或麦克风轨道策略。
- `dev` 用于选择候选；`test` 只做候选与 v0.17.0 的 `s54_t50_f70.json` 基线的确认，不用于继续调参。
- 当前公开记录只有英语 AMI 约 40 分钟、无注册声纹；不能据此推断实际用户、实名识别或中文场景表现。
- 评测音频、人工 RTTM、声纹模型、预测输出和任何私人录音都不入仓；共享结果时只提交去标识化的数值和必要的配置文件。

## v0.17.2 中文复现步骤

以下流程冻结 v0.17.2 的离线 speaker replay 复现口径，不重新搜索阈值网格。固定评测配置为 `s46_t46_f70.json`；它只代表离线系统轨的匿名说话人时间轴，不改变实时、麦克风、实名声纹或历史手动重聚类逻辑。

### 数据范围

沿用 v0.17.1 的八场 AMI 音频，并保留上一轮追加的四场 `ES2002a`、`IS1000a`、`TS3005a`、`EN2001a`；再追加四场未调参会议：`ES2003a`、`IS1001a`、`TS3006a`、`EN2003a`。最终共 16 场，均使用同一种 `Mix-Headset` 音频，格式为 16 kHz、mono、16-bit PCM；每场只评测音频前 300 秒。

上一轮追加的四场和本轮新增四场均使用 AMI 固定提交中的 `train` RTTM。不能直接把整场 RTTM 传给评测器；必须先将每条 RTTM 记录裁剪到 `[0, 300)` 秒、匿名化 speaker 标签，并将音频重写成标准 16 kHz mono 16-bit WAV。下面的清单保证音频、RTTM 和输出路径覆盖全部 16 场：

```sh
EVAL_ROOT=/path/outside/resona-speaker-eval-v0.17.2
AMI_AUDIO="$EVAL_ROOT/ami-audio"
AMI_SETUP="$EVAL_ROOT/AMI-diarization-setup"
RTTM_ROOT="$AMI_SETUP/only_words/rttms"
PREPARED="$EVAL_ROOT/prepared"
mkdir -p "$AMI_AUDIO"

for id in ES2011a IS1008a TS3004a IB4001 ES2004a IS1009a TS3003a EN2002a \
          ES2002a IS1000a TS3005a EN2001a ES2003a IS1001a TS3006a EN2003a; do
  curl --fail --location --retry 3 \
    --range 0-9600043 \
    "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/$id/audio/$id.Mix-Headset.wav" \
    -o "$AMI_AUDIO/$id.download"
done

PYTHONPATH=scripts python3 - "$AMI_AUDIO" "$RTTM_ROOT" "$PREPARED" <<'PY'
from pathlib import Path
import sys
import wave

from prepare_ami_evaluation import parse_rttm, read_audio, source_path

audio_dir, rttm_root, output = map(Path, sys.argv[1:])
output.joinpath("wav").mkdir(parents=True, exist_ok=True)
output.joinpath("truth").mkdir(parents=True, exist_ok=True)
ids = [
    "ES2011a", "IS1008a", "TS3004a", "IB4001", "ES2004a", "IS1009a",
    "TS3003a", "EN2002a", "ES2002a", "IS1000a", "TS3005a", "EN2001a",
    "ES2003a", "IS1001a", "TS3006a", "EN2003a",
]
split = {
    "ES2011a": "dev", "IS1008a": "dev", "TS3004a": "dev", "IB4001": "dev",
    "ES2004a": "test", "IS1009a": "test", "TS3003a": "test", "EN2002a": "test",
}
split.update({meeting: "train" for meeting in ids[8:]})
parsed = {}
speakers = {name: set() for name in ("dev", "test", "train")}
for meeting in ids:
    raw = read_audio(source_path(audio_dir, meeting), 300)
    segments = parse_rttm(rttm_root / split[meeting] / f"{meeting}.rttm", meeting, 300)
    parsed[meeting] = (raw, segments)
    speakers[split[meeting]].update(speaker for _, _, speaker in segments)
anonymous = {
    group: {speaker: f"anon-{index:03d}" for index, speaker in enumerate(sorted(values), 1)}
    for group, values in speakers.items()
}
for meeting in ids:
    raw, segments = parsed[meeting]
    with wave.open(str(output / "wav" / f"{meeting}.wav"), "wb") as destination:
        destination.setnchannels(1)
        destination.setsampwidth(2)
        destination.setframerate(16000)
        destination.writeframes(raw)
    group = split[meeting]
    lines = [
        f"SPEAKER {meeting} 1 {start:.6f} {end - start:.6f} <NA> <NA> {anonymous[group][speaker]} <NA> <NA>"
        for start, end, speaker in segments
    ]
    (output / "truth" / f"{meeting}.rttm").write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
```

`read_audio` 会按 WAV 内容校验格式并只读取前 300 秒；`wave` 会把 `.download` 重写为可被 replay 正确识别的 `$PREPARED/wav/$id.wav`。`parse_rttm` 负责前 300 秒裁剪，输出为匿名 `$PREPARED/truth/$id.rttm`。不要直接把 `.download` 或整场 RTTM 传给 replay/评测器。

### 回放与增益开关

首轮 12 场用于发现正常响度回退；本轮仍不调参，固定读取 `s46_t46_f70.json`。回退门控为：连续 `8.192s` 块的整体 RMS 达到或高于 `-32 dBFS` 时旁路增益；否则按连续 `2.048s` 窗处理。`RESONA_OFFLINE_GAIN=1` 只切换这条离线评测预处理链，不能代表产品默认行为。

产品系统轨在导入与重转写中默认自动启用同一套增益门控，不读取 `RESONA_OFFLINE_GAIN`；该环境变量只供 replay 工具切换评测输入链路。评测以外不得用它推断产品默认行为，也不适用于实时、麦克风、实名声纹或其他轨道。

```sh
BINARY="$EVAL_ROOT/bin/speaker-replay"
PRED="$EVAL_ROOT/predictions"
mkdir -p "$PRED"

export RESONA_SPEAKER_MODEL=/path/to/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
export RESONA_ALLOW_EMPTY_REPLAY=1
export RESONA_OFFLINE_GAIN=1

for id in ES2011a IS1008a TS3004a IB4001 ES2004a IS1009a TS3003a EN2002a \
          ES2002a IS1000a TS3005a EN2001a ES2003a IS1001a TS3006a EN2003a; do
  "$BINARY" "$PREPARED/wav/$id.wav" "$PRED/$id"
done
```

每个输出目录中固定使用：

```text
$PRED/$id/s46_t46_f70.json
```

`RESONA_ALLOW_EMPTY_REPLAY=1` 只允许无句或无 speaker window 时写出空数组或保留整段 fallback；它不表示模型或音频初始化成功，也不能把空预测当作识别成功。缺模型、无效音频或 native engine 初始化失败仍应视为失败。应保留 replay stderr，其中的 final 数、窗口数、fallback 数用于确认输入确实进入了离线路径。

### `evaluate_speakers.py` 比较

评测器只读取固定预测 JSON 和裁剪后的 RTTM，不读取音频、会议目录中的其他文件，也不读取转写文本。对十六场分别运行：

```sh
REPORT="$EVAL_ROOT/reports"
mkdir -p "$REPORT"

python3 scripts/evaluate_speakers.py \
  --segments "$PRED/ES2002a/s46_t46_f70.json" \
  --truth "$PREPARED/truth/ES2002a.rttm" \
  --pretty > "$REPORT/ES2002a.s46_t46_f70.json"
```

对其余会议按相同规则替换会议 ID 和 RTTM 路径，统一使用 `$PREPARED/truth/$id.rttm`。八场追加会议的这些文件来自对应 `train` RTTM 的前 300 秒裁剪和匿名化；不要把完整 train RTTM 直接作为 truth，也不要用评测器的全场时间轴去抵消 replay 只处理前 300 秒的范围。

评测输出沿用本页前述口径：匿名标签先做全窗口最佳一对一映射，再计算轨道口径 DER、miss、false alarm、confusion、coverage、重叠和 fragment 等字段。固定 `s46_t46_f70` 只作为被比较的预测配置；本步骤不做候选选择、不修改阈值、不把增益后的数字写回产品策略。若需要与无增益输入作诊断比较，应在另一个全新的输出目录中取消 `RESONA_OFFLINE_GAIN` 后重复回放，再分别调用 `evaluate_speakers.py`；两组不得混写同一预测目录。

### v0.17.2 实测结果

DER 按 `reference_track_seconds` 加权，单位为百分比；每场输入均为 `4,800,000` 个样本，未发生长度变化。原 dev/test 为上一轮固定评测组；第 1 批新增为 `ES2002a`、`IS1000a`、`TS3005a`、`EN2001a`；末批为 `ES2003a`、`IS1001a`、`TS3006a`、`EN2003a`。

| 组别 | 原 DER | v0.17.2 DER | 变化 | 降低场数 |
| --- | ---: | ---: | ---: | ---: |
| 原 dev | 45.2299% | 30.0084% | -15.2215 个百分点 | — |
| 原 test | 45.9878% | 34.8884% | -11.0994 个百分点 | — |
| 第 1 批新增 4 场 | 45.7109% | 32.6546% | -13.0563 个百分点 | — |
| 末批未调参 4 场 | 53.9038% | 38.6606% | -15.2432 个百分点 | 4/4 |
| 整体 16 场 | 47.6001% | 34.0086% | -13.5915 个百分点 | 14/16 |

整体时间代价为：漏检 `1112.657s → 530.278s`，误检 `281.254s → 337.477s`，混淆 `244.737s → 303.000s`；碎片数 `40 → 82`。

诊断样例：`TS3004a` DER `96.621% → 34.782%`，有效窗口 `3 → 188`；`IS1000a` 回退 DER `47.752% → 52.217%`，无 `8.192s` 门控时为 `55.062%`；`EN2001a` DER `20.350% → 21.253%`。

这些结果不能称为身份识别改善。它们只表示固定 `s46_t46_f70` 下、指定音频范围和 RTTM 裁剪口径的匿名时间轴评测变化；漏检下降同时伴随误检、混淆和碎片增加，需结合逐场诊断解读。

### 范围与局限

- 本复现只覆盖匿名系统轨、固定阈值组合和前 300 秒窗口；不能外推到全场会议、实时延迟、在线身份映射、实名声纹、中文文本质量或麦克风轨道。
- replay 环境变量只改变评测工具送入离线 ASR/CAM++ 的输入；产品导入与重转写默认自动门控、不读取该变量。它不能证明声纹算法本身改善，也不能外推到实时或其他轨道；输入 RMS、峰值和样本计数只用于检查处理链路。
- `Mix-Headset` 是单一数据源口径；八场追加会议使用 train RTTM 的前 300 秒裁剪，不能与整场 train 标注混合比较，也不能据此代表 AMI 全部 train 分布。
- `evaluate_speakers.py` 的最佳映射使用整个 300 秒窗口的信息，不能代表系统在实时运行中已经知道该映射。时间偏移、VAD 断句、重叠标注完整性、未知标签和裁剪边界都会影响结果。
- 结果仅适用于本节固定的 16 场、前 300 秒、`Mix-Headset` 和评测专用增益门控，不能外推到产品其他轨道或全场会议。

## v0.17.3 复现说明

v0.17.3 沿用 v0.17.2 的预处理、`Mix-Headset`、前 300 秒裁剪和匿名 RTTM 口径，并固定启用 `RESONA_OFFLINE_GAIN=1`。回放仍会生成完整的 56 组候选；本比较仅使用固定配置 `s46_t46_f70.json`，不重新搜索阈值。

评测集合包含原 v0.17.2 的 16 场回归，以及额外独立、未调参的 `train` RTTM 前 300 秒四场：`ES2006a`、`IS1003a`、`TS3007a`、`EN2004a`。额外四场不参与参数选择，与原 16 场分开记录后再汇总。

基线使用带有 `v0.17.2` tag 的既有预测目录；候选目录由同一配置重新回放生成：

```sh
EVAL_ROOT=/path/outside/resona-speaker-eval-v0.17.3
BASELINE=/path/to/predictions-v0.17.2
CANDIDATE="$EVAL_ROOT/predictions-candidate"
TRUTH="$EVAL_ROOT/prepared/truth"
BINARY="$EVAL_ROOT/bin/speaker-replay"

export RESONA_SPEAKER_MODEL=/path/to/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx
export RESONA_ALLOW_EMPTY_REPLAY=1
export RESONA_OFFLINE_GAIN=1
for id in ES2011a IS1008a TS3004a IB4001 ES2004a IS1009a TS3003a EN2002a \
          ES2002a IS1000a TS3005a EN2001a ES2003a IS1001a TS3006a EN2003a \
          ES2006a IS1003a TS3007a EN2004a; do
  "$BINARY" "$EVAL_ROOT/prepared/wav/$id.wav" "$CANDIDATE/$id"
done

python3 scripts/compare_speaker_decisions.py \
  --baseline "$BASELINE" --candidate "$CANDIDATE" --truth "$TRUTH" --pretty \
  > "$EVAL_ROOT/compare.v0.17.3.json"
```

比较结果只表示固定评测范围内的匿名说话人时间轴变化，不代表实名识别准确率，也不代表实时、麦克风或其他产品轨道的表现。


### v0.17.3 实测结果

原 16 场回归的 DER 为 `34.0086% → 32.9135%`，其中 13 场改善、3 场退化；混淆为 `303.0005s → 302.4265s`，碎片数为 `82 → 81`。额外独立、未调参的 `train` 前 300 秒四场 DER 为 `22.3335% → 21.6951%`，其中 2 场改善、2 场持平；混淆为 `48.5125s → 43.7755s`，碎片数为 `42 → 41`。

20 场合计覆盖 100 分钟：加权 DER 为 `31.3960% → 30.4031%`，15 场改善、3 场退化、2 场持平；漏检为 `625.756s → 576.7145s`，误检为 `415.1315s → 425.452s`，混淆为 `351.513s → 346.202s`，碎片数为 `124 → 122`。

回退场次为：`TS3006a` `+5.39` 个百分点（漏检增加 `13.728s`）、`IB4001` `+0.15` 个百分点、`IS1008a` `+0.12` 个百分点。以上仅是固定配置下的匿名说话人时间轴结果，不代表实名识别准确率。

## v0.17.4 中文会议验收

### 固定数据与复现

使用真实中文会议语料 [AISHELL/AISHELL-4（Hugging Face 固定修订）](https://huggingface.co/datasets/AISHELL/AISHELL-4/tree/aada72727856313b19d4a030383c426364931dbf)，修订为 `aada72727856313b19d4a030383c426364931dbf`。只用 `test` 下的 `L_R003S01C02`、`L_R004S02C01`、`M_R003S04C01`、`S_R003S04C01`。输入音频是 `test/wav/ID.flac`，真值是 `test/TextGrid/ID.rttm`（大小写敏感）。每场取音频前 300 秒，只选原始第 0 声道，不做多声道混音；参考 RTTM 同样裁剪到 `[0, 300)`，保留与该场音频相同的时间原点。

在仓库根目录运行下列命令。`DATA` 指向已按上述修订准备好的本地数据目录，`RUN` 使用仓库外全新的目录。回放需要本地已安装的 Resona native engine、SenseVoice、VAD 和 CAM++ 模型（默认路径见 `Tests/SpeakerReplay/main.swift`）；以下命令不下载数据或模型。

```sh
set -e
DATA=/path/to/local/AISHELL-4
RUN=$(mktemp -d /tmp/resona-v0174.XXXXXX)
mkdir -p "$RUN/wav" "$RUN/truth" "$RUN/predictions"
bash scripts/build_speaker_replay.sh "$RUN/speaker-replay"

for id in L_R003S01C02 L_R004S02C01 M_R003S04C01 S_R003S04C01; do
  ffmpeg -i "$DATA/test/wav/$id.flac" -af 'pan=mono|c0=c0' -t 300 -ar 16000 -c:a pcm_s16le \
    "$RUN/wav/$id.wav"

  python3 - "$DATA/test/TextGrid/$id.rttm" "$RUN/truth/$id.rttm" <<'PY'
from decimal import Decimal
from pathlib import Path
import sys

source, destination = map(Path, sys.argv[1:])
clipped = []
for line in source.read_text(encoding="utf-8").splitlines():
    fields = line.split()
    if fields[:1] != ["SPEAKER"]:
        continue
    start, duration = map(Decimal, fields[3:5])
    left, right = max(Decimal(0), start), min(Decimal(300), start + duration)
    if right > left:
        fields[3:5] = [format(left, "f"), format(right - left, "f")]
        clipped.append(" ".join(fields))
if not clipped:
    raise SystemExit(f"no SPEAKER intervals in [0, 300): {source}")
destination.write_text("\n".join(clipped) + "\n", encoding="utf-8")
PY

  RESONA_OFFLINE_GAIN=1 RESONA_ENROLLMENT_SECONDS=120 \
    RESONA_ENROLLMENT_RTTM="$RUN/truth/$id.rttm" \
    "$RUN/speaker-replay" "$RUN/wav/$id.wav" "$RUN/predictions/$id"
done
```

每场只使用回放实际产出的 `speakerWindows`。合格窗口须由同一真值说话人覆盖至少 70%，且与其他说话人零重叠。前 120 秒用于注册：按时间顺序为每人选最多 8 个互不重叠的窗口，至少 2 个有效样本才建档。后 180 秒逐个评测合格窗口；跨越 120 秒切分点的窗口既不注册也不评测。没有有效注册档案或没有合格评测窗口时，回放报错。

同一次回放、同一批注册向量和评测窗口，使用同一个生产 `VoiceprintPolicy.matchProfile` 及默认阈值与分差门槛。基线模拟旧档案的**仅中心向量**表示；候选保留**同一个中心向量**，用同批注册向量经 `VoiceprintPolicy.representativeSamples(existing: nil, incoming: vectors)` 生成代表样本。**这不是用旧版二进制对跑**，也没有用不同模型重新提取向量。每场的 `$RUN/predictions/$id/enrollment.json` 只保存数值汇总，不含转写、说话人标签或向量。

### 实测结果与边界

四场合计 **7 个场内注册档案、49 个注册窗口样本**。以下是同批窗口上的计数：

| 评测窗口 | 结果 | 仅中心 | 同中心 + 代表样本 |
| --- | --- | ---: | ---: |
| 已注册（397） | 正确 | 387 | 378 |
| 已注册（397） | 错认 | 2 | 1 |
| 已注册（397） | 拒绝 | 8 | 18 |
| 未注册（183） | 误接 | 8 | 0 |
| 未注册（183） | 拒绝 | 175 | 183 |

本次未注册误接从 8 降到 0，同时已注册拒绝增加 10 个、正确减少 9 个。这是这批数据上的误接与拒绝权衡，不代表误接率在其他数据上为零，也不能称为整体实名识别改善。评测窗口之间可能重叠，且同一说话人、同一会议内的窗口相关，不能视为独立样本；注册和评测来自同一会议、同一录音和同一声道，不是跨会议或跨设备验证。结果只覆盖符合筛选规则的窗口，不代表重叠语音、整场、实时或实际用户的表现。

### 独立的匿名时间轴指标

同批四场另用裁剪后的完整 300 秒 RTTM 和固定 `s46_t46_f70.json` 评测匿名时间轴。记录的单次汇总 DER 为 **19.4407%**（按参考说话人轨道秒数加权）；它用匿名标签最佳映射计分，**不等于实名识别**，也不是以上两种注册表示的 DER 对比。下列命令汇总 `enrollment.json`，并另算该匿名 DER：

```sh
PYTHONPATH=scripts python3 - "$RUN" <<'PY'
from collections import Counter
import json
from pathlib import Path
import sys

import evaluate_speakers
from compare_speaker_decisions import evaluate_directory

run = Path(sys.argv[1])
counts = Counter()
outcomes = {"baseline": Counter(), "candidate": Counter()}
for truth in sorted((run / "truth").glob("*.rttm")):
    report = json.loads((run / "predictions" / truth.stem / "enrollment.json").read_text(encoding="utf-8"))
    for key in ("registeredSpeakers", "enrollmentSamples", "registeredEvaluationWindows", "unregisteredEvaluationWindows"):
        counts[key] += report[key]
    for mode, totals in outcomes.items():
        totals.update(report[mode])
print(json.dumps({**counts, **outcomes}, indent=2))
_, anonymous = evaluate_directory(run / "predictions", run / "truth", evaluate_speakers)
print(f"Anonymous DER: {anonymous['der']:.4%}")
PY
```

### 无模型合成窗口回归

```sh
scripts/run_speaker_enrollment_tests.sh
```
