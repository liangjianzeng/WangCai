@echo off
call "D:/VisualStudio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul
set SDK=C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0
set SDKLIB=C:/Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0
set INCLUDE=%INCLUDE%;%SDK%\ucrt;%SDK%\um;%SDK%\shared
set LIB=%LIB%;%SDKLIB%\ucrt\x64;%SDKLIB%\um\x64
cl /O2 /fp:fast /EHsc /Fe:D:/MyWork/WangCai/tools/mem_bw_test.exe D:/MyWork/WangCai/tools/mem_bw_test.cpp
