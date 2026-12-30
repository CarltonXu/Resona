# v0.18.0 发布验收

从仓库根目录运行。需要 macOS、Xcode 或 Command Line Tools、Python 3；浮窗测试需登录 macOS 图形会话。下列是复验命令，不代表每项已在最终发布包上通过。

## 自动验收

```bash
bash scripts/run_core_tests.sh
bash scripts/run_voiceprint_integration_tests.sh
bash scripts/run_intelligence_integration_tests.sh
bash scripts/run_speaker_enrollment_tests.sh
NATIVE_SPEAKER_SANITIZER=undefined UBSAN_OPTIONS=halt_on_error=1 bash scripts/run_native_speaker_tests.sh
python3 scripts/check_l10n.py
python3 scripts/check_core_boundary.py
python3 scripts/check_settings_ia.py
python3 -m unittest discover -s Tests/SpeakerEvaluation -p 'test_*.py'
python3 scripts/test_overlay_window.py
bash Tests/UpdateTests/run.sh
bash scripts/run_recording_stability_tests.sh
RECORDING_STABILITY_SECONDS=10800 bash scripts/run_recording_stability_tests.sh
```

- **逐字稿性能实测：**一次本机核心测试，40,000 段冷布局 **162.8 ms**、冷搜索 **285.1 ms**；1,000 次缓存刷新 **1.4 ms**；10,000 次随机定位中，单次二分查找最多 **16 次探测**。这是非 UI 测量，不是帧率、首屏耗时或其他机器上的性能承诺。
- **录音稳定性：**`10800` 指正常停止用例的合成音频时长（3 小时），不是测试的实际耗时；`SIGKILL` 恢复是独立用例，检查已封存检查点和未封存尾部。测试覆盖音频提交、解码帧数、顺序和尾部，不使用真实录音设备，不等同于 3 小时实录或断电测试。
- **更新与集成：**更新测试验证退出确认、安全暂存和失败时保留旧包；集成、浮窗及 UBSan 测试只覆盖各自用例，不代替真实服务验证、主窗口交互验收或最终更新通道验证。

## 双架构打包

```bash
bash scripts/fetch_native_asr.sh
bash scripts/build_app.sh --universal
bash scripts/make_dmg.sh --universal
lipo -verify_arch arm64 x86_64 build/Resona.app/Contents/MacOS/Resona
codesign --verify --deep --strict --all-architectures build/Resona.app
```

`make_dmg.sh` 会重新构建 App；只要 DMG 时无需先单独运行 `build_app.sh`。双架构切片和签名校验不代表已在两种机器上运行，也不代表使用了 Developer ID 或已通过 Apple 公证。正式分发前对**最终** DMG 核对版本、SHA-256、签名身份与 Gatekeeper 安装行为；如走公证流程，另行记录公证结果并用 `xcrun stapler validate` 校验最终 DMG。

## 手工验收清单

- [ ] 用长录音打开逐字稿和分栏，快速输入、清空和切换搜索关键词；核对命中数、前后循环、原文和译文命中。修改同一段或切换录音后，不显示旧结果。
- [ ] 在说话人筛选下跳到被隐藏的段落；验证清筛选后定位到正确段落。检查暂停拖动、跨段播放跟随、切轨以及播完停在末尾。
- [ ] 主窗口非编辑状态下按空格只切换一次播放；搜索框、逐字稿编辑、其他窗口及弹窗中的空格不被播放快捷键抢占。
- [ ] 在获授权的真实设备上验证长录、双轨同步、设备切换、暂停恢复、正常停止，以及强退重启后的恢复；回听尾段并确认摘要和导出可读。
- [ ] 在 Apple Silicon 和 Intel 实机安装并首次打开最终 DMG，检查权限和原生转写；从旧版试一次真实更新，验证用户数据保留及失败后的旧版可用性。
