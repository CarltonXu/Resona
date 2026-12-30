// Resona native ASR shim over the sherpa-onnx C API (v2.0.4 header,
// vendored under sherpa-onnx/c-api/c-api.h, Apache-2.0, Xiaomi Corp).
//
// The shim dlopen()s libsherpa-onnx-c-api.dylib at runtime instead of
// linking it, so the app still builds and runs (Python fallback) when
// the native library has not been fetched yet. All config-struct layout
// risk stays in C, against the exact upstream header.
#ifndef RESONA_ASR_H
#define RESONA_ASR_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ResonaASR ResonaASR;

typedef struct ResonaSpeakerWindow {
  int64_t start_sample;
  int32_t num_samples;
  float *embedding;
  int32_t embedding_dim;
} ResonaSpeakerWindow;

typedef struct ResonaSegment {
  int64_t start_sample;  // at 16 kHz
  int32_t num_samples;
  char *text;  // malloc'ed; free with resona_asr_free_segment
  char *lang;  // malloc'ed, may be empty; free with resona_asr_free_segment
  int32_t is_partial;  // 1 = streaming preview, replaced by the final segment
  float *embedding;      // malloc'ed speaker embedding (or NULL)
  int32_t embedding_dim; // length of embedding vector
  ResonaSpeakerWindow *speaker_windows;
  int32_t speaker_window_count;
} ResonaSegment;

// lib_dir contains libsherpa-onnx-c-api.dylib (+ libonnxruntime.dylib).
// Returns NULL on failure and writes a message into err (if provided).
ResonaASR *resona_asr_create(const char *lib_dir, const char *model,
                             const char *tokens, const char *vad_model,
                             int32_t num_threads, char *err, int32_t err_len);

ResonaASR *resona_asr_create_whisper(
    const char *lib_dir, const char *encoder, const char *decoder,
    const char *tokens, const char *vad_model, const char *language,
    int32_t num_threads, char *err, int32_t err_len);

// Optionally attach a speaker embedding ONNX model (e.g. 3D-Speaker CAM++).
// Returns 1 on success, 0 on failure.
int32_t resona_asr_set_speaker_model(ResonaASR *asr, const char *spk_model,
                                     int32_t num_threads);

// Switch between live conversational VAD/partials (batch_mode = 0) and
// offline media/re-transcribe batch segmentation (batch_mode = 1).
void resona_asr_set_batch_mode(ResonaASR *asr, int32_t batch_mode);

// Feed PCM16 mono 16 kHz. track: 0 = system, 1 = microphone.
// Decoded segments queue internally; drain with resona_asr_poll.
void resona_asr_feed(ResonaASR *asr, int32_t track, const int16_t *pcm,
                     int32_t num_samples);

// Flush the VAD tail for a track (call before destroying).
void resona_asr_flush(ResonaASR *asr, int32_t track);

// Returns 1 and fills *out when a decoded segment is queued, else 0.
int32_t resona_asr_poll(ResonaASR *asr, int32_t track, ResonaSegment *out);

void resona_asr_free_segment(ResonaSegment *segment);
void resona_asr_destroy(ResonaASR *asr);
const char *resona_asr_version(ResonaASR *asr);

// MARK: - Keyword spotting (wake word)
//
// Same dlopen contract as ASR: the app builds and runs without
// the native library; wake-word listening then reports itself
// unavailable instead of pretending. One spotter, one stream;
// the keyword definition (pinyin tokens + @surface) is supplied
// in memory so renaming the pet rebuilds the spotter with the
// new wake phrase — no keywords file is ever written.

typedef struct ResonaKWS ResonaKWS;

// encoder/decoder/joiner/tokens: files of a sherpa-onnx KWS
// Zipformer model directory. keywords_buf uses the upstream
// keyword format, e.g. "x iao3 m ing2 @..." with tone-mark
// pinyin tokens. Returns NULL on failure (message in err).
ResonaKWS *resona_kws_create(const char *lib_dir, const char *encoder,
                             const char *decoder, const char *joiner,
                             const char *tokens, const char *keywords_buf,
                             float keywords_score, float keywords_threshold,
                             char *err, int32_t err_len);

// Feed PCM16 mono 16 kHz. Returns 1 exactly once per trigger
// (the stream is reset internally so the next wake phrase is
// detected independently), else 0. On a trigger, the decoded
// token string and phrase duration (last-first token
// timestamp, seconds) are written to the optional out params
// for diagnosis — upstream exposes no trigger score.
int32_t resona_kws_feed(ResonaKWS *kws, const int16_t *pcm,
                        int32_t num_samples, char *tokens_buf,
                        int32_t tokens_buf_len,
                        float *duration_seconds);

void resona_kws_reset(ResonaKWS *kws);
void resona_kws_destroy(ResonaKWS *kws);

// MARK: - Local TTS (sherpa-onnx VITS, optional provider)
//
// Same dlopen contract. The model folder is user-supplied
// (a sherpa-onnx VITS package: *.onnx + tokens.txt, optional
// lexicon.txt); nothing is downloaded by this shim. Failure
// at any point returns NULL/0 and the caller falls back to
// the system voice.

typedef struct ResonaTTS ResonaTTS;

ResonaTTS *resona_tts_create(const char *lib_dir, const char *model,
                             const char *tokens, const char *lexicon,
                             const char *data_dir, const char *dict_dir,
                             const char *rule_fsts,
                             char *err, int32_t err_len);

// Generate mono float samples in [-1, 1]. On success returns 1
// and hands ownership of *out_samples (malloc'ed copy) to the
// caller; free with free(). *out_sample_rate receives the
// model rate (e.g. 22050). `sid` selects speaker (0 = default),
// `speed` > 0 scales speech rate (1.0 = normal).
int32_t resona_tts_generate(ResonaTTS *tts, const char *text,
                            int32_t sid, float speed,
                            float **out_samples, int32_t *out_count,
                            int32_t *out_sample_rate);

int32_t resona_tts_num_speakers(ResonaTTS *tts);

void resona_tts_destroy(ResonaTTS *tts);

#ifdef __cplusplus
}
#endif

#endif  // RESONA_ASR_H
