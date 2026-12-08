<#
.SYNOPSIS
Builds a minimal jlink Java 17 runtime for Windows release bundles.

.DESCRIPTION
Packages only the modules required by the JVM extension sidecar into a compact
jre/ folder (~38 MB) next to the Windows application executable so end users do
not need Java installed globally.
#>
param(
    [string]$JdkHome = $env:JAVA_HOME,
    [string]$OutputDir = ".\build\windows\x64\runner\Release\jre"
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($JdkHome)) {
    throw "JAVA_HOME is not set. Pass -JdkHome pointing to a JDK 17 installation."
}

$jlink = Join-Path $JdkHome "bin\jlink.exe"
if (-not (Test-Path $jlink)) {
    throw "jlink.exe not found at $jlink"
}

if (Test-Path $OutputDir) {
    Remove-Item -Recurse -Force $OutputDir
}

$modules = @(
    "java.base",
    "java.logging",
    "java.net.http",
    "java.naming",
    "java.sql",
    "java.xml",
    "java.desktop",
    "jdk.crypto.ec",
    "jdk.unsupported"
) -join ","

& $jlink `
    --add-modules $modules `
    --strip-debug `
    --no-man-pages `
    --no-header-files `
    --compress=2 `
    --output $OutputDir

Write-Host "Custom Windows JRE created at $OutputDir"
