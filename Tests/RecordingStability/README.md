# Recording stability

Run on macOS with Xcode Command Line Tools:

```sh
scripts/run_recording_stability_tests.sh
RECORDING_STABILITY_SECONDS=10800 scripts/run_recording_stability_tests.sh
```

`RECORDING_STABILITY_SECONDS` is the synthetic audio duration for normal stop (default: 65 seconds). The crash scenario separately kills a synthetic writer after two sealed checkpoints plus an open tail. The suite uses the production AAC writer, rolling checkpoint finalizer, mic-part merger, and mono reader. It checks decoded frame counts, checkpoint order, end-of-file, and the final tone; no audio devices or user recordings are opened.

Files are generated in a temporary directory and removed on exit. Allow at least 1 GB of free space for a three-hour run.
