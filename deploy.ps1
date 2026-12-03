<#
.SYNOPSIS
    Publica o build estatico do Power Motor na branch gh-pages (GitHub Pages).

.DESCRIPTION
    Execute este script NA RAIZ da branch gh-pages, apos substituir os
    arquivos pelo novo build.

    O que ele faz:
      1. Ajusta os caminhos absolutos ("/...") para o prefixo "/Power-Motor-APK/"
         (necessario porque o site fica em https://<user>.github.io/Power-Motor-APK/).
         Ajusta index.html, static/js/main.*.chunk.js, static/js/runtime-main.*.js,
         service-worker.js, asset-manifest.json e manifest.json.
      2. Garante a presenca do arquivo .nojekyll.
      3. Faz git add, commit e push para a branch gh-pages.

    O script e IDEMPOTENTE: pode ser rodado varias vezes sem duplicar o prefixo.

.PARAMETER Message
    Mensagem do commit. Padrao: "deploy: atualiza build (yyyy-MM-dd HH:mm)".

.PARAMETER NoPush
    Faz o commit mas NAO executa o push.

.PARAMETER SkipPathFix
    Pula o ajuste de caminhos (util se o build ja vier com
    PUBLIC_URL=/Power-Motor-APK configurado no momento do build).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\deploy.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\deploy.ps1 -Message "feat: nova tela"
#>

[CmdletBinding()]
param(
    [string]$Message,
    [switch]$NoPush,
    [switch]$SkipPathFix
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Configuracao
# ---------------------------------------------------------------------------
$BasePath = '/Power-Motor-APK'   # prefixo do GitHub Pages de projeto
$Branch   = 'gh-pages'
$Remote   = 'origin'
$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

if (-not $Message) {
    $Message = 'deploy: atualiza build ' + (Get-Date -Format 'yyyy-MM-dd HH:mm')
}

function Write-Step([string]$Text) { Write-Host ''; Write-Host ('==> ' + $Text) -ForegroundColor Cyan }
function Write-Ok([string]$Text)   { Write-Host ('    OK  ' + $Text) -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host ('    !!  ' + $Text) -ForegroundColor Yellow }

# Aplica uma transformacao em um arquivo, gravando sem BOM.
# Retorna $true se o conteudo mudou.
function Update-FileContent {
    param([string]$FilePath, [scriptblock]$Transform)

    if (-not (Test-Path -LiteralPath $FilePath)) { return $false }
    $raw = [System.IO.File]::ReadAllText($FilePath)
    $new = & $Transform $raw
    if ($new -ne $raw) {
        [System.IO.File]::WriteAllText($FilePath, $new, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    }
    return $false
}

# ---------------------------------------------------------------------------
# Pre-condicoes
# ---------------------------------------------------------------------------
Write-Step "Validando repositorio em $RepoRoot"

if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot '.git'))) {
    throw "Nao encontrei a pasta .git em '$RepoRoot'. Rode o script na raiz do repo."
}

Push-Location $RepoRoot
try {
    $currentBranch = (git rev-parse --abbrev-ref HEAD 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw 'Nao foi possivel determinar a branch atual (o git esta instalado e no PATH?).'
    }
    if ($currentBranch -ne $Branch) {
        throw "Voce esta na branch '$currentBranch'. Troque para '$Branch' (git switch $Branch) antes de rodar."
    }
    Write-Ok "branch atual: $currentBranch"

    # -----------------------------------------------------------------------
    # 1. Ajuste de caminhos absolutos -> prefixo do GitHub Pages
    # -----------------------------------------------------------------------
    if (-not $SkipPathFix) {
        Write-Step "Ajustando caminhos para o prefixo '$BasePath/'"

        $EscPrefix = [regex]::Escape($BasePath.TrimStart('/'))
        $changed = @()

        # -- index.html: href/src absolutos de recurso local ------------------
        $t = {
            param($s)
            $s = [regex]::Replace($s,
                '(?<=href=")/(?!' + $EscPrefix + '/)(?=favicon\.ico|manifest\.json|logo192\.png|logo512\.png)',
                ($BasePath + '/'))
            $s = [regex]::Replace($s,
                '(?<=src=")/(?!' + $EscPrefix + '/)(?=static/)',
                ($BasePath + '/'))
            return $s
        }
        if (Update-FileContent 'index.html' $t) { $changed += 'index.html' }

        # -- static/js/main.*.chunk.js: registro do service worker -----------
        Get-ChildItem -LiteralPath 'static\js' -Filter 'main.*.chunk.js' -File -ErrorAction SilentlyContinue | ForEach-Object {
            $name = $_.Name
            $t = {
                param($s)
                $s = $s.Replace('"/service-worker.js"', ('"' + $BasePath + '/service-worker.js"'))
                $s = $s.Replace(('"' + $BasePath + $BasePath + '/service-worker.js"'), ('"' + $BasePath + '/service-worker.js"'))
                return $s
            }
            if (Update-FileContent $_.FullName $t) { $changed += $name }
        }

        # -- static/js/runtime-main.*.js: webpack publicPath (p.p) -----------
        Get-ChildItem -LiteralPath 'static\js' -Filter 'runtime-main.*.js' -File -ErrorAction SilentlyContinue | ForEach-Object {
            $name = $_.Name
            $t = {
                param($s)
                $s = [regex]::Replace($s, 'p\.p="/"', ('p.p="' + $BasePath + '/"'))
                $s = $s.Replace(('p.p="' + $BasePath + $BasePath + '/"'), ('p.p="' + $BasePath + '/"'))
                return $s
            }
            if (Update-FileContent $_.FullName $t) { $changed += $name }
        }

        # -- service-worker.js: rotas "/", "/index.html" e publicPath r.p ----
        $t = {
            param($s)
            $s = [regex]::Replace($s, 'r\.p="/"', ('r.p="' + $BasePath + '/"'))
            $s = $s.Replace('"/"===a.pathname', ('"' + $BasePath + '/"===a.pathname'))
            $s = $s.Replace('r.match("/")', ('r.match("' + $BasePath + '/")'))
            $s = $s.Replace('self.location.origin,"/"', ('self.location.origin,"' + $BasePath + '/"'))
            $s = $s.Replace('r.match("/index.html")', ('r.match("' + $BasePath + '/index.html")'))
            $s = $s.Replace('self.location.origin,"/index.html"', ('self.location.origin,"' + $BasePath + '/index.html"'))
            # normaliza possiveis duplicacoes do prefixo
            $s = $s.Replace(($BasePath + $BasePath), $BasePath)
            return $s
        }
        if (Update-FileContent 'service-worker.js' $t) { $changed += 'service-worker.js' }

        # -- asset-manifest.json: URLs "files" -------------------------------
        $t = {
            param($s)
            $s = [regex]::Replace($s, '": "/(?!' + $EscPrefix + '/)', ('": "' + $BasePath + '/'))
            $s = $s.Replace(('"' + $BasePath + $BasePath), ('"' + $BasePath))
            return $s
        }
        if (Update-FileContent 'asset-manifest.json' $t) { $changed += 'asset-manifest.json' }

        # -- manifest.json: "id": "/" ---------------------------------------
        $t = {
            param($s)
            $s = [regex]::Replace($s, '"id"\s*:\s*"/"', ('"id": "' + $BasePath + '/"'))
            $s = $s.Replace(('"id": "' + $BasePath + $BasePath + '/"'), ('"id": "' + $BasePath + '/"'))
            return $s
        }
        if (Update-FileContent 'manifest.json' $t) { $changed += 'manifest.json' }

        $changed = $changed | Sort-Object -Unique
        if (@($changed).Count -gt 0) {
            Write-Ok ('arquivos ajustados: ' + ($changed -join ', '))
        }
        else {
            Write-Ok 'nenhum ajuste necessario (caminhos ja estavam corretos)'
        }
    }
    else {
        Write-Warn 'ajuste de caminhos ignorado (-SkipPathFix)'
    }

    # -----------------------------------------------------------------------
    # 2. Garante .nojekyll
    # -----------------------------------------------------------------------
    Write-Step 'Garantindo .nojekyll'
    if (-not (Test-Path -LiteralPath '.nojekyll')) {
        New-Item -ItemType File -Path '.nojekyll' -Force | Out-Null
        Write-Ok '.nojekyll criado'
    }
    else {
        Write-Ok '.nojekyll ja existe'
    }

    # -----------------------------------------------------------------------
    # 3. Commit + push
    # -----------------------------------------------------------------------
    Write-Step 'Preparando commit'
    git add -A
    if ($LASTEXITCODE -ne 0) { throw 'Falha no git add.' }

    $staged = git status --porcelain
    if (-not $staged) {
        Write-Warn 'Nada para commitar - build sem alteracoes.'
    }
    else {
        git commit -m $Message
        if ($LASTEXITCODE -ne 0) { throw 'Falha no git commit.' }
        Write-Ok ('commit criado: ' + $Message)
    }

    if ($NoPush) {
        Write-Warn ('push ignorado (-NoPush). Rode "git push ' + $Remote + ' ' + $Branch + '" quando quiser publicar.')
    }
    else {
        Write-Step "Executando push em $Remote $Branch"
        git push $Remote $Branch
        if ($LASTEXITCODE -ne 0) { throw 'Falha no git push.' }
        Write-Ok 'push concluido'
    }

    Write-Host ''
    Write-Host 'Deploy finalizado. O GitHub Pages atualiza em ~1-2 minutos.' -ForegroundColor Green
    Write-Host 'URL: https://ainertec.github.io/Power-Motor-APK/' -ForegroundColor Green
}
finally {
    Pop-Location
}

