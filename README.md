# 本地汐音（ShionLocal-iOS）

原生 SwiftUI iOS App，在 iPhone 上以 llama.cpp（Metal）本地推論
Qwen3.5-4B 量化模型，套用汐音的性格與使用者自寫的短記憶。
除使用者主動下載模型外不連網，無 analytics、無追蹤。

- 目標裝置：iPhone 15 Pro Max（A17 Pro、8GB RAM）；最低 iOS 17
- Bundle ID：`com.wonteddiscovery.shionlocal`
- 交付：GitHub Actions 編譯 unsigned IPA，AltStore / SideStore 側載
- 模型不進 repo / IPA，首次開啟在 App 內下載：
  - 推薦 Qwen3.5-4B IQ4_XS（約 2.5GB）
  - 或 Qwen3.5-4B Q4_K_S（約 2.6GB）
  - 來源：Hugging Face `unsloth/Qwen3.5-4B-GGUF`（Apache-2.0，revision 已 pin，下載後驗證 SHA-256）
  - 也可從「檔案」匯入自己的 .gguf

## 架構

- `App/` — SwiftUI 介面（聊天／模型／記憶／設定）、人格 prompt、
  Qwen ChatML template、模型下載與驗證、llama.cpp 引擎封裝
- `Tests/main.swift` — 純邏輯單元測試（template、think 過濾、人格、記憶挑選）
- `.github/workflows/build-ipa.yml` — 雙模式 CI：
  - push = 快速輪：只編譯打包 IPA 上傳短期 artifact，不動 Release
  - workflow_dispatch `verify=true` = 完整驗證輪：單元測試、模擬器截圖與實點，通過才發布 Release
- llama.cpp 在 CI 以 pinned tag 從原始碼建置 xcframework（ios-device + ios-sim），
  不把第三方 binary 進 repo

## 隱私

對話、記憶筆記與設定只存在裝置本機（Application Support）。
Repo 與 IPA 不包含任何私人資料；初始記憶為空，由使用者在 App 內新增。

## 授權出處

- Qwen3.5-4B：Alibaba Cloud Qwen 團隊，Apache License 2.0
- GGUF 量化：Unsloth，Apache License 2.0
- llama.cpp：ggml-org，MIT License
