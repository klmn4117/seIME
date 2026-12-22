# Windows build and source provenance

The seIME application and strict Windows input-method DLLs are compiled from the Windows branch. The matching source ZIP is generated from the exact commit used to build the package (not from an uncommitted worktree).

The distribution reuses the unchanged `mozc/` helper payload from [Meltype v1.8.0](https://github.com/meltype/Meltype/releases/tag/v1.8.0), not the upstream executable or its Windows input method. The [upstream source at the matching tag](https://github.com/meltype/Meltype/tree/v1.8.0) includes the helper and its build recipe; the Mozc revision is recorded in `native/mozc/MOZC_COMMIT`. The upstream ZIP digest is pinned in the setup script. The package keeps Mozc's license and the third-party credits. The app-local Microsoft DLLs from upstream are omitted from the end-user package: users with no compatible Visual C++ runtime obtain it directly from Microsoft through the installer. The optional source path is for developers and does not replace the default prebuilt helper.

Keep the matching source and notices beside any published binary. Do not include local learning histories, configuration, or build caches.

## Runtime notices and exact source

The unchanged Windows Node.js v24.24.0 LICENSE (including bundled-library terms) and .NET 11.0.1 Windows runtime packages' license and notices are included under windows-notices. The locked E5 model, ONNX Runtime, tokenizer engine, and the installed JavaScript modules retain their respective notices. Legacy notices inherited from Meltype describe upstream combinations and may mention other platforms or packages not shipped here.

For each release, the published corresponding source is the Windows release tag and its source ZIP. It includes this build recipe; run Setup-seIME.ps1 for a source build, then tools/Pack-seIMEWindows.ps1 -Package build/seIME-windows-x64 -Archive seIME-1.0.2-windows-x64.zip for the runtime-only archive. The Windows download manifest records the published runtime archive name and SHA-256.


Windows v1.0.1 (2026-12-21) rebuilds the x64 and x86 TIP implementation DLLs from this tag. It reuses the unmodified v1.0.0 Windows runtime, including the managed conversion engine, registration stubs, installers, icons, and their notices. The registration stubs are left unchanged to support in-place upgrades.

Windows v1.0.2 (2026-12-22) rebuilds the x64 and x86 TSF implementation DLLs from the tagged Windows source (native/tip/build.ps1 -OriginalImeStrictTrial -Architectures x64,x86). The release keeps the unchanged v1.0.1 runtime and byte-identical registration stubs, so the previous package can be supplied for an in-place TIP update. Starting from the verified v1.0.1 package, replace only MeltypeTipImpl.dll and its SHA-256 sidecar for x64 and x86, replace Install-seIME.ps1 with tools/Install-Prebuilt-seIME.ps1, and copy this provenance document. Package that runtime directory using the command above. The newly compiled registration stubs are not substituted into this release.
