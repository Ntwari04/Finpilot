# Creates the Android upload key and the git-ignored android/key.properties that release builds read.
# Run it yourself in PowerShell: it asks for a password, which is never printed.
#
# BACK UP the .jks file and the password somewhere safe, off this computer. Every future update of the app must be
# signed with the same key.
param(
    [string]$KeystorePath = (Join-Path $env:USERPROFILE 'finpilot-upload.jks'),
    [string]$PropertiesPath = (Join-Path $PSScriptRoot '..\mobile\android\key.properties'),
    [securestring]$Password
)
$ErrorActionPreference = 'Stop'

foreach ($path in $KeystorePath, $PropertiesPath) {
    if (Test-Path $path) { throw "$path already exists. Nothing was changed." }
}

$keytool = @(
    $(if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME 'bin\keytool.exe' }),
    'C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe',
    $((Get-Command keytool.exe -ErrorAction SilentlyContinue).Source)
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $keytool) { throw 'keytool.exe was not found. Install Android Studio or set JAVA_HOME.' }

function ConvertTo-Plain([securestring]$s) { [System.Net.NetworkCredential]::new('', $s).Password }

if (-not $Password) {
    $Password = Read-Host 'New key password (8 characters or more)' -AsSecureString
    $again = Read-Host 'Type it again' -AsSecureString
    if ((ConvertTo-Plain $Password) -cne (ConvertTo-Plain $again)) { throw 'The passwords differ. Nothing was changed.' }
}
$plain = ConvertTo-Plain $Password
if ($plain.Length -lt 8 -or $plain -notmatch '^[\x21-\x7E]+$') {
    throw 'Use 8 or more characters: letters, digits and symbols, no spaces or accents. Nothing was changed.'
}

$env:FINPILOT_KEY_PASSWORD = $plain
try {
    $ErrorActionPreference = 'Continue' # keytool reports progress on stderr
    & $keytool -genkeypair -keystore $KeystorePath -storetype PKCS12 -alias upload -keyalg RSA -keysize 2048 `
        -validity 10000 -dname 'CN=FinPilot' '-storepass:env' FINPILOT_KEY_PASSWORD '-keypass:env' FINPILOT_KEY_PASSWORD 2>&1 | Out-Null
    $ErrorActionPreference = 'Stop'
    if ($LASTEXITCODE -ne 0) { throw 'keytool could not create the key.' }
} finally {
    Remove-Item Env:FINPILOT_KEY_PASSWORD
}

# A .properties file treats a backslash as an escape character.
$escaped = $plain.Replace('\', '\\')
$store = (Resolve-Path $KeystorePath).Path.Replace('\', '/')
Set-Content -Path $PropertiesPath -Encoding ascii -Value @(
    "storeFile=$store"
    "storePassword=$escaped"
    "keyAlias=upload"
    "keyPassword=$escaped"
)
Write-Host "Key created: $KeystorePath"
Write-Host "Settings written: $PropertiesPath (git-ignored)"
Write-Host 'Back up the key file and the password now, somewhere other than this computer.'
