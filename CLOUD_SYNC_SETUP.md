# 雲端同步設定（公開版 v1.0）

## 1. 安裝／登入 Firebase CLI

在專案根目錄執行：

```powershell
firebase login
```

本專案已附 `.firebaserc`，預設專案為 `class-729-app`。

## 2. 權限設計（firestore.rules）

| 路徑 | 內容 | 誰能讀寫 |
|---|---|---|
| `plans/{班級代碼}` | `plan`（`pro` 或 `vip`）、`expiresAt`（timestamp 到期日） | 該班成員只能讀；只有 Firebase Console 能改 |
| `classSecrets/{班級代碼}` | `joinKey`（加入碼，字串） | App 完全讀寫不到，只給規則比對 |
| `classes/{班級代碼}/members/{uid}` | 已加入的裝置 | 加入碼正確、方案有效才建立得了；只能讀自己那份 |
| `classes/{班級代碼}/**` | 班級所有資料 | 必須是成員，而且方案是 Pro／VIP、還沒到期 |
| 其他路徑（含 `licenses`） | — | 全部拒絕 |

- 試用 14 天：`plan` 寫 `pro`，`expiresAt` 設成 14 天後。
- 續約：直接把 `expiresAt` 改晚。到期後該班所有裝置都讀寫不了雲端。
- Firebase Console 不受規則限制，所以方案和加入碼都在 Console 手動設定。

## 3. 開一個新班級（在 Firebase Console → Firestore）

1. 新增文件 `plans/{班級代碼}`：
   - `plan`（string）：`pro` 或 `vip`
   - `expiresAt`（timestamp）：到期日
2. 新增文件 `classSecrets/{班級代碼}`：
   - `joinKey`（string）：隨機長代碼（建議 12 碼以上英數混合，不要用 PIN）
3. 把「班級代碼」和「加入碼」交給老師。

## 4. 裝置加入班級

每台裝置第一次輸入班級代碼時，同時輸入加入碼：

- 電腦版：教師後台「雲端與裝置」，或大屏的「大屏裝置設定」
- 網頁版：班級代碼頁

已經加入過的裝置，之後加入碼可以不填。重灌 App 或換瀏覽器會變成新的裝置，要再輸入一次。

## 5. 部署規則（順序很重要）

1. 先在 Console 建好 `plans/{班級代碼}` 和 `classSecrets/{班級代碼}`。
2. 發布新版 App（release.bat）。
3. 每台裝置（教師後台、大屏、網頁）都輸入一次加入碼。
4. 最後才部署規則：

```powershell
firebase deploy --only firestore:rules
```

如果先部署規則，還沒加入的裝置會馬上讀寫不到雲端。

## 6. 注意

- 規則每次會多查方案和成員文件，讀取次數會多一點（10 班以內仍約 0 元）。
- 教師和大屏目前都是匿名登入，權限一樣；等帳號系統做好再分開。
- 加入碼外流的話：在 Console 換掉 `joinKey`（已加入的裝置不受影響，要移除得在 Console 刪掉 `members` 裡的文件）。
