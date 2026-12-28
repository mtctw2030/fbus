# Fbus 台中公車查詢（Flutter 版）

> `Fbus 公車查詢 V 1.0.0` ・ made by **梅問題**

與網頁版 tbus（https://mtctw2030.github.io/tbus/）共用同一個 Cloudflare 資料代理（`bus.mtc98.dpdns.org`），針對 iOS / Android 原生體驗強化地圖、定位與操作流程。

## 功能一覽

### 1. 品牌視覺與開機啟動
- **專屬 3D 圓盤 App 圖示**：黃橘 3D 側身公車＋突出立體圓環＋右上 3D 綠色定位針（主圖示 [assets/app_icon.png](assets/app_icon.png)，已套用至 iOS、Android、Web）。
- **開機品牌啟動畫面（3.5 秒）**：啟動時顯示 [assets/fbus_brand.png](assets/fbus_brand.png)（`Fbus 公車查詢 V 1.0.0` / `made by 梅問題`），背景同步執行定位與站牌查詢，輕觸任意處可提前略過。

### 2. Google Maps 地圖與大頭針收合
- **原生 Google Maps**（`google_maps_flutter`）：與網頁版 `tbus` 視覺一致的藍／紅圓形編號標記（`1～8`）與綠色起點圓點。
- **上下欄點地圖自動收合**：未鎖定狀態下，點地圖空白處自動平滑收合上方搜尋／規劃區與下方站牌清單，釋放滿版地圖視野；地圖上下緣浮出「展開搜尋・規劃」與「附近 N 站清單」膠囊隨時拉回。
- **📌 大頭針鎖定開關**：AppBar 右上角大頭針可鎖定上下欄，鎖定後點地圖不再自動收合，方便邊看地圖邊對照方案與清單。

### 3. 三種查詢情境（單欄／雙欄皆可用）
- **查附近快進站公車**：開啟自動定位查最近 8 個站位，依到站時間排序（「即將進站」紅字標示，尚未發車顯示下一班發車時間）；定位失敗時備援使用中國醫藥大學（`24.1595, 120.6845`）。
- **只填目的地找直達車**：「要去哪裡？」輸入目的地（例如 `中友百貨`）呼叫 `/api/plan`，方案卡片顯示搭哪條、哪站上車（步行分鐘）、到站時間、哪站下車、共坐站數；**點選方案卡片會將地圖移至該上車站**並同步高亮浮動資訊卡，卡片區附「關閉」按鈕。
- **自訂起點 → 目的地**：上欄輸入站名（例如 `市政府`）切換起點後，狀態列會顯示「目前起點：XXX」並附一鍵「回到我的位置」，若下欄已有目的地會**自動以新起點重算方案**。
- **純數字路線篩選**：上欄輸入純數字（例如 `700`、`12`）僅即時篩選附近站牌與浮動卡路線，不跳全市站名搜尋。
- **點路線看站序**：點擊任一路線在浮動資訊卡顯示去程／返程完整站序，紅字標示「你在這站」。

### 4. 手機鍵盤與操作細節
- 支援繁體中文（`zh_TW`）鍵盤按鈕（「搜尋」直接查詢），點地圖、滑動地圖、點空白處或滑動清單皆會自動收起鍵盤。
- 鍵盤升起時於鍵盤正上方顯示中文提示工具列與一鍵 **「完成」** 收鍵盤按鈕。

---

## 架構與代理端點

```text
Flutter App (fbus) ──► Cloudflare Worker (bus.mtc98.dpdns.org) ──► 交通部 TDX
                       （TDX 金鑰藏在 Worker Secrets，App 內無任何 TDX 金鑰）
地圖底圖 ──► Google Maps SDK（iOS / Android 各用獨立專用金鑰，不進 Git）
```

代理端點：
- `GET /api/nearby?lat=&lon=&radius=500`：附近站位與即時到站
- `GET /api/route-stops?route=700`：路線站序（Worker 具 L1 記憶體 + L2 Cloudflare Edge 24 小時快取）
- `GET /api/search-station?q=市政府`：全市站名搜尋
- `GET /api/plan?lat=&lon=&dest=中友百貨`：起訖直達規劃（批次合併查詢路線站序，避免 TDX 429 限流，修正台灣 UTC+8 時區，錯誤回應不快取）

---

## Google Maps API Key 本地設定（不進 Git）

Android 與 iOS 各使用獨立一把 Google Cloud API Key（套件識別碼皆為 `com.mtc98.fbus`）：

1. **Android**（啟用 **Maps SDK for Android**，限制套件 `com.mtc98.fbus`＋SHA-1）：
   - 填入 `android/local.properties`（已在 `android/.gitignore` 排除）：
     ```properties
     MAPS_API_KEY=你的Android金鑰
     ```
2. **iOS**（啟用 **Maps SDK for iOS**，限制 Bundle ID `com.mtc98.fbus`）：
   - 填入 `ios/Flutter/Secrets.xcconfig`（已在 `ios/.gitignore` 排除）：
     ```text
     MAPS_API_KEY=你的iOS金鑰
     ```

## 開發與執行

```bash
flutter pub get
flutter analyze
flutter test
flutter run
```

## 注意事項
- 查詢範圍為台中市公車（與網頁版 `tbus` 相同，彰化、南投未涵蓋）。
- 技術棧：Flutter 3.50+ / `material_ui` / `google_maps_flutter` / `geolocator` / `http`。
