# Full Bodies and HAR Export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Store complete bodies on disk, show them decoded, and export HAR 1.2.

**Architecture:** The Go proxy tees bodies into files in an App Group folder. The app reads the files directly, decodes them, and streams HAR to a temporary file.

**Tech Stack:** Go stdlib, Swift 5, UIKit, Apple Compression.

**Spec:** `docs/superpowers/specs/2026-12-24-full-bodies-har-export-design.md`

## Global Constraints
- iOS 15.6 deployment target; no third-party dependencies.
- 25 MB per body, 500 MB per folder, 100 MB decoded, 512 KB shown on screen.
- App Group `group.sb.moe.mitmcat`, TrollStore entitlements only.
- Old history JSON must still decode. A body write failure must never affect traffic.
- Nothing is committed or pushed until the user asks.

## Review Focus
- Interrupted download: marked incomplete (Go test).
- Stored file evicted: falls back to preview with a note (Swift test).
- Truncated text ending inside a UTF-8 character: still text (Swift test).
- Unknown encoding such as zstd: base64 with a comment (Swift test).
- Leftover partial files after the tunnel is killed: removed at start (Go test).

### Task 1: Body storage in the proxy
**Files:** create `MitmCatGo/bodies.go`, `MitmCatGo/bodies_test.go`; modify `capture.go`, `proxy.go`, `capi.go`, `PacketTunnel/MitmCatGo.h`, `PacketTunnelProvider.swift`, both TrollStore entitlements, `Scripts/build_ipa.sh`.

**Produces:** `mitmcat_set_body_dir(const char *)`; `Capture` JSON fields `url`, `reqBodyFile`, `respBodyFile`, `reqBodyTruncated`, `respBodyTruncated`.
- [ ] Failing tests: full body over 16 KB, per-body limit, folder eviction, partial cleanup, write failure, interrupted response, port in URL
- [ ] Implement; `go test -race ./...` passes

### Task 2: Body loading and HAR writing
**Files:** create `MitmCat/BodyStorage.swift`, `MitmCat/BodyLoader.swift`, `MitmCat/HARExporter.swift`, `Tests/HAR/main.swift`, `Scripts/test_har.sh`; modify `Capture.swift`, the Xcode project, the release workflow.

**Produces:** `BodyLoader.load(_:side:) -> CaptureBody`; `HARExporter.write(_:to:) throws`.
- [ ] Failing tests: structure, start time, base64, gzip, brotli, truncated body, old history, plus Review Focus
- [ ] Implement; `Scripts/test_har.sh` passes

### Task 3: App UI and lifecycle
**Files:** create `MitmCat/HARExportUI.swift`; modify `CaptureStore.swift`, `MainViewController.swift`, `HistoryViewController.swift`, `CaptureDetailViewController.swift`, `README.md`.
- [ ] Pin favorite bodies; delete unreferenced session bodies
- [ ] Load full bodies on the detail screen; full-body copy
- [ ] Export from list, session, favorites and one request, with a secrets warning
- [ ] CI build passes; device checks from the spec
