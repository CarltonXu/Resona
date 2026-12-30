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
