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

typedef struct ResonaSegment {
  int64_t start_sample;  // at 16 kHz
  int32_t num_samples;
  char *text;  // malloc'ed; free with resona_asr_free_segment
  char *lang;  // malloc'ed, may be empty; free with resona_asr_free_segment
  int32_t is_partial;  // 1 = streaming preview, replaced by the final segment
  float *embedding;      // malloc'ed speaker embedding (or NULL)
  int32_t embedding_dim; // length of embedding vector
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
// detected independently), else 0.
int32_t resona_kws_feed(ResonaKWS *kws, const int16_t *pcm,
                        int32_t num_samples);

void resona_kws_destroy(ResonaKWS *kws);

#ifdef __cplusplus
}
#endif

#endif  // RESONA_ASR_H
