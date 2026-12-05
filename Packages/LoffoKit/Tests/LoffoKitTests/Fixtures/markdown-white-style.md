# Contributing to Loffo

Loffo is a native macOS reader for following local files and reviewing Git changes. A contribution should make that workflow **faster, easier to follow, and more faithful to the source.**

从阅读到审查，让每一次改动都清晰可见。保持界面安静，把注意力留给内容。

## Build and check

Use macOS 14 or later with Swift 6 and `swift format`. Open `Package.swift` in Xcode, or run the following from the repository root.

```sh
# Check the source, then open the app
scripts/check.sh
python3 scripts/smoke-app.py build/Loffo-Debug.app
open build/Loffo-Debug.app
```

## Make changes easy to verify

- **For a bug**, include the smallest example that reproduces it.
- **For a source change**, follow the module responsibilities.
  - Reuse the appropriate owner.
  - Add a regression test for the defect you fixed.
- **For a UI change**, check both wide and narrow windows.

> Good tools stay out of the way. Good documentation helps you find yours.

## A place for everything

| Module | Responsibility | Layer |
| :--- | :--- | :---: |
| `LoffoDomain` | Immutable models & contracts | Core |
| `LoffoDocument` | Document loading & Markdown | Service |
| `LoffoEditorUI` | Selection, layout & decoration | Interface |

## Before you share

- [x] Source formatting is consistent.
- [ ] The interface has been checked in the running app.

> [!NOTE]
> Use synthetic fixtures in public reports. Keep private source out of screenshots.
