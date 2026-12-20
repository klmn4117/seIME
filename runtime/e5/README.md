# seIME E5 runtime for Windows x64

The runtime uses pinned Windows x64 Node.js and only the Windows x64 binary bindings from the upstream tokenizer and ONNX Runtime packages. The build extracts selected files after verifying each original archive. It does not run an npm package lifecycle script or install the npm CLI.

The shipped inference worker runs off-line; the model, tokenizer and native dependencies are included in the Windows runtime ZIP. See the third-party notices shipped with the model and runtime.
