# assets/sherpa

This folder ships `model_manifest.json` (kept in git) describing the offline
sherpa-onnx ASR model used by the app. The model binaries themselves are
**not** committed because the encoder alone is ~150 MB, which exceeds
GitHub's 100 MB per-file limit.

## What is included in git

- `model_manifest.json` — version, download URL, and per-file minimum sizes
  consumed by `lib/services/sherpa_model_manager.dart`.

## What is excluded (see root `.gitignore`)

- `encoder.int8.onnx`
- `decoder.onnx`
- `joiner.int8.onnx`
- `tokens.txt`

## How the app gets the models

`SherpaModelManager.ensureReady()` (see `lib/services/sherpa_model_manager.dart`)
runs the following fallback chain at first launch:

1. **Bundled assets** — if the four files above are placed in this folder
   before building the app, they are copied to the app documents directory.
2. **Online download** — otherwise the manager downloads the tar.bz2 package
   referenced by `model_manifest.json.packageUrl` and extracts the four files.

So a normal `flutter run` / `flutter build` on a fresh clone will work as
long as the device has network access on first launch.

## Re-bundling the models into the APK

If you want the models shipped inside the install package (no first-run
download), download the package manually and place the four files in this
folder:

```bash
# 1. Download the package referenced by model_manifest.json
curl -L -o sherpa-model.tar.bz2 \
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30.tar.bz2"

# 2. Extract and copy the required files
tar -xjf sherpa-model.tar.bz2
cp sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/encoder.int8.onnx \
   sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/decoder.onnx \
   sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/joiner.int8.onnx \
   sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30/tokens.txt \
   assets/sherpa/
```

Then rebuild the app. The `model_manifest.json` `version` field is written
into the documents directory after a successful copy / download, so the
manager will only redownload when the version changes.
