# Resona 设置页 IA 重组对照表（v2 七页）

基线：main v0.14.11（6acd92b）`Views.swift` SettingsView（2597–3414）+ `PetVoiceViews.swift` PetVoiceSettingsSection。
原则：偏好 key / 钥匙串零改动、行为不变，只挪 UI + 改名 + 路标。`AppSettings.swift` 未改动。
盘点项数：**93 项**（含绑定、按钮动作、状态/只读行；旧版「重新运行初始化」在通用+关于重复出现，新版只保留维护分组一处，计 1 项）。
核对脚本：`python3 scripts/check_settings_ia.py --base 6acd92b`（绑定集合 diff / 搜索索引↔对照表↔页面锚点（索引文件本身不计入锚点来源，按 `.settingsAnchor`/`anchorID:` 匹配）/ 旧 tab 映射逐 case 解析校验 / AppSettings 零改动）。

新七页：通用 general / 录音与转写 recording / 字幕浮窗 overlay / AI ai / 连接器 connectors / 桌宠 pet / 隐私与数据 privacy。
旧 tab 深链兜底：capture→recording、engine→recording、about→general、connectors/overlay/ai/general 原样，新增 pet/privacy，未知值→general。
搜索索引与本表一一对应（同源生成，条目 id 即页面锚点 id；条件显示项另有 scroll 兜底锚点指向所属分组标题）。搜索除项名外还命中分组名与页名（搜「高级」「隐私」命中整组）；占位符只对桌宠名 key 填桌宠名，版本/占用/档案数显示占位说明，匹配不被占位符污染。跳转滚动请求滚动后即消费，回访页面不重复跳旧目标（高亮仍短暂保留）。

| # | 条目 id | 旧页 | 新页 | 分组(L10n key) | 项(L10n key) | 绑定属性/key 或动作 | 本地/联网 |
|---|---|---|---|---|---|---|---|
| 1 | `general.language` | general | general | `settings.interfaceSection` | `settings.language` | `$settings.languageMode` | 本地 |
| 2 | `general.appearance` | general | general | `settings.interfaceSection` | `settings.appearance` | `$settings.appearanceMode` | 本地 |
| 3 | `general.autoScroll` | general | general | `settings.reading` | `settings.autoScroll` | `$settings.autoScroll` | 本地 |
| 4 | `general.rerunOnboarding` | general+about(重复) | general | `settings.maintenance` | `settings.rerunOnboarding` | `setup.rerunOnboarding()` | 本地 |
| 119 | `general.exportDiagnostics` | 新增 | general | `settings.maintenance` | `general.exportDiagnostics` | `appState.exportSanitizedDiagnostics()` | 本地(脱敏报告) |
| 5 | `general.version` | about | general | `settings.versionSection` | `settings.version` | `UpdateService.currentVersion / settings.aboutBody` | 本地 |
| 6 | `general.autoCheckUpdates` | about | general | `settings.versionSection` | `update.autoCheck` | `$settings.autoCheckUpdates` | 联网(查版本) |
| 7 | `general.checkNow` | about | general | `settings.versionSection` | `update.checkNow` | `appState.checkForUpdates(manual:)` | 联网 |
| 8 | `general.downloadUpdate` | about | general | `settings.versionSection` | `update.downloadAndUpdate` | `appState.showUpdateSheet (有新版时)` | 联网 |
| 9 | `general.repoLink` | about | general | `about.openSource` | `about.repository` | `NSWorkspace.open(repoURL)` | 联网(打开浏览器) |
| 10 | `general.releasesLink` | about | general | `about.openSource` | `about.releases` | `NSWorkspace.open(releasesPageURL)` | 联网(打开浏览器) |
| 11 | `general.issuesLink` | about | general | `about.openSource` | `about.issues` | `NSWorkspace.open(issuesURL)` | 联网(打开浏览器) |
| 12 | `general.license` | about | general | `about.openSource` | `about.license` | `只读 MIT License` | 本地 |
| 13 | `recording.captureSystem` | capture | recording | `settings.captureSources` | `settings.captureSystem` | `$settings.captureSystem` | 本地 |
| 14 | `recording.captureMic` | capture | recording | `settings.captureSources` | `settings.captureMic` | `$settings.captureMic` | 本地 |
| 115 | `recording.micDevice` | 新增 | recording | `settings.captureSources` | `settings.micDevice` | `$settings.preferredMicUID` | 本地 |
| 116 | `recording.saveAudioFiles` | 新增 | recording | `settings.captureSources` | `settings.saveAudioFiles` | `$settings.saveAudioFiles` | 本地 |
| 101 | `recording.silenceAlert` | 新增 | recording | `settings.captureSources` | `settings.silenceAlert` | `$settings.silenceAlertEnabled` | 本地 |
| 102 | `recording.meetingAlert` | 新增 | recording | `settings.captureSources` | `settings.meetingAlert` | `$settings.meetingAlertEnabled` | 本地 |
| 120 | `recording.autoStopMeeting` | 新增 | recording | `settings.captureSources` | `settings.autoStopMeeting` | `$settings.autoStopWhenMeetingEnds` | 本地 |
| 117 | `recording.osNotifications` | 新增 | recording | `settings.captureSources` | `settings.osNotifications` | `$settings.osNotificationsEnabled` | 本地 |
| 118 | `recording.compliancePrompt` | 新增 | recording | `settings.captureSources` | `settings.compliancePrompt` | `$settings.recordingCompliancePromptEnabled` | 本地 |
| 15 | `recording.memoHotKeyEnabled` | general | recording | `settings.memoSection` | `settings.memoHotKey` | `$settings.memoHotKeyEnabled` | 本地 |
| 16 | `recording.memoHotKeyRecord` | general | recording | `settings.memoSection` | `hotkey.label` | `appState.toggleHotKeyRecording() / settings.resetMemoHotKey()` | 本地 |
| 103 | `recording.memoHotKeyMode` | 新增 | recording | `settings.memoSection` | `hotkey.mode` | `$settings.memoHotKeyMode` | 本地 |
| 104 | `recording.memoAutoPaste` | 新增 | recording | `settings.memoSection` | `memo.autoPaste` | `$settings.memoAutoPasteEnabled` | 本地 |
| 105 | `recording.memoAutoPolish` | 新增 | recording | `settings.memoSection` | `memo.autoPolish` | `$settings.memoAutoPolishEnabled` | 联网(可选润色) |
| 17 | `recording.engineStatus` | engine | recording | `settings.engineStatus` | `settings.engineStatus` | `setup.engineReady 状态行` | 本地 |
| 18 | `recording.engineInstall` | engine | recording | `settings.engineStatus` | `settings.engineInstall` | `setup.runEngineSetup() (安装/修复)` | 联网(下载模型) |
| 124 | `recording.setupMirror` | 新增 | recording | `settings.engineStatus` | `setup.mirror` | `$setup.setupUseMirror` | 联网(下载源) |
| 19 | `recording.asrModelFamily` | engine | recording | `settings.engine` | `settings.asrModelFamily` | `$settings.asrModelFamily` | 本地 |
| 20 | `recording.asrLanguageHint` | engine | recording | `settings.engine` | `settings.asrLanguageHint` | `$settings.asrLanguageHint (Whisper 时)` | 本地 |
| 21 | `recording.whisperDownload` | engine | recording | `settings.engine` | `settings.whisperDownload` | `setup.runWhisperSetup() (Whisper 时)` | 联网(下载模型) |
| 22 | `recording.asrEngineMode` | engine | recording | `settings.engine` | `settings.enginePicker` | `$settings.asrEngineMode (+当前引擎只读)` | 本地 |
| 125 | `recording.asrGlossary` | 新增 | recording | `settings.engine` | `settings.asrGlossary` | `ASRGlossaryEditorSheet` | 本地 |
| 23 | `recording.voiceprintEnabled` | engine | recording | `voiceprint.section` | `voiceprint.enable` | `$settings.voiceprintEnabled` | 本地 |
| 24 | `recording.voiceprintDownload` | engine | recording | `voiceprint.section` | `voiceprint.download` | `setup.runVoiceprintSetup()` | 联网(下载模型) |
| 25 | `recording.voiceprintProfiles` | engine | recording | `voiceprint.section` | `voiceprint.profiles` | `voiceprints.profiles 列表/删除 (有档案时)` | 本地 |
| 26 | `recording.pythonPath` | engine | recording | `settings.advanced` | `settings.pythonPath` | `$settings.pythonPath` | 本地 |
| 27 | `recording.modelDir` | engine | recording | `settings.advanced` | `settings.modelDir` | `$settings.modelDir` | 本地 |
| 28 | `recording.vadModelPath` | engine | recording | `settings.advanced` | `settings.vadPath` | `$settings.vadModelPath` | 本地 |
| 29 | `recording.workerPath` | engine | recording | `settings.advanced` | `settings.workerPath` | `$settings.workerPath` | 本地 |
| 30 | `overlay.showOverlay` | overlay | overlay | `settings.panel` | `settings.showOverlay` | `$settings.showOverlay` | 本地 |
| 31 | `overlay.showFloatingBar` | overlay | overlay | `settings.panel` | `settings.showFloatingBar` | `$settings.showFloatingBar` | 本地 |
| 32 | `overlay.showOriginal` | overlay | overlay | `settings.panel` | `settings.showOriginal` | `$settings.showOriginal` | 本地 |
| 33 | `overlay.showTranslation` | overlay | overlay | `settings.panel` | `settings.showTranslation` | `$settings.showTranslation` | 本地 |
| 34 | `overlay.edgeSnap` | overlay | overlay | `settings.panel` | `settings.edgeSnap` | `$settings.overlayEdgeSnap` | 本地 |
| 35 | `overlay.fontSize` | overlay | overlay | `settings.style` | `settings.fontSize` | `$settings.subtitleFontSize` | 本地 |
| 36 | `overlay.opacity` | overlay | overlay | `settings.style` | `settings.opacity` | `$settings.overlayOpacity` | 本地 |
| 37 | `overlay.width` | overlay | overlay | `settings.style` | `settings.overlayWidth` | `$settings.overlayWidth` | 本地 |
| 38 | `overlay.height` | overlay | overlay | `settings.style` | `settings.overlayHeight` | `$settings.overlayMaxHeight` | 本地 |
| 39 | `overlay.preview` | overlay | overlay | `settings.preview` | `settings.preview` | `OverlayStylePreview 只读预览` | 本地 |
| 40 | `ai.provider` | ai | ai | `settings.llmSection` | `settings.translationService` | `$settings.translationProvider` | 视配置(Ollama本地/其余联网) |
| 41 | `ai.apiProtocol` | ai | ai | `settings.llmSection` | `settings.apiProtocol` | `$settings.translationAPIProtocol (自定义时)` | 视配置 |
| 42 | `ai.baseURL` | ai | ai | `settings.interface` | `settings.baseURL` | `$settings.translationBaseURL` | 视配置 |
| 43 | `ai.model` | ai | ai | `settings.interface` | `settings.model` | `$settings.translationModel` | 视配置 |
| 113 | `ai.fastModel` | 新增 | ai | `settings.interface` | `settings.fastModel` | `$settings.translationFastModel` | 视配置 |
| 114 | `ai.reasoningEffort` | 新增 | ai | `settings.interface` | `settings.reasoningEffort` | `$settings.responsesReasoningEffort (Responses 时)` | 本地参数 |
| 44 | `ai.apiKey` | ai | ai | `settings.interface` | `settings.apiKey` | `$settings.apiKeyInput (钥匙串)` | 视配置 |
| 45 | `ai.test` | ai | ai | `settings.interface` | `ai.testButton` | `intelligence.testAIConnection()` | 视配置 |
| 46 | `ai.autoTranslate` | ai | ai | `settings.aiAutomation` | `settings.autoTranslateMeeting` | `$settings.autoTranslateMeeting` | 视配置(逐字稿发LLM) |
| 47 | `ai.targetLanguage` | ai | ai | `settings.aiAutomation` | `settings.targetLanguage` | `$settings.translationTargetLanguage` | 本地 |
| 48 | `ai.autoTitle` | ai | ai | `settings.aiAutomation` | `settings.autoTitle` | `$settings.autoTitleOnStop` | 视配置 |
| 49 | `ai.autoSummary` | ai | ai | `settings.aiAutomation` | `settings.autoSummary` | `$settings.autoSummaryOnStop` | 视配置 |
| 50 | `ai.autoMinutes` | ai | ai | `settings.aiAutomation` | `settings.autoMinutes` | `$settings.autoMinutesOnStop` | 视配置 |
| 123 | `ai.autoProofread` | 新增 | ai | `settings.aiAutomation` | `settings.autoProofread` | `$settings.autoProofreadOnStop` | 视配置(逐字稿发LLM) |
| 119 | `ai.summaryLanguage` | 新增 | ai | `settings.aiAutomation` | `settings.summaryLanguage` | `$settings.summaryLanguage` | 本地 |
| 51 | `ai.scout` | connectors | ai | `settings.scoutSection` | `connectors.proactiveScout` | `$settings.proactiveScoutEnabled` | 视配置(逐字稿发LLM) |
| 52 | `ai.replySprout` | general(桌宠区) | ai | `settings.scoutSection` | `settings.replySprout` | `$settings.replySproutEnabled` | 视配置(画面文字总闸约束) |
| 108 | `connectors.agentMode` | 新增 | connectors | `agent.modeSection` | `agent.modeTitle` | `$settings.agentExecutionMode` | 视配置 |
| 109 | `connectors.externalAgent` | 新增 | connectors | `agent.externalSection` | `agent.externalTitle` | `agentHub.externalRunner.config` | 本地(或配置网关) |
| 110 | `connectors.skills` | 新增 | connectors | `agent.skillsSection` | `agent.skillsTitle` | `agentHub.skillService.skills` | 视配置(白名单) |
| 111 | `connectors.mcp` | 新增 | connectors | `agent.mcpSection` | `agent.mcpTitle` | `agentHub.mcpService.servers` | 视配置(stdio/HTTP) |
| 53 | `connectors.historySource` | connectors | connectors | `settings.localSourceSection` | `connectors.historySource` | `$settings.historySourceEnabled` | 本地(本机索引) |
| 54 | `connectors.notionEnabled` | connectors | connectors | `connectors.notionSection` | `connectors.notionEnable` | `$settings.notionEnabled` | 联网(检索关键词) |
| 55 | `connectors.notionToken` | connectors | connectors | `connectors.notionSection` | `connectors.notionToken` | `$settings.notionToken (钥匙串)` | 联网 |
| 56 | `connectors.notionTest` | connectors | connectors | `connectors.notionSection` | `connectors.test` | `intelligence.testConnector(notion)` | 联网 |
| 57 | `connectors.feishuEnabled` | connectors | connectors | `connectors.feishuSection` | `connectors.feishuEnable` | `$settings.feishuEnabled` | 联网(检索关键词) |
| 58 | `connectors.feishuAppID` | connectors | connectors | `connectors.feishuSection` | `connectors.feishuAppID` | `$settings.feishuAppID` | 联网 |
| 59 | `connectors.feishuAppSecret` | connectors | connectors | `connectors.feishuSection` | `connectors.feishuAppSecret` | `$settings.feishuAppSecret (钥匙串)` | 联网 |
| 60 | `connectors.feishuTest` | connectors | connectors | `connectors.feishuSection` | `connectors.test` | `intelligence.testConnector(feishu)` | 联网 |
| 61 | `connectors.customEnabled` | connectors | connectors | `connectors.customSection` | `connectors.customEnable` | `$settings.customConnectorEnabled` | 视配置(检索关键词；本机地址为本地) |
| 62 | `connectors.customName` | connectors | connectors | `connectors.customSection` | `connectors.customName` | `$settings.customConnectorName` | 本地 |
| 63 | `connectors.customURL` | connectors | connectors | `connectors.customSection` | `connectors.customURL` | `$settings.customConnectorURL` | 联网 |
| 64 | `connectors.customToken` | connectors | connectors | `connectors.customSection` | `connectors.customToken` | `$settings.customConnectorToken (钥匙串)` | 联网 |
| 65 | `connectors.customTest` | connectors | connectors | `connectors.customSection` | `connectors.test` | `intelligence.testConnector(custom-http)` | 联网 |
| 66 | `pet.show` | general | pet | `settings.petAppearance` | `pet.show` | `$settings.showOctopusPet` | 本地 |
| 120 | `pet.summonHotKeyEnabled` | 新增 | pet | `settings.petAppearance` | `pet.summonHotKey` | `$settings.petSummonHotKeyEnabled` | 本地 |
| 121 | `pet.summonHotKeyRecord` | 新增 | pet | `settings.petAppearance` | `pet.summonHotKeyLabel` | `$settings.petSummonHotKeyCode / Modifiers` | 本地 |
| 67 | `pet.activity` | general | pet | `settings.petAppearance` | `pet.activity` | `$settings.petActivityLevel` | 本地 |
| 68 | `pet.autoPeek` | general | pet | `settings.petAppearance` | `pet.autoPeek` | `$settings.petAutoPeek` | 本地 |
| 122 | `pet.followActiveScreen` | 新增 | pet | `settings.petAppearance` | `pet.followActiveScreen` | `$settings.petFollowActiveScreen` | 本地 |
| 69 | `pet.outfit` | general | pet | `settings.petAppearance` | `pet.outfit` | `$settings.petOutfitChoice` | 本地 |
| 70 | `pet.birthdayMonth` | general | pet | `settings.petAppearance` | `pet.birthdayMonth` | `$settings.petBirthdayMonth` | 本地 |
| 71 | `pet.birthdayDay` | general | pet | `settings.petAppearance` | `pet.birthdayDay` | `$settings.petBirthdayDay` | 本地 |
| 72 | `pet.name` | general(PetVoice) | pet | `voice.section` | `voice.name` | `$settings.petName` | 本地 |
| 73 | `pet.wakeEnabled` | general(PetVoice) | pet | `voice.section` | `voice.wakeToggle` | `$settings.petWakeEnabled (+状态行)` | 本地(音频不落盘) |
| 74 | `pet.wakeTest` | general(PetVoice) | pet | `voice.section` | `voice.wakeTest` | `voice.recheckWake() + 诊断行` | 本地 |
| 75 | `pet.wakeDownload` | general(PetVoice) | pet | `voice.section` | `voice.downloadModel` | `setup.runWakeWordSetup() (缺模型时)` | 联网(下载模型) |
| 76 | `pet.wakeImport` | general(PetVoice) | pet | `voice.section` | `voice.importModel` | `setup.chooseLocalWakeModelDirectory() (缺模型时)` | 本地 |
| 77 | `pet.setupMirror` | general(PetVoice) | pet | `voice.section` | `setup.mirror` | `$setup.setupUseMirror (缺模型时)` | 联网(下载源) |
| 78 | `pet.openEngineSetup` | general(PetVoice) | pet | `voice.section` | `voice.openEngineSetup` | `setup.openEngineSetup() (缺原生库时)` | 本地 |
| 79 | `pet.speechEnabled` | general(PetVoice) | pet | `settings.petSpeech` | `voice.speechToggle` | `$settings.petSpeechEnabled` | 视TTS配置 |
| 112 | `pet.bargeInMode` | 新增 | pet | `settings.petSpeech` | `voice.bargeInMode` | `$settings.voiceBargeInMode` | 本地 |
| 80 | `pet.ttsProvider` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsProvider` | `$settings.ttsProvider` | 视配置(系统/本地/联网) |
| 81 | `pet.ttsReuseLLM` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsReuseLLM` | `$settings.ttsReuseLLMConfig (OpenAI兼容时)` | 联网 |
| 82 | `pet.ttsBaseURL` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsBaseURL` | `$settings.ttsBaseURL (不复用时)` | 联网 |
| 83 | `pet.ttsAPIKey` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsAPIKey` | `$settings.ttsAPIKeyInput (钥匙串,不复用时)` | 联网 |
| 84 | `pet.ttsGroupID` | 新增 | pet | `settings.petSpeech` | `voice.ttsGroupID` | `$settings.ttsGroupID (MiniMax 时)` | 联网 |
| 85 | `pet.ttsModel` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsModel` | `$settings.ttsModel (远端TTS时)` | 联网 |
| 86 | `pet.ttsVoice` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsVoice` | `$settings.ttsVoice (远端TTS时)` | 联网 |
| 87 | `pet.ttsStyle` | 新增 | pet | `settings.petSpeech` | `voice.ttsStyleInstruction` | `$settings.ttsStyleInstruction (MiMo/OpenAI)` | 联网 |
| 88 | `pet.ttsSpeed` | 新增 | pet | `settings.petSpeech` | `voice.ttsSpeed` | `$settings.ttsSpeed` | 本地参数 |
| 89 | `pet.ttsSherpaDir` | general(PetVoice) | pet | `settings.petSpeech` | `voice.ttsSherpaDir` | `$settings.ttsSherpaModelDir (本地sherpa时)` | 本地 |
| 107 | `pet.ttsSherpaSpeakerID` | 新增 | pet | `settings.petSpeech` | `voice.ttsSherpaSpeakerID` | `$settings.ttsSherpaSpeakerID (多音色包)` | 本地 |
| 90 | `pet.talk` | general(PetVoice) | pet | `settings.petSpeech` | `voice.talk` | `voice.beginVoiceInput()` | 本地识别/视问答配置 |
| 91 | `pet.testSpeech` | general(PetVoice) | pet | `settings.petSpeech` | `voice.testSpeech` | `voice.testSpeechConfiguration(...)` | 视TTS配置 |
| 92 | `pet.continuousWatching` | general(桌宠区) | pet | `settings.petPerception` | `settings.continuousWatching` | `$settings.continuousWatchingEnabled` | 本地OCR |
| 93 | `pet.screenTextToLLM` | general(桌宠区) | pet | `settings.petPerception` | `settings.screenTextToLLM` | `$settings.screenTextToLLMEnabled` | 联网(画面文字发LLM) |
| 94 | `storage.dataPath` | 新增 | storage | `settings.data` | `storage.currentLocation` | `appState.currentDataDirectoryURL` | 本地 |
| 95 | `storage.changePath` | 新增 | storage | `settings.data` | `storage.changeLocation` | `appState.applyDataDirectoryChange(...)` | 本地 |
| 96 | `storage.openDataFolder` | 新增 | storage | `settings.data` | `settings.openDataFolder` | `appState.openDataFolder()` | 本地 |
| 121 | `storage.backupExport` | 新增 | storage | `settings.data` | `storage.backupExport` | `appState.exportBackupArchive()` | 本地 |
| 122 | `storage.backupImport` | 新增 | storage | `settings.data` | `storage.backupImport` | `appState.importBackupArchive()` | 本地 |
| 106 | `storage.audioRetention` | 新增 | storage | `storage.retentionSection` | `storage.audioRetention` | `$settings.audioRetentionDays` | 本地 |
| 97 | `storage.storageUsed` | 新增 | storage | `storage.summarySection` | `settings.storageUsedLabel` | `library.storageBytes 只读` | 本地 |
| 98 | `privacy.storageUsed` | general | privacy | `settings.data` | `settings.storageUsed` | `library.storageBytes 只读` | 本地 |
| 99 | `privacy.dataPath` | general | privacy | `settings.data` | `settings.dataPath` | `只读路径说明` | 本地 |
| 100 | `privacy.openDataFolder` | general | privacy | `settings.data` | `settings.openDataFolder` | `appState.openDataFolder()` | 本地 |

## 新增（非旧项搬运）

- 侧栏设置搜索（标题子串匹配，中英标题均可命中；点击跳页+滚动+短暂高亮）。
- 路标状态行：AI Scout 分组↔连接器互跳；桌宠感知拟回复状态→AI；桌宠 TTS→AI 大模型配置；隐私页外发总览各项→开关处。均为只读状态+跳转，不新增开关、不改状态。
- 隐私页外发总览（画面文字/逐字稿发 LLM/连接器关键词/语音回复文本 TTS/声纹/唤醒音频，只读镜像）+ 本地数据（由通用页数据分组迁入，见上表 91–93）。总览状态按实际开关与端点判定（大模型未配置=不发送、本机地址=本地、Scout/自动化全关=仅手动、连接器关键词随 Scout 开关、声纹禁用仍显示已建档份数、云端 TTS 联网/系统与本地 sherpa 本地）；范围为自动/后台外发，手动触发、测试连接、查更新与模型下载不在总览内（页内注明）。TTS 行为新增路标行，不计入 93 项盘点。
- 分组隐私徽标（本地/联网/视配置）与录音页、桌宠页页内锚点条。徽标按实际端点/动作判定：大模型徽标看配置地址是否本机（不看服务商名），自定义连接器本机地址标本地，含模型下载的分组（引擎状态/识别引擎/声纹/桌宠名字与语音）标视配置。
- 改名：AI 服务→大模型服务（设置/初始化向导/错误提示/洞察问答提示同步，L10n key 不变）；数据源→连接器（页名与同类措辞，key 不变）。

## 备注

- 旧 SettingsView 内未被引用的 topActionHeader/detailTitle 副本（主窗口同名实现仍在 Views.swift）随抽出删除，非设置项。
- 桌宠外观项旧版仅在桌宠开启时显示；新版常显但桌宠关闭时禁用（纯 UI 可见性，绑定与行为不变），保证搜索可定位。生日「日」同理常显、未设月时禁用。感知/隐私开关（持续感知、画面文字可发给大模型）例外：桌宠关闭时仍可改（关隐私闸不应先开桌宠），页内注明开启桌宠并吸附后生效。
- 连接器计数口径全站统一：外部连接器按「已启用且凭据齐全」（与实际检索的启用条件一致）计数，本地历史源单列，不再混算。AI 页路标与隐私页总览同口径。
- 高级路径折叠标题与分组标题去重（分组「高级（手动指定路径）」/ 折叠行「路径设置」）。
- 高级路径旧版为常显分组；新版折叠（DisclosureGroup），搜索跳入时自动展开。
