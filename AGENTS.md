# Agent Instructions

Read `CLAUDE.md` for project conventions, task tracking rules, platform checks, and UI architecture decisions.

## Quick Reference

- **Task tracking**: `TASKS.md` is the single source of truth for progress. Update it before/during/after work.
- **Platform check**: Run `uname -s` before any Xcode/build operation. Must return `Darwin` (macOS).
- **UI**: SwiftUI-first. Only approved UIKit exceptions: `WKWebView` (WebBridge/) and inverted `UITableView` (InvertedMessageList.swift).
- **Skills**: Read `skills/<name>/SKILL.md` Common Mistakes + Review Checklist before implementing a module.

## Current Phase

Phase 2 — rich media (BMO stickers, image wall, uploads, rendering cache), message recall/edit, reply preview.
Next: active recall/edit entry points + Phase 3 social features (reactions, read receipts, notifications).

## Key Files

| File | Purpose |
|------|---------|
| `IOS_APP_SPEC.md` | Development blueprint |
| `TASKS.md` | Progress ledger (update this) |
| `VERIFICATION.md` | API verification results |
| `refs/` | Reference implementations (android, backend, exyte-chat) |
