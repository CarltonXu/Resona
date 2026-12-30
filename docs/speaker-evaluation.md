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
