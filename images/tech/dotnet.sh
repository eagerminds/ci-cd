#!/usr/bin/env bash
# .NET runner: SDK from the base image + SonarScanner for .NET and trx2junit
# (JUnit reports for test reporters).
set -Eeuo pipefail
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
dotnet tool install --global dotnet-sonarscanner
dotnet tool install --global trx2junit
dotnet --version
