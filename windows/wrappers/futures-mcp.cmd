@echo off
rem Runs on the Electron that comes with Futures AI, so nothing else needs installing.
setlocal
set ELECTRON_RUN_AS_NODE=1
"%~dp0Futures AI.exe" "%~dp0resources\app.asar\dist\mcp.mjs" %*
