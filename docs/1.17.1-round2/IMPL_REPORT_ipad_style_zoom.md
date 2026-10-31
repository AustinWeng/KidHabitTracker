<!-- 1.17.1 第二輪實作報告（C：iPad 切換家長畫面風格忽大忽小＋主題顏色排版（16 組合））。由實作 agent 在 2026-10-30～31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中提到的 scratchpad 路徑與截圖不在 repo 內。行號以各報告標示的 commit 為準。 -->

# iPad 切換家長畫面風格忽大忽小＋主題顏色排版（1.17.1）
結論：重現成功，兩件都已修好。放大縮小不是動畫，是版面瞬間跳變：糖果貼紙／清爽繪本的縮圖照卡寬等比放大，在 iPad 大好幾倍；主題顏色的 1.16 四格是固定寬度靠左排，手機手繪塗鴉撐破卡片、iPad 擠在左邊。兩個 commit，都沒 push。路徑以下 `SP`＝`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad`。

## 重現與觀察
- 裝置：iPad Pro 11 (M5) 直向、橫向；iPad mini (A17 Pro) 直向；iPhone 17 對照。一開始沒有模擬器點按權限，先用暫時的 DEBUG 掛鉤（每 3 秒呼叫 `chooseStyle`，和點卡片同一條路；已移除、未提交）錄影抽幀。後來拿到權限，在橫向 iPad 用真的點按重現一次：糖果貼紙點「手繪塗鴉」。
- 每次切換只有 1–4 個影格、沒有中間幀，所以不是縮放動畫。底部 `TabletBottomNavigation`、字體、NavigationStack 也都沒跳。跳的是「家長畫面風格」卡：1.16 卡的縮圖固定 84×50pt；B／C 卡的縮圖在 11 吋直向約 330×240pt，橫向約 530×385pt，橫向光第一列卡就佔滿整個畫面（塗鴉縮圖被放大 2.4–3.9 倍）。小孩「我的」頁三張一列，症狀一樣但比較輕。
- 影格：`SP/shots/ipad_pro_portrait_parent_before_vs_after.png`、`ipad_pro_landscape_parent_before_vs_after.png`、`ipad_mini_portrait_parent_before_vs_after.png`、`ipad_pro_portrait_child_before_vs_after.png`；真點按：`ipad_pro_landscape_realtap_before_1_candy.png` → `..._2_after_tap_doodle.png`；錄影與抽幀在 `SP/shots/ipad_*/`。

## 根因（行號以 HEAD 60a2566 的 `KidHabitTracker/Views/Doodle/DoodlePaletteSwitcher.swift` 為準）
1. :349 B／C 卡的 `VisualStylePreview(style:palette:)` 沒有限寬；縮圖本身 :614／:620 是 `.aspectRatio(137/100, .fit).frame(maxWidth: .infinity)`，塗鴉縮圖 :610 是 `.scaleEffect(fitScale)`，都照卡寬等比放大。1.16 卡在 :422 固定 `fixedHeight: 50`，兩種卡由 :253 `bodyVariant` 依風格切換。
2. 主題顏色：:131 `HStack(spacing: 12)`＋:189 `.padding(6)` 讓每格固定 74pt，四格共 332pt，加上卡片內距是 368pt。手機手繪塗鴉的列寬只有 327pt，整張卡被撐寬；iPad 的全寬卡裡四格則擠在左邊。

## 修法
- 77f6bb1：:273 加 `styledPreviewMaxWidth = 180`，:362 讓 B／C 縮圖套 `.frame(maxWidth:)`。手機最寬的縮圖約 161pt，碰不到上限。iPhone 17 設定頁修前修後逐像素比對，切換卡區域 0 差異。
- 1f02623：:134 改成 `HStack(spacing: legacyTileSpacing=4)`，:193 改成 `.padding(.vertical, 6).frame(maxWidth: .infinity).contentShape(Rectangle())`，四格等寬平分（和 B／C 主題色列一樣），整欄都可以點。B／C 程式碼沒動。
- 修後對照：`SP/shots/ipad_pro_*_parent_before_vs_after.png`（縮放）；`theme_iphone_legacy_before_vs_after.png`、`theme_ipad_portrait_legacy_before_vs_after.png`、`theme_after_ipad_landscape_sheet.png`（主題顏色）。

## 主題顏色排版（4 風格 × iPhone 17／iPad Pro 11 × 直／橫）
修前在 `SP/shots/theme_before/`（用 77f6bb1 的 build 截，主題色程式碼和 HEAD 相同，好處是 B／C 的主題色不會被大縮圖推出畫面）；修後在 `SP/shots/theme_<style>_<device>_<orient>.png`。
| 組合 | 修前 | 修後 |
|---|---|---|
| iPhone 直／橫 · 手繪塗鴉 | 怪：卡被撐到 368pt，左右各凸出上方卡約 20pt | OK，與上方卡左右對齊 |
| iPhone 直／橫 · 經典簡約 | OK（剛好塞進，四格偏左） | OK，四格平分 |
| iPhone 直／橫 · 糖果／繪本 | OK | OK（逐像素相同） |
| iPad 直／橫 · 手繪塗鴉 | 怪：四格擠在全寬卡左側、右半空白，和上方兩欄平分不一致 | OK：四等分，1–2 格對齊左欄、3–4 格對齊右欄 |
| iPad 直／橫 · 經典簡約 | 怪：同上 | OK：同上 |
| iPad 直／橫 · 糖果／繪本 | OK：四等分（橫向要往下捲才看得到，修縮放後不用捲） | OK（逐像素相同） |
- iPhone App 只支援直向，模擬器轉到橫向後畫面和直向逐像素相同，判定照直向。16 個組合的色塊都等寬等高；中文字沒有被截斷或怪換行；勾選記號位置一致（1.16 卡在右上角、B／C 在圓心）。

## 測試
- 新測試：`testStyledSwitcherDoesNotGrowWithIPadWidth`（拿掉上限時 16 項失敗）、`testLegacyPaletteRowFitsPhoneAndSpreadsOnIPad`（舊排法 9 項失敗），都在 `KidHabitTrackerTests/VisualStyleSwitcherTests.swift`。
- 全量（iPhone 17、序列執行）：77f6bb1 跑出 1,547 個、0 失敗、1 略過。1f02623 跑出 1,548 個、2 失敗、1 略過。這 2 個是 `DiaryRecorderServiceTests.testEngineConfigurationChange…`（量到 115.9 秒，上限 5 秒）和 `StyleHeaderBandTests.testSectionTitleSitsBelowTheBand`（單一測試跑了 1,148 秒），當時機器負載 110–190、五台模擬器同時在跑；單獨重跑兩者加上 `VisualStyleSwitcherTests`，18/18 通過。沒有新增字串。

## 沒驗到的
實機；iPad mini 橫向與 13 吋；Split View／Stage Manager 窄視窗；大字級；英文、日文；VoiceOver；iPhone 小孩「我的」頁的主題色（`-screenshotRole=child` 在 iPhone 停在選人頁，點按也沒反應；iPad 小孩頁已驗）；修後沒有再用真的點按重驗（機器過載，模擬器輸入逾時，修後畫面是靠 DEBUG 掛鉤錄影確認的）。
