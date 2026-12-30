#include "../../Sources/CSherpa/resona_asr.c"

#include <stdio.h>

static const SherpaOnnxOnlineStream *stub_create_stream(
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor) {
  (void)extractor;
  return (const SherpaOnnxOnlineStream *)malloc(1);
}

static void stub_destroy_stream(const SherpaOnnxOnlineStream *stream) {
  free((void *)stream);
}

static void stub_accept_waveform(const SherpaOnnxOnlineStream *stream,
                                 int32_t sample_rate, const float *samples,
                                 int32_t n) {
  (void)stream;
  (void)sample_rate;
  (void)samples;
  (void)n;
}

static void stub_input_finished(const SherpaOnnxOnlineStream *stream) {
  (void)stream;
}

static int32_t stub_is_ready(
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor,
    const SherpaOnnxOnlineStream *stream) {
  (void)extractor;
  (void)stream;
  return 1;
}

static const float *stub_compute(
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor,
    const SherpaOnnxOnlineStream *stream) {
  (void)extractor;
  (void)stream;
  float *embedding = (float *)malloc(2 * sizeof(float));
  if (embedding) {
    embedding[0] = 1.0f;
    embedding[1] = 0.0f;
  }
  return embedding;
}

static void stub_destroy_embedding(const float *embedding) {
  free((void *)embedding);
}

static int check(int condition, const char *message) {
  if (condition) return 0;
  fprintf(stderr, "%s\n", message);
  return 1;
}

int main(void) {
  ResonaASR asr = {0};
  asr.spk_extractor = (const SherpaOnnxSpeakerEmbeddingExtractor *)1;
  asr.spk_dim = 2;
  asr.spk_create_stream = stub_create_stream;
  asr.spk_destroy_stream = stub_destroy_stream;
  asr.spk_accept_waveform = stub_accept_waveform;
  asr.spk_input_finished = stub_input_finished;
  asr.spk_is_ready = stub_is_ready;
  asr.spk_compute = stub_compute;
  asr.spk_destroy_embedding = stub_destroy_embedding;

  const int32_t sample_count = 100000;
  float *samples = (float *)calloc((size_t)sample_count, sizeof(float));
  if (check(samples != NULL, "sample allocation failed")) return 1;
  for (int32_t i = 0; i < sample_count; i++) samples[i] = 0.1f;

  ResonaSegment segment = {0};
  int status = extract_speaker_windows(&asr, &segment, samples, sample_count, 3200);
  if (check(status == 1, "speech window extraction failed")) return 1;
  if (check(segment.speaker_window_count == 6, "unexpected window count")) return 1;
  const int64_t expected_starts[] = {3200, 17200, 31200, 45200, 59200, 71200};
  for (int32_t i = 0; i < segment.speaker_window_count; i++) {
    if (check(segment.speaker_windows[i].start_sample == expected_starts[i],
              "unexpected window boundary")) return 1;
    if (check(segment.speaker_windows[i].num_samples == kSpeakerWindowSamples,
              "unexpected window duration")) return 1;
  }
  resona_asr_free_segment(&segment);
  resona_asr_free_segment(&segment);

  for (int32_t i = 0; i < sample_count; i++) samples[i] = 0.0f;
  segment = (ResonaSegment){0};
  status = extract_speaker_windows(&asr, &segment, samples, sample_count, 0);
  free(samples);
  if (check(status == 0, "silent windows were not rejected")) return 1;
  if (check(segment.speaker_windows == NULL && segment.speaker_window_count == 0,
            "silent windows left allocations")) return 1;
  resona_asr_free_segment(&segment);
  return 0;
}
