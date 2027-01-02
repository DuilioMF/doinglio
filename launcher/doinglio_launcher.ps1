$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$Root = "C:\Sistemas\DoingLioLauncher"
$Runtime = "C:\Sistemas\DoingLioRuntime"
$BuildRuntime = "C:\Sistemas\DoingLioRuntime.new"
$Connector = "C:\Sistemas\DoingLioConnector"
$BridgeDir = Join-Path $Connector "bridge"
$Bridge = Join-Path $BridgeDir "capitan_rodolfo_local.ps1"
$SqlWorker = Join-Path $BridgeDir "doinglio_sql_queue_worker.ps1"
$CoreLink = Join-Path $BridgeDir "doinglio_core_link.ps1"
$WorkerStamp = Join-Path $Connector "worker-version.txt"
$WorkerNeedsRestart = $true
$VersionFile = Join-Path $Connector "VERSION"
$Allowlist = Join-Path $Connector "sp_allowlist.json"
$ServerScript = Join-Path $Root "doinglio_web_server.ps1"
$WebPidFile = Join-Path $Root "web.pid"
$WebPortFile = Join-Path $Root "web.port"
$Log = Join-Path $Root "launcher.log"
$CancelFlag = Join-Path $Root "cancel.flag"
$CachedBuild = Join-Path $Root "last_build.txt"
$CI = ($env:DOINGLIO_CI -eq "1")

New-Item -ItemType Directory -Force -Path $Root,$Connector,$BridgeDir | Out-Null
Add-Content -Path $Log -Value ("["+(Get-Date).ToString("s")+"] Inicio de lanzador DoingLio; BUILD se verifica tras descarga")

function Log([string]$Message){
  Add-Content -Path $Log -Value ("["+(Get-Date).ToString("s")+"] "+$Message)
}

function Download-Text([string]$Url,[string]$OutFile){
  Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $OutFile -TimeoutSec 30
}
# Actualizar el reloj, el cerebro SVG y el VBS sin tocar el acceso del usuario.
# Si falta el icono del cerebro, recuperarlo desde la fuente canónica existente.
# El cambio aparece en la SIGUIENTE apertura; la ventana abierta ya usa su HTA cargado.
if(-not $CI -and (Test-Path (Join-Path $Root "DoingLioInicio.vbs"))){
  foreach($item in @(
    @{source="reloj_inicio.hta";dest="reloj_inicio.hta"},
    @{source="DoingLioInicio.vbs";dest="DoingLioInicio.vbs"}
  )){
    $target=Join-Path $Root $item.dest
    $tmp=$target+".download"
    try {
      Download-Text ("https://raw.githubusercontent.com/DuilioMF/doinglio/main/launcher/"+$item.source) $tmp
      if((Get-Item $tmp).Length -lt 100){throw "Descarga incompleta"}
      Move-Item $tmp $target -Force
    } catch {
      Log ("Reloj de apertura: no pude actualizar "+$item.source+": "+$_.Exception.Message)
    } finally {Remove-Item $tmp -Force -ErrorAction SilentlyContinue}
  }
}


# El splash muestra el mismo cerebro naranja del Cuaderno Maestro.
# Actualizar SVG incluso si el acceso fue instalado en una versión anterior.
if(-not $CI){
  $brainSvg=Join-Path $Root 'brain-davinci.svg'
  $brainTemp=$brainSvg+'.download'
  try{
    Download-Text 'https://raw.githubusercontent.com/DuilioMF/doinglio/main/brain-davinci.svg' $brainTemp
    if((Get-Item $brainTemp).Length -lt 200){throw 'Cerebro SVG incompleto'}
    Move-Item $brainTemp $brainSvg -Force
  }catch{Log ('Cerebro en el inicio: '+$_.Exception.Message)}
  finally{Remove-Item $brainTemp -Force -ErrorAction SilentlyContinue}
  $brainIco=Join-Path $Root 'brain-davinci.ico'
  if(-not (Test-Path $brainIco)){
    $b64=Join-Path $Root 'brain-davinci.ico.b64'
    try{
      Download-Text 'https://raw.githubusercontent.com/DuilioMF/doinglio/main/launcher/brain-davinci.ico.b64' $b64
      [IO.File]::WriteAllBytes($brainIco,[Convert]::FromBase64String(([IO.File]::ReadAllText($b64)).Trim()))
      Log 'Ícono de cerebro ICO restaurado sin modificar el acceso del escritorio'
    }catch{Log ('No se pudo recuperar brain-davinci.ico: '+$_.Exception.Message)}
    finally{Remove-Item $b64 -Force -ErrorAction SilentlyContinue}
  }
}


function Expand-Repo([string]$Repo,[string]$Destination,[string]$Work){
  $zip = Join-Path $Work ($Repo + ".zip")
  $extract = Join-Path $Work ($Repo + "_extract")
  if(Test-Path $extract){ Remove-Item $extract -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $extract | Out-Null
  $url = "https://github.com/DuilioMF/$Repo/archive/refs/heads/main.zip"
  Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip -TimeoutSec 60
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [System.IO.Compression.ZipFile]::ExtractToDirectory($zip,$extract)
  $source = Get-ChildItem -Path $extract -Directory | Select-Object -First 1
  if($null -eq $source){ throw "No pude extraer $Repo" }
  New-Item -ItemType Directory -Force -Path $Destination | Out-Null
  Copy-Item -Path (Join-Path $source.FullName "*") -Destination $Destination -Recurse -Force
}

function Get-ManagedProcesses([string]$ScriptFullPath){
  # Solo detener procesos cuyos argumentos apuntan a NUESTRA instalacion.
  $match = [regex]::Escape($ScriptFullPath)
  try {
    @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" -ErrorAction Stop |
      Where-Object { $_.CommandLine -and $_.CommandLine -match $match })
  } catch {
    Log ("No pude consultar procesos propios de " + $ScriptFullPath + ": " + $_.Exception.Message)
    @()
  }
}
function Stop-ManagedBridge {
  # La tarea podria estar ejecutando el antiguo script residente.
  # No se borran credenciales, bases ni archivos de estado.
  try { & schtasks.exe /End /TN "CapitanRodolfoLocal" 2>$null | Out-Null } catch {}
  foreach($proc in @(Get-ManagedProcesses $Bridge)){
    if($proc.ProcessId -eq $PID){ continue }
    Log ("Deteniendo SOLO conector anterior PID=" + $proc.ProcessId)
    try { Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop }
    catch { Log ("ERROR deteniendo PID " + $proc.ProcessId + ": " + $_.Exception.Message) }
  }
  Start-Sleep -Milliseconds 400
}
function Get-ManagedWorkers {
  $paths=@($SqlWorker,
    (Join-Path $Runtime 'capitan-rodolfo\bridge\doinglio_sql_queue_worker.ps1'),
    'C:\Sistemas\DoingLio\bridge\doinglio_sql_queue_worker.ps1',
    'C:\Sistemas\DoingLio\capitan-rodolfo\bridge\doinglio_sql_queue_worker.ps1')
  $patterns=@($paths | ForEach-Object { [regex]::Escape($_) })
  $matcher='(?i)(?:^|\s)-File\s+["'']?(?:'+($patterns -join '|')+')(?:["'']|\s|$)'
  @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" -ErrorAction Stop |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine -match $matcher })
}
function Stop-ManagedWorker {
  # Stop only this installation's queue task and recognized worker scripts.
  try { & schtasks.exe /End /TN "CapitanRodolfoSqlQueue" 2>$null | Out-Null } catch {}
  foreach($proc in @(Get-ManagedWorkers)){
    Log ("Deteniendo trabajador WhatsApp anterior PID="+$proc.ProcessId)
    try{Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop}
    catch{if(Get-Process -Id $proc.ProcessId -ErrorAction SilentlyContinue){throw "No se pudo detener el trabajador WhatsApp anterior PID=$($proc.ProcessId)"}}
  }
  Start-Sleep -Milliseconds 400
  if(@(Get-ManagedWorkers).Count){throw "Todavia hay un trabajador WhatsApp de DoingLio anterior"}
  Remove-Item $WorkerStamp -Force -ErrorAction SilentlyContinue
}
function Stop-PreviousWeb {
  # El pid guardado puede haber sido reutilizado. Validar la linea de comandos.
  foreach($proc in @(Get-ManagedProcesses $ServerScript)){
    if($proc.ProcessId -eq $PID){ continue }
    Log ("Cerrando servidor web propio anterior PID=" + $proc.ProcessId)
    try { Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop }
    catch { Log ("ERROR cerrando web anterior: " + $_.Exception.Message) }
  }
  Remove-Item $WebPidFile,$WebPortFile -Force -ErrorAction SilentlyContinue
}

function Get-FreePort {
  foreach($p in @(8790,8791,18790,27890,37890)){
    try {
      $t=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$p)
      $t.Start()
      $t.Stop()
      return $p
    } catch {}
  }
  throw "No encontré un puerto local libre para DoingLio."
}

$ConnectorServiceStatusPath = "C:\Sistemas\DoingLio\data\capitan\estado.json"
function Get-ConnectorCandidatePorts {
  # El conector guarda el puerto REAL que eligio Windows en estado.json.
  $ports = @()
  if(Test-Path $ConnectorServiceStatusPath){
    try{
      $st=Get-Content $ConnectorServiceStatusPath -Raw | ConvertFrom-Json
      $actual=0
      if([int]::TryParse([string]$st.port,[ref]$actual) -and $actual -ge 1024 -and $actual -le 65535){
        $ports += $actual
      }
    }catch{Log ("No se pudo leer puerto de conector: " + $_.Exception.Message)}
  }
  $ports += @(8787,8797,18787,27877,37877,48787,57877)
  return @($ports | Select-Object -Unique)
}
function Test-Connector {
  foreach($p in @(Get-ConnectorCandidatePorts)){
    try {
      $r=Invoke-RestMethod -Uri ("http://127.0.0.1:"+$p+"/health") -TimeoutSec 1
      if($r.ok -and $r.service -eq "Capitan Rodolfo Local" -and
         [string]$r.version -eq $ExpectedConnectorVersion -and $r.apiSqlObject -eq $true){ return $p }
    } catch {}
  }
  return $null
}

# 1. Descargar SIEMPRE la ultima pagina y especialistas en una carpeta nueva.
$work = Join-Path $env:TEMP ("doinglio_" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $work | Out-Null
try {
  if(Test-Path $BuildRuntime){ Remove-Item $BuildRuntime -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $BuildRuntime | Out-Null

  Log "Descargando DoingLio main"
  Expand-Repo -Repo "doinglio" -Destination $BuildRuntime -Work $work
  Log "Descargando Capitan Rodolfo"
  Expand-Repo -Repo "capitan-rodolfo" -Destination (Join-Path $BuildRuntime "capitan-rodolfo") -Work $work
  Log "Descargando Ruben"
  Expand-Repo -Repo "ruben" -Destination (Join-Path $BuildRuntime "ruben") -Work $work
  Log "Descargando Lola Redes"
  Expand-Repo -Repo "lola-redes" -Destination (Join-Path $BuildRuntime "lola-redes") -Work $work

  # El codigo descargado y el bridge residente deben quedar en la MISMA version.
  # Antes de reemplazar el archivo, retirar solo instancias de nuestro conector viejo.
  $NewConnectorVersion = (Get-Content (Join-Path $BuildRuntime "capitan-rodolfo\VERSION") -Raw).Trim()
  if(-not $CI){
    $oldRunning = $false
    foreach($port in @(Get-ConnectorCandidatePorts)){
      try {
        $h=Invoke-RestMethod -Uri ("http://127.0.0.1:"+$port+"/health") -TimeoutSec 1
        if($h.ok -and $h.service -eq "Capitan Rodolfo Local" -and
           [string]$h.version -eq $NewConnectorVersion -and $h.apiSqlObject -eq $true){
          $oldRunning=$true
          Log ("Conector correcto v" + $NewConnectorVersion + " ya activo en " + $port)
          break
        }
      } catch {}
    }
    if(-not $oldRunning){
      Log ("Retirando conector anterior antes de activar v" + $NewConnectorVersion)
      Stop-ManagedBridge
    }
  }

  # Copiar y validar todos los componentes del mismo release antes de iniciar.
  $workerSource=Join-Path $BuildRuntime 'capitan-rodolfo\bridge\doinglio_sql_queue_worker.ps1'
  $coreSource=Join-Path $BuildRuntime 'capitan-rodolfo\bridge\doinglio_core_link.ps1'
  foreach($source in @($workerSource,$coreSource)){
    if(-not (Test-Path $source)){throw "El release de Capitan no incluye todos los componentes de WhatsApp"}
    $tokens=$null;$parseErrors=$null
    [System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$parseErrors)|Out-Null
    if($parseErrors.Count){throw "El componente WhatsApp descargado tiene errores de sintaxis"}
  }
  $workerHash=(Get-FileHash -LiteralPath $workerSource -Algorithm SHA256).Hash
  $workerMarker=$NewConnectorVersion+':'+$workerHash
  if(-not $CI){
    $previousMarker=if(Test-Path $WorkerStamp){(Get-Content -LiteralPath $WorkerStamp -Raw).Trim()}else{''}
    $workerProcesses=@(Get-ManagedWorkers)
    $WorkerNeedsRestart=($previousMarker -ne $workerMarker -or $workerProcesses.Count -ne 1 -or -not (Test-Path $SqlWorker))
    if(-not $WorkerNeedsRestart){$WorkerNeedsRestart=((Get-FileHash -LiteralPath $SqlWorker -Algorithm SHA256).Hash -ne $workerHash -or $workerProcesses[0].CommandLine -notmatch [regex]::Escape($SqlWorker))}
    if($WorkerNeedsRestart){Stop-ManagedWorker}
  }
  Copy-Item -LiteralPath $workerSource -Destination $SqlWorker -Force
  Copy-Item -LiteralPath $coreSource -Destination $CoreLink -Force
  Log ("Componentes WhatsApp sincronizados con Capitan v"+$NewConnectorVersion)

  # Copiar el componente SQL desde la misma version de Capitan que acabamos de bajar.
  Copy-Item (Join-Path $BuildRuntime "capitan-rodolfo\bridge\capitan_rodolfo_local.ps1") $Bridge -Force
  Copy-Item (Join-Path $BuildRuntime "capitan-rodolfo\VERSION") $VersionFile -Force
  # SP descargado en cada apertura. Solo el conector (con credenciales locales)
  # puede instalarlo si el usuario SQL tiene permiso de esquema.
  $circuitSource = Join-Path $BuildRuntime "capitan-rodolfo\sql\PA_CapitanRodolfo_CircuitoEstacion.sql"
  $circuitFolder = Join-Path $Connector "sql"
  if(Test-Path $circuitSource){
    New-Item -ItemType Directory -Path $circuitFolder -Force | Out-Null
    Copy-Item $circuitSource (Join-Path $circuitFolder "PA_CapitanRodolfo_CircuitoEstacion.sql") -Force
    Log "SP de circuito sincronizado desde GitHub. Instalacion automatica: solo si el usuario SQL cuenta con permisos."
  } else {
    Log "ADVERTENCIA: la descarga de Capitan no contiene el SP de circuito"
  }

  if(Test-Path (Join-Path $BuildRuntime "capitan-rodolfo\sp_allowlist.json")){
    Copy-Item (Join-Path $BuildRuntime "capitan-rodolfo\sp_allowlist.json") $Allowlist -Force
  }

  # Actualizar el servidor local desde GitHub.
  Download-Text "https://raw.githubusercontent.com/DuilioMF/doinglio/main/launcher/doinglio_web_server.ps1" $ServerScript

  Stop-PreviousWeb

  if(Test-Path $Runtime){ Remove-Item $Runtime -Recurse -Force }
  Move-Item $BuildRuntime $Runtime
  # Publicar el build descargado para el reloj de inicio.
  $runtimeBuild = Join-Path $Runtime 'BUILD'
  if(Test-Path $runtimeBuild){
    $actualBuild = (Get-Content $runtimeBuild -Raw).Trim()
    if($actualBuild -match '^\d+$'){
      [IO.File]::WriteAllText($CachedBuild,$actualBuild)
      Log ("Build disponible durante el inicio: D" + $actualBuild)
    }
  }
  Log "Pagina local actualizada"
}
catch {
  Log ("ERROR actualizando pagina: " + $_.Exception.Message)
  if(Test-Path $BuildRuntime){ Remove-Item $BuildRuntime -Recurse -Force -ErrorAction SilentlyContinue }
  if(-not (Test-Path (Join-Path $Runtime "index.html"))){ throw }
}
finally {
  Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

# La X del reloj cancela el inicio antes de habilitar la conexión SQL.
if(Test-Path $CancelFlag){
  Log 'Inicio cancelado desde la X del reloj; no abrir navegador.'
  exit 0
}

# 2. Levantar la conexion SQL local, verificar su version y recordar su puerto.
$ExpectedConnectorVersion = "desconocida"
if(Test-Path $VersionFile){ $ExpectedConnectorVersion = (Get-Content $VersionFile -Raw).Trim() }
Log ("Version esperada del conector: "+$ExpectedConnectorVersion)
if(-not $CI){
  $connectorPort = Test-Connector
  if(-not $connectorPort -and (Test-Path $Bridge)){
    try {
      $bridgeOut = Join-Path $Connector "bridge.out.log"
      $bridgeErr = Join-Path $Connector "bridge.err.log"
      $bridgeProcess = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @(
        "-NoProfile","-ExecutionPolicy","Bypass","-File",$Bridge,"-AppDir",$Connector,"-BackgroundChild"
      ) -RedirectStandardOutput $bridgeOut -RedirectStandardError $bridgeErr
      Log ("Conector SQL v"+$ExpectedConnectorVersion+" lanzado PID="+$bridgeProcess.Id+"; esperando health. stdout="+$bridgeOut+" stderr="+$bridgeErr)
    } catch {
      Log ("ERROR lanzando SQL: " + $_.Exception.Message)
    }
  }

  if(-not $connectorPort){
    for($i=0;$i -lt 30;$i++){
      Start-Sleep -Milliseconds 500
      $connectorPort = Test-Connector
      if($connectorPort){ break }
    }
  }

  if($connectorPort){
    Log ("Conector SQL v$ExpectedConnectorVersion listo puerto " + $connectorPort)
    # The worker is a separate process: start it after the bridge responds.
    try {
      if(-not (Test-Path $SqlWorker)){throw 'Falta el trabajador WhatsApp instalado'}
      if($WorkerNeedsRestart -or @(Get-ManagedWorkers).Count -eq 0){
        if(@(Get-ManagedWorkers).Count){Stop-ManagedWorker}
        $workerOut=Join-Path $Connector 'worker.out.log'
        $workerErr=Join-Path $Connector 'worker.err.log'
        $workerProcess=Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @(
          "-NoProfile","-ExecutionPolicy","Bypass","-File",$SqlWorker
        ) -RedirectStandardOutput $workerOut -RedirectStandardError $workerErr
        Start-Sleep -Milliseconds 700
        $workerProcess.Refresh()
        if($workerProcess.HasExited){throw 'El trabajador WhatsApp termino al iniciar. Revisar worker.err.log'}
        $hash=(Get-FileHash -LiteralPath $SqlWorker -Algorithm SHA256).Hash
        [IO.File]::WriteAllText($WorkerStamp,($ExpectedConnectorVersion+':'+$hash))
        Log ("Trabajador WhatsApp v"+$ExpectedConnectorVersion+" iniciado PID="+$workerProcess.Id)
      } else {
        Log ("Trabajador WhatsApp v"+$ExpectedConnectorVersion+" ya activo")
      }
    }catch{Log ("ERROR iniciando trabajador WhatsApp: "+$_.Exception.Message)}
    try {
      @{ok=$true;port=[int]$connectorPort;version=$ExpectedConnectorVersion;updatedAt=(Get-Date).ToString("o")} |
        ConvertTo-Json | Set-Content -Path (Join-Path $Runtime "connector.json") -Encoding UTF8
    } catch { Log ("No pude escribir connector.json: "+$_.Exception.Message) }
  } else {
    Log ("ERROR: el conector SQL v"+$ExpectedConnectorVersion+" no respondio /health luego de 15 segundos")
    try { if(Test-Path (Join-Path $Connector "bridge.err.log")){ Get-Content (Join-Path $Connector "bridge.err.log") -Tail 12 | ForEach-Object { Log ("bridge.err: "+$_) } } } catch {}
    try { if(Test-Path "C:\Sistemas\DoingLio\data\capitan\estado.json"){ Log ("Existe estado local en C:\Sistemas\DoingLio\data\capitan\estado.json") } } catch {}
    try {
      @{ok=$false;port=$null;version=$ExpectedConnectorVersion;updatedAt=(Get-Date).ToString("o")} |
        ConvertTo-Json | Set-Content -Path (Join-Path $Runtime "connector.json") -Encoding UTF8
    } catch {}
  }
}

# 3. Servir la copia local actualizada.
$webPort = Get-FreePort
$web = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -ArgumentList @(
  "-NoProfile","-ExecutionPolicy","Bypass","-File",$ServerScript,"-Root",$Runtime,"-Port",$webPort
)
[IO.File]::WriteAllText($WebPidFile,[string]$web.Id)
[IO.File]::WriteAllText($WebPortFile,[string]$webPort)

$ready=$false
for($i=0;$i -lt 20;$i++){
  Start-Sleep -Milliseconds 150
  try {
    $h=Invoke-RestMethod -Uri ("http://127.0.0.1:"+$webPort+"/_doinglio_health") -TimeoutSec 1
    if($h.ok){ $ready=$true; break }
  } catch {}
}
if(-not $ready){
  try{ Stop-Process -Id $web.Id -Force }catch{}
  throw "La pagina local no pudo iniciar."
}
Log ("Web local lista en puerto " + $webPort)
if(Test-Path $CancelFlag){
  Log 'Inicio cancelado; no abrir navegador.'
  try{Stop-Process -Id $web.Id -Force}catch{}
  exit 0
}

if($CI){
  try{ Stop-Process -Id $web.Id -Force }catch{}
  exit 0
}

# Abrir la versión descargada en una ventana inmersiva propia.
# Start-Process de una URL abre el navegador NORMAL (barra de direcciones).
# Modo --app evita pestanas/barra y --start-maximized pide a Windows/Chromium
# crear la ventana ya maximizada, sin pasar por fullscreen después del render.
# El perfil propio evita que una ventana anterior absorba los flags.
function Open-ImmersiveDoingLio([string]$Url) {
  $bases = @(
    [Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),
    [Environment]::GetEnvironmentVariable('ProgramFiles'),
    [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
  )
  $candidates = New-Object 'System.Collections.Generic.List[object]'
  foreach($base in $bases) {
    if([string]::IsNullOrWhiteSpace($base)){continue}
    foreach($relative in @('Microsoft\Edge\Application\msedge.exe','Google\Chrome\Application\chrome.exe')) {
      $executable = Join-Path $base $relative
      if((Test-Path $executable) -and -not @($candidates | Where-Object { $_.path -eq $executable }).Count) {
        $candidates.Add(@{path=$executable;name=if($relative.StartsWith('Microsoft')){'Edge'}else{'Chrome'}})
      }
    }
  }
  foreach($browser in $candidates) {
    try {
      $profile = Join-Path $Root ('browser-profile-' + $browser.name.ToLowerInvariant())
      New-Item -ItemType Directory -Path $profile -Force | Out-Null
      $args = @(
        '--app=' + $Url,
        '--start-maximized',
        '--new-window',
        '--no-first-run',
        '--no-default-browser-check',
        '--user-data-dir="' + $profile + '"'
      )
      $process = Start-Process -FilePath $browser.path -ArgumentList $args -PassThru -ErrorAction Stop
      Log ('DoingLio: ventana inmersiva sin barra con ' + $browser.name + '; PID=' + $process.Id)
      return $true
    } catch {
      Log ('No pude abrir ' + $browser.name + ' en modo aplicacion: ' + $_.Exception.Message)
    }
  }
  Log 'ADVERTENCIA: no se encontro Edge/Chrome funcional; abriendo URL en navegador habitual CON barra.'
  Start-Process $Url
  return $false
}

$desktopUrl = 'http://127.0.0.1:'+$webPort+'/?desktop=1'
$null = Open-ImmersiveDoingLio $desktopUrl
exit 0
