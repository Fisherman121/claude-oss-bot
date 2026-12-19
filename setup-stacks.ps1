# Installs the toolchains the bot needs for more language stacks. Logs to logs\setup-stacks.log.
$ErrorActionPreference = 'Continue'
$log = Join-Path $PSScriptRoot 'logs\setup-stacks.log'
function L($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m) }
function Update-Path { $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') }
function Install-Pkg([string]$id, [string]$extra = '') {
  L "winget install $id ..."
  $args = @('install', '--id', $id, '-e', '--source', 'winget', '--accept-source-agreements', '--accept-package-agreements', '--silent', '--disable-interactivity')
  if ($extra) { $args += @('--override', $extra) }
  $out = & winget @args 2>&1 | Select-Object -Last 2
  L "  -> exit $LASTEXITCODE : $($out -join ' | ')"
}

L '=== stack setup started'
Install-Pkg 'GoLang.Go'
Install-Pkg 'Microsoft.OpenJDK.21'
Install-Pkg 'Microsoft.DotNet.SDK.9'
Install-Pkg 'Microsoft.DotNet.SDK.11'
Install-Pkg 'RubyInstallerTeam.RubyWithDevKit.3.4'
Install-Pkg 'PHP.PHP.NTS.8.4'
# C++ build tools: needed by Rust (MSVC linker) and by native Python/Node packages
Install-Pkg 'Microsoft.VisualStudio.2022.BuildTools' '--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended'
Install-Pkg 'Rustlang.Rustup'
Update-Path

# Rust: stable MSVC toolchain + clippy
$rustup = Join-Path $env:USERPROFILE '.cargo\bin\rustup.exe'
if (Test-Path $rustup) { & $rustup default stable-x86_64-pc-windows-msvc 2>&1 | Select-Object -Last 1 | ForEach-Object { L "rustup: $_" }; & $rustup component add clippy 2>&1 | Out-Null }

# Ruby: bundler
Update-Path
$gem = (Get-Command gem -ErrorAction SilentlyContinue).Source
if ($gem) { & $gem install bundler --no-document 2>&1 | Select-Object -Last 1 | ForEach-Object { L "bundler: $_" } }

# PHP: enable common extensions, then Composer (official phar, SHA-256 verified)
$php = (Get-Command php -ErrorAction SilentlyContinue).Source
if ($php) {
  $phpDir = Split-Path $php; $ini = Join-Path $phpDir 'php.ini'
  if (-not (Test-Path $ini) -and (Test-Path (Join-Path $phpDir 'php.ini-development'))) {
    $t = Get-Content (Join-Path $phpDir 'php.ini-development') -Raw
    foreach ($ext in 'curl', 'fileinfo', 'mbstring', 'openssl', 'pdo_sqlite', 'sqlite3', 'zip', 'intl', 'sodium') { $t = $t -replace ";extension=$ext\b", "extension=$ext" }
    $t = $t -replace ';extension_dir = "ext"', 'extension_dir = "ext"'
    Set-Content $ini $t -Encoding ASCII; L 'php.ini created with common extensions'
  }
  $bin = Join-Path $env:LOCALAPPDATA 'claude-oss-bot-tools'; New-Item -ItemType Directory -Force $bin | Out-Null
  $phar = Join-Path $bin 'composer.phar'
  & curl.exe -sSL -o $phar https://getcomposer.org/download/latest-stable/composer.phar
  $want = ((& curl.exe -sSL https://getcomposer.org/download/latest-stable/composer.phar.sha256sum) -split '\s+')[0]
  $have = (Get-FileHash $phar -Algorithm SHA256).Hash.ToLower()
  if ($want -and $have -eq $want.ToLower()) {
    Set-Content (Join-Path $bin 'composer.bat') "@php `"%~dp0composer.phar`" %*" -Encoding ASCII
    $up = [Environment]::GetEnvironmentVariable('Path', 'User'); if ($up -notlike "*$bin*") { [Environment]::SetEnvironmentVariable('Path', "$up;$bin", 'User') }
    L 'composer installed (sha256 verified)'
  } else { Remove-Item $phar -ErrorAction SilentlyContinue; L "composer checksum mismatch; not installed" }
}

# Maven (many Java repos ship mvnw/gradlew wrappers, but some need mvn): official zip, SHA-512 verified
$java = Get-ChildItem 'C:\Program Files\Microsoft\jdk-21*' -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
if ($java) { [Environment]::SetEnvironmentVariable('JAVA_HOME', $java.FullName, 'User'); L "JAVA_HOME=$($java.FullName)" }
$mvnVer = '3.9.16'
try { $idx = (Invoke-WebRequest -UseBasicParsing 'https://dlcdn.apache.org/maven/maven-3/').Content; $vs = [regex]::Matches($idx, 'href="(3\.9\.\d+)/"') | ForEach-Object { [version]$_.Groups[1].Value } | Sort-Object -Descending; if ($vs) { $mvnVer = "$($vs[0])" } } catch {}
$mvnDir = Join-Path $env:LOCALAPPDATA "claude-oss-bot-tools\apache-maven-$mvnVer"
if (-not (Test-Path $mvnDir)) {
  $zip = Join-Path $env:TEMP "maven-$mvnVer.zip"
  & curl.exe -sSL -o $zip "https://dlcdn.apache.org/maven/maven-3/$mvnVer/binaries/apache-maven-$mvnVer-bin.zip"
  $want = ((& curl.exe -sSL "https://downloads.apache.org/maven/maven-3/$mvnVer/binaries/apache-maven-$mvnVer-bin.zip.sha512") -split '\s+')[0]
  if ($want -and (Get-FileHash $zip -Algorithm SHA512).Hash.ToLower() -eq $want.ToLower()) {
    Expand-Archive $zip (Split-Path $mvnDir) -Force
    $up = [Environment]::GetEnvironmentVariable('Path', 'User'); [Environment]::SetEnvironmentVariable('Path', "$up;$mvnDir\bin", 'User'); L "maven $mvnVer installed (sha512 verified)"
  } else { L 'maven download/checksum failed; skipped (repos with mvnw still work)' }
}

Update-Path
foreach ($c in 'go version', 'cargo --version', 'java -version', 'dotnet --list-sdks', 'ruby --version', 'bundle --version', 'php --version', 'composer --version', 'mvn --version') {
  $exe, $rest = $c -split ' ', 2
  $o = (& cmd /c "$c 2>&1" | Select-Object -First 1); L ("check {0,-10} {1}" -f $exe, $o)
}
L '=== stack setup finished'
