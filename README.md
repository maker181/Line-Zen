# Line-Zen
Zen life of Line windows

  功能重點

  • 自動偵測 %LOCALAPPDATA%\LINE（並檢查是否為 NTFS 磁碟），顯示
  Data\advertisement 與 Cache\<帳號>\e 目前鎖定狀態（0/16 ~ 16/16）。
  • 只鎖定 40 字元帳號資料夾（自動避開 qmlcache / qtpipelinecache-*）。
  • 使用 NTFS ACL 語言無關 SID (*S-1-1-0)：只拒絕寫入／新建／刪除（W,D,
  DC），保留讀取權限，且隨時可乾淨還原。
  • 純 PowerShell 解析 JPEG 檔頭：模式 [2] 鎖定前會自動掃描已快取的 1280x720
  JPEG 橫幅廣告（已用你剛剛那 3
  張實際廣告樣本驗證通過），詢問是否先清除，其餘表情貼與官方帳號圖片完全保留
  。
  • 4 個模式：
      • [1] 標準純淨（僅鎖 Data\advertisement，解鎖 Cache\*\e）
      • [2] 嚴格無廣告（鎖 Data\advertisement + 鎖 Cache\<帳號>\e\0~f
      保留舊快取）
      • [3] 關閉 Zen 模式（完整還原讀寫）
      • [4] 緊急修復（全數解除整個 Cache 的拒絕規則）

  ──────
  Windows 上怎麼執行？

  先從右下角系統匣完全結束 LINE，把 line-zen.ps1 複製到 Windows
  電腦，選以下任一種方式執行即可：

  1. 免改系統設定（最推薦，單次放行）：在存放 line-zen.ps1
  的資料夾開啟終端機／PowerShell，輸入：
    powershell -ExecutionPolicy Bypass -File .\line-zen.ps1

  2. 之後想直接右鍵「使用 PowerShell 執行」：在 PowerShell
  跑一次（僅影響目前使用者，允許本機無簽章腳本）：
    Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
  （若是從網路或別台電腦傳過去，檔案上點右鍵「內容」若有看到「解除封鎖」記得
  打勾，再右鍵執行即可。）
