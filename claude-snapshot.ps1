# claude-snapshot.ps1
# 把"当前开着的 Claude 交互会话"快照到 claude-open-snapshot.json。
# 由后台计划任务每隔几分钟自动调用，也可手动运行当作"冻结当前会话"。
#
# 关键设计：
# - 只在确实有会话时才写；全部关闭时不覆盖，从而保留"最后一次开着的那一组"。
# - v2: 主数据源是 claude.exe 命令行里的 --resume <id>，不是只读 ~/.claude/sessions/<pid>.json。
#   后台 WT 标签页常常迟迟不写 sessions 注册文件；命令行能立刻抓到 sessionId。
# - v3: 写入前保留历史快照；如果新快照比旧快照明显缩水，只写 candidate，不覆盖主快照。

$ErrorActionPreference = 'SilentlyContinue'
$snapshotPath = Join-Path $env:USERPROFILE 'claude-open-snapshot.json'
$candidatePath = Join-Path $env:USERPROFILE 'claude-open-snapshot.candidate.json'
$historyDir   = Join-Path $env:USERPROFILE 'claude-open-snapshots'
$projRoot     = Join-Path $env:USERPROFILE '.claude\projects'
$sessDir      = Join-Path $env:USERPROFILE '.claude\sessions'

# 注册表 map: pid -> 记录（用于补 cwd / 新开会话）
$regByPid = @{}
if (Test-Path $sessDir) {
  foreach ($f in Get-ChildItem $sessDir -Filter *.json) {
    try { $j = Get-Content $f.FullName -Raw | ConvertFrom-Json } catch { continue }
    if ($j.pid) { $regByPid[[int]$j.pid] = $j }
  }
}

# 从会话 jsonl 里查 cwd（注册表没有该会话时用），带缓存
$cwdCache = @{}
function Get-SessionCwd($sid) {
  if ($cwdCache.ContainsKey($sid)) { return $cwdCache[$sid] }
  $cwd = $null
  $file = Get-ChildItem $projRoot -Filter "$sid.jsonl" -Recurse -Depth 1 -ErrorAction SilentlyContinue |
          Where-Object { $_.Directory.Parent.FullName -eq $projRoot } | Select-Object -First 1
  if ($file) {
    $n = 0
    foreach ($l in [System.IO.File]::ReadLines($file.FullName)) {
      if (++$n -gt 80) { break }
      if ($l -match '"cwd"\s*:\s*"([^"]+)"') {
        $cwd = $matches[1] -replace '\\\\', '\'
        break
      }
    }
  }
  $cwdCache[$sid] = $cwd
  return $cwd
}

# 遍历存活的 claude 进程
$seen = @{}
$open = foreach ($p in Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue) {
  $sid = $null; $cwd = $null
  if ($p.CommandLine -and $p.CommandLine -match '--resume\s+([0-9a-fA-F-]{36})') {
    $sid = $matches[1]
    $reg = $regByPid[[int]$p.ProcessId]
    $cwd = if ($reg -and $reg.cwd) { $reg.cwd } else { Get-SessionCwd $sid }
  } else {
    $reg = $regByPid[[int]$p.ProcessId]
    if ($reg -and $reg.sessionId -and $reg.kind -eq 'interactive' -and $reg.entrypoint -eq 'cli') {
      $sid = $reg.sessionId; $cwd = $reg.cwd
    }
  }
  if (-not $sid -or -not $cwd) { continue }
  if ($seen.ContainsKey($sid)) { continue }
  $seen[$sid] = $true
  [PSCustomObject]@{ sessionId = $sid; cwd = $cwd; pid = [int]$p.ProcessId }
}

$open = @($open | Sort-Object sessionId)
if ($open.Count -eq 0) { exit 0 }   # 没有开着的会话 -> 不覆盖旧快照

$payload = [ordered]@{
  savedAt  = (Get-Date).ToString('o')
  count    = $open.Count
  sessions = $open
}
$json = $payload | ConvertTo-Json -Depth 5

# v3: 历史快照 + 缩水保护
$old = $null
if (Test-Path $snapshotPath) {
  try { $old = Get-Content $snapshotPath -Raw | ConvertFrom-Json } catch { $old = $null }
}

if ($old -and $old.count) {
  $oldCount = [int]$old.count
  $newCount = [int]$open.Count
  $drop = $oldCount - $newCount
  $ratio = if ($oldCount -gt 0) { $newCount / $oldCount } else { 1 }

  # 明显缩水：例如 23 -> 14。不要把不完整状态写成新真相。
  if ($drop -ge 3 -and $ratio -lt 0.85) {
    $json | Set-Content -Path $candidatePath -Encoding UTF8
    exit 0
  }

  New-Item -ItemType Directory -Force -Path $historyDir | Out-Null
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
  $backup = Join-Path $historyDir ("$stamp-count$oldCount.json")
  Copy-Item $snapshotPath $backup -Force
}

$json | Set-Content -Path $snapshotPath -Encoding UTF8
Remove-Item $candidatePath -Force -ErrorAction SilentlyContinue
