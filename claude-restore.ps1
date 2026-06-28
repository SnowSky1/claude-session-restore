# claude-restore.ps1
# 一键恢复"上次开着的那一组" Claude 会话：每个会话单独一个 Windows Terminal 标签页，自动 resume。
# 数据来源：claude-open-snapshot.json（由 claude-snapshot.ps1 后台自动维护）。
#
# 用法：
#   .\claude-restore.ps1            # 按快照恢复全部开着的会话
#   .\claude-restore.ps1 -DryRun    # 只预览，不打开

param([switch]$DryRun)

$snapshotPath = Join-Path $env:USERPROFILE 'claude-open-snapshot.json'
$projRoot     = Join-Path $env:USERPROFILE '.claude\projects'

if (-not (Test-Path $snapshotPath)) {
  Write-Error "找不到快照 $snapshotPath。请确认后台快照任务已在运行（claude-snapshot.ps1）。"
  exit 1
}
$snap = Get-Content $snapshotPath -Raw | ConvertFrom-Json
if (-not $snap.sessions) { Write-Warning "快照里没有会话。"; exit 0 }

# 给会话取个标签名：读对应 jsonl 的第一条真实用户消息
function Get-Title($sessionId) {
  $file = Get-ChildItem $projRoot -Recurse -Filter "$sessionId.jsonl" -ErrorAction SilentlyContinue |
          Where-Object { $_.Directory.Parent.FullName -eq $projRoot } | Select-Object -First 1
  if (-not $file) { return $null }   # jsonl 不存在 -> 会话已被删
  $title = $null
  foreach ($l in [System.IO.File]::ReadLines($file.FullName)) {
    try { $o = $l | ConvertFrom-Json } catch { continue }
    if ($o.type -eq 'user') {
      $c = $o.message.content
      $t = if ($c -is [string]) { $c } elseif ($c) { ($c | Where-Object { $_.type -eq 'text' } | Select-Object -First 1).text }
      if ($t -and $t -notmatch '^\s*<') { $title = $t; break }
    }
  }
  if (-not $title) { $title = $sessionId.Substring(0,8) }
  $title = ($title -replace '\s+', ' ').Trim()
  if ($title.Length -gt 24) { $title = $title.Substring(0,24) }
  return $title
}

$plan = foreach ($s in $snap.sessions) {
  $title = Get-Title $s.sessionId
  if (-not $title) { continue }   # 跳过已删除的会话
  [PSCustomObject]@{ Id = $s.sessionId; Cwd = $s.cwd; Title = $title }
}

if (-not $plan) { Write-Warning "快照里的会话都已不存在。"; exit 0 }

$savedAt = try { ([datetime]$snap.savedAt).ToString('MM-dd HH:mm') } catch { $snap.savedAt }
Write-Host "将恢复上次开着的 $($plan.Count) 个会话（快照时间 $savedAt）：" -ForegroundColor Cyan
$plan | Format-Table Cwd, Title, @{n='ID';e={$_.Id.Substring(0,8)}} -AutoSize | Out-String | Write-Host

if ($DryRun) { Write-Host "(DryRun，未真正打开)" -ForegroundColor Yellow; exit 0 }

# 组装 wt 多标签页命令。
# 坑：PowerShell 5.1 的 Start-Process -ArgumentList 传【数组】时，含空格的元素不会自动加引号，
# 会被 wt 拆成多个参数 —— 标题里有空格的会话因此启动失败（报 0x80070002，把标题第二个词当成程序去运行）。
# 因此自己拼【带引号的命令字符串】。规则（Quote-WtArg）：
#   - 值不含空格 -> 原样输出（复刻旧的可用行为，避免给 D:\ 这类加引号反而出错）
#   - 值含空格   -> 加双引号，并把【结尾的反斜杠翻倍】，否则 "D:\" 的 \" 会被当成转义引号
function Quote-WtArg([string]$v) {
  if ($v -match '\s') { return '"' + ($v -replace '(\\+)$', '$1$1') + '"' }
  return $v
}
$tabs = New-Object System.Collections.Generic.List[string]
foreach ($p in $plan) {
  # 标题去掉会破坏解析的字符：双引号、分号(wt 标签分隔符)、反引号、控制字符
  $safeTitle = ($p.Title -replace '[";`]', ' ' -replace '[\x00-\x1f]', ' ').Trim()
  if (-not $safeTitle) { $safeTitle = $p.Id.Substring(0, 8) }
  $cmd = "claude --resume $($p.Id)"
  $tabs.Add("new-tab -d $(Quote-WtArg $p.Cwd) --title $(Quote-WtArg $safeTitle) powershell -NoExit -Command $(Quote-WtArg $cmd)")
}
$argString = $tabs -join ' ; '   # ' ; ' 是 wt 的标签页分隔符
Start-Process wt -ArgumentList $argString
Write-Host "已在 Windows Terminal 打开 $($plan.Count) 个标签页。" -ForegroundColor Green
