# Arbeitsablauf.ps1
# Fuehrt den kompletten Ablauf fuer Pack-Aenderungen aus:
#   1. git pull
#   2. Warten, bis du deine Aenderungen gemacht hast
#   3. packwiz refresh (optional mit Testserver)
#   4. Commit-Nachricht abfragen, committen, pushen
#   5. Optional: Release-Workflow starten
#
# Konflikte, die nur pack\pack.toml und pack\index.toml betreffen, loest das
# Skript selbst - vor dem Pull (Reste eines frueheren Laufs), nach dem Pull
# und beim Push. Es behaelt dabei den Stand von GitHub (z. B. die Version
# eines Releases) und berechnet den Index mit packwiz refresh neu. Bei
# Konflikten in anderen Dateien haelt es an und zeigt, was zu tun ist.
#
# Ablage: tools\Arbeitsablauf.ps1 im Repo. packwiz.exe liegt im Ordner pack.
# Start per Doppelklick ueber Arbeitsablauf.bat im Repo-Hauptordner.

$repoRoot = Split-Path $PSScriptRoot -Parent
$packDir  = Join-Path $repoRoot "pack"
$packwiz  = Join-Path $repoRoot "pack/packwiz.exe"

# Diese Dateien schreibt packwiz selbst. Konflikte darin loest das Skript.
$indexFiles = @("pack/pack.toml", "pack/index.toml")

function Write-Step($text) {
    Write-Host ""
    Write-Host "==> $text" -ForegroundColor Cyan
}

function Stop-WithError($text) {
    Write-Host ""
    Write-Host "FEHLER: $text" -ForegroundColor Red
    Write-Host ""
    Read-Host "Enter zum Beenden"
    exit 1
}

function Ask-YesNo($question) {
    $answer = Read-Host "$question (j/n)"
    return ($answer -match '^(j|ja|y|yes)$')
}

# Dateien mit offenem Git-Konflikt (Pfade relativ zum Repo, mit /)
function Get-Conflicts {
    return @(git diff --name-only --diff-filter=U)
}

function Test-RebaseInProgress {
    return (Test-Path (Join-Path $gitDir "rebase-merge")) -or (Test-Path (Join-Path $gitDir "rebase-apply"))
}

function Update-PackIndex {
    Push-Location $packDir
    & $packwiz refresh | Out-Host
    $code = $LASTEXITCODE
    Pop-Location
    return ($code -eq 0)
}

# Entfernt Konfliktmarker und behaelt jeweils die obere Variante. Bei
# git pull --rebase und beim Zurueckspielen deiner Aenderungen (autostash)
# ist das der Stand von GitHub. Den Hash rechnet packwiz refresh danach neu.
function Remove-ConflictMarkers($relPath) {
    $path = Join-Path $repoRoot $relPath
    if (-not (Test-Path $path)) { return }
    $lines = [IO.File]::ReadAllLines($path)
    if (-not ($lines | Where-Object { $_.StartsWith("<<<<<<<") })) { return }
    $out = New-Object System.Collections.Generic.List[string]
    $state = 0   # 0 = normal, 1 = obere Variante (behalten), 2 = Basis, 3 = untere Variante
    foreach ($l in $lines) {
        if ($l.StartsWith("<<<<<<<"))                   { $state = 1; continue }
        if ($state -eq 1 -and $l.StartsWith("|||||||")) { $state = 2; continue }
        if ($state -ne 0 -and $l -eq "=======")         { $state = 3; continue }
        if ($state -eq 3 -and $l.StartsWith(">>>>>>>")) { $state = 0; continue }
        if ($state -le 1) { $out.Add($l) }
    }
    if ($state -ne 0) { Stop-WithError "Unvollstaendige Konfliktmarker in $relPath - bitte von Hand bereinigen." }
    [IO.File]::WriteAllText($path, (($out -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))
}

# Loest offene Konflikte, wenn sie nur pack.toml/index.toml betreffen.
# $true = keine Konflikte (mehr), $false = andere Dateien sind betroffen.
function Resolve-IndexConflicts {
    $conflicts = @(Get-Conflicts)
    if ($conflicts.Count -eq 0) { return $true }
    if ($conflicts | Where-Object { $_ -notin $indexFiles }) { return $false }
    Write-Host "Konflikt in $($conflicts -join ' und ') - wird automatisch geloest (Stand von GitHub, Index neu berechnet)..." -ForegroundColor Yellow
    foreach ($file in $conflicts) { Remove-ConflictMarkers $file }
    if (-not (Update-PackIndex)) { Stop-WithError "packwiz refresh fehlgeschlagen." }
    git add -- $indexFiles | Out-Host
    return (@(Get-Conflicts).Count -eq 0)
}

# Fuehrt einen angehaltenen Rebase zu Ende, solange nur pack.toml/index.toml kollidieren.
function Complete-Rebase {
    for ($i = 0; ($i -lt 50) -and (Test-RebaseInProgress); $i++) {
        if (-not (Resolve-IndexConflicts)) { return $false }
        git -c core.editor=true rebase --continue | Out-Host
        if (($LASTEXITCODE -ne 0) -and (Test-RebaseInProgress) -and (@(Get-Conflicts).Count -eq 0)) {
            git diff --cached --quiet
            if ($LASTEXITCODE -ne 0) { return $false }
            # Nach dem Aufloesen ist der Commit leer (die Aenderung ist schon auf GitHub) - ueberspringen
            git rebase --skip | Out-Host
        }
    }
    return (-not (Test-RebaseInProgress))
}

function Stop-WithConflicts {
    Write-Host ""
    Write-Host "Diese Dateien kollidieren mit dem Stand auf GitHub:" -ForegroundColor Red
    foreach ($file in @(Get-Conflicts)) { Write-Host "    $file" }
    Write-Host ""
    Write-Host "Deine Aenderungen sind nicht verloren. So geht es weiter:"
    Write-Host "  1. Jede Datei oben oeffnen und die Stellen zwischen <<<<<<< und >>>>>>> bereinigen"
    Write-Host "     (oben steht der Stand von GitHub, unten deine Aenderung)."
    Write-Host "  2. Im Repo-Ordner fuer jede dieser Dateien 'git add <Datei>' ausfuehren."
    Write-Host "  3. Arbeitsablauf.bat neu starten. pack.toml und index.toml loest das Skript selbst."
    Stop-WithError "Konflikt, den das Skript nicht selbst loesen kann."
}

# --- Voraussetzungen ---
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Stop-WithError "Git wurde nicht gefunden." }
if (-not (Test-Path $packwiz)) { Stop-WithError "packwiz.exe nicht gefunden in $packDir" }
if (-not (Test-Path (Join-Path $packDir "pack.toml"))) { Stop-WithError "Keine pack.toml in $packDir" }

Set-Location $repoRoot
$Host.UI.RawUI.WindowTitle = "Revelation++ Arbeitsablauf"
$gitDir = git rev-parse --absolute-git-dir

# GitHub-Repo aus der Remote-Adresse ermitteln (fuer Links und Release)
$remote = git remote get-url origin
$repoSlug = ""
if ($remote -match 'github\.com[:/](.+?)(\.git)?$') { $repoSlug = $Matches[1] }

# --- 1. Neuesten Stand holen ---
# Zuerst Reste frueherer Laeufe aufraeumen, sonst verweigert Git den Pull.
$pending = [ordered]@{ "MERGE_HEAD" = "git merge --abort"; "CHERRY_PICK_HEAD" = "git cherry-pick --abort"; "REVERT_HEAD" = "git revert --abort" }
foreach ($name in $pending.Keys) {
    if (Test-Path (Join-Path $gitDir $name)) {
        Stop-WithError "Ein frueherer Git-Vorgang ist nicht abgeschlossen. Brich ihn im Repo-Ordner mit '$($pending[$name])' ab und starte das Skript neu."
    }
}
if (Test-RebaseInProgress) {
    Write-Step "Schliesse einen unterbrochenen git pull ab..."
    if (-not (Complete-Rebase)) {
        Stop-WithError "Ein unterbrochener git pull laesst sich nicht automatisch abschliessen. Brich ihn im Repo-Ordner mit 'git rebase --abort' ab und starte das Skript neu."
    }
}
if (@(Get-Conflicts).Count -gt 0) {
    Write-Step "Loese offenen Konflikt von einem frueheren Lauf..."
    if (-not (Resolve-IndexConflicts)) { Stop-WithConflicts }
}

Write-Step "Hole neuesten Stand von GitHub (git pull)..."
$stashBefore = git rev-parse -q --verify refs/stash
git pull --rebase --autostash
$pullCode = $LASTEXITCODE

# Ein noch nicht hochgeladener Commit kollidiert mit GitHub
if (Test-RebaseInProgress) {
    if (-not (Complete-Rebase)) {
        git rebase --abort 2>$null
        Stop-WithError "Dein noch nicht hochgeladener Commit kollidiert mit GitHub. Der vorherige Stand ist wiederhergestellt, bitte manuell zusammenfuehren."
    }
    $pullCode = 0
}

# Hattest du schon vor dem Start etwas geaendert, spielt Git diese Aenderungen
# nach dem Pull zurueck (autostash). Kollidieren sie mit GitHub, legt Git eine
# Sicherheitskopie an (git stash) und markiert die Dateien als Konflikt.
$stashAfter = git rev-parse -q --verify refs/stash
$backupStash = $null
if ($stashAfter -and ($stashAfter -ne $stashBefore)) { $backupStash = $stashAfter }
if (@(Get-Conflicts).Count -gt 0) {
    if (-not (Resolve-IndexConflicts)) { Stop-WithConflicts }
    $pullCode = 0
}
if ($pullCode -ne 0) {
    Stop-WithError "git pull fehlgeschlagen. Bitte die Meldung oben pruefen."
}

# --- 2. Auf Aenderungen warten ---
Write-Step "Du kannst jetzt deine Aenderungen machen."
Write-Host "    Pack-Ordner: $packDir"
Write-Host ""
Read-Host "Druecke Enter, wenn du fertig bist"

# --- 3. Index aktualisieren ---
Write-Step "Aktualisiere packwiz-Index..."
if (-not (Update-PackIndex)) { Stop-WithError "packwiz refresh fehlgeschlagen." }

if (Ask-YesNo "Vor dem Hochladen mit dem Testserver ausprobieren?") {
    Write-Host ""
    Write-Host "    Testserver laeuft in einem eigenen Fenster."
    Write-Host "    Test-Instanz mit http://localhost:8080/pack.toml starten."
    $server = Start-Process -FilePath $packwiz -ArgumentList "serve" -WorkingDirectory $packDir -PassThru
    Read-Host "Druecke Enter, wenn der Test fertig ist"
    if (-not $server.HasExited) { Stop-Process -Id $server.Id -Force }

    if (-not (Ask-YesNo "Hat alles funktioniert und soll hochgeladen werden?")) {
        Write-Host ""
        Write-Host "Abgebrochen. Deine Aenderungen bleiben lokal erhalten." -ForegroundColor Yellow
        Read-Host "Enter zum Beenden"
        exit 0
    }

    Update-PackIndex | Out-Null
}

# --- 4. Aenderungen anzeigen ---
$changes = @(git status --porcelain)
# Commits, die ein frueherer Lauf nicht hochladen konnte
$ahead = 0
$aheadText = git rev-list --count "@{u}..HEAD" 2>$null
if ($aheadText) { $ahead = [int]$aheadText }

if (($changes.Count -eq 0) -and ($ahead -eq 0)) {
    Write-Host ""
    Write-Host "Keine Aenderungen gefunden - es gibt nichts hochzuladen." -ForegroundColor Yellow
    Read-Host "Enter zum Beenden"
    exit 0
}

if ($changes.Count -gt 0) {
    Write-Step "Folgende Dateien haben sich geaendert ($($changes.Count)):"
    git status --short

    # --- 5. Commit und Push ---
    Write-Host ""
    $message = ""
    while (-not $message.Trim()) {
        $message = Read-Host "Commit-Nachricht (was hast du geaendert?)"
    }

    Write-Step "Committe und lade hoch..."
    git add -A
    git commit -m $message
    if ($LASTEXITCODE -ne 0) { Stop-WithError "git commit fehlgeschlagen." }
} else {
    Write-Step "Keine neuen Aenderungen, aber $ahead Commit(s) von frueher sind noch nicht hochgeladen. Lade hoch..."
}

git push
if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "Push abgelehnt - vermutlich gibt es neue Aenderungen auf GitHub. Hole sie nach..." -ForegroundColor Yellow
    git pull --rebase
    # Typischer Fall: Ein Release hat Version und Index geaendert, du auch.
    # Betrifft der Konflikt nur pack.toml/index.toml, loest Complete-Rebase ihn selbst.
    if (($LASTEXITCODE -ne 0) -and -not ((Test-RebaseInProgress) -and (Complete-Rebase))) {
        git rebase --abort 2>$null
        Stop-WithError "Deine Aenderungen kollidieren mit denen auf GitHub. Dein Commit ist lokal gespeichert, bitte manuell zusammenfuehren."
    }
    git push
    if ($LASTEXITCODE -ne 0) { Stop-WithError "git push fehlgeschlagen. Bitte die Meldung oben pruefen." }
}

Write-Host ""
Write-Host "Hochgeladen! Spieler bekommen die Aenderungen beim naechsten Start." -ForegroundColor Green

# Die Sicherheitskopie aus Schritt 1 wird jetzt nicht mehr gebraucht
if ($backupStash -and ((git rev-parse -q --verify refs/stash) -eq $backupStash)) {
    git stash drop -q
}

# --- 6. Optional: Release starten ---
Write-Host ""
if ($repoSlug -and (Ask-YesNo "Jetzt ein Release mit Discord-Nachricht erstellen?")) {
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    $ghReady = $false
    if ($gh) {
        gh auth status *> $null
        $ghReady = ($LASTEXITCODE -eq 0)
    }

    if ($ghReady) {
        $notes = Read-Host "Was ist neu? (fuer Release und Discord, leer lassen fuer keinen Text)"
        $ping = "false"
        if (Ask-YesNo "@everyone im Discord benachrichtigen?") { $ping = "true" }
        gh workflow run release.yml --repo $repoSlug -f "notes=$notes" -f "ping=$ping"
        if ($LASTEXITCODE -eq 0) {
            Write-Host ""
            Write-Host "Release gestartet. Fortschritt: https://github.com/$repoSlug/actions" -ForegroundColor Green
        } else {
            Write-Host "Start ueber gh fehlgeschlagen - oeffne die Seite im Browser." -ForegroundColor Yellow
            Start-Process "https://github.com/$repoSlug/actions/workflows/release.yml"
        }
    } else {
        Write-Host "    Oeffne die Release-Seite im Browser - dort auf 'Run workflow' klicken."
        Start-Process "https://github.com/$repoSlug/actions/workflows/release.yml"
    }
}

Write-Host ""
Read-Host "Fertig. Enter zum Beenden"
