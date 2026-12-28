# 台中公車查詢 Flutter 版（fbus）

與網頁版 tbus（https://mtctw2030.github.io/tbus/）共用同一個資料代理，功能對齊，做來比較 Flutter 與網頁兩種做法。

## 功能

- 定位查附近 8 個站位，地圖編號標記＋清單；定位失敗用中國醫藥大學（24.1595, 120.6845）並標示預設位置
- 浮動資訊卡疊在地圖下方：站名、方位距離、步行時間（每分鐘 80 公尺）、去程／返程、到站分鐘，可收合／關閉
- 點路線看站序，目前站紅字標「你在這站」
- 全市站名搜尋（例如打「市政府」），點結果跳到該站附近
- 尚未發車顯示下一班發車時間；查詢失敗自動重試一次
- 起訖規劃已加入：「要去哪裡？」輸入目的地站名（例如中友百貨），用目前定位打代理 `/api/plan`，方案卡片顯示搭哪條、哪站上車、步行分鐘、到站標籤、哪站下車、共坐站數（第一版只做直達）

## 與網頁版比較

| 項目 | 網頁版 tbus | Flutter 版 fbus |
|---|---|---|
| 地圖 | Google Maps（tbus-web 金鑰，限網站） | OpenStreetMap（flutter_map，免金鑰） |
| 定位 | 瀏覽器定位，Muse 內建畫面讀不到 | App 原生定位，權限一次給好 |
| 安裝 | 開網址就能用，可加到主畫面 | 要編譯安裝（Android APK／iOS 需簽章） |
| 更新 | 推 GitHub Pages，重新整理就是新版 | 改版要重新編譯、重新安裝 |
| 分享 | 傳連結給同學即可 | 要傳安裝檔或上商店 |
| 資料 | 同一個代理 bus.mtc98.dpdns.org | 同一個代理，TDX 金鑰不進 App |

之後想換 Google Maps：Flutter 要用 google_maps_flutter，iOS 與 Android 各建一把專用金鑰（跟 fmap4 一樣分開管），不能共用網頁的 tbus-web 金鑰。

## 架構

```
使用者 App ──► Cloudflare 代理 bus.mtc98.dpdns.org ──► 交通部 TDX
              （TDX 金鑰藏在代理的安全設定，App 裡沒有任何金鑰）
地圖圖磚 ──► OpenStreetMap
```

用到的代理端點：

- `GET /api/nearby?lat=&lon=&radius=500` 附近站位＋即時到站
- `GET /api/route-stops?route=700` 路線站序（去程／返程兩組）
- `GET /api/search-station?q=市政府` 全市站名搜尋

## 執行步驟

這個資料夾是程式本體＋最小平台骨架，第一次跑先補齊平台檔案：

```
cd fbus
flutter create . --project-name fbus
flutter pub get
flutter run
```

- `flutter create .` 會補齊 android/、ios/ 等平台資料夾；補完確認 AndroidManifest 有定位＋網路權限、Info.plist 有定位說明（骨架裡已寫好，若被覆蓋照著加回）。
- 手機實機測試定位最準；模擬器要手動設定位置。
- 程式只有 `lib/main.dart` 一個檔案，繁體中文註解。

## 注意

- 尚未編譯驗證：產生這個專案的環境沒有 Flutter SDK，第一次 `flutter run` 若有錯誤，把錯誤訊息貼回來修。
- 彰化、南投未涵蓋（台中版，與網頁版相同）。
