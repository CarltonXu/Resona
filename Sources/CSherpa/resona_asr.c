// Resona native ASR shim: Silero VAD + SenseVoice via sherpa-onnx C API.
// Mirrors asr/worker.py exactly (512-sample windows, VAD thresholds,
// use_itn) so native and Python engines produce the same segments.
#include "resona_asr.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sherpa-onnx/c-api/c-api.h"

#define kTracks 2
#define kWindow 512
#define kSampleRate 16000
#define kSpeakerWindowSamples 32000
#define kSpeakerWindowStride 14000
#define kSpeakerWindowMinTail 12000
#define kSpeakerWindowMinRms 0.0025
#define kSpeakerWindowMinActiveRatio 0.20
#define kSpeakerWindowActiveLevel 0.005
#define kMaxSpeakerWindows 32

typedef const SherpaOnnxOfflineRecognizer *(*CreateRecognizerFn)(
    const SherpaOnnxOfflineRecognizerConfig *);
typedef void (*DestroyRecognizerFn)(const SherpaOnnxOfflineRecognizer *);
typedef const SherpaOnnxOfflineStream *(*CreateStreamFn)(
    const SherpaOnnxOfflineRecognizer *);
typedef void (*DestroyStreamFn)(const SherpaOnnxOfflineStream *);
typedef void (*AcceptWaveformFn)(const SherpaOnnxOfflineStream *, int32_t,
                                 const float *, int32_t);
typedef void (*DecodeFn)(const SherpaOnnxOfflineRecognizer *,
                         const SherpaOnnxOfflineStream *);
typedef const SherpaOnnxOfflineRecognizerResult *(*GetResultFn)(
    const SherpaOnnxOfflineStream *);
typedef void (*DestroyResultFn)(const SherpaOnnxOfflineRecognizerResult *);
typedef const SherpaOnnxVoiceActivityDetector *(*CreateVadFn)(
    const SherpaOnnxVadModelConfig *, float);
typedef void (*DestroyVadFn)(const SherpaOnnxVoiceActivityDetector *);
typedef void (*VadAcceptFn)(const SherpaOnnxVoiceActivityDetector *,
                            const float *, int32_t);
typedef int32_t (*VadEmptyFn)(const SherpaOnnxVoiceActivityDetector *);
typedef int32_t (*VadDetectedFn)(const SherpaOnnxVoiceActivityDetector *);
typedef const SherpaOnnxSpeechSegment *(*VadFrontFn)(
    const SherpaOnnxVoiceActivityDetector *);
typedef void (*VadPopFn)(const SherpaOnnxVoiceActivityDetector *);
typedef void (*VadFlushFn)(const SherpaOnnxVoiceActivityDetector *);
typedef void (*DestroySegmentFn)(const SherpaOnnxSpeechSegment *);
typedef const char *(*VersionFn)(void);
typedef const SherpaOnnxSpeakerEmbeddingExtractor *(*CreateSpkExtractorFn)(
    const SherpaOnnxSpeakerEmbeddingExtractorConfig *);
typedef void (*DestroySpkExtractorFn)(
    const SherpaOnnxSpeakerEmbeddingExtractor *);
typedef int32_t (*SpkDimFn)(const SherpaOnnxSpeakerEmbeddingExtractor *);
typedef const SherpaOnnxOnlineStream *(*SpkCreateStreamFn)(
    const SherpaOnnxSpeakerEmbeddingExtractor *);
typedef void (*SpkDestroyOnlineStreamFn)(const SherpaOnnxOnlineStream *);
typedef void (*SpkAcceptWaveFn)(const SherpaOnnxOnlineStream *, int32_t,
                                const float *, int32_t);
typedef void (*SpkInputFinishedFn)(const SherpaOnnxOnlineStream *);
typedef int32_t (*SpkIsReadyFn)(const SherpaOnnxSpeakerEmbeddingExtractor *,
                                const SherpaOnnxOnlineStream *);
typedef const float *(*SpkComputeFn)(
    const SherpaOnnxSpeakerEmbeddingExtractor *,
    const SherpaOnnxOnlineStream *);
typedef void (*SpkDestroyEmbeddingFn)(const float *);

typedef struct SegmentNode {
  ResonaSegment segment;
  struct SegmentNode *next;
} SegmentNode;

// Streaming partials: keep a rolling window of recent audio per track
// so the in-progress utterance is re-decoded every ~0.6 s (capped at 8 s).
#define kHistorySeconds 14
#define kPartialIntervalSamples 6400   // SenseVoice default: 0.4 s at 16 kHz
#define kPartialMinSamples 6400        // don't preview < 0.4 s of speech
#define kPartialMaxSamples 128000      // cap SenseVoice preview window at 8 s
#define kWhisperPartialIntervalSamples 28800  // Whisper CPU protection: 1.8 s
#define kWhisperPartialMinSamples 16000       // don't preview < 1.0 s for Whisper
#define kWhisperPartialMaxSamples 64000       // cap Whisper preview window at 4 s

typedef struct TrackState {
  const SherpaOnnxVoiceActivityDetector *vad;
  float pending[kWindow];
  int32_t pending_count;
  SegmentNode *head;
  SegmentNode *tail;
  float *history;              // rolling float audio, kHistorySeconds max
  int64_t history_start;       // absolute sample index of history[0]
  int32_t history_count;
  int64_t total_samples;       // absolute samples fed so far
  int64_t last_final_end;      // absolute end of last final segment
  int64_t last_partial_at;     // total_samples at last partial decode
} TrackState;

struct ResonaASR {
  void *handle;
  const SherpaOnnxOfflineRecognizer *recognizer;
  TrackState tracks[kTracks];
  CreateStreamFn create_stream;
  DestroyStreamFn destroy_stream;
  AcceptWaveformFn accept_waveform;
  DecodeFn decode;
  GetResultFn get_result;
  DestroyResultFn destroy_result;
  DestroyRecognizerFn destroy_recognizer;
  CreateVadFn create_vad;
  DestroyVadFn destroy_vad;
  char *vad_model;
  int32_t batch_mode;
  int32_t partial_interval_samples;
  int32_t partial_min_samples;
  int32_t partial_max_samples;
  VadAcceptFn vad_accept;
  VadEmptyFn vad_empty;
  VadDetectedFn vad_detected;
  VadFrontFn vad_front;
  VadPopFn vad_pop;
  VadFlushFn vad_flush;
  DestroySegmentFn destroy_segment;
  VersionFn version;
  const SherpaOnnxSpeakerEmbeddingExtractor *spk_extractor;
  int32_t spk_dim;
  CreateSpkExtractorFn spk_create_extractor;
  DestroySpkExtractorFn spk_destroy_extractor;
  SpkDimFn spk_get_dim;
  SpkCreateStreamFn spk_create_stream;
  SpkDestroyOnlineStreamFn spk_destroy_stream;
  SpkAcceptWaveFn spk_accept_waveform;
  SpkInputFinishedFn spk_input_finished;
  SpkIsReadyFn spk_is_ready;
  SpkComputeFn spk_compute;
  SpkDestroyEmbeddingFn spk_destroy_embedding;
};

static void set_err(char *err, int32_t err_len, const char *message) {
  if (err && err_len > 0) snprintf(err, (size_t)err_len, "%s", message);
}

static void *sym(void *handle, const char *name, char *err, int32_t err_len) {
  void *p = dlsym(handle, name);
  if (!p) {
    char buf[256];
    snprintf(buf, sizeof(buf), "missing symbol %s in sherpa-onnx library",
             name);
    set_err(err, err_len, buf);
  }
  return p;
}

static char *dup_or_empty(const char *s) {
  const char *src = s ? s : "";
  size_t len = strlen(src) + 1;
  char *copy = (char *)malloc(len);
  if (copy) memcpy(copy, src, len);
  return copy;
}

static void free_segment_payload(ResonaSegment *segment) {
  if (!segment) return;
  free(segment->text);
  free(segment->lang);
  free(segment->embedding);
  if (segment->speaker_windows) {
    for (int32_t i = 0; i < segment->speaker_window_count; i++) {
      free(segment->speaker_windows[i].embedding);
    }
    free(segment->speaker_windows);
  }
}

static void enqueue(TrackState *track, ResonaSegment segment) {
  SegmentNode *node = (SegmentNode *)malloc(sizeof(SegmentNode));
  if (!node) {
    free_segment_payload(&segment);
    return;
  }
  node->segment = segment;
  node->next = NULL;
  if (track->tail) {
    track->tail->next = node;
  } else {
    track->head = node;
  }
  track->tail = node;
}

static float *compute_embedding(ResonaASR *asr, const float *samples,
                                int32_t n) {
  if (!asr || !samples || n <= 0 || !asr->spk_extractor || asr->spk_dim <= 0) {
    return NULL;
  }
  const SherpaOnnxOnlineStream *stream =
      asr->spk_create_stream(asr->spk_extractor);
  if (!stream) return NULL;
  asr->spk_accept_waveform(stream, kSampleRate, samples, n);
  asr->spk_input_finished(stream);
  float *copy = NULL;
  if (asr->spk_is_ready(asr->spk_extractor, stream)) {
    const float *embedding = asr->spk_compute(asr->spk_extractor, stream);
    if (embedding) {
      copy = (float *)malloc((size_t)asr->spk_dim * sizeof(float));
      if (copy) {
        memcpy(copy, embedding, (size_t)asr->spk_dim * sizeof(float));
      }
      asr->spk_destroy_embedding(embedding);
    }
  }
  asr->spk_destroy_stream(stream);
  return copy;
}

static int speaker_window_has_energy(const float *samples, int32_t n) {
  if (!samples || n <= 0) return 0;
  double sum_sq = 0.0;
  int32_t active = 0;
  for (int32_t i = 0; i < n; i++) {
    double sample = (double)samples[i];
    sum_sq += sample * sample;
    if (sample > kSpeakerWindowActiveLevel ||
        sample < -kSpeakerWindowActiveLevel) {
      active++;
    }
  }
  double mean_sq = sum_sq / (double)n;
  return mean_sq >= (kSpeakerWindowMinRms * kSpeakerWindowMinRms) &&
         (double)active / (double)n >= kSpeakerWindowMinActiveRatio;
}

static int extract_speaker_windows(ResonaASR *asr, ResonaSegment *out,
                                   const float *samples, int32_t n,
                                   int64_t start_sample) {
  if (!asr || !out || !samples || n < kSpeakerWindowSamples ||
      !asr->spk_extractor || asr->spk_dim <= 0) {
    return -1;
  }
  int32_t starts[kMaxSpeakerWindows];
  int32_t count = 0;
  for (int32_t start = 0;
       start + kSpeakerWindowSamples <= n && count < kMaxSpeakerWindows;
       start += kSpeakerWindowStride) {
    starts[count++] = start;
  }
  int32_t last_start = n - kSpeakerWindowSamples;
  if (count < kMaxSpeakerWindows && count > 0 &&
      last_start - starts[count - 1] >= kSpeakerWindowMinTail &&
      last_start != starts[count - 1]) {
    starts[count++] = last_start;
  }
  if (count == 0) return -1;
  ResonaSpeakerWindow *windows = (ResonaSpeakerWindow *)calloc(
      (size_t)count, sizeof(ResonaSpeakerWindow));
  if (!windows) return -1;
  int32_t valid = 0;
  int32_t energy_candidates = 0;
  for (int32_t i = 0; i < count; i++) {
    const float *window_samples = samples + starts[i];
    if (!speaker_window_has_energy(window_samples, kSpeakerWindowSamples)) {
      continue;
    }
    energy_candidates++;
    float *embedding = compute_embedding(asr, window_samples,
                                         kSpeakerWindowSamples);
    if (!embedding) continue;
    windows[valid].start_sample = start_sample + starts[i];
    windows[valid].num_samples = kSpeakerWindowSamples;
    windows[valid].embedding = embedding;
    windows[valid].embedding_dim = asr->spk_dim;
    valid++;
  }
  if (valid == 0) {
    free(windows);
    return energy_candidates == 0 ? 0 : -1;
  }
  out->speaker_windows = windows;
  out->speaker_window_count = valid;
  return 1;
}

static void decode_audio(ResonaASR *asr, TrackState *track,
                         int64_t start_sample, const float *samples,
                         int32_t n, int32_t is_partial) {
  const SherpaOnnxOfflineStream *stream = asr->create_stream(asr->recognizer);
  if (!stream) return;
  asr->accept_waveform(stream, kSampleRate, samples, n);
  asr->decode(asr->recognizer, stream);
  const SherpaOnnxOfflineRecognizerResult *result = asr->get_result(stream);
  if (result && result->text && result->text[0] != '\0') {
    ResonaSegment out;
    out.start_sample = start_sample;
    out.num_samples = n;
    out.text = dup_or_empty(result->text);
    out.lang = dup_or_empty(result->lang);
    out.is_partial = is_partial;
    out.embedding = NULL;
    out.embedding_dim = 0;
    out.speaker_windows = NULL;
    out.speaker_window_count = 0;

    if (!is_partial && n >= kSampleRate && asr->spk_extractor && asr->spk_dim > 0) {
      if (n >= kSpeakerWindowSamples) {
        int window_status = extract_speaker_windows(
            asr, &out, samples, n, start_sample);
        if (window_status < 0) {
          out.embedding = compute_embedding(asr, samples, n);
          if (out.embedding) out.embedding_dim = asr->spk_dim;
        }
      } else {
        out.embedding = compute_embedding(asr, samples, n);
        if (out.embedding) out.embedding_dim = asr->spk_dim;
      }
    }
    enqueue(track, out);
  }
  if (result) asr->destroy_result(result);
  asr->destroy_stream(stream);
}

static void decode_segment(ResonaASR *asr, TrackState *track,
                           const SherpaOnnxSpeechSegment *segment) {
  decode_audio(asr, track, segment->start, segment->samples, segment->n, 0);
  track->last_final_end = segment->start + segment->n;
  track->last_partial_at = track->total_samples;
}

// Re-decode the still-open utterance from the rolling history.
static void maybe_partial(ResonaASR *asr, TrackState *track) {
  if (asr->batch_mode) return;
  if (!asr->vad_detected || !asr->vad_detected(track->vad)) return;
  int32_t partial_interval = asr->partial_interval_samples > 0
      ? asr->partial_interval_samples : kPartialIntervalSamples;
  if (track->total_samples - track->last_partial_at < partial_interval) {
    return;
  }
  int64_t start = track->last_final_end;
  if (start < track->history_start) start = track->history_start;
  int64_t available = track->total_samples - start;
  int32_t partial_min = asr->partial_min_samples > 0
      ? asr->partial_min_samples : kPartialMinSamples;
  int32_t partial_max = asr->partial_max_samples > 0
      ? asr->partial_max_samples : kPartialMaxSamples;
  if (available < partial_min) return;
  if (available > partial_max) {
    start = track->total_samples - partial_max;
    available = partial_max;
  }
  int32_t offset = (int32_t)(start - track->history_start);
  if (offset < 0 || offset + available > track->history_count) return;
  track->last_partial_at = track->total_samples;
  decode_audio(asr, track, start, track->history + offset,
               (int32_t)available, 1);
}

static void history_append(TrackState *track, const float *samples,
                           int32_t n) {
  const int32_t capacity = kHistorySeconds * kSampleRate;
  if (!track->history) {
    track->history = (float *)malloc((size_t)capacity * sizeof(float));
    if (!track->history) return;
    track->history_start = track->total_samples;
    track->history_count = 0;
  }
  if (track->history_count + n > capacity) {
    int32_t drop = track->history_count + n - capacity;
    if (drop > track->history_count) drop = track->history_count;
    memmove(track->history, track->history + drop,
            (size_t)(track->history_count - drop) * sizeof(float));
    track->history_count -= drop;
    track->history_start += drop;
  }
  int32_t take = n;
  if (take > capacity - track->history_count) {
    take = capacity - track->history_count;
  }
  memcpy(track->history + track->history_count, samples,
         (size_t)take * sizeof(float));
  track->history_count += take;
}

static int segment_has_energy(const SherpaOnnxSpeechSegment *segment) {
  if (!segment || !segment->samples || segment->n <= 0) return 0;
  double sum_sq = 0.0;
  for (int32_t i = 0; i < segment->n; i++) {
    double s = (double)segment->samples[i];
    sum_sq += s * s;
  }
  double mean_sq = sum_sq / (double)segment->n;
  // Drop pure electrical/muted-mic noise floor (RMS < 0.0025).
  return mean_sq >= (0.0025 * 0.0025);
}

static void drain_vad(ResonaASR *asr, TrackState *track) {
  while (!asr->vad_empty(track->vad)) {
    const SherpaOnnxSpeechSegment *segment = asr->vad_front(track->vad);
    if (segment && segment_has_energy(segment)) decode_segment(asr, track, segment);
    asr->vad_pop(track->vad);
    if (segment) asr->destroy_segment(segment);
  }
}

static const SherpaOnnxVoiceActivityDetector *create_track_vad(
    ResonaASR *asr, int track_index, int32_t batch_mode) {
  if (!asr || !asr->create_vad || !asr->vad_model) return NULL;
  SherpaOnnxVadModelConfig vad_config;
  memset(&vad_config, 0, sizeof(vad_config));
  vad_config.silero_vad.model = asr->vad_model;
  // Track 0 (system) needs higher sensitivity for attenuated meeting audio;
  // Track 1 (mic) uses a stricter threshold to ignore muted-mic clicks.
  vad_config.silero_vad.threshold = (track_index == 0) ? 0.40f : 0.52f;
  vad_config.silero_vad.min_silence_duration = batch_mode ? 1.2f : 0.42f;
  vad_config.silero_vad.min_speech_duration = (track_index == 0) ? 0.25f : 0.30f;
  vad_config.silero_vad.window_size = kWindow;
  vad_config.silero_vad.max_speech_duration = batch_mode ? 18.0f : 10.0f;
  vad_config.sample_rate = kSampleRate;
  vad_config.num_threads = 1;
  vad_config.provider = "cpu";
  return asr->create_vad(&vad_config, 120.0f);
}

static ResonaASR *resona_asr_create_with_config(
    const char *lib_dir, const SherpaOnnxOfflineRecognizerConfig *config,
    const char *vad_model, char *err, int32_t err_len) {
  char path[4096];
  snprintf(path, sizeof(path), "%s/libsherpa-onnx-c-api.dylib", lib_dir);
  void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    set_err(err, err_len, dlerror());
    return NULL;
  }

  ResonaASR *asr = (ResonaASR *)calloc(1, sizeof(ResonaASR));
  if (!asr) {
    dlclose(handle);
    set_err(err, err_len, "out of memory");
    return NULL;
  }
  asr->handle = handle;

  CreateRecognizerFn create_recognizer =
      (CreateRecognizerFn)sym(handle, "SherpaOnnxCreateOfflineRecognizer",
                              err, err_len);
  CreateVadFn create_vad = (CreateVadFn)sym(
      handle, "SherpaOnnxCreateVoiceActivityDetector", err, err_len);
  asr->create_stream = (CreateStreamFn)sym(
      handle, "SherpaOnnxCreateOfflineStream", err, err_len);
  asr->destroy_stream = (DestroyStreamFn)sym(
      handle, "SherpaOnnxDestroyOfflineStream", err, err_len);
  asr->accept_waveform = (AcceptWaveformFn)sym(
      handle, "SherpaOnnxAcceptWaveformOffline", err, err_len);
  asr->decode =
      (DecodeFn)sym(handle, "SherpaOnnxDecodeOfflineStream", err, err_len);
  asr->get_result = (GetResultFn)sym(
      handle, "SherpaOnnxGetOfflineStreamResult", err, err_len);
  asr->destroy_result = (DestroyResultFn)sym(
      handle, "SherpaOnnxDestroyOfflineRecognizerResult", err, err_len);
  asr->destroy_recognizer = (DestroyRecognizerFn)sym(
      handle, "SherpaOnnxDestroyOfflineRecognizer", err, err_len);
  asr->destroy_vad = (DestroyVadFn)sym(
      handle, "SherpaOnnxDestroyVoiceActivityDetector", err, err_len);
  asr->vad_accept = (VadAcceptFn)sym(
      handle, "SherpaOnnxVoiceActivityDetectorAcceptWaveform", err, err_len);
  asr->vad_empty = (VadEmptyFn)sym(
      handle, "SherpaOnnxVoiceActivityDetectorEmpty", err, err_len);
  // Optional: partial previews degrade gracefully without it.
  asr->vad_detected = (VadDetectedFn)dlsym(
      handle, "SherpaOnnxVoiceActivityDetectorDetected");
  asr->vad_front = (VadFrontFn)sym(
      handle, "SherpaOnnxVoiceActivityDetectorFront", err, err_len);
  asr->vad_pop = (VadPopFn)sym(handle, "SherpaOnnxVoiceActivityDetectorPop",
                               err, err_len);
  asr->vad_flush = (VadFlushFn)sym(
      handle, "SherpaOnnxVoiceActivityDetectorFlush", err, err_len);
  asr->destroy_segment = (DestroySegmentFn)sym(
      handle, "SherpaOnnxDestroySpeechSegment", err, err_len);
  asr->version =
      (VersionFn)sym(handle, "SherpaOnnxGetVersionStr", err, err_len);

  if (!create_recognizer || !create_vad || !asr->create_stream ||
      !asr->destroy_stream || !asr->accept_waveform || !asr->decode ||
      !asr->get_result || !asr->destroy_result || !asr->destroy_recognizer ||
      !asr->destroy_vad || !asr->vad_accept || !asr->vad_empty ||
      !asr->vad_front || !asr->vad_pop || !asr->vad_flush ||
      !asr->destroy_segment) {
    resona_asr_destroy(asr);
    return NULL;
  }

  asr->recognizer = create_recognizer(config);
  if (!asr->recognizer) {
    set_err(err, err_len, "failed to create offline ASR recognizer");
    resona_asr_destroy(asr);
    return NULL;
  }

  asr->create_vad = create_vad;
  asr->vad_model = vad_model ? strdup(vad_model) : NULL;
  asr->batch_mode = 0;
  asr->partial_interval_samples = kPartialIntervalSamples;
  asr->partial_min_samples = kPartialMinSamples;
  asr->partial_max_samples = kPartialMaxSamples;

  for (int i = 0; i < kTracks; i++) {
    asr->tracks[i].vad = create_track_vad(asr, i, 0);
    if (!asr->tracks[i].vad) {
      set_err(err, err_len, "failed to create Silero VAD");
      resona_asr_destroy(asr);
      return NULL;
    }
  }
  return asr;
}

void resona_asr_set_batch_mode(ResonaASR *asr, int32_t batch_mode) {
  if (!asr) return;
  int32_t normalized = batch_mode ? 1 : 0;
  if (asr->batch_mode == normalized) return;
  asr->batch_mode = normalized;
  if (!asr->create_vad || !asr->vad_model || !asr->destroy_vad) return;
  for (int i = 0; i < kTracks; i++) {
    const SherpaOnnxVoiceActivityDetector *replacement =
        create_track_vad(asr, i, normalized);
    if (replacement) {
      if (asr->tracks[i].vad) asr->destroy_vad(asr->tracks[i].vad);
      asr->tracks[i].vad = replacement;
      asr->tracks[i].pending_count = 0;
    }
  }
}

ResonaASR *resona_asr_create(const char *lib_dir, const char *model,
                             const char *tokens, const char *vad_model,
                             int32_t num_threads, char *err,
                             int32_t err_len) {
  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof(config));
  config.feat_config.sample_rate = kSampleRate;
  config.feat_config.feature_dim = 80;
  config.model_config.sense_voice.model = model;
  config.model_config.sense_voice.language = "auto";
  config.model_config.sense_voice.use_itn = 1;
  config.model_config.tokens = tokens;
  config.model_config.num_threads = num_threads > 0 ? num_threads : 2;
  config.model_config.provider = "cpu";
  config.decoding_method = "greedy_search";
  return resona_asr_create_with_config(lib_dir, &config, vad_model, err, err_len);
}

ResonaASR *resona_asr_create_whisper(
    const char *lib_dir, const char *encoder, const char *decoder,
    const char *tokens, const char *vad_model, const char *language,
    int32_t num_threads, char *err, int32_t err_len) {
  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof(config));
  config.feat_config.sample_rate = kSampleRate;
  config.feat_config.feature_dim = 80;
  config.model_config.whisper.encoder = encoder;
  config.model_config.whisper.decoder = decoder;
  config.model_config.whisper.language = (language && language[0]) ? language : "";
  config.model_config.whisper.task = "transcribe";
  config.model_config.whisper.tail_paddings = -1;
  config.model_config.tokens = tokens;
  config.model_config.num_threads = num_threads > 0 ? num_threads : 2;
  config.model_config.provider = "cpu";
  config.decoding_method = "greedy_search";
  ResonaASR *asr = resona_asr_create_with_config(lib_dir, &config, vad_model, err, err_len);
  if (asr) {
    asr->partial_interval_samples = kWhisperPartialIntervalSamples;
    asr->partial_min_samples = kWhisperPartialMinSamples;
    asr->partial_max_samples = kWhisperPartialMaxSamples;
  }
  return asr;
}

void resona_asr_feed(ResonaASR *asr, int32_t track_id, const int16_t *pcm,
                     int32_t num_samples) {
  if (!asr || track_id < 0 || track_id >= kTracks || !pcm) return;
  TrackState *track = &asr->tracks[track_id];
  int32_t offset = 0;
  while (offset < num_samples) {
    int32_t take = kWindow - track->pending_count;
    if (take > num_samples - offset) take = num_samples - offset;
    for (int32_t i = 0; i < take; i++) {
      track->pending[track->pending_count + i] =
          (float)pcm[offset + i] / 32768.0f;
    }
    track->pending_count += take;
    offset += take;
    if (track->pending_count == kWindow) {
      history_append(track, track->pending, kWindow);
      track->total_samples += kWindow;
      asr->vad_accept(track->vad, track->pending, kWindow);
      track->pending_count = 0;
      drain_vad(asr, track);
      maybe_partial(asr, track);
    }
  }
}

void resona_asr_flush(ResonaASR *asr, int32_t track_id) {
  if (!asr || track_id < 0 || track_id >= kTracks) return;
  TrackState *track = &asr->tracks[track_id];
  if (track->pending_count > 0) {
    memset(track->pending + track->pending_count, 0,
           (size_t)(kWindow - track->pending_count) * sizeof(float));
    asr->vad_accept(track->vad, track->pending, kWindow);
    track->pending_count = 0;
  }
  asr->vad_flush(track->vad);
  drain_vad(asr, track);
}

int32_t resona_asr_poll(ResonaASR *asr, int32_t track_id,
                        ResonaSegment *out) {
  if (!asr || track_id < 0 || track_id >= kTracks || !out) return 0;
  TrackState *track = &asr->tracks[track_id];
  SegmentNode *node = track->head;
  if (!node) return 0;
  track->head = node->next;
  if (!track->head) track->tail = NULL;
  *out = node->segment;
  free(node);
  return 1;
}

int32_t resona_asr_set_speaker_model(ResonaASR *asr, const char *spk_model,
                                     int32_t num_threads) {
  if (!asr || !asr->handle || !spk_model || !spk_model[0]) return 0;
  if (asr->spk_extractor && asr->spk_destroy_extractor) {
    asr->spk_destroy_extractor(asr->spk_extractor);
    asr->spk_extractor = NULL;
    asr->spk_dim = 0;
  }
  asr->spk_create_extractor = (CreateSpkExtractorFn)dlsym(
      asr->handle, "SherpaOnnxCreateSpeakerEmbeddingExtractor");
  asr->spk_destroy_extractor = (DestroySpkExtractorFn)dlsym(
      asr->handle, "SherpaOnnxDestroySpeakerEmbeddingExtractor");
  asr->spk_get_dim = (SpkDimFn)dlsym(
      asr->handle, "SherpaOnnxSpeakerEmbeddingExtractorDim");
  asr->spk_create_stream = (SpkCreateStreamFn)dlsym(
      asr->handle, "SherpaOnnxSpeakerEmbeddingExtractorCreateStream");
  asr->spk_destroy_stream = (SpkDestroyOnlineStreamFn)dlsym(
      asr->handle, "SherpaOnnxDestroyOnlineStream");
  asr->spk_accept_waveform = (SpkAcceptWaveFn)dlsym(
      asr->handle, "SherpaOnnxOnlineStreamAcceptWaveform");
  asr->spk_input_finished = (SpkInputFinishedFn)dlsym(
      asr->handle, "SherpaOnnxOnlineStreamInputFinished");
  asr->spk_is_ready = (SpkIsReadyFn)dlsym(
      asr->handle, "SherpaOnnxSpeakerEmbeddingExtractorIsReady");
  asr->spk_compute = (SpkComputeFn)dlsym(
      asr->handle, "SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding");
  asr->spk_destroy_embedding = (SpkDestroyEmbeddingFn)dlsym(
      asr->handle, "SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding");

  if (!asr->spk_create_extractor || !asr->spk_destroy_extractor ||
      !asr->spk_get_dim || !asr->spk_create_stream || !asr->spk_destroy_stream ||
      !asr->spk_accept_waveform || !asr->spk_input_finished ||
      !asr->spk_is_ready || !asr->spk_compute || !asr->spk_destroy_embedding) {
    return 0;
  }

  SherpaOnnxSpeakerEmbeddingExtractorConfig cfg;
  memset(&cfg, 0, sizeof(cfg));
  cfg.model = spk_model;
  cfg.num_threads = num_threads > 0 ? num_threads : 1;
  cfg.debug = 0;
  cfg.provider = "cpu";
  asr->spk_extractor = asr->spk_create_extractor(&cfg);
  if (!asr->spk_extractor) return 0;
  asr->spk_dim = asr->spk_get_dim(asr->spk_extractor);
  if (asr->spk_dim <= 0) {
    asr->spk_destroy_extractor(asr->spk_extractor);
    asr->spk_extractor = NULL;
    return 0;
  }
  return 1;
}

void resona_asr_free_segment(ResonaSegment *segment) {
  if (!segment) return;
  free_segment_payload(segment);
  segment->text = NULL;
  segment->lang = NULL;
  segment->embedding = NULL;
  segment->embedding_dim = 0;
  segment->speaker_windows = NULL;
  segment->speaker_window_count = 0;
}

void resona_asr_destroy(ResonaASR *asr) {
  if (!asr) return;
  if (asr->spk_extractor && asr->spk_destroy_extractor) {
    asr->spk_destroy_extractor(asr->spk_extractor);
    asr->spk_extractor = NULL;
  }
  for (int i = 0; i < kTracks; i++) {
    TrackState *track = &asr->tracks[i];
    SegmentNode *node = track->head;
    while (node) {
      SegmentNode *next = node->next;
      resona_asr_free_segment(&node->segment);
      free(node);
      node = next;
    }
    free(track->history);
    if (track->vad && asr->destroy_vad) asr->destroy_vad(track->vad);
  }
  if (asr->recognizer && asr->destroy_recognizer) {
    asr->destroy_recognizer(asr->recognizer);
  }
  free(asr->vad_model);
  if (asr->handle) dlclose(asr->handle);
  free(asr);
}

const char *resona_asr_version(ResonaASR *asr) {
  if (!asr || !asr->version) return "";
  return asr->version();
}

// MARK: - Keyword spotting (wake word)
//
// One spotter + one stream over the same dlopen'ed library.
// The caller owns microphone capture and fans PCM in; audio is
// consumed frame by frame and never buffered to disk here.

typedef const SherpaOnnxKeywordSpotter *(*CreateKwsFn)(
    const SherpaOnnxKeywordSpotterConfig *);
typedef void (*DestroyKwsFn)(const SherpaOnnxKeywordSpotter *);
typedef const SherpaOnnxOnlineStream *(*CreateKwsStreamFn)(
    const SherpaOnnxKeywordSpotter *);
typedef int32_t (*KwsReadyFn)(const SherpaOnnxKeywordSpotter *,
                              const SherpaOnnxOnlineStream *);
typedef void (*KwsDecodeFn)(const SherpaOnnxKeywordSpotter *,
                            const SherpaOnnxOnlineStream *);
typedef void (*KwsResetFn)(const SherpaOnnxKeywordSpotter *,
                           const SherpaOnnxOnlineStream *);
typedef const SherpaOnnxKeywordResult *(*KwsResultFn)(
    const SherpaOnnxKeywordSpotter *, const SherpaOnnxOnlineStream *);
typedef void (*DestroyKwsResultFn)(const SherpaOnnxKeywordResult *);

struct ResonaKWS {
  void *handle;
  const SherpaOnnxKeywordSpotter *spotter;
  const SherpaOnnxOnlineStream *stream;
  KwsReadyFn is_ready;
  KwsDecodeFn decode;
  KwsResetFn reset;
  KwsResultFn get_result;
  DestroyKwsResultFn destroy_result;
  DestroyKwsFn destroy_spotter;
  SpkDestroyOnlineStreamFn destroy_stream;
  SpkAcceptWaveFn accept_waveform;
};

ResonaKWS *resona_kws_create(const char *lib_dir, const char *encoder,
                             const char *decoder, const char *joiner,
                             const char *tokens, const char *keywords_buf,
                             float keywords_score, float keywords_threshold,
                             char *err, int32_t err_len) {
  char path[4096];
  snprintf(path, sizeof(path), "%s/libsherpa-onnx-c-api.dylib", lib_dir);
  void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    set_err(err, err_len, dlerror());
    return NULL;
  }
  ResonaKWS *kws = (ResonaKWS *)calloc(1, sizeof(ResonaKWS));
  if (!kws) {
    dlclose(handle);
    set_err(err, err_len, "out of memory");
    return NULL;
  }
  kws->handle = handle;

  CreateKwsFn create_spotter = (CreateKwsFn)sym(
      handle, "SherpaOnnxCreateKeywordSpotter", err, err_len);
  CreateKwsStreamFn create_stream = (CreateKwsStreamFn)sym(
      handle, "SherpaOnnxCreateKeywordStream", err, err_len);
  kws->destroy_spotter = (DestroyKwsFn)sym(
      handle, "SherpaOnnxDestroyKeywordSpotter", err, err_len);
  kws->is_ready = (KwsReadyFn)sym(
      handle, "SherpaOnnxIsKeywordStreamReady", err, err_len);
  kws->decode = (KwsDecodeFn)sym(
      handle, "SherpaOnnxDecodeKeywordStream", err, err_len);
  kws->reset = (KwsResetFn)sym(
      handle, "SherpaOnnxResetKeywordStream", err, err_len);
  kws->get_result = (KwsResultFn)sym(
      handle, "SherpaOnnxGetKeywordResult", err, err_len);
  kws->destroy_result = (DestroyKwsResultFn)sym(
      handle, "SherpaOnnxDestroyKeywordResult", err, err_len);
  kws->accept_waveform = (SpkAcceptWaveFn)sym(
      handle, "SherpaOnnxOnlineStreamAcceptWaveform", err, err_len);
  kws->destroy_stream = (SpkDestroyOnlineStreamFn)sym(
      handle, "SherpaOnnxDestroyOnlineStream", err, err_len);

  if (!create_spotter || !create_stream || !kws->destroy_spotter ||
      !kws->is_ready || !kws->decode || !kws->reset ||
      !kws->get_result || !kws->destroy_result ||
      !kws->accept_waveform || !kws->destroy_stream) {
    // Older library without the KWS API: fail closed, the
    // caller surfaces "wake word unavailable" honestly.
    resona_kws_destroy(kws);
    return NULL;
  }

  SherpaOnnxKeywordSpotterConfig config;
  memset(&config, 0, sizeof(config));
  config.feat_config.sample_rate = kSampleRate;
  config.feat_config.feature_dim = 80;
  config.model_config.transducer.encoder = encoder;
  config.model_config.transducer.decoder = decoder;
  config.model_config.transducer.joiner = joiner;
  config.model_config.tokens = tokens;
  config.model_config.num_threads = 1;
  config.model_config.provider = "cpu";
  config.max_active_paths = 4;
  config.num_trailing_blanks = 1;
  config.keywords_score = keywords_score;
  config.keywords_threshold = keywords_threshold;
  config.keywords_buf = keywords_buf;
  config.keywords_buf_size = (int32_t)strlen(keywords_buf);

  kws->spotter = create_spotter(&config);
  if (!kws->spotter) {
    set_err(err, err_len, "failed to create keyword spotter");
    resona_kws_destroy(kws);
    return NULL;
  }
  kws->stream = create_stream(kws->spotter);
  if (!kws->stream) {
    set_err(err, err_len, "failed to create keyword stream");
    resona_kws_destroy(kws);
    return NULL;
  }
  return kws;
}

int32_t resona_kws_feed(ResonaKWS *kws, const int16_t *pcm,
                        int32_t num_samples, char *tokens_buf,
                        int32_t tokens_buf_len,
                        float *duration_seconds) {
  if (!kws || !kws->spotter || !kws->stream || !pcm ||
      num_samples <= 0) {
    return 0;
  }
  // Convert in bounded chunks so a large capture buffer never
  // forces a large allocation on the audio path.
  float chunk[4096];
  int32_t offset = 0;
  while (offset < num_samples) {
    int32_t take = num_samples - offset;
    if (take > 4096) take = 4096;
    for (int32_t i = 0; i < take; i++) {
      chunk[i] = (float)pcm[offset + i] / 32768.0f;
    }
    kws->accept_waveform(kws->stream, kSampleRate, chunk, take);
    offset += take;
    while (kws->is_ready(kws->spotter, kws->stream)) {
      kws->decode(kws->spotter, kws->stream);
      const SherpaOnnxKeywordResult *result =
          kws->get_result(kws->spotter, kws->stream);
      int32_t triggered =
          result && result->keyword && result->keyword[0] != '\0';
      if (triggered && result) {
        if (tokens_buf && tokens_buf_len > 0) {
          snprintf(tokens_buf, (size_t)tokens_buf_len, "%s",
                   result->tokens ? result->tokens : "");
        }
        if (duration_seconds) {
          *duration_seconds =
              (result->timestamps && result->count > 1)
                  ? result->timestamps[result->count - 1] -
                        result->timestamps[0]
                  : 0;
        }
      }
      if (result) kws->destroy_result(result);
      if (triggered) {
        // Reset immediately (upstream pattern) so the tail of
        // this wake phrase cannot retrigger the next one.
        kws->reset(kws->spotter, kws->stream);
        return 1;
      }
    }
  }
  return 0;
}

void resona_kws_reset(ResonaKWS *kws) {
  if (!kws || !kws->spotter || !kws->stream || !kws->reset) return;
  kws->reset(kws->spotter, kws->stream);
}

void resona_kws_destroy(ResonaKWS *kws) {
  if (!kws) return;
  if (kws->stream && kws->destroy_stream) {
    kws->destroy_stream(kws->stream);
  }
  if (kws->spotter && kws->destroy_spotter) {
    kws->destroy_spotter(kws->spotter);
  }
  if (kws->handle) dlclose(kws->handle);
  free(kws);
}

// MARK: - Local TTS (sherpa-onnx VITS, optional provider)
//
// One offline TTS instance over the same dlopen'ed library.
// VITS only: the common sherpa-onnx Chinese/English packages
// (vits-*) are a model .onnx + tokens.txt (+ lexicon.txt).
// Generation is synchronous and CPU-bound; the Swift caller
// runs it off the main actor and falls back to the system
// voice on any failure.

typedef const SherpaOnnxOfflineTts *(*CreateTtsFn)(
    const SherpaOnnxOfflineTtsConfig *);
typedef void (*DestroyTtsFn)(const SherpaOnnxOfflineTts *);
typedef const SherpaOnnxGeneratedAudio *(*TtsGenerateFn)(
    const SherpaOnnxOfflineTts *, const char *, int32_t, float);
typedef void (*DestroyGeneratedAudioFn)(
    const SherpaOnnxGeneratedAudio *);
typedef int32_t (*TtsNumSpeakersFn)(const SherpaOnnxOfflineTts *);

struct ResonaTTS {
  void *handle;
  const SherpaOnnxOfflineTts *tts;
  DestroyTtsFn destroy_tts;
  TtsGenerateFn generate;
  DestroyGeneratedAudioFn destroy_audio;
  TtsNumSpeakersFn num_speakers;
};

ResonaTTS *resona_tts_create(const char *lib_dir, const char *model,
                             const char *tokens, const char *lexicon,
                             const char *data_dir, const char *dict_dir,
                             const char *rule_fsts,
                             char *err, int32_t err_len) {
  char path[4096];
  snprintf(path, sizeof(path), "%s/libsherpa-onnx-c-api.dylib", lib_dir);
  void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!handle) {
    set_err(err, err_len, dlerror());
    return NULL;
  }
  ResonaTTS *tts = (ResonaTTS *)calloc(1, sizeof(ResonaTTS));
  if (!tts) {
    dlclose(handle);
    set_err(err, err_len, "out of memory");
    return NULL;
  }
  tts->handle = handle;

  CreateTtsFn create_tts = (CreateTtsFn)sym(
      handle, "SherpaOnnxCreateOfflineTts", err, err_len);
  tts->destroy_tts = (DestroyTtsFn)sym(
      handle, "SherpaOnnxDestroyOfflineTts", err, err_len);
  tts->generate = (TtsGenerateFn)sym(
      handle, "SherpaOnnxOfflineTtsGenerate", err, err_len);
  tts->destroy_audio = (DestroyGeneratedAudioFn)sym(
      handle, "SherpaOnnxDestroyOfflineTtsGeneratedAudio",
      err, err_len);
  tts->num_speakers = (TtsNumSpeakersFn)dlsym(
      handle, "SherpaOnnxOfflineTtsNumSpeakers");
  if (!create_tts || !tts->destroy_tts || !tts->generate ||
      !tts->destroy_audio) {
    resona_tts_destroy(tts);
    return NULL;
  }

  SherpaOnnxOfflineTtsConfig config;
  memset(&config, 0, sizeof(config));
  config.model.vits.model = model;
  config.model.vits.tokens = tokens;
  config.model.vits.lexicon = (lexicon && lexicon[0]) ? lexicon : "";
  config.model.vits.data_dir = (data_dir && data_dir[0]) ? data_dir : "";
  config.model.vits.dict_dir = (dict_dir && dict_dir[0]) ? dict_dir : "";
  config.model.vits.noise_scale = 0.667f;
  config.model.vits.noise_scale_w = 0.8f;
  config.model.vits.length_scale = 1.0f;
  config.model.num_threads = 2;
  config.model.provider = "cpu";
  config.rule_fsts = (rule_fsts && rule_fsts[0]) ? rule_fsts : "";
  config.max_num_sentences = 2;

  tts->tts = create_tts(&config);
  if (!tts->tts) {
    set_err(err, err_len, "failed to create offline TTS (check model, tokens, or espeak-ng-data)");
    resona_tts_destroy(tts);
    return NULL;
  }
  return tts;
}

int32_t resona_tts_num_speakers(ResonaTTS *tts) {
  if (!tts || !tts->tts || !tts->num_speakers) return 1;
  int32_t n = tts->num_speakers(tts->tts);
  return n > 0 ? n : 1;
}

int32_t resona_tts_generate(ResonaTTS *tts, const char *text,
                            int32_t sid, float speed,
                            float **out_samples, int32_t *out_count,
                            int32_t *out_sample_rate) {
  if (!tts || !tts->tts || !text || !out_samples || !out_count ||
      !out_sample_rate) {
    return 0;
  }
  *out_samples = NULL;
  *out_count = 0;
  *out_sample_rate = 0;
  int32_t safe_sid = sid >= 0 ? sid : 0;
  float safe_speed = (speed > 0.25f && speed < 3.0f) ? speed : 1.0f;
  const SherpaOnnxGeneratedAudio *audio =
      tts->generate(tts->tts, text, safe_sid, safe_speed);
  if (!audio || !audio->samples || audio->n <= 0 ||
      audio->sample_rate <= 0) {
    if (audio) tts->destroy_audio(audio);
    return 0;
  }
  float *copy = (float *)malloc(sizeof(float) * (size_t)audio->n);
  if (!copy) {
    tts->destroy_audio(audio);
    return 0;
  }
  memcpy(copy, audio->samples, sizeof(float) * (size_t)audio->n);
  *out_samples = copy;
  *out_count = audio->n;
  *out_sample_rate = audio->sample_rate;
  tts->destroy_audio(audio);
  return 1;
}

void resona_tts_destroy(ResonaTTS *tts) {
  if (!tts) return;
  if (tts->tts && tts->destroy_tts) tts->destroy_tts(tts->tts);
  if (tts->handle) dlclose(tts->handle);
  free(tts);
}
